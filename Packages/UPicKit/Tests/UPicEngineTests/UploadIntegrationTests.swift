import UPicLocalization
#if os(macOS)
import Foundation
import Darwin
import ImageIO
import UniformTypeIdentifiers
import Testing
@testable import UPicDomain
import UPicData
import UPicPlugins
@testable import UPicEngine

private enum FixtureFailure: Error { case timeout(String), serverExited(Int32, String) }

// Foundation Process termination notifications are tied to run loops and can hang
// when a Swift Testing task resumes on another executor thread. Own this test-only
// subprocess with POSIX primitives instead, with bounded cleanup and captured stderr.
private final class LoopbackProcess: @unchecked Sendable {
    let pid: pid_t
    let diagnostics: URL
    private var reaped = false

    init(script: URL, ready: URL, diagnostics: URL) throws {
        self.diagnostics = diagnostics
        var actions: posix_spawn_file_actions_t?
        posix_spawn_file_actions_init(&actions)
        defer { posix_spawn_file_actions_destroy(&actions) }
        posix_spawn_file_actions_addopen(&actions, STDIN_FILENO, "/dev/null", O_RDONLY, 0)
        posix_spawn_file_actions_addopen(&actions, STDOUT_FILENO, "/dev/null", O_WRONLY, 0)
        posix_spawn_file_actions_addopen(&actions, STDERR_FILENO, diagnostics.path, O_WRONLY | O_CREAT | O_TRUNC, 0o600)
        var attributes: posix_spawnattr_t?
        posix_spawnattr_init(&attributes)
        defer { posix_spawnattr_destroy(&attributes) }
        var defaultSignals = sigset_t()
        sigfillset(&defaultSignals)
        var emptyMask = sigset_t()
        sigemptyset(&emptyMask)
        posix_spawnattr_setsigdefault(&attributes, &defaultSignals)
        posix_spawnattr_setsigmask(&attributes, &emptyMask)
        posix_spawnattr_setflags(&attributes, Int16(POSIX_SPAWN_SETSIGDEF | POSIX_SPAWN_SETSIGMASK | POSIX_SPAWN_CLOEXEC_DEFAULT))
        var arguments: [UnsafeMutablePointer<CChar>?] = []
        for argument in ["/usr/bin/env", "python3", script.path, "--ready-file", ready.path] {
            arguments.append(strdup(argument))
        }
        arguments.append(nil)
        defer { for argument in arguments { free(argument) } }
        let inherited = ProcessInfo.processInfo.environment
        let path = inherited["PATH"] ?? "/usr/bin:/bin:/opt/homebrew/bin"
        var environmentValues = ["PATH=" + path, "PYTHONIOENCODING=utf-8", "PYTHONDONTWRITEBYTECODE=1"]
        for key in ["HOME", "TMPDIR", "DEVELOPER_DIR"] {
            if let value = inherited[key] { environmentValues.append("\(key)=\(value)") }
        }
        var environment: [UnsafeMutablePointer<CChar>?] = []
        for value in environmentValues {
            environment.append(strdup(value))
        }
        environment.append(nil)
        defer { for value in environment { free(value) } }
        var child: pid_t = 0
        let result = posix_spawn(&child, "/usr/bin/env", &actions, &attributes, &arguments, &environment)
        guard result == 0 else { throw POSIXError(POSIXErrorCode(rawValue: result) ?? .EIO) }
        pid = child
    }

    func stderrText() -> String {
        ((try? String(contentsOf: diagnostics, encoding: .utf8)) ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
    }

    func checkRunning() throws {
        var status: Int32 = 0
        if waitpid(pid, &status, WNOHANG) == pid {
            reaped = true
            throw FixtureFailure.serverExited(status, stderrText())
        }
    }

    func stop() {
        guard !reaped else { return }
        kill(pid, SIGTERM)
        var status: Int32 = 0
        for _ in 0..<50 {
            if waitpid(pid, &status, WNOHANG) == pid { reaped = true; return }
            usleep(10_000)
        }
        kill(pid, SIGKILL)
        _ = waitpid(pid, &status, 0)
        reaped = true
    }
}

private struct Observation: Decodable, Sendable {
    var method: String
    var path: String
    var authorization: String?
    var contentType: String
    var sha256: String
    var md5: String
    var byteCount: Int
    var bodyByteCount: Int
    var fields: [String: String]
    var filename: String?
    var fileField: String?
}

/// Pause after real JS has decoded a successful response, before history commits.
private actor FinishingGate: PluginExecuting {
    let runtime: QuickJSPluginRuntime
    private(set) var enteredCount = 0
    var entered: Bool { enteredCount > 0 }
    private var released = false
    private var continuations: [CheckedContinuation<Void, Never>] = []
    init(catalog: PluginCatalog) { runtime = QuickJSPluginRuntime(catalog: catalog) }
    func prepare(plugin: PluginPackage, context: PluginContext) async throws -> PreparedUpload {
        try await runtime.prepare(plugin: plugin, context: context)
    }
    func finish(plugin: PluginPackage, context: PluginContext, prepared: PreparedUpload, response: PluginResponse) async throws -> UploadResult {
        let result = try await runtime.finish(plugin: plugin, context: context, prepared: prepared, response: response)
        enteredCount += 1
        if !released { await withCheckedContinuation { continuations.append($0) } }
        return result
    }
    func open() {
        released = true
        let waiters = continuations
        continuations.removeAll()
        for continuation in waiters { continuation.resume() }
    }
}

private actor PreparationObserver: PluginExecuting {
    let runtime: QuickJSPluginRuntime
    private(set) var prepareCalls = 0
    init(catalog: PluginCatalog) { runtime = QuickJSPluginRuntime(catalog: catalog) }
    func prepare(plugin: PluginPackage, context: PluginContext) async throws -> PreparedUpload {
        prepareCalls += 1
        return try await runtime.prepare(plugin: plugin, context: context)
    }
    func finish(plugin: PluginPackage, context: PluginContext, prepared: PreparedUpload, response: PluginResponse) async throws -> UploadResult {
        try await runtime.finish(plugin: plugin, context: context, prepared: prepared, response: response)
    }
}

/// Sparse local files keep the cancellation test independent of network speed
/// and avoid writing a gigabyte merely to prepare a hashing fixture.
private struct LargePreparationFixture: Sendable {
    static let size: UInt64 = 1024 * 1024 * 1024
    static let marker = Data("uPic-preparation-cancellation-fixture".utf8)
    let job: UploadJob
    let source: URL
    let staged: URL

    static func make(in fixture: UploadFixture) async throws -> Self {
        let id = UUID()
        let source = fixture.root.appendingPathComponent("original-large-\(id).bin")
        let staged = fixture.store.stagingDirectory.appendingPathComponent("\(id).bin")
        try FileManager.default.createDirectory(at: fixture.store.stagingDirectory, withIntermediateDirectories: true)
        for file in [source, staged] {
            try marker.write(to: file)
            let handle = try FileHandle(forWritingTo: file)
            defer { try? handle.close() }
            try handle.truncate(atOffset: size)
            try handle.seek(toOffset: size - UInt64(marker.count))
            try handle.write(contentsOf: marker)
        }
        let job = UploadJob(id: id, destination: fixture.destination, pluginVersion: fixture.package.manifest.version,
                            filename: "large.bin", stagedFileName: staged.lastPathComponent, objectKey: "\(id).bin")
        try await fixture.store.saveJob(job)
        return Self(job: job, source: source, staged: staged)
    }

    func assertRetained() throws {
        for file in [source, staged] {
            let handle = try FileHandle(forReadingFrom: file)
            defer { try? handle.close() }
            #expect(try handle.seekToEnd() == Self.size)
            try handle.seek(toOffset: 0)
            #expect(try handle.read(upToCount: Self.marker.count) == Self.marker)
            try handle.seek(toOffset: Self.size - UInt64(Self.marker.count))
            #expect(try handle.read(upToCount: Self.marker.count) == Self.marker)
        }
    }

    /// Observe the actual reader descriptor, not a timer or a production flag.
    /// No other descriptor paths are retained or printed.
    func hasOpenReader() -> Bool {
        let expectedPath = staged.resolvingSymlinksInPath().path
        for name in (try? FileManager.default.contentsOfDirectory(atPath: "/dev/fd")) ?? [] {
            guard let descriptor = Int32(name) else { continue }
            var path = [CChar](repeating: 0, count: Int(MAXPATHLEN))
            guard fcntl(descriptor, F_GETPATH, &path) == 0 else { continue }
            let candidate = String(decoding: path.prefix { $0 != 0 }.map { UInt8(bitPattern: $0) }, as: UTF8.self)
            if URL(fileURLWithPath: candidate).resolvingSymlinksInPath().path == expectedPath { return true }
        }
        return false
    }
}

/// Real loopback HTTP, real QuickJS, real file upload, and real Core Data persistence.
/// The fixture intentionally does not use Keychain or any cloud-provider credentials.
private final class UploadFixture: @unchecked Sendable {
    let root: URL
    let process: LoopbackProcess
    let origin: String
    let store: LibraryStore
    let catalog: PluginCatalog
    let package: PluginPackage
    let transfer: NativeTransfer
    let coordinator: UploadCoordinator
    let source: URL
    let payload: Data
    var destination: Destination

    private init(root: URL, process: LoopbackProcess, origin: String, store: LibraryStore, catalog: PluginCatalog,
                 package: PluginPackage, transfer: NativeTransfer, coordinator: UploadCoordinator,
                 source: URL, payload: Data, destination: Destination) {
        self.root = root; self.process = process; self.origin = origin; self.store = store
        self.catalog = catalog; self.package = package; self.transfer = transfer; self.coordinator = coordinator
        self.source = source; self.payload = payload; self.destination = destination
    }

    private static let defaultPayload: Data = Data((0..<(1024 * 1024 + 257)).map { UInt8(truncatingIfNeeded: $0) })

    static func make(path: String = "/upload", multipart: Bool = false, trusted: Bool = true,
                     acceptedStatus: Int = 200, finishFailure: Bool = false,
                     fileSaveCapability: FileSaveCapability? = nil) async throws -> UploadFixture {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("UPicUploadIntegration-\(UUID())")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let ready = root.appendingPathComponent("server.json")
        var project = URL(fileURLWithPath: #filePath)
        for _ in 0..<5 { project.deleteLastPathComponent() }
        let server = project.appendingPathComponent("Scripts/mock-upload-server.py")
        let process = try LoopbackProcess(script: server, ready: ready, diagnostics: root.appendingPathComponent("server-error.log"))
        do {
            let deadline = ContinuousClock.now.advanced(by: .seconds(15))
            while !FileManager.default.fileExists(atPath: ready.path) {
                try process.checkRunning()
                guard ContinuousClock.now < deadline else {
                    let details = process.stderrText()
                    let message = details.isEmpty ? "Python loopback server startup" : "Python loopback server startup: \(details)"
                    throw FixtureFailure.timeout(message)
                }
                try await Task.sleep(for: .milliseconds(20))
            }
            struct Ready: Decodable { var origin: String }
            let origin = try JSONDecoder().decode(Ready.self, from: Data(contentsOf: ready)).origin
            let store = try LibraryStore(directory: root.appendingPathComponent("library"))
            let catalog = try PluginCatalog(rootDirectory: root.appendingPathComponent("plugins"))
            let packageDirectory = root.appendingPathComponent("test-package")
            try FileManager.default.createDirectory(at: packageDirectory, withIntermediateDirectories: true)
            let manifest = PluginManifest(id: "test.local-upload", name: "Loopback test plugin", version: "1.0.0",
                sdkVersion: fileSaveCapability == nil || fileSaveCapability == .serverAssigned ? 1 : 2,
                publisher: "Local tests", description: "Synthetic protocol for isolated engine integration tests",
                endpointFields: ["endpoint"], fields: [
                    .init(id: "endpoint", label: "Loopback endpoint", required: true),
                    .init(id: "accessToken", label: "Fixture token", type: .secret, required: true)
                ], requiredCapabilities: fileSaveCapability == nil || fileSaveCapability == .serverAssigned ? nil : ["upload.naming"],
                fileSaveCapability: fileSaveCapability)
            try JSONEncoder().encode(manifest).write(to: packageDirectory.appendingPathComponent("manifest.json"))
            let script = #"""
            function prepareUpload(ctx) {
              if (ctx.config.accessToken !== undefined || !ctx.secrets.accessToken) {
                throw new Error("Fixture secret was not separated from public configuration");
              }
              var multipart = ctx.config.multipart === "true";
              return {
                url: ctx.config.endpoint + ctx.config.path,
                method: multipart || ctx.config.path !== "/upload" ? "POST" : "PUT",
                headers: { Authorization: "Bearer " + ctx.secrets.accessToken },
                body: multipart ? { kind: "multipart", fileField: "upload", fields: {
                  description: "你好 +%&=\r\nnext", expectedSHA256: ctx.file.sha256
                }} : { kind: "file" },
                idempotent: false
              };
            }
            function finishUpload(ctx) {
              if (ctx.config.accessToken !== undefined || ctx.prepared.headers.Authorization !== "Bearer " + ctx.secrets.accessToken) {
                throw new Error("Fixture finish did not preserve its original secret snapshot");
              }
              if (ctx.response.status !== Number(ctx.config.acceptedStatus) || ctx.config.finishFailure === "true") {
                throw new Error("Fixture HTTP rejection: " + ctx.response.body + ctx.secrets.accessToken);
              }
              var received = JSON.parse(ctx.response.body);
              if (received.sha256 !== ctx.file.sha256 || received.md5 !== ctx.file.md5 || received.byteCount !== ctx.file.size) {
                throw new Error("Bytes received by Python do not match the host digest");
              }
              return { url: received.url, remoteID: received.sha256 };
            }
            """#
            try Data(script.utf8).write(to: packageDirectory.appendingPathComponent("plugin.js"))
            let package = try await catalog.install(from: packageDirectory)
            #expect(try await !catalog.isTrusted(package))
            if trusted { try await catalog.setTrusted(package, trusted: true) }
            let transfer = try NativeTransfer(directory: root.appendingPathComponent("receipts"))
            let coordinator = UploadCoordinator(store: store, catalog: catalog, runtime: QuickJSPluginRuntime(catalog: catalog),
                transfer: transfer)
            let source = root.appendingPathComponent("payload.bin")
            // Cross the 1 MiB streaming buffer boundary and include arbitrary non-UTF-8 bytes.
            let payload = Self.defaultPayload
            try payload.write(to: source)
            var destination = Destination(name: "Local fixture", pluginID: manifest.id,
                configuration: ["endpoint": origin, "path": path, "multipart": String(multipart),
                                "accessToken": "synthetic-test-only",
                                "acceptedStatus": String(acceptedStatus), "finishFailure": String(finishFailure)])
            try await store.saveDestination(destination)
            destination = try #require(await store.snapshot().destinations.first { $0.id == destination.id })
            return UploadFixture(root: root, process: process, origin: origin, store: store, catalog: catalog,
                package: package, transfer: transfer, coordinator: coordinator, source: source, payload: payload, destination: destination)
        } catch {
            process.stop()
            try? FileManager.default.removeItem(at: root)
            throw error
        }
    }

    func close() {
        process.stop()
        try? FileManager.default.removeItem(at: root)
    }

    func enqueue() async throws -> UUID {
        try #require(await coordinator.enqueue(files: [source], destination: destination).first)
    }

    func saveQueuedJob(state: UploadState = .queued) async throws -> UUID {
        let id = UUID()
        let staged = try UploadFiles.stage(source, directory: store.stagingDirectory, id: id, options: .init())
        try await store.saveJob(UploadJob(id: id, destination: destination, pluginVersion: "1.0.0", filename: "payload.bin",
            stagedFileName: staged.lastPathComponent, objectKey: id.uuidString + ".bin", state: state))
        return id
    }

    func terminal(_ id: UUID) async throws -> UploadJob {
        let deadline = ContinuousClock.now.advanced(by: .seconds(8))
        while ContinuousClock.now < deadline {
            if let job = try await store.snapshot().jobs.first(where: { $0.id == id }), job.state.isTerminal { return job }
            try await Task.sleep(for: .milliseconds(20))
        }
        throw FixtureFailure.timeout("terminal upload state")
    }

    func waitForTaskRelease(_ id: UUID) async throws {
        let url = store.directory.appendingPathComponent("TaskLocks/\(id.uuidString)")
        let descriptor = open(url.path, O_RDWR | O_CLOEXEC)
        guard descriptor >= 0 else {
            if errno == ENOENT { return }
            throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
        }
        defer { Darwin.close(descriptor) }
        let deadline = ContinuousClock.now.advanced(by: .seconds(8))
        while ContinuousClock.now < deadline {
            if flock(descriptor, LOCK_EX | LOCK_NB) == 0 {
                flock(descriptor, LOCK_UN)
                return
            }
            guard errno == EWOULDBLOCK else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
            try await Task.sleep(for: .milliseconds(1))
        }
        throw FixtureFailure.timeout("upload task file lock release")
    }

    func events() async throws -> [Observation] {
        let (data, response) = try await URLSession.shared.data(from: URL(string: origin + "/events")!)
        #expect((response as? HTTPURLResponse)?.statusCode == 200)
        return try JSONDecoder().decode([Observation].self, from: data)
    }

    func waitForReceived(_ path: String) async throws {
        let deadline = ContinuousClock.now.advanced(by: .seconds(5))
        while ContinuousClock.now < deadline {
            if try await events().contains(where: { $0.path == path }) { return }
            try await Task.sleep(for: .milliseconds(20))
        }
        throw FixtureFailure.timeout("server receipt at \(path)")
    }

    func release() async throws {
        var request = URLRequest(url: URL(string: origin + "/release")!)
        request.httpMethod = "POST"
        _ = try await URLSession.shared.data(for: request)
    }
}

@Suite(.serialized)
struct UploadInvocationIntegrationTests {
    @Test func emptyInvocationDoesNotAdmitOrResumeAnyLibraryJob() async throws {
        let fixture = try await UploadFixture.make(); defer { fixture.close() }
        _ = try await fixture.saveQueuedJob()
        let before = try await fixture.store.snapshot().jobs
        let generation = try await fixture.store.accountGeneration()
        let invocation = UploadInvocation(store: fixture.store, catalog: fixture.catalog, checkpoints: MemoryUploadCheckpointStore())
        await #expect(throws: UPicError.self) {
            try await invocation.upload(files: [], destination: fixture.destination, expectedGeneration: generation)
        }
        #expect(try await fixture.store.snapshot().jobs == before)
        #expect(try await fixture.events().isEmpty)
    }

    @Test func removingAnActiveInvocationJobReportsTheChangeWithoutInventingSuccess() async throws {
        let fixture = try await UploadFixture.make(path: "/hold"); defer { fixture.close() }
        let generation = try await fixture.store.accountGeneration()
        let invocation = UploadInvocation(store: fixture.store, catalog: fixture.catalog, checkpoints: MemoryUploadCheckpointStore())
        let upload = Task { try await invocation.upload(files: [fixture.source], destination: fixture.destination,
                                                       expectedGeneration: generation) }
        defer { upload.cancel() }
        try await waitForRequests(1, fixture: fixture)
        let job = try #require(await fixture.store.snapshot().jobs.first)
        #expect(job.state == .uploading)
        #expect(job.suppressAutoCopy == true)
        try await fixture.store.deleteJob(id: job.id, expectedGeneration: generation)
        do {
            _ = try await upload.value
            Issue.record("A removed invocation job must not return an empty or successful result.")
        } catch {
            #expect(error.localizedDescription == L10n.tr("本次上传任务已被重新尝试或移除，请在 uPic 中检查任务和历史。"))
        }
        try await fixture.waitForTaskRelease(job.id)
        let after = try await fixture.store.snapshot()
        #expect(after.jobs.isEmpty && after.records.isEmpty)
    }

    @Test func cancellingInvocationLeavesMainAppsRetryRunningWhileStoppingItsOtherFile() async throws {
        let fixture = try await UploadFixture.make(path: "/reject-once-hold"); defer { fixture.close() }
        let generation = try await fixture.store.accountGeneration()
        let checkpoints = MemoryUploadCheckpointStore()
        let invocation = UploadInvocation(store: fixture.store, catalog: fixture.catalog, checkpoints: checkpoints)
        let upload = Task { try await invocation.upload(files: [fixture.source, fixture.source],
            destination: fixture.destination, expectedGeneration: generation) }
        defer { upload.cancel() }
        let original = try await waitingBatch(fixture)
        let failed = try #require(original.first { $0.state == .failed })
        let waiting = try #require(original.first { $0.state == .uploading })
        try await fixture.waitForTaskRelease(failed.id)
        // Allow the caller's normal 400 ms polling to observe the first terminal
        // result before another process changes it; no production fixture hook.
        try await Task.sleep(for: .milliseconds(900))
        let app = try mainAppCoordinator(fixture, checkpoints: checkpoints)
        try await app.retry(failed.id, expectedGeneration: generation)
        try await waitForRequests(3, fixture: fixture)
        let retry = try #require(await fixture.store.snapshot().jobs.first { $0.id == failed.id })
        #expect(retry.state == .uploading && retry.executionAttemptID != failed.executionAttemptID)
        #expect(failed.suppressAutoCopy == true && waiting.suppressAutoCopy == true)
        #expect(retry.suppressAutoCopy != true)

        upload.cancel()
        await #expect(throws: CancellationError.self) { try await upload.value }
        let after = try await fixture.store.snapshot(expectedGeneration: generation).jobs
        #expect(after.first { $0.id == retry.id }?.executionAttemptID == retry.executionAttemptID)
        #expect(after.first { $0.id == retry.id }?.state == .uploading)
        #expect(after.first { $0.id == waiting.id }?.state == .cancelled)
        try await fixture.release()
        #expect(try await fixture.terminal(retry.id).state == .succeeded)
        try await fixture.waitForTaskRelease(retry.id)
        try await fixture.waitForTaskRelease(waiting.id)
        #expect(try await fixture.store.snapshot().records.map(\.id) == [retry.id])
    }

    @Test func invocationReportsItsOriginalFailureInsteadOfReturningMainAppsRetryResult() async throws {
        let fixture = try await UploadFixture.make(path: "/reject-once-hold"); defer { fixture.close() }
        let generation = try await fixture.store.accountGeneration()
        let checkpoints = MemoryUploadCheckpointStore()
        let invocation = UploadInvocation(store: fixture.store, catalog: fixture.catalog, checkpoints: checkpoints)
        let upload = Task { try await invocation.upload(files: [fixture.source, fixture.source],
            destination: fixture.destination, expectedGeneration: generation) }
        defer { upload.cancel() }
        let original = try await waitingBatch(fixture)
        let failed = try #require(original.first { $0.state == .failed })
        let waiting = try #require(original.first { $0.state == .uploading })
        try await fixture.waitForTaskRelease(failed.id)
        try await Task.sleep(for: .milliseconds(900))
        let app = try mainAppCoordinator(fixture, checkpoints: checkpoints)
        try await app.retry(failed.id, expectedGeneration: generation)
        try await waitForRequests(3, fixture: fixture)
        try await fixture.release()
        do {
            _ = try await upload.value
            Issue.record("The invocation must not return the main app's replacement result.")
        } catch {
            let originalFailure = try #require(failed.errorMessage)
            #expect(error.localizedDescription == L10n.tr("\(1) 个文件已上传，\(1) 个未完成。已完成链接已保留在 uPic 历史中：\(originalFailure)"))
        }
        #expect(try await fixture.terminal(failed.id).state == .succeeded)
        #expect(try await fixture.terminal(waiting.id).state == .succeeded)
        try await fixture.waitForTaskRelease(failed.id)
        try await fixture.waitForTaskRelease(waiting.id)
        #expect(try await fixture.store.snapshot().records.count == 2)
    }

    @Test func invocationReturnsInputOrderAndNeverSchedulesAnOldQueuedJob() async throws {
        let fixture = try await UploadFixture.make(); defer { fixture.close() }
        let old = try await fixture.saveQueuedJob()
        let oldJob = try #require(await fixture.store.snapshot().jobs.first { $0.id == old })
        let generation = try await fixture.store.accountGeneration()
        let other = fixture.root.appendingPathComponent("different.bin")
        try Data([1, 4, 9]).write(to: other)
        let invocation = UploadInvocation(store: fixture.store, catalog: fixture.catalog, checkpoints: MemoryUploadCheckpointStore())
        let output = try await invocation.upload(files: [other, fixture.source], destination: fixture.destination,
                                                 expectedGeneration: generation)
        let jobs = try await fixture.store.snapshot().jobs
        #expect(jobs.first { $0.id == old } == oldJob)
        let own = jobs.filter { $0.id != old }.sorted { $0.position < $1.position }
        #expect(output.count == 2 && output[0] != output[1])
        #expect(own.map(\.filename) == ["different.bin", "payload.bin"])
        #expect(output == own.compactMap(\.resultURL))
        #expect(try await fixture.events().count == 2)
        for job in own { try await fixture.waitForTaskRelease(job.id) }
    }

    private func mainAppCoordinator(_ fixture: UploadFixture, checkpoints: MemoryUploadCheckpointStore) throws -> UploadCoordinator {
        let transfer = try NativeTransfer(directory: fixture.store.directory.appendingPathComponent("Receipts"))
        return UploadCoordinator(store: fixture.store, catalog: fixture.catalog,
            runtime: QuickJSPluginRuntime(catalog: fixture.catalog), transfer: transfer, checkpoints: checkpoints)
    }

    private func waitingBatch(_ fixture: UploadFixture) async throws -> [UploadJob] {
        let deadline = ContinuousClock.now.advanced(by: .seconds(8))
        while ContinuousClock.now < deadline {
            let jobs = try await fixture.store.snapshot().jobs
            if jobs.count == 2, jobs.filter({ $0.state == .failed }).count == 1,
               jobs.filter({ $0.state == .uploading }).count == 1, try await fixture.events().count == 2 { return jobs }
            try await Task.sleep(for: .milliseconds(20))
        }
        throw FixtureFailure.timeout("one original failure and one held invocation file")
    }

    private func waitForRequests(_ count: Int, fixture: UploadFixture) async throws {
        let deadline = ContinuousClock.now.advanced(by: .seconds(8))
        while ContinuousClock.now < deadline {
            if try await fixture.events().count == count { return }
            try await Task.sleep(for: .milliseconds(20))
        }
        throw FixtureFailure.timeout("main app retry reaching the real HTTP server")
    }
}

@Suite(.serialized)
struct UploadIntegrationTests {
    @Test func closingOldShareAdmissionCannotCancelAnotherCoordinatorsRetry() async throws {
        let fixture = try await UploadFixture.make(path: "/reject-once-hold"); defer { fixture.close() }
        let share = UploadCoordinator(store: fixture.store, catalog: fixture.catalog,
            runtime: QuickJSPluginRuntime(catalog: fixture.catalog), transfer: fixture.transfer, executionScope: .newJobsOnly)
        let generation = try await fixture.store.accountGeneration()
        let id = try #require(await share.enqueue(files: [fixture.source], destination: fixture.destination,
                                                  expectedGeneration: generation).first)
        #expect(try await fixture.terminal(id).state == .failed)
        try await fixture.waitForTaskRelease(id)
        let appTransfer = try NativeTransfer(directory: fixture.root.appendingPathComponent("receipts"))
        let app = UploadCoordinator(store: fixture.store, catalog: fixture.catalog,
            runtime: QuickJSPluginRuntime(catalog: fixture.catalog), transfer: appTransfer)
        try await app.retry(id, expectedGeneration: generation)
        let deadline = ContinuousClock.now.advanced(by: .seconds(5))
        while try await fixture.events().count < 2, ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(10))
        }
        #expect(try await fixture.events().count == 2)
        #expect(try await fixture.store.snapshot().jobs.first?.state == .uploading)

        // Same attempt-scoped action used by ShareUploadAdmission.stop.
        try await share.cancelOwnedAdmissions([id], expectedGeneration: generation)

        #expect(try await fixture.store.snapshot().jobs.first?.state == .uploading)
        try await fixture.release()
        #expect(try await fixture.terminal(id).state == .succeeded)
        try await fixture.waitForTaskRelease(id)
        #expect(try await fixture.store.snapshot().records.map(\.id) == [id])
    }

    @Test func shareAdmissionCannotCancelOrOwnARetryWhenTheAppExecutedItsOriginalAttempt() async throws {
        let fixture = try await UploadFixture.make(path: "/hold"); defer { fixture.close() }
        let share = UploadCoordinator(store: fixture.store, catalog: fixture.catalog,
            runtime: QuickJSPluginRuntime(catalog: fixture.catalog), transfer: fixture.transfer, executionScope: .newJobsOnly)
        let generation = try await fixture.store.accountGeneration()
        // Fill the share coordinator's real capacity so the app, not the share
        // process, executes the fourth admitted job. Its original share grant
        // therefore has not received a local completion callback to retire it.
        var blockers: [UUID] = []
        for _ in 0..<3 {
            blockers += try await share.enqueue(files: [fixture.source], destination: fixture.destination,
                                                expectedGeneration: generation)
        }
        let capacityDeadline = ContinuousClock.now.advanced(by: .seconds(5))
        while try await fixture.events().count < 3, ContinuousClock.now < capacityDeadline {
            try await Task.sleep(for: .milliseconds(10))
        }
        #expect(try await fixture.events().count == 3)
        var target = Destination(name: "Retry target", pluginID: fixture.destination.pluginID,
                                 configuration: fixture.destination.configuration)
        target.configuration["path"] = "/reject-once-hold"
        target = try await fixture.store.saveDestination(target, intent: .create, expectedGeneration: generation)
        let id = try #require(await share.enqueue(files: [fixture.source], destination: target,
                                                  expectedGeneration: generation).first)
        let original = try #require(await fixture.store.snapshot().jobs.first { $0.id == id })
        #expect(original.state == .queued)
        let appTransfer = try NativeTransfer(directory: fixture.root.appendingPathComponent("receipts"))
        let app = UploadCoordinator(store: fixture.store, catalog: fixture.catalog,
            runtime: QuickJSPluginRuntime(catalog: fixture.catalog), transfer: appTransfer)
        await app.runPending()
        #expect(try await fixture.terminal(id).state == .failed)
        try await fixture.waitForTaskRelease(id)
        try await app.retry(id, expectedGeneration: generation)
        let retryDeadline = ContinuousClock.now.advanced(by: .seconds(5))
        while try await fixture.events().count < 5, ContinuousClock.now < retryDeadline {
            try await Task.sleep(for: .milliseconds(10))
        }
        #expect(try await fixture.events().count == 5)
        let retry = try #require(await fixture.store.snapshot().jobs.first { $0.id == id })
        #expect(retry.state == .uploading)
        #expect(retry.executionAttemptID != original.executionAttemptID)
        #expect(retry.pluginVersion == original.pluginVersion)

        try await share.cancelOwnedAdmissions([id], expectedGeneration: generation)
        #expect(try await fixture.store.snapshot().jobs.first { $0.id == id } == retry)
        try await fixture.release()
        #expect(try await fixture.terminal(id).state == .succeeded)
        try await fixture.waitForTaskRelease(id)
        for blocker in blockers {
            #expect(try await fixture.terminal(blocker).state == .succeeded)
            try await fixture.waitForTaskRelease(blocker)
        }
        #expect(await share.ownedResultJobIDs(in: generation) == Set(blockers))
        #expect(try await fixture.store.snapshot().records.contains { $0.id == id })
    }

    @Test func shareScopeLeavesOldQueueUntouchedAndExecutesItsOwnNewUpload() async throws {
        let fixture = try await UploadFixture.make(); defer { fixture.close() }
        let oldID = try await fixture.saveQueuedJob()
        let oldJob = try #require(await fixture.store.snapshot().jobs.first)
        let share = UploadCoordinator(store: fixture.store, catalog: fixture.catalog,
            runtime: QuickJSPluginRuntime(catalog: fixture.catalog), transfer: fixture.transfer, executionScope: .newJobsOnly)

        // Initial and subsequent monitor passes have no implicit admission.
        await share.runPending(); await share.runPending()
        #expect(try await fixture.store.snapshot().jobs == [oldJob])
        #expect(try await fixture.events().isEmpty)

        let ownID = try #require(await share.enqueue(files: [fixture.source], destination: fixture.destination).first)
        #expect(try await fixture.terminal(ownID).state == .succeeded)
        try await fixture.waitForTaskRelease(ownID)
        await share.runPending()
        let snapshot = try await fixture.store.snapshot()
        #expect(snapshot.jobs.first(where: { $0.id == oldID }) == oldJob)
        #expect(snapshot.records.map(\.id) == [ownID])
        #expect(try await fixture.events().count == 1)
        let generation = try await fixture.store.accountGeneration()
        #expect(await share.ownedResultJobIDs(in: generation) == [ownID])
    }

    @Test func shareDoesNotAdoptAnotherCoordinatorsRetryAfterItsOwnAttemptEnds() async throws {
        let fixture = try await UploadFixture.make(path: "/reject"); defer { fixture.close() }
        let share = UploadCoordinator(store: fixture.store, catalog: fixture.catalog,
            runtime: QuickJSPluginRuntime(catalog: fixture.catalog), transfer: fixture.transfer, executionScope: .newJobsOnly)
        let ownID = try #require(await share.enqueue(files: [fixture.source], destination: fixture.destination).first)
        #expect(try await fixture.terminal(ownID).state == .failed)
        try await fixture.waitForTaskRelease(ownID)
        let generation = try await fixture.store.accountGeneration()
        #expect(await share.ownedResultJobIDs(in: generation).isEmpty)
        // Do not run a share monitor pass: terminal persistence itself must
        // retire the original execution grant, before any later snapshot.

        // Occupy the other coordinator's actual three-job capacity. Its retry
        // is now a real committed queued attempt, without racing its upload.
        fixture.destination.configuration["path"] = "/hold"
        var blockers: [UUID] = []
        for _ in 0..<3 { blockers.append(try await fixture.saveQueuedJob()) }
        let library = fixture.coordinator
        let schedulers = (0..<3).map { _ in Task { await library.runPending() } }
        let deadline = ContinuousClock.now.advanced(by: .seconds(8))
        var allReceived = false
        while ContinuousClock.now < deadline {
            if try await fixture.events().filter({ $0.path == "/hold" }).count == 3 { allReceived = true; break }
            try await Task.sleep(for: .milliseconds(10))
        }
        guard allReceived else {
            for id in blockers { try? await library.cancel(id) }
            try? await fixture.release()
            for scheduler in schedulers { await scheduler.value }
            throw FixtureFailure.timeout("three occupied library upload slots")
        }
        try await library.retry(ownID)
        await library.runPending()
        await share.runPending()
        #expect(try await fixture.store.snapshot().jobs.first(where: { $0.id == ownID })?.state == .queued)
        #expect(try await fixture.events().count == 4)
        #expect(try await fixture.store.snapshot().records.isEmpty)

        // Explicit cleanup also prevents a deferred library scheduler from
        // starting the retry as its three slots become available.
        try await library.cancel(ownID)
        for id in blockers { try await library.cancel(id) }
        try await fixture.release()
        for scheduler in schedulers { await scheduler.value }
    }

    @Test func shareScopeCanCancelItsUploadWithoutRunningTheOldQueue() async throws {
        let fixture = try await UploadFixture.make(path: "/hold"); defer { fixture.close() }
        let oldID = try await fixture.saveQueuedJob()
        let share = UploadCoordinator(store: fixture.store, catalog: fixture.catalog,
            runtime: QuickJSPluginRuntime(catalog: fixture.catalog), transfer: fixture.transfer, executionScope: .newJobsOnly)
        let ownID = try #require(await share.enqueue(files: [fixture.source], destination: fixture.destination).first)
        try await fixture.waitForReceived("/hold")
        #expect(try await fixture.store.snapshot().jobs.first(where: { $0.id == ownID })?.state == .uploading)
        let generation = try await fixture.store.accountGeneration()
        try await share.cancelOwnedAdmissions([ownID], expectedGeneration: generation)
        try await fixture.waitForTaskRelease(ownID)
        await share.runPending()
        #expect(try await fixture.terminal(ownID).state == .cancelled)
        #expect(try await fixture.store.snapshot().jobs.first(where: { $0.id == oldID })?.state == .queued)
        #expect(try await fixture.store.snapshot().records.isEmpty)
        #expect(try await fixture.events().count == 1)
        try await fixture.release()
    }

    @Test func shareScopeExplicitRetryAdmitsOnlyTheChosenOldFailure() async throws {
        let fixture = try await UploadFixture.make(); defer { fixture.close() }
        let oldID = try await fixture.saveQueuedJob()
        let failedID = try await fixture.saveQueuedJob(state: .failed)
        let share = UploadCoordinator(store: fixture.store, catalog: fixture.catalog,
            runtime: QuickJSPluginRuntime(catalog: fixture.catalog), transfer: fixture.transfer, executionScope: .newJobsOnly)
        await share.runPending()
        #expect(try await fixture.events().isEmpty)
        try await share.retry(failedID)
        #expect(try await fixture.terminal(failedID).state == .succeeded)
        try await fixture.waitForTaskRelease(failedID)
        await share.runPending()
        #expect(try await fixture.store.snapshot().jobs.first(where: { $0.id == oldID })?.state == .queued)
        #expect(try await fixture.store.snapshot().records.map(\.id) == [failedID])
        #expect(try await fixture.events().count == 1)
    }

    @Test func shareScopeDoesNotReuseAdmissionAfterLeavingAndReturningToAnAccount() async throws {
        let fixture = try await UploadFixture.make(path: "/hold"); defer { fixture.close() }
        _ = try await fixture.store.activateCloudAccount("share-account-a")
        fixture.destination = try #require(await fixture.store.snapshot().destinations.first)
        let oldID = try await fixture.saveQueuedJob()
        let share = UploadCoordinator(store: fixture.store, catalog: fixture.catalog,
            runtime: QuickJSPluginRuntime(catalog: fixture.catalog), transfer: fixture.transfer, executionScope: .newJobsOnly)
        let ownID = try #require(await share.enqueue(files: [fixture.source], destination: fixture.destination).first)
        try await fixture.waitForReceived("/hold")
        _ = try await fixture.store.activateCloudAccount("share-account-b")
        await share.stopForAccountChange()
        try await fixture.waitForTaskRelease(ownID)
        #expect(try await fixture.store.snapshot().jobs.isEmpty)
        #expect(try await fixture.store.snapshot().records.isEmpty)
        try await fixture.release()

        _ = try await fixture.store.activateCloudAccount("share-account-a")
        let restored = try await fixture.store.snapshot()
        #expect(restored.jobs.first(where: { $0.id == oldID })?.state == .queued)
        #expect(restored.jobs.first(where: { $0.id == ownID })?.state == .uploading)
        await share.runPending()
        #expect(try await fixture.store.snapshot().jobs == restored.jobs)
        #expect(try await fixture.store.snapshot().records.isEmpty)
        #expect(try await fixture.events().count == 1)

        // The same share coordinator may admit a newly selected batch under
        // the fresh generation, without adopting the archived unfinished one.
        let nextID = try #require(await share.enqueue(files: [fixture.source], destination: fixture.destination).first)
        #expect(try await fixture.terminal(nextID).state == .succeeded)
        try await fixture.waitForTaskRelease(nextID)
        #expect(try await fixture.store.snapshot().jobs.first(where: { $0.id == ownID })?.state == .uploading)
        #expect(try await fixture.store.snapshot().records.map(\.id) == [nextID])
        #expect(try await fixture.events().count == 2)
    }

    @Test func shareAccountNotificationCancelsOwnUploadButNotOtherLibraryJobs() async throws {
        let fixture = try await UploadFixture.make(path: "/hold"); defer { fixture.close() }
        let oldID = try await fixture.saveQueuedJob()
        let oldJob = try #require(await fixture.store.snapshot().jobs.first)
        let generation = try await fixture.store.accountGeneration()
        let share = UploadCoordinator(store: fixture.store, catalog: fixture.catalog,
            runtime: QuickJSPluginRuntime(catalog: fixture.catalog), transfer: fixture.transfer, executionScope: .newJobsOnly)
        let ownID = try #require(await share.enqueue(files: [fixture.source], destination: fixture.destination).first)
        try await fixture.waitForReceived("/hold")
        try await share.cancelPendingForAccountChange(expectedGeneration: generation)
        try await fixture.waitForTaskRelease(ownID)
        await share.runPending()
        #expect(try await fixture.terminal(ownID).state == .cancelled)
        #expect(try await fixture.store.snapshot().jobs.first(where: { $0.id == oldID }) == oldJob)
        #expect(try await fixture.store.snapshot().records.isEmpty)
        #expect(try await fixture.events().count == 1)
        try await fixture.release()
    }

    @Test func libraryAccountNotificationStillCancelsEveryPendingJob() async throws {
        let fixture = try await UploadFixture.make(); defer { fixture.close() }
        let first = try await fixture.saveQueuedJob()
        let second = try await fixture.saveQueuedJob(state: .preparing)
        let generation = try await fixture.store.accountGeneration()
        try await fixture.coordinator.cancelPendingForAccountChange(expectedGeneration: generation)
        await fixture.coordinator.runPending()
        let snapshot = try await fixture.store.snapshot()
        #expect(Set(snapshot.jobs.map(\.id)) == [first, second])
        #expect(snapshot.jobs.allSatisfy { $0.state == .cancelled })
        #expect(try await fixture.events().isEmpty)
    }

    @Test func cancellingSchedulerLeavesAdmittedUploadRunningButDoesNotStartNextJob() async throws {
        let fixture = try await UploadFixture.make(); defer { fixture.close() }
        // Fill all 3 concurrent upload slots plus 1 waiting job that must remain queued.
        let active = [
            try await fixture.saveQueuedJob(),
            try await fixture.saveQueuedJob(),
            try await fixture.saveQueuedJob()
        ]
        let waiting = try await fixture.saveQueuedJob()
        let gate = FinishingGate(catalog: fixture.catalog)
        let coordinator = UploadCoordinator(store: fixture.store, catalog: fixture.catalog,
                                            runtime: gate, transfer: fixture.transfer)
        let scheduler = Task { await coordinator.runPending() }
        let deadline = ContinuousClock.now.advanced(by: .seconds(8))
        while (await gate.enteredCount) < active.count, ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(10))
        }
        guard (await gate.enteredCount) == active.count else {
            await gate.open(); await scheduler.value
            throw FixtureFailure.timeout("scheduler cancellation finish gate")
        }
        scheduler.cancel()
        await gate.open()
        await scheduler.value

        for id in active {
            #expect(try await fixture.terminal(id).state == .succeeded)
        }
        #expect(try await fixture.store.snapshot().jobs.first(where: { $0.id == waiting })?.state == .queued)
        #expect(Set(try await fixture.store.snapshot().records.map(\.id)) == Set(active))
        #expect(try await fixture.events().count == active.count)
    }

    @Test func cancellationDuringHashingEntersCoordinatorBeforePluginOrNetwork() async throws {
        let fixture = try await UploadFixture.make(); defer { fixture.close() }
        let large = try await LargePreparationFixture.make(in: fixture)
        let observer = PreparationObserver(catalog: fixture.catalog)
        let coordinator = UploadCoordinator(store: fixture.store, catalog: fixture.catalog, runtime: observer, transfer: fixture.transfer)
        let processing = Task { await coordinator.runPending() }
        let observed = await waitForPreparation { large.hasOpenReader() }
        let start = ContinuousClock.now
        try await coordinator.cancel(large.job.id)
        let cancellationLatency = start.duration(to: .now)
        await processing.value

        #expect(observed, "Cancellation must be issued while the real staged-file reader is open.")
        #expect(cancellationLatency < .seconds(3))
        #expect(await observer.prepareCalls == 0)
        #expect(try await fixture.terminal(large.job.id).state == .cancelled)
        #expect(try await fixture.events().isEmpty)
        #expect(try await fixture.store.snapshot().records.isEmpty)
        #expect(await fixture.transfer.activeIDs().isEmpty)
        try large.assertRetained()
    }

    @Test func cancellationDuringMultipartStopsBeforeNetworkAndRemovesBody() async throws {
        let fixture = try await UploadFixture.make(multipart: true); defer { fixture.close() }
        let large = try await LargePreparationFixture.make(in: fixture)
        let configuration = try PluginConfiguration(fixture.destination.configuration, manifest: fixture.package.manifest)
        // A persisted prepared request bypasses hashing so this test isolates
        // cancellation while the real multipart body is being written.
        let info = UploadFileInfo(name: large.job.filename, size: Int64(LargePreparationFixture.size),
                                  mimeType: "application/octet-stream", sha256: String(repeating: "0", count: 64), md5: String(repeating: "0", count: 32))
        let context = PluginContext(config: configuration.values, secrets: configuration.secrets, file: info, objectKey: large.job.objectKey)
        let runtime = QuickJSPluginRuntime(catalog: fixture.catalog)
        let prepared = try await runtime.prepare(plugin: fixture.package, context: context)
        let checkpoints = MemoryUploadCheckpointStore()
        try checkpoints.save(UploadCheckpoint(prepared: prepared, context: context), id: large.job.id)
        let coordinator = UploadCoordinator(store: fixture.store, catalog: fixture.catalog, runtime: runtime,
                                            transfer: fixture.transfer, checkpoints: checkpoints)
        let output = fixture.store.stagingDirectory.appendingPathComponent("\(large.job.id).multipart")
        let processing = Task { await coordinator.runPending() }
        let observed = await waitForPreparation {
            guard let attributes = try? FileManager.default.attributesOfItem(atPath: output.path),
                  let size = attributes[.size] as? NSNumber else { return false }
            return size.uint64Value >= 1024 * 1024 && size.uint64Value < LargePreparationFixture.size
        }
        let start = ContinuousClock.now
        try await coordinator.cancel(large.job.id)
        let cancellationLatency = start.duration(to: .now)
        await processing.value

        #expect(observed)
        #expect(cancellationLatency < .seconds(3))
        #expect(try await fixture.terminal(large.job.id).state == .cancelled)
        #expect(!FileManager.default.fileExists(atPath: output.path))
        #expect(try await fixture.events().isEmpty)
        #expect(try await fixture.store.snapshot().records.isEmpty)
        try large.assertRetained()
        #expect(try checkpoints.load(id: large.job.id) != nil, "Cancelled jobs retain their retry material until explicit discard.")
    }

    @Test func sharedCancellationSnapshotStopsAnActiveHashTask() async throws {
        let fixture = try await UploadFixture.make(); defer { fixture.close() }
        let large = try await LargePreparationFixture.make(in: fixture)
        let observer = PreparationObserver(catalog: fixture.catalog)
        let coordinator = UploadCoordinator(store: fixture.store, catalog: fixture.catalog, runtime: observer, transfer: fixture.transfer)
        let processing = Task { await coordinator.runPending() }
        let observed = await waitForPreparation { large.hasOpenReader() }
        try await fixture.coordinator.cancel(large.job.id)
        await coordinator.runPending()
        await processing.value

        #expect(observed)
        #expect(await observer.prepareCalls == 0)
        #expect(try await fixture.terminal(large.job.id).state == .cancelled)
        #expect(try await fixture.events().isEmpty)
        #expect(try await fixture.store.snapshot().records.isEmpty)
        try large.assertRetained()
    }

    @Test func accountChangeStopsHashingWithoutPublishingIntoTheNewAccount() async throws {
        let fixture = try await UploadFixture.make(); defer { fixture.close() }
        _ = try await fixture.store.activateCloudAccount("preparation-account-a")
        fixture.destination = try #require(await fixture.store.snapshot().destinations.first)
        let large = try await LargePreparationFixture.make(in: fixture)
        let observer = PreparationObserver(catalog: fixture.catalog)
        let coordinator = UploadCoordinator(store: fixture.store, catalog: fixture.catalog, runtime: observer, transfer: fixture.transfer)
        let processing = Task { await coordinator.runPending() }
        let observed = await waitForPreparation { large.hasOpenReader() }
        _ = try await fixture.store.activateCloudAccount("preparation-account-b")
        await coordinator.stopForAccountChange()
        await processing.value

        #expect(observed)
        #expect(await observer.prepareCalls == 0)
        #expect(try await fixture.store.snapshot().jobs.isEmpty)
        #expect(try await fixture.store.snapshot().records.isEmpty)
        #expect(try await fixture.events().isEmpty)
        try large.assertRetained()
    }

    private func waitForPreparation(_ condition: @Sendable () -> Bool) async -> Bool {
        let deadline = ContinuousClock.now.advanced(by: .seconds(8))
        while ContinuousClock.now < deadline {
            if condition() { return true }
            try? await Task.sleep(for: .milliseconds(1))
        }
        return false
    }

    @Test func queuedUploadRetainsCompleteConfigurationWhenDestinationIsRenamedAndCredentialsChange() async throws {
        let fixture = try await UploadFixture.make(); defer { fixture.close() }
        let original = fixture.destination
        let id = try await fixture.saveQueuedJob()
        var edited = original
        edited.name = "Renamed fixture"
        edited.configuration["accessToken"] = "replacement-test-token"
        edited.configuration["path"] = "/updated-upload"
        try await fixture.store.saveDestination(edited)
        fixture.destination = try #require(await fixture.store.snapshot().destinations.first { $0.id == edited.id })

        // Read through a second persistence instance so the assertion covers the
        // saved job snapshot, not just Swift's in-memory value semantics.
        let reopened = try LibraryStore(directory: fixture.store.directory)
        let pending = try #require(await reopened.snapshot().jobs.first { $0.id == id })
        #expect(pending.destination == original)
        #expect(try await reopened.snapshot().destinations.first?.configuration["accessToken"] == "replacement-test-token")

        await fixture.coordinator.runPending()
        #expect(try await fixture.terminal(id).state == .succeeded)
        let first = try #require(await fixture.events().first)
        #expect(first.path == "/upload")
        #expect(first.authorization == "Bearer synthetic-test-only")
        let record = try #require(await fixture.store.snapshot().records.first { $0.id == id })
        #expect(record.destinationName == original.name)

        let nextID = try await fixture.enqueue()
        #expect(try await fixture.terminal(nextID).state == .succeeded)
        let events = try await fixture.events()
        #expect(events.count == 2)
        #expect(events.last?.path == "/updated-upload")
        #expect(events.last?.authorization == "Bearer replacement-test-token")
        #expect(try await fixture.store.snapshot().records.first { $0.id == nextID }?.destinationName == "Renamed fixture")
    }

    @Test func missingRequiredUnifiedCredentialRejectsAdmissionWithoutStagingFiles() async throws {
        let fixture = try await UploadFixture.make(); defer { fixture.close() }
        fixture.destination.configuration.removeValue(forKey: "accessToken")
        try await fixture.store.saveDestination(fixture.destination)
        fixture.destination = try #require(await fixture.store.snapshot().destinations.first)
        await #expect(throws: (any Error).self) { try await fixture.enqueue() }
        #expect(try await fixture.store.snapshot().jobs.isEmpty)
        #expect(try FileManager.default.contentsOfDirectory(atPath: fixture.store.stagingDirectory.path).isEmpty)
        #expect(try await fixture.events().isEmpty)
    }

    @Test func staleEntryGenerationCannotAdmitAfterReturningToSameAccountAndDestinationRevision() async throws {
        let fixture = try await UploadFixture.make(); defer { fixture.close() }
        _ = try await fixture.store.activateCloudAccount("account-a")
        let generation = try await fixture.store.accountGeneration()
        let destination = try #require(await fixture.store.snapshot().destinations.first)
        _ = try await fixture.store.activateCloudAccount("account-b")
        _ = try await fixture.store.activateCloudAccount("account-a")
        #expect(try await fixture.store.snapshot().destinations == [destination])
        #expect(try await fixture.store.accountGeneration() != generation)
        await #expect(throws: LibraryError.accountChanged) {
            try await fixture.coordinator.enqueue(files: [fixture.source], destination: destination, expectedGeneration: generation)
        }
        #expect(try await fixture.store.snapshot().jobs.isEmpty)
        #expect(try FileManager.default.contentsOfDirectory(atPath: fixture.store.stagingDirectory.path).isEmpty)
        #expect(try await fixture.events().isEmpty)
    }

    @Test func staleRetryGenerationCannotRestartRestoredJob() async throws {
        let fixture = try await UploadFixture.make(); defer { fixture.close() }
        _ = try await fixture.store.activateCloudAccount("account-a")
        let generation = try await fixture.store.accountGeneration()
        let id = try await fixture.saveQueuedJob(state: .failed)
        let original = try #require(await fixture.store.snapshot().jobs.first)
        _ = try await fixture.store.activateCloudAccount("account-b")
        _ = try await fixture.store.activateCloudAccount("account-a")
        await #expect(throws: LibraryError.accountChanged) {
            try await fixture.coordinator.retry(id, expectedGeneration: generation)
        }
        #expect(try await fixture.store.snapshot().jobs == [original])
        #expect(FileManager.default.fileExists(atPath: fixture.store.stagingDirectory.appendingPathComponent(original.stagedFileName).path))
        #expect(try await fixture.events().isEmpty)
        let currentGeneration = try await fixture.store.accountGeneration()
        try await fixture.coordinator.retry(id, expectedGeneration: currentGeneration)
        #expect(try await fixture.terminal(id).state == .succeeded)
        #expect(try await fixture.events().count == 1)
    }

    @Test func alreadyCancelledCallerCannotStageOrAdmitUpload() async throws {
        let fixture = try await UploadFixture.make(); defer { fixture.close() }
        let admission = Task {
            withUnsafeCurrentTask { $0?.cancel() }
            return try await fixture.coordinator.enqueue(files: [fixture.source], destination: fixture.destination)
        }
        await #expect(throws: CancellationError.self) { try await admission.value }
        #expect(try await fixture.store.snapshot().jobs.isEmpty)
        #expect(try FileManager.default.contentsOfDirectory(atPath: fixture.store.stagingDirectory.path).isEmpty)
        #expect(try await fixture.events().isEmpty)
    }

    @Test func staleDiscardGenerationCannotRemoveRestoredJobOrItsFiles() async throws {
        let fixture = try await UploadFixture.make(); defer { fixture.close() }
        _ = try await fixture.store.activateCloudAccount("account-a")
        let generation = try await fixture.store.accountGeneration()
        let id = try await fixture.saveQueuedJob(state: .failed)
        let original = try #require(await fixture.store.snapshot().jobs.first)
        let staged = fixture.store.stagingDirectory.appendingPathComponent(original.stagedFileName)
        _ = try await fixture.store.activateCloudAccount("account-b")
        _ = try await fixture.store.activateCloudAccount("account-a")
        await #expect(throws: LibraryError.accountChanged) {
            try await fixture.coordinator.discard(id, expectedGeneration: generation)
        }
        #expect(try await fixture.store.snapshot().jobs == [original])
        #expect(FileManager.default.fileExists(atPath: staged.path))
        let currentGeneration = try await fixture.store.accountGeneration()
        try await fixture.coordinator.discard(id, expectedGeneration: currentGeneration)
        #expect(try await fixture.store.snapshot().jobs.isEmpty)
        #expect(!FileManager.default.fileExists(atPath: staged.path))
        #expect(try await fixture.events().isEmpty)
    }

    @Test func admittedBatchCancellationStopsRemainingFilesBeforeHistoryPublishes() async throws {
        let fixture = try await UploadFixture.make(); defer { fixture.close() }
        let generation = try await fixture.store.accountGeneration()
        let batch = UUID()
        // 3 files fill the concurrent slots at FinishingGate while the 4th remains queued.
        let jobs = try (0..<4).map { position -> UploadJob in
            let id = UUID()
            let file = try UploadFiles.stage(fixture.source, directory: fixture.store.stagingDirectory, id: id, options: .init())
            return UploadJob(id: id, batchID: batch, position: position, destination: fixture.destination,
                pluginVersion: fixture.package.manifest.version, filename: "payload.bin", stagedFileName: file.lastPathComponent,
                objectKey: id.uuidString + ".bin")
        }
        try await fixture.store.saveJobs(jobs, expectedGeneration: generation)
        #expect(try await fixture.store.snapshot().jobs.count == 4)
        let gate = FinishingGate(catalog: fixture.catalog)
        let coordinator = UploadCoordinator(store: fixture.store, catalog: fixture.catalog, runtime: gate, transfer: fixture.transfer)
        let processing = Task { await coordinator.runPending() }
        let deadline = ContinuousClock.now.advanced(by: .seconds(8))
        while (await gate.enteredCount) < 3, ContinuousClock.now < deadline { try await Task.sleep(for: .milliseconds(20)) }
        guard (await gate.enteredCount) == 3 else {
            await gate.open(); await processing.value
            throw FixtureFailure.timeout("batch finish gate")
        }
        // A separate coordinator observes the fully admitted batch and cancels
        // both its finishing files and the remaining queued file through store CAS.
        await fixture.coordinator.stopForExpiration(ids: Set(jobs.map(\.id)), expectedGeneration: generation)
        await gate.open(); await processing.value
        let stopped = try await fixture.store.snapshot().jobs
        #expect(stopped.count == 4)
        #expect(stopped.allSatisfy { $0.batchID == batch && $0.state == .cancelled })
        #expect(stopped.allSatisfy { FileManager.default.fileExists(atPath: fixture.store.stagingDirectory.appendingPathComponent($0.stagedFileName).path) })
        #expect(try await fixture.events().count == 3)
        #expect(try await fixture.store.snapshot().records.isEmpty)
    }

    @Test func disabledPluginRejectsNewWorkButRetainedTrustedVersionCompletesQueuedTask() async throws {
        let fixture = try await UploadFixture.make(); defer { fixture.close() }
        let id = try await fixture.saveQueuedJob()
        try await fixture.catalog.setEnabled(false, for: fixture.package.manifest.id)
        await #expect(throws: PluginFailure.disabled) { try await fixture.enqueue() }
        #expect(try await fixture.store.snapshot().destinations == [fixture.destination])
        #expect(try await fixture.store.snapshot().jobs.count == 1)
        await fixture.coordinator.runPending()
        #expect(try await fixture.terminal(id).state == .succeeded)
        #expect(try await fixture.events().count == 1)
        #expect(FileManager.default.fileExists(atPath: fixture.package.directory.path))
        try await fixture.catalog.setEnabled(true, for: fixture.package.manifest.id)
        let next = try await fixture.enqueue()
        #expect(try await fixture.terminal(next).state == .succeeded)
        #expect(try await fixture.events().count == 2)
    }

    @Test func preparedCheckpointCannotUploadAfterExecutionTrustWasRevoked() async throws {
        let fixture = try await UploadFixture.make(); defer { fixture.close() }
        let id = try await fixture.saveQueuedJob(state: .preparing)
        let job = try #require(await fixture.store.snapshot().jobs.first)
        let file = fixture.store.stagingDirectory.appendingPathComponent(job.stagedFileName)
        let configuration = try PluginConfiguration(fixture.destination.configuration, manifest: fixture.package.manifest)
        let context = PluginContext(config: configuration.values, secrets: configuration.secrets,
            file: try UploadFiles.describe(file, name: job.filename), objectKey: job.objectKey)
        let runtime = QuickJSPluginRuntime(catalog: fixture.catalog)
        let prepared = try await runtime.prepare(plugin: fixture.package, context: context)
        let checkpoints = MemoryUploadCheckpointStore()
        try checkpoints.save(UploadCheckpoint(prepared: prepared, context: context), id: id)
        let resumed = UploadCoordinator(store: fixture.store, catalog: fixture.catalog, runtime: runtime,
            transfer: fixture.transfer, checkpoints: checkpoints)
        try await fixture.catalog.setTrusted(fixture.package, trusted: false)
        await resumed.runPending()
        #expect(try await fixture.terminal(id).state == .failed)
        #expect(try await fixture.events().isEmpty)
        #expect(try await fixture.store.snapshot().records.isEmpty)
        #expect(FileManager.default.fileExists(atPath: file.path))
        #expect(try checkpoints.load(id: id)?.prepared == prepared)
        await #expect(throws: PluginFailure.untrusted) { try await resumed.retry(id) }
        try await fixture.catalog.setTrusted(fixture.package, trusted: true)
        try await resumed.retry(id)
        #expect(try await fixture.terminal(id).state == .succeeded)
        #expect(try await fixture.events().count == 1)
    }

    @Test func batchStagingFailureDoesNotAdmitOrStartEarlierFiles() async throws {
        let fixture = try await UploadFixture.make(); defer { fixture.close() }
        await #expect(throws: (any Error).self) {
            try await fixture.coordinator.enqueue(files: [fixture.source, fixture.root.appendingPathComponent("missing.bin")],
                                                   destination: fixture.destination)
        }
        await fixture.coordinator.runPending()
        #expect(try await fixture.store.snapshot().jobs.isEmpty)
        #expect(try await fixture.events().isEmpty)
        #expect(try FileManager.default.contentsOfDirectory(atPath: fixture.store.stagingDirectory.path).isEmpty)
    }

    @Test func cancellationFromAnotherCoordinatorWinsBeforeHistoryAndBlocksRetryDiscardUntilReleased() async throws {
        let fixture = try await UploadFixture.make(); defer { fixture.close() }
        let gate = FinishingGate(catalog: fixture.catalog)
        let coordinator = UploadCoordinator(store: fixture.store, catalog: fixture.catalog, runtime: gate,
            transfer: fixture.transfer)
        let id = try await fixture.saveQueuedJob()
        let processing = Task { await coordinator.runPending() }
        let deadline = ContinuousClock.now.advanced(by: .seconds(8))
        while !(await gate.entered), ContinuousClock.now < deadline { try await Task.sleep(for: .milliseconds(20)) }
        guard await gate.entered else {
            await gate.open(); await processing.value
            throw FixtureFailure.timeout("finish gate")
        }
        // This coordinator has independent in-memory flags. The shared database
        // cancellation and OS file lock must protect the other coordinator.
        try await fixture.coordinator.cancel(id)
        await #expect(throws: (any Error).self) { try await fixture.coordinator.retry(id, acknowledgePossibleDuplicate: true) }
        await #expect(throws: (any Error).self) { try await fixture.coordinator.discard(id) }
        #expect(try await fixture.store.snapshot().records.isEmpty)
        await gate.open(); await processing.value
        #expect(try await fixture.terminal(id).state == .cancelled)
        #expect(try await fixture.store.snapshot().records.isEmpty)
        #expect(try await fixture.events().count == 1)
        try await fixture.coordinator.discard(id)
        await coordinator.runPending()
        #expect(try await fixture.store.snapshot().jobs.isEmpty)
        #expect(try await fixture.store.snapshot().records.isEmpty)
        #expect(try FileManager.default.contentsOfDirectory(atPath: fixture.store.stagingDirectory.path).isEmpty)
    }

    @Test func continuedRuntimeExpirationCancelsQueuedAndPreparingFilesBeforeNetworkAdmission() async throws {
        let fixture = try await UploadFixture.make(); defer { fixture.close() }
        let queued = try await fixture.saveQueuedJob(), preparing = try await fixture.saveQueuedJob(state: .preparing)
        let generation = try await fixture.store.accountGeneration()
        await fixture.coordinator.stopForExpiration(ids: [queued, preparing], expectedGeneration: generation)
        await fixture.coordinator.runPending()
        #expect(try await fixture.store.snapshot().jobs.allSatisfy { $0.state == .cancelled })
        #expect(try await fixture.events().isEmpty)
        #expect(try await fixture.store.snapshot().records.isEmpty)
    }

    @Test func staleRuntimeExpirationCannotCancelNewAccountActiveTransferWithTheSameID() async throws {
        let fixture = try await UploadFixture.make(path: "/hold"); defer { fixture.close() }
        _ = try await fixture.store.activateCloudAccount("expiration-account-a")
        let oldGeneration = try await fixture.store.accountGeneration()
        let id = try await fixture.saveQueuedJob()
        let original = try #require(await fixture.store.snapshot().jobs.first)
        _ = try await fixture.store.activateCloudAccount("expiration-account-b")
        let generation = try await fixture.store.accountGeneration()
        var current = original
        current.destination.name = "Account B target"
        try await fixture.store.saveJob(current, expectedGeneration: generation)
        let running = Task { await fixture.coordinator.runPending() }
        try await fixture.waitForReceived("/hold")

        await fixture.coordinator.stopForExpiration(ids: [id], expectedGeneration: oldGeneration)
        #expect(await fixture.transfer.activeIDs().contains(id))
        #expect(try await fixture.store.snapshot(expectedGeneration: generation).jobs.first?.state == .uploading)
        try await fixture.release()
        await running.value
        #expect(try await fixture.terminal(id).state == .succeeded)
        #expect(try await fixture.store.snapshot().records.first?.destinationName == "Account B target")
        #expect(try await fixture.events().count == 1)
        _ = try await fixture.store.activateCloudAccount("expiration-account-a")
        #expect(try await fixture.store.snapshot().jobs == [original])
    }

    @Test func staleRuntimeExpirationStopsOldNativeWorkWithoutCancellingNewAccountJob() async throws {
        let fixture = try await UploadFixture.make(path: "/hold"); defer { fixture.close() }
        _ = try await fixture.store.activateCloudAccount("expiration-native-a")
        let oldGeneration = try await fixture.store.accountGeneration()
        let id = try await fixture.saveQueuedJob()
        let original = try #require(await fixture.store.snapshot().jobs.first)
        let running = Task { await fixture.coordinator.runPending() }
        try await fixture.waitForReceived("/hold")
        _ = try await fixture.store.activateCloudAccount("expiration-native-b")
        let generation = try await fixture.store.accountGeneration()
        var current = original
        current.destination.name = "Untouched B target"
        try await fixture.store.saveJob(current, expectedGeneration: generation)

        await fixture.coordinator.stopForExpiration(ids: [id], expectedGeneration: oldGeneration)
        await running.value
        #expect(await fixture.transfer.activeIDs().isEmpty)
        #expect(try await fixture.store.snapshot(expectedGeneration: generation).jobs == [current])
        #expect(try await fixture.store.snapshot().records.isEmpty)
        #expect(try await fixture.events().count == 1)
        try await fixture.release()
    }

    @Test func cancellationWithStaleAccountGenerationCannotTouchCurrentTask() async throws {
        let fixture = try await UploadFixture.make(); defer { fixture.close() }
        let oldGeneration = try await fixture.store.accountGeneration()
        _ = try await fixture.store.activateCloudAccount("account-a")
        let id = try await fixture.saveQueuedJob()
        await #expect(throws: (any Error).self) { try await fixture.coordinator.cancel(id, expectedGeneration: oldGeneration) }
        #expect(try await fixture.store.snapshot().jobs.first?.state == .queued)
        #expect(try await fixture.events().isEmpty)
    }

    @Test func nativeTransferRetainsAllObserversAndMissingRecoveryReturnsWithoutHanging() async throws {
        let fixture = try await UploadFixture.make(path: "/hold"); defer { fixture.close() }
        let missing = await fixture.transfer.waitForExisting(UUID())
        #expect(missing.error != nil)
        let id = UUID()
        let request: URLRequest = {
            var value = URLRequest(url: URL(string: fixture.origin + "/hold")!)
            value.httpMethod = "POST"
            return value
        }()
        let original = Task { await fixture.transfer.upload(id: id, request: request, file: fixture.source) }
        try await fixture.waitForReceived("/hold")
        let firstObserver = Task { await fixture.transfer.waitForExisting(id) }
        let secondObserver = Task { await fixture.transfer.waitForExisting(id) }
        try await fixture.release()
        let originalReceipt = await original.value, first = await firstObserver.value, second = await secondObserver.value
        #expect(originalReceipt.response?.status == 200)
        #expect(first.response == originalReceipt.response)
        #expect(second.response == originalReceipt.response)
        #expect(await fixture.transfer.activeIDs().isEmpty)
        let recovered = await fixture.transfer.upload(id: id, request: request, file: fixture.source)
        #expect(recovered.response == originalReceipt.response)
        #expect(try await fixture.events().count == 1)
    }

    @Test func untrustedPackageCannotAdmitJobThenTrustedPUTPersistsVerifiedHistory() async throws {
        let fixture = try await UploadFixture.make(trusted: false); defer { fixture.close() }
        await #expect(throws: (any Error).self) { try await fixture.enqueue() }
        #expect(try await fixture.store.snapshot().jobs.isEmpty)
        #expect(try await fixture.events().isEmpty)
        try await fixture.catalog.setTrusted(fixture.package, trusted: true)
        let id = try await fixture.enqueue()
        let job = try await fixture.terminal(id)
        #expect(job.state == .succeeded)
        #expect(job.progress == 1)
        let observed = try #require(await fixture.events().first)
        let expected = try UploadFiles.describe(fixture.source, name: fixture.source.lastPathComponent)
        #expect(observed.method == "PUT")
        #expect(observed.sha256 == expected.sha256)
        #expect(observed.md5 == expected.md5)
        #expect(observed.byteCount == fixture.payload.count)
        #expect(observed.authorization == "Bearer synthetic-test-only")
        let reopened = try LibraryStore(directory: fixture.store.directory)
        let snapshot = try await reopened.snapshot()
        let history = try #require(snapshot.records.first)
        #expect(history.id == id)
        #expect(history.remoteID == expected.sha256)
        #expect(history.url == "https://result.example/" + expected.sha256)
        #expect(history.byteCount == Int64(fixture.payload.count))
        #expect(history.destinationID == fixture.destination.id)
        #expect(history.thumbnailName == nil)
        #expect(snapshot.jobs.first?.state == .succeeded)
        #expect(try Data(contentsOf: fixture.source) == fixture.payload)
        #expect(!FileManager.default.fileExists(atPath: fixture.store.stagingDirectory.appendingPathComponent(job.stagedFileName).path))
    }

    @Test func multipartTravelsAsBinaryFileAndUnicodeFieldsThroughNativeSession() async throws {
        let fixture = try await UploadFixture.make(multipart: true); defer { fixture.close() }
        let id = try await fixture.enqueue(), job = try await fixture.terminal(id)
        #expect(job.state == .succeeded)
        let event = try #require(await fixture.events().first)
        #expect(event.method == "POST")
        #expect(event.contentType.hasPrefix("multipart/form-data; boundary=uPic-"))
        #expect(event.fileField == "upload")
        #expect(event.filename == "payload.bin")
        #expect(event.fields["description"] == "你好 +%&=\r\nnext")
        #expect(event.fields["expectedSHA256"] == event.sha256)
        #expect(event.bodyByteCount > event.byteCount)
        #expect(event.byteCount == fixture.payload.count)
        #expect(!FileManager.default.fileExists(atPath: fixture.store.stagingDirectory.appendingPathComponent(id.uuidString + ".multipart").path))
    }

    @Test func acceptedBytesWithDroppedResponseBecomeUncertainAndDoNotAutoRetry() async throws {
        let fixture = try await UploadFixture.make(path: "/drop"); defer { fixture.close() }
        let id = try await fixture.enqueue(), job = try await fixture.terminal(id)
        #expect(job.state == .uncertain)
        #expect(try await fixture.store.snapshot().records.isEmpty)
        #expect(FileManager.default.fileExists(atPath: fixture.store.stagingDirectory.appendingPathComponent(job.stagedFileName).path))
        #expect(try await fixture.events().count == 1)
        await #expect(throws: (any Error).self) { try await fixture.coordinator.retry(id) }
        await fixture.coordinator.runPending()
        #expect(try await fixture.events().count == 1)
        let reopened = try LibraryStore(directory: fixture.store.directory)
        #expect(try await reopened.snapshot().jobs.first?.state == .uncertain)
    }

    @Test func recoveredUploadingWithoutReceiptDoesNotSendAnotherRequest() async throws {
        let fixture = try await UploadFixture.make(); defer { fixture.close() }
        let id = UUID()
        let staged = try UploadFiles.stage(fixture.source, directory: fixture.store.stagingDirectory, id: id, options: .init())
        let job = UploadJob(id: id, destination: fixture.destination, pluginVersion: "1.0.0", filename: "payload.bin",
            stagedFileName: staged.lastPathComponent, objectKey: "existing-key.bin", state: .uploading)
        try await fixture.store.saveJob(job)
        await fixture.coordinator.runPending()
        #expect(try await fixture.terminal(id).state == .uncertain)
        #expect(try await fixture.events().isEmpty)
        #expect(try await fixture.store.snapshot().records.isEmpty)
    }

    @Test func redirectDoesNotForwardCredentialsOrCreateSuccessHistory() async throws {
        let fixture = try await UploadFixture.make(path: "/redirect"); defer { fixture.close() }
        let id = try await fixture.enqueue(), job = try await fixture.terminal(id)
        #expect(job.state == .uncertain)
        let events = try await fixture.events()
        #expect(events.map(\.path) == ["/redirect"])
        #expect(events.first?.authorization == "Bearer synthetic-test-only")
        #expect(fixture.transfer.receipt(for: id)?.response?.status == 307)
        #expect(try await fixture.store.snapshot().records.isEmpty)
    }

    @Test func explicitRejectionIsFailedAndKeepsStagedFileForUserRetry() async throws {
        let fixture = try await UploadFixture.make(path: "/reject"); defer { fixture.close() }
        let id = try await fixture.enqueue(), job = try await fixture.terminal(id)
        #expect(job.state == .failed)
        #expect(fixture.transfer.receipt(for: id)?.response?.status == 403)
        #expect(try await fixture.store.snapshot().records.isEmpty)
        #expect(FileManager.default.fileExists(atPath: fixture.store.stagingDirectory.appendingPathComponent(job.stagedFileName).path))
    }

    @Test(arguments: [401, 403, 413, 429, 503])
    func knownHTTPRejectionExplainsStatusWithoutLeakingProviderOrScriptContent(status: Int) async throws {
        let fixture = try await UploadFixture.make(path: "/status/\(status)"); defer { fixture.close() }
        let id = try await fixture.enqueue(), job = try await fixture.terminal(id)
        let message = try #require(job.errorMessage)
        #expect(message.contains("HTTP \(status)"))
        let reasons = [
            401: L10n.tr("存储服务未通过身份验证，请检查访问凭据"),
            403: L10n.tr("存储服务拒绝访问，请检查访问凭据和上传权限"),
            413: L10n.tr("文件超过存储服务允许的大小"),
            429: L10n.tr("上传请求过于频繁，请稍后重试"),
            503: L10n.tr("存储服务暂时不可用")
        ]
        let reason = try #require(reasons[status])
        let rejection = L10n.tr("\(reason)（HTTP \(status)）。")
        let expectedMessage = status >= 500
            ? L10n.tr("\(rejection)无法确认文件是否已保存，请检查远端后再决定是否重试。")
            : rejection
        #expect(message == expectedMessage)
        #expect(!message.contains("synthetic-test-only"))
        #expect(!message.contains("synthetic-private-response"))
        #expect(!message.contains("Fixture HTTP rejection"))
        #expect(job.state == (status < 500 ? .failed : .uncertain))
        #expect(try await fixture.store.snapshot().records.isEmpty)
        #expect(FileManager.default.fileExists(atPath: fixture.store.stagingDirectory.appendingPathComponent(job.stagedFileName).path))
        if status >= 500 {
            await #expect(throws: (any Error).self) { try await fixture.coordinator.retry(id) }
        }
        await fixture.coordinator.runPending()
        #expect(try await fixture.events().count == 1)
    }

    @Test(arguments: [409, 503])
    func pluginMayAcceptItsOwnNon2xxSuccessStatus(status: Int) async throws {
        let fixture = try await UploadFixture.make(path: "/status/\(status)", acceptedStatus: status)
        defer { fixture.close() }
        let id = try await fixture.enqueue(), job = try await fixture.terminal(id)
        #expect(job.state == .succeeded)
        #expect(job.errorMessage == nil)
        #expect(try await fixture.store.snapshot().records.map(\.id) == [id])
    }

    @Test(arguments: [200, 307, 599])
    func successfulOrUnclassifiedHTTPStatusKeepsPluginFailureExplanation(status: Int) async throws {
        let fixture = try await UploadFixture.make(path: "/status/\(status)", finishFailure: true)
        defer { fixture.close() }
        let id = try await fixture.enqueue(), job = try await fixture.terminal(id)
        #expect(job.state == .uncertain)
        #expect(job.errorMessage == PluginFailure.executionFailed.localizedDescription)
        #expect(try await fixture.store.snapshot().records.isEmpty)
    }

    @Test func cancellationStopsNativeTaskAndRetainsUncertainRemoteStateWithoutHistory() async throws {
        let fixture = try await UploadFixture.make(path: "/hold"); defer { fixture.close() }
        let id = try await fixture.enqueue()
        try await fixture.waitForReceived("/hold")
        try await fixture.coordinator.cancel(id)
        let deadline = ContinuousClock.now.advanced(by: .seconds(5))
        while fixture.transfer.receipt(for: id) == nil, ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(20))
        }
        #expect(fixture.transfer.receipt(for: id)?.cancelled == true)
        #expect(await fixture.transfer.activeIDs().isEmpty)
        #expect(try await fixture.terminal(id).state == .cancelled)
        #expect(try await fixture.store.snapshot().records.isEmpty)
        await #expect(throws: (any Error).self) { try await fixture.coordinator.retry(id) }
        try await fixture.release()
        #expect(try await fixture.events().count == 1)
    }

    @Test func accountSwitchDuringTransferCannotWriteOldHistoryIntoNewAccount() async throws {
        let fixture = try await UploadFixture.make(path: "/hold"); defer { fixture.close() }
        _ = try await fixture.store.activateCloudAccount("fixture-account-a")
        fixture.destination = try #require(await fixture.store.snapshot().destinations.first)
        let id = UUID()
        let staged = try UploadFiles.stage(fixture.source, directory: fixture.store.stagingDirectory, id: id, options: .init())
        let job = UploadJob(id: id, destination: fixture.destination, pluginVersion: "1.0.0", filename: "payload.bin",
            stagedFileName: staged.lastPathComponent, objectKey: "account-a-object.bin")
        try await fixture.store.saveJob(job)
        // Own the entire processing Task so this test can await the callback/persistence boundary.
        let processing = Task { await fixture.coordinator.runPending() }
        try await fixture.waitForReceived("/hold")
        #expect(try await fixture.store.activateCloudAccount("fixture-account-b"))
        try await fixture.release()
        await processing.value
        #expect(fixture.transfer.receipt(for: id)?.response?.status == 200)
        let current = try await fixture.store.snapshot()
        #expect(current.records.isEmpty)
        #expect(current.jobs.isEmpty)
        #expect(current.destinations.isEmpty)
        #expect(try await fixture.events().count == 1)
        // Admission also rejects a stale UI destination from the previous account.
        await #expect(throws: (any Error).self) { try await fixture.enqueue() }
    }
}
private actor NamingCapture: PluginExecuting {
    let runtime: QuickJSPluginRuntime
    let failFirst: Bool
    private(set) var contexts: [PluginContext] = []
    init(catalog: PluginCatalog, failFirst: Bool = false) { runtime = QuickJSPluginRuntime(catalog: catalog); self.failFirst = failFirst }
    func prepare(plugin: PluginPackage, context: PluginContext) async throws -> PreparedUpload {
        contexts.append(context)
        if failFirst && contexts.count == 1 { throw UPicError.message("Synthetic preparation rejection") }
        return try await runtime.prepare(plugin: plugin, context: context)
    }
    func finish(plugin: PluginPackage, context: PluginContext, prepared: PreparedUpload, response: PluginResponse) async throws -> UploadResult {
        try await runtime.finish(plugin: plugin, context: context, prepared: prepared, response: response)
    }
}

@Suite(.serialized)
struct FileSaveEngineTests {
    private func save(_ options: FileSaveOptions, fixture: UploadFixture, imageOptions: ImageOptions = .init()) async throws -> Destination {
        let generation = try await fixture.store.accountGeneration()
        var target = fixture.destination
        target.fileSaveOptions = options; target.imageOptions = imageOptions
        return try await fixture.store.saveDestination(target, intent: .update(expectedRevision: target.revision), expectedGeneration: generation)
    }

    @Test func multipartUsesFrozenFilenameWhileHistoryKeepsOriginalNameAndFilenameCapabilityUsesRoot() async throws {
        let fixture = try await UploadFixture.make(multipart: true, fileSaveCapability: .filename); defer { fixture.close() }
        let target = try await save(.init(directoryMode: .custom, nameMode: .custom,
            directoryTemplate: "../ignored", nameTemplate: "中文 100%-{filename}-{random}"), fixture: fixture)
        let id = try #require(try await fixture.coordinator.enqueue(files: [fixture.source], destination: target).first)
        let job = try await fixture.terminal(id)
        #expect(job.state == .succeeded)
        #expect(job.filename == "payload.bin")
        #expect(job.effectiveUploadFilename == "中文 100%-payload-\(id.uuidString.lowercased()).bin")
        #expect(job.objectKey == job.effectiveUploadFilename)
        let event = try #require(try await fixture.events().first)
        #expect(event.filename == job.effectiveUploadFilename)
        #expect(try await fixture.store.snapshot().records.first?.filename == "payload.bin")
        #expect(try Data(contentsOf: fixture.source) == fixture.payload)
    }

    @Test func retryKeepsOriginalNamingSnapshotAndVersionAfterTargetRulesChange() async throws {
        let fixture = try await UploadFixture.make(fileSaveCapability: .objectKey); defer { fixture.close() }
        let options = FileSaveOptions(directoryMode: .custom, nameMode: .custom,
            directoryTemplate: "文章/{year}/{month}/{day}", nameTemplate: "{filename}-{random}")
        let target = try await save(options, fixture: fixture)
        let capture = NamingCapture(catalog: fixture.catalog, failFirst: true)
        let coordinator = UploadCoordinator(store: fixture.store, catalog: fixture.catalog, runtime: capture, transfer: fixture.transfer)
        let id = try #require(try await coordinator.enqueue(files: [fixture.source], destination: target).first)
        let failed = try await fixture.terminal(id)
        #expect(failed.state == .failed)
        try await fixture.waitForTaskRelease(id)
        let generation = try await fixture.store.accountGeneration()
        var edited = target; edited.fileSaveOptions = .init(directoryMode: .root, nameMode: .original)
        _ = try await fixture.store.saveDestination(edited, intent: .update(expectedRevision: target.revision), expectedGeneration: generation)
        try await coordinator.retry(id, expectedGeneration: generation)
        let done = try await fixture.terminal(id)
        #expect(done.state == .succeeded)
        #expect(done.objectKey == failed.objectKey && done.uploadFilename == failed.uploadFilename)
        #expect(done.pluginVersion == failed.pluginVersion)
        #expect(done.destination.fileSaveOptions == options)
        let contexts = await capture.contexts
        #expect(contexts.count == 2)
        #expect(contexts[0].objectKey == failed.objectKey && contexts[1].objectKey == failed.objectKey)
        #expect(contexts[0].file.name == failed.effectiveUploadFilename && contexts[1].file.name == failed.effectiveUploadFilename)
        #expect(try await fixture.events().count == 1)
    }

    @Test func invalidRulesRejectBeforeOpeningFilesAndRenderFailureCleansWholeStagedBatch() async throws {
        let fixture = try await UploadFixture.make(fileSaveCapability: .objectKey); defer { fixture.close() }
        var target = try await save(.init(nameMode: .custom, nameTemplate: "{unsupported}"), fixture: fixture)
        await #expect(throws: FileSaveRuleError.self) {
            try await fixture.coordinator.enqueue(files: [fixture.root.appendingPathComponent("does-not-exist")], destination: target)
        }
        #expect(try await fixture.store.snapshot().jobs.isEmpty)
        target.fileSaveOptions = .init(directoryMode: .root, nameMode: .custom, nameTemplate: String(repeating: "p", count: 210) + "{filename}")
        let generation = try await fixture.store.accountGeneration()
        target = try await fixture.store.saveDestination(target, intent: .update(expectedRevision: target.revision), expectedGeneration: generation)
        let longName = fixture.root.appendingPathComponent(String(repeating: "x", count: 50) + ".bin")
        try fixture.payload.write(to: longName)
        await #expect(throws: FileSaveRuleError.self) {
            try await fixture.coordinator.enqueue(files: [fixture.source, longName], destination: target)
        }
        #expect(try await fixture.store.snapshot().jobs.isEmpty)
        #expect(try FileManager.default.contentsOfDirectory(atPath: fixture.store.stagingDirectory.path).isEmpty)
        #expect(try await fixture.events().isEmpty)
        #expect(try Data(contentsOf: longName) == fixture.payload)
    }

    @Test func oldUnspecifiedCapabilityPreservesWireNameAndIgnoresNewRules() async throws {
        let fixture = try await UploadFixture.make(multipart: true); defer { fixture.close() }
        let target = try await save(.init(directoryMode: .custom, nameMode: .custom,
            directoryTemplate: "{unsupported}", nameTemplate: "../ignored"), fixture: fixture)
        let id = try #require(try await fixture.coordinator.enqueue(files: [fixture.source], destination: target).first)
        let job = try await fixture.terminal(id)
        #expect(job.state == .succeeded)
        #expect(job.effectiveUploadFilename == "payload.bin")
        #expect(job.objectKey.hasSuffix("/\(id.uuidString.lowercased()).bin"))
        #expect(try await fixture.events().first?.filename == "payload.bin")
    }

    @Test func processedExtensionDrivesWireNameAndMIMEWithoutRenamingOriginal() async throws {
        let fixture = try await UploadFixture.make(multipart: true, fileSaveCapability: .objectKey); defer { fixture.close() }
        let source = fixture.root.appendingPathComponent("原图.heic")
        let context = try #require(CGContext(data: nil, width: 8, height: 8, bitsPerComponent: 8, bytesPerRow: 32,
            space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue))
        context.setFillColor(CGColor(red: 0.3, green: 0.5, blue: 0.7, alpha: 1)); context.fill(CGRect(x: 0, y: 0, width: 8, height: 8))
        let image = try #require(context.makeImage())
        let writer = try #require(CGImageDestinationCreateWithURL(source as CFURL, UTType.heic.identifier as CFString, 1, nil))
        CGImageDestinationAddImage(writer, image, nil); try #require(CGImageDestinationFinalize(writer))
        let originalBytes = try Data(contentsOf: source)
        let target = try await save(.init(directoryMode: .root, nameMode: .original), fixture: fixture, imageOptions: .init(convertHEICToJPEG: true))
        let capture = NamingCapture(catalog: fixture.catalog)
        let coordinator = UploadCoordinator(store: fixture.store, catalog: fixture.catalog, runtime: capture, transfer: fixture.transfer)
        let id = try #require(try await coordinator.enqueue(files: [source], destination: target).first)
        let job = try await fixture.terminal(id)
        #expect(job.state == .succeeded)
        #expect(job.filename == "原图.heic" && job.effectiveUploadFilename == "原图.jpg")
        #expect(job.objectKey == "原图.jpg")
        #expect(await capture.contexts.first?.file.mimeType == "image/jpeg")
        #expect(try await fixture.events().first?.filename == "原图.jpg")
        #expect(try Data(contentsOf: source) == originalBytes)
        #expect(try await fixture.store.snapshot().records.first?.filename == "原图.heic")
    }

    @Test func oneBatchSharesFrozenDateWhileEachFileGetsItsOwnUUID() async throws {
        let fixture = try await UploadFixture.make(fileSaveCapability: .objectKey); defer { fixture.close() }
        let options = FileSaveOptions(directoryMode: .custom, directoryTemplate: "{year}{month}{day}{hour}{minute}{second}")
        let target = try await save(options, fixture: fixture)
        let ids = try await fixture.coordinator.enqueue(files: [fixture.source, fixture.source], destination: target)
        let first = try await fixture.terminal(ids[0]), second = try await fixture.terminal(ids[1])
        #expect(first.state == .succeeded && second.state == .succeeded)
        #expect(first.createdAt == second.createdAt)
        #expect(first.objectKey != second.objectKey)
        for job in [first, second] {
            let expected = try options.resolve(filename: "payload.bin", date: job.createdAt, identifier: job.id, timeZone: .current)
            #expect(job.objectKey == expected.objectKey && job.effectiveUploadFilename == expected.filename)
        }
    }
}
@Suite(.serialized)
struct UploadRuntimeIntegrationTests {
    @Test func runtimeDenialLeavesQueuedFileUntouchedWithoutNetworkOrTaskLock() async throws {
        let fixture = try await UploadFixture.make(); defer { fixture.close() }
        let id = try await fixture.saveQueuedJob()
        let before = try await fixture.store.snapshot().jobs
        let coordinator = UploadCoordinator(store: fixture.store, catalog: fixture.catalog,
            runtime: QuickJSPluginRuntime(catalog: fixture.catalog), transfer: fixture.transfer,
            fileActivity: { _ in throw CancellationError() })
        await coordinator.runPending()
        #expect(try await fixture.store.snapshot().jobs == before)
        #expect(try await fixture.events().isEmpty)
        #expect(!FileManager.default.fileExists(atPath: fixture.store.directory.appendingPathComponent("TaskLocks/\(id.uuidString)").path))
    }

    @Test func runtimeExpirationCancelsActualHeldTransferAndReleasesTaskLock() async throws {
        let fixture = try await UploadFixture.make(path: "/hold"); defer { fixture.close() }
        let activity = FileRuntimeActivity(granted: true)
        let coordinator = UploadCoordinator(store: fixture.store, catalog: fixture.catalog,
            runtime: QuickJSPluginRuntime(catalog: fixture.catalog), transfer: fixture.transfer,
            fileActivity: { _ in activity })
        let id = try await fixture.saveQueuedJob()
        let execution = Task { await coordinator.runPending() }
        let deadline = ContinuousClock.now.advanced(by: .seconds(5))
        while try await fixture.events().isEmpty, ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(10))
        }
        #expect(try await fixture.events().count == 1)
        activity.expire()
        await execution.value
        try await fixture.waitForTaskRelease(id)
        let snapshot = try await fixture.store.snapshot()
        #expect(snapshot.jobs.first?.state == .cancelled)
        #expect(snapshot.records.isEmpty)
        #expect(activity.isFinished)
        // An automatic queue pass cannot interpret runtime expiry as permission
        // to resend an upload whose remote outcome may be unknown.
        await fixture.coordinator.runPending()
        #expect(try await fixture.events().count == 1)
    }

    @Test func cancellingWaitForExistingStopsUnderlyingTransfer() async throws {
        let fixture = try await UploadFixture.make(path: "/hold"); defer { fixture.close() }
        let id = UUID()
        var request = URLRequest(url: URL(string: fixture.origin + "/hold")!)
        request.httpMethod = "PUT"
        let upload = Task { await fixture.transfer.upload(id: id, request: request, file: fixture.source) }
        let deadline = ContinuousClock.now.advanced(by: .seconds(5))
        while try await fixture.events().isEmpty, ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(10))
        }
        #expect(try await fixture.events().count == 1)
        let waiter = Task { await fixture.transfer.waitForExisting(id) }
        waiter.cancel()
        #expect(await waiter.value.cancelled)
        #expect(await upload.value.cancelled)
        #expect(await fixture.transfer.activeIDs().isEmpty)
    }

    @Test func finishUploadRejectsOverflowingPortAndBackslashResultURLs() async throws {
        let fixture = try await UploadFixture.make(); defer { fixture.close() }
        for badURL in ["https://result.example:99999/object.bin", "https://result.example:0/object.bin", "https://result.example/a\\b.bin"] {
            let runtime = FixedResultRuntime(catalog: fixture.catalog, resultURL: badURL)
            let coordinator = UploadCoordinator(store: fixture.store, catalog: fixture.catalog,
                runtime: runtime, transfer: fixture.transfer)
            let id = try #require(await coordinator.enqueue(files: [fixture.source], destination: fixture.destination).first)
            let job = try await fixture.terminal(id)
            #expect(job.state == .uncertain)
            #expect(job.resultURL == nil)
            #expect(try await fixture.store.snapshot().records.isEmpty)
        }
    }
}

private struct FixedResultRuntime: PluginExecuting {
    let catalog: PluginCatalog
    let resultURL: String

    func prepare(plugin: PluginPackage, context: PluginContext) async throws -> PreparedUpload {
        try await QuickJSPluginRuntime(catalog: catalog).prepare(plugin: plugin, context: context)
    }

    func finish(plugin: PluginPackage, context: PluginContext, prepared: PreparedUpload, response: PluginResponse) async throws -> UploadResult {
        UploadResult(url: resultURL)
    }
}
#endif
