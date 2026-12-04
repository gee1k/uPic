#if os(macOS)
import Foundation
import Darwin
import CoreGraphics
import ImageIO
import UniformTypeIdentifiers
import Testing
@testable import UPicDomain
import UPicData
import UPicPlugins
@testable import UPicEngine

private final class RetryLoopbackServer: @unchecked Sendable {
    let pid: pid_t
    let origin: String
    private let root: URL
    private var reaped = false

    struct Event: Decodable, Sendable {
        var method: String
        var path: String
        var authorization: String?
        var pluginVersion: String?
        var objectKey: String?
        var uploadFilename: String?
        var contentType: String?
        var byteCount: Int
        var bodyBase64: String
    }

    init(root: URL) async throws {
        self.root = root
        let script = root.appendingPathComponent("retry-loopback.py")
        let ready = root.appendingPathComponent("ready.json")
        let stderrLog = root.appendingPathComponent("stderr.log")
        let pythonCode = #"""
import argparse, base64, json, socketserver
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from pathlib import Path

class Server(ThreadingHTTPServer):
    daemon_threads = True
    def __init__(self):
        super().__init__(("127.0.0.1", 0), Handler)
        self.events = []
    def server_bind(self):
        socketserver.TCPServer.server_bind(self)
        host, port = self.server_address[:2]
        self.server_name = host
        self.server_port = port

class Handler(BaseHTTPRequestHandler):
    protocol_version = "HTTP/1.1"
    def address_string(self): return self.client_address[0]
    def log_message(self, *_): pass

    def reply(self, status, obj):
        data = json.dumps(obj).encode("utf-8")
        self.send_response(status)
        self.send_header("Content-Type", "application/json")
        self.send_header("Content-Length", str(len(data)))
        self.send_header("Connection", "close")
        self.end_headers()
        self.wfile.write(data)
        self.close_connection = True

    def do_GET(self):
        if self.path == "/events":
            self.reply(200, self.server.events)
        else:
            self.reply(404, {"error": "not found"})

    def do_PUT(self):
        length = int(self.headers.get("Content-Length", "0"))
        raw = self.rfile.read(length) if length > 0 else b""
        auth = self.headers.get("Authorization")
        self.server.events.append({
            "method": self.command,
            "path": self.path,
            "authorization": auth,
            "pluginVersion": self.headers.get("X-Plugin-Version"),
            "objectKey": self.headers.get("X-Object-Key"),
            "uploadFilename": self.headers.get("X-Upload-Filename"),
            "contentType": self.headers.get("Content-Type"),
            "byteCount": len(raw),
            "bodyBase64": base64.b64encode(raw).decode("ascii"),
        })
        if auth != "Bearer good-token":
            self.reply(401, {"error": "unauthorized"})
            return
        self.reply(200, {"url": "https://cdn.example.invalid" + self.path})

parser = argparse.ArgumentParser()
parser.add_argument("--ready-file", required=True)
args = parser.parse_args()
server = Server()
tmp = Path(args.ready_file).with_suffix(".tmp")
tmp.write_text(json.dumps({"origin": f"http://127.0.0.1:{server.server_port}"}))
tmp.replace(Path(args.ready_file))
server.serve_forever(poll_interval=0.05)
"""#
        try Data(pythonCode.utf8).write(to: script)

        var actions: posix_spawn_file_actions_t?
        posix_spawn_file_actions_init(&actions)
        defer { posix_spawn_file_actions_destroy(&actions) }
        posix_spawn_file_actions_addopen(&actions, STDIN_FILENO, "/dev/null", O_RDONLY, 0)
        posix_spawn_file_actions_addopen(&actions, STDOUT_FILENO, "/dev/null", O_WRONLY, 0)
        posix_spawn_file_actions_addopen(&actions, STDERR_FILENO, stderrLog.path, O_WRONLY | O_CREAT | O_TRUNC, 0o600)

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
        for value in environmentValues { environment.append(strdup(value)) }
        environment.append(nil)
        defer { for value in environment { free(value) } }

        var child: pid_t = 0
        let status = posix_spawn(&child, "/usr/bin/env", &actions, &attributes, &arguments, &environment)
        guard status == 0 else { throw POSIXError(POSIXErrorCode(rawValue: status) ?? .EIO) }
        self.pid = child

        let deadline = ContinuousClock.now.advanced(by: .seconds(15))
        while !FileManager.default.fileExists(atPath: ready.path) {
            if ContinuousClock.now >= deadline {
                kill(child, SIGKILL)
                var waitStatus: Int32 = 0
                _ = waitpid(child, &waitStatus, 0)
                throw UPicError.message("Loopback server failed to start")
            }
            try await Task.sleep(for: .milliseconds(20))
        }
        struct Ready: Decodable { var origin: String }
        self.origin = try JSONDecoder().decode(Ready.self, from: Data(contentsOf: ready)).origin
    }

    func events() async throws -> [Event] {
        let (data, _) = try await URLSession.shared.data(from: URL(string: origin + "/events")!)
        return try JSONDecoder().decode([Event].self, from: data)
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

private final class RetryFixture: @unchecked Sendable {
    let root: URL
    let server: RetryLoopbackServer
    let store: LibraryStore
    let catalog: PluginCatalog
    let transfer: NativeTransfer
    let coordinator: UploadCoordinator
    let pluginID = "test.retry-current"
    let source: URL
    let payload: Data
    var destination: Destination

    init(executionScope: UploadExecutionScope = .library) async throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent("UPicRetryCurrent-\(UUID())")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        server = try await RetryLoopbackServer(root: root)
        store = try LibraryStore(directory: root.appendingPathComponent("library"))
        catalog = try PluginCatalog(rootDirectory: root.appendingPathComponent("plugins"))
        transfer = try NativeTransfer(directory: root.appendingPathComponent("receipts"))
        coordinator = UploadCoordinator(
            store: store,
            catalog: catalog,
            runtime: QuickJSPluginRuntime(catalog: catalog),
            transfer: transfer,
            executionScope: executionScope
        )
        payload = Data("retry-current-destination-fixture-payload".utf8)
        source = root.appendingPathComponent("payload.bin")
        try payload.write(to: source)
        _ = try await Self.installPlugin(in: catalog, root: root, id: pluginID, version: "1.0.0", trusted: true)
        let generation = try await store.accountGeneration()
        destination = try await store.saveDestination(
            Destination(
                name: "Initial Target",
                pluginID: pluginID,
                configuration: [
                    "endpoint": server.origin + "/upload",
                    "accessToken": "bad-token",
                    "allowInsecureHTTP": "true"
                ],
                fileSaveOptions: FileSaveOptions(directoryMode: .custom, nameMode: .custom,
                                                 directoryTemplate: "old", nameTemplate: "{filename}")
            ),
            intent: .create,
            expectedGeneration: generation
        )
    }

    @discardableResult
    static func installPlugin(in catalog: PluginCatalog, root: URL, id: String,
                              version: String, trusted: Bool) async throws -> PluginPackage {
        let dir = root.appendingPathComponent("plugin-\(version)-\(UUID())")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let manifest = PluginManifest(
            id: id,
            name: "Retry Current Plugin",
            version: version,
            sdkVersion: 2,
            publisher: "Local tests",
            description: "Synthetic plugin for retry-with-current-destination tests",
            endpointFields: ["endpoint"],
            fields: [
                .init(id: "endpoint", label: "Endpoint", required: true),
                .init(id: "accessToken", label: "Token", type: .secret, required: true)
            ],
            requiredCapabilities: ["upload.naming"],
            fileSaveCapability: .objectKey
        )
        let encoder = JSONEncoder(); encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        try encoder.encode(manifest).write(to: dir.appendingPathComponent("manifest.json"))
        let script = """
        function prepareUpload(ctx) {
            var encodedPath = ctx.objectKey.split("/").map(encodeURIComponent).join("/");
            return {
                method: "PUT",
                url: ctx.config.endpoint + "/" + encodedPath,
                headers: {
                    "Authorization": "Bearer " + ctx.secrets.accessToken,
                    "Content-Type": ctx.file.mimeType,
                    "X-Plugin-Version": "\(version)",
                    "X-Object-Key": ctx.objectKey,
                    "X-Upload-Filename": ctx.file.name
                },
                body: { kind: "file" },
                idempotent: false
            };
        }
        function finishUpload(ctx) {
            if (ctx.response.status !== 200) throw new Error("HTTP " + ctx.response.status);
            var body = JSON.parse(ctx.response.body);
            return { url: body.url };
        }
        """
        try Data(script.utf8).write(to: dir.appendingPathComponent("plugin.js"))
        let installed = try await catalog.install(from: dir)
        try await catalog.setTrusted(installed, trusted: trusted)
        return installed
    }

    func updateDestination(_ mutate: (inout Destination) -> Void) async throws -> Destination {
        let generation = try await store.accountGeneration()
        var edited = destination
        mutate(&edited)
        let saved = try await store.saveDestination(edited, intent: .update(expectedRevision: destination.revision),
                                                    expectedGeneration: generation)
        destination = saved
        return saved
    }

    func terminal(_ id: UUID, timeout: Duration = .seconds(10)) async throws -> UploadJob {
        let deadline = ContinuousClock.now.advanced(by: timeout)
        while ContinuousClock.now < deadline {
            if let job = try await store.snapshot().jobs.first(where: { $0.id == id }), job.state.isTerminal {
                try await waitForTaskRelease(id)
                return job
            }
            try await Task.sleep(for: .milliseconds(20))
        }
        throw UPicError.message("Timed out waiting for job \(id)")
    }

    func waitForTaskRelease(_ id: UUID) async throws {
        let lockPath = store.directory.appendingPathComponent("TaskLocks/\(id.uuidString)").path
        let deadline = ContinuousClock.now.advanced(by: .seconds(5))
        while ContinuousClock.now < deadline {
            let fd = open(lockPath, O_RDWR | O_CLOEXEC)
            if fd < 0 { return }
            if flock(fd, LOCK_EX | LOCK_NB) == 0 {
                flock(fd, LOCK_UN); Darwin.close(fd); return
            }
            Darwin.close(fd)
            try await Task.sleep(for: .milliseconds(15))
        }
    }

    func makeImage(filename: String, utType: UTType, width: Int, height: Int) throws -> URL {
        let url = root.appendingPathComponent(filename)
        let context = try #require(CGContext(
            data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4,
            space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue
        ))
        context.setFillColor(CGColor(red: 0.2, green: 0.6, blue: 0.9, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        let image = try #require(context.makeImage())
        let writer = try #require(CGImageDestinationCreateWithURL(url as CFURL, utType.identifier as CFString, 1, nil))
        CGImageDestinationAddImage(writer, image, nil)
        try #require(CGImageDestinationFinalize(writer))
        return url
    }

    func close() {
        server.stop()
        try? FileManager.default.removeItem(at: root)
    }
}

@Suite(.serialized)
struct UploadRetryWithCurrentDestinationTests {
    @Test func retryWithCurrentDestinationUsesUpdatedCredentialsAndRegeneratesObjectKey() async throws {
        let fixture = try await RetryFixture(); defer { fixture.close() }
        let id = try #require(try await fixture.coordinator.enqueue(files: [fixture.source], destination: fixture.destination).first)
        let failed = try await fixture.terminal(id)
        #expect(failed.state == .failed)
        #expect(failed.objectKey == "old/payload.bin")

        let expectedMD5 = try UploadFiles.md5(of: fixture.source)
        let updated = try await fixture.updateDestination { dest in
            dest.name = "Fixed Target"
            dest.configuration["accessToken"] = "good-token"
            dest.fileSaveOptions = FileSaveOptions(
                directoryMode: .custom,
                nameMode: .custom,
                directoryTemplate: "retried",
                nameTemplate: "{filename}-{md5}"
            )
            dest.urlSuffix = "?v=2"
        }

        let generation = try await fixture.store.accountGeneration()
        try await fixture.coordinator.retry(id, useCurrentDestination: true, expectedGeneration: generation)
        let done = try await fixture.terminal(id)

        #expect(done.state == .succeeded)
        #expect(done.destination == updated)
        #expect(done.executionAttemptID != failed.executionAttemptID)
        #expect(done.objectKey == "retried/payload-\(expectedMD5).bin")
        #expect(done.effectiveUploadFilename == "payload-\(expectedMD5).bin")

        let events = try await fixture.server.events()
        #expect(events.count == 2)
        #expect(events[0].authorization == "Bearer bad-token")
        #expect(events[1].authorization == "Bearer good-token")
        #expect(events[1].objectKey == "retried/payload-\(expectedMD5).bin")
        #expect(events[1].uploadFilename == "payload-\(expectedMD5).bin")

        let record = try #require(await fixture.store.snapshot().records.first(where: { $0.id == id }))
        #expect(record.destinationName == "Fixed Target")
        #expect(record.remoteKey == "retried/payload-\(expectedMD5).bin")
        #expect(try FileManager.default.contentsOfDirectory(atPath: fixture.store.stagingDirectory.path).isEmpty)
    }

    @Test func retryWithCurrentDestinationUpgradesToActivePluginVersion() async throws {
        let fixture = try await RetryFixture(); defer { fixture.close() }
        let id = try #require(try await fixture.coordinator.enqueue(files: [fixture.source], destination: fixture.destination).first)
        let failed = try await fixture.terminal(id)
        #expect(failed.state == .failed)
        #expect(failed.pluginVersion == "1.0.0")

        _ = try await RetryFixture.installPlugin(in: fixture.catalog, root: fixture.root,
                                                 id: fixture.pluginID, version: "2.0.0", trusted: true)
        _ = try await fixture.updateDestination { $0.configuration["accessToken"] = "good-token" }

        let generation = try await fixture.store.accountGeneration()
        try await fixture.coordinator.retry(id, useCurrentDestination: true, expectedGeneration: generation)
        let done = try await fixture.terminal(id)

        #expect(done.state == .succeeded)
        #expect(done.pluginVersion == "2.0.0")
        let events = try await fixture.server.events()
        #expect(events.count == 2)
        #expect(events[0].pluginVersion == "1.0.0")
        #expect(events[1].pluginVersion == "2.0.0")
    }

    @Test func retryWithCurrentDestinationReprocessesImageAndPreservesOriginalByteCount() async throws {
        let fixture = try await RetryFixture(); defer { fixture.close() }
        let pngURL = try fixture.makeImage(filename: "banner.png", utType: .png, width: 32, height: 32)
        let originalSize = Int64(try Data(contentsOf: pngURL).count)

        let id = try #require(try await fixture.coordinator.enqueue(files: [pngURL], destination: fixture.destination).first)
        let failed = try await fixture.terminal(id)
        #expect(failed.state == .failed)
        #expect(failed.filename == "banner.png")
        #expect(failed.effectiveUploadFilename == "banner.png")
        #expect(failed.originalByteCount == originalSize)
        let oldStagedPath = fixture.store.stagingDirectory.appendingPathComponent(failed.stagedFileName).path
        #expect(FileManager.default.fileExists(atPath: oldStagedPath))

        _ = try await fixture.updateDestination { dest in
            dest.configuration["accessToken"] = "good-token"
            dest.imageOptions = ImageOptions(maximumDimension: 16, outputFormat: .jpeg)
            dest.fileSaveOptions = FileSaveOptions(directoryMode: .root, nameMode: .original)
        }

        let generation = try await fixture.store.accountGeneration()
        try await fixture.coordinator.retry(id, useCurrentDestination: true, expectedGeneration: generation)
        let done = try await fixture.terminal(id)

        #expect(done.state == .succeeded)
        #expect(done.filename == "banner.png")
        #expect(done.effectiveUploadFilename == "banner.jpg")
        #expect(done.objectKey == "banner.jpg")
        #expect(done.originalByteCount == originalSize)

        let uploadEvent = try #require(try await fixture.server.events().last)
        #expect(uploadEvent.contentType == "image/jpeg")
        let uploadedData = try #require(Data(base64Encoded: uploadEvent.bodyBase64))
        #expect(done.uploadedByteCount == Int64(uploadedData.count))
        let imageSource = try #require(CGImageSourceCreateWithData(uploadedData as CFData, nil))
        let props = try #require(CGImageSourceCopyPropertiesAtIndex(imageSource, 0, nil) as? [CFString: Any])
        #expect((props[kCGImagePropertyPixelWidth] as? NSNumber)?.intValue == 16)
        #expect((props[kCGImagePropertyPixelHeight] as? NSNumber)?.intValue == 16)
        #expect(try FileManager.default.contentsOfDirectory(atPath: fixture.store.stagingDirectory.path).isEmpty)
    }

    @Test func retryWithCurrentDestinationPreservesProcessedBytesWhenImageOptionsUnchangedOrTurnedOff() async throws {
        let fixture = try await RetryFixture(); defer { fixture.close() }
        let heicURL = try fixture.makeImage(filename: "shot.heic", utType: .heic, width: 24, height: 24)
        _ = try await fixture.updateDestination { dest in
            dest.imageOptions = ImageOptions(convertHEICToJPEG: true)
            dest.fileSaveOptions = FileSaveOptions(directoryMode: .root, nameMode: .original)
        }

        let id = try #require(try await fixture.coordinator.enqueue(files: [heicURL], destination: fixture.destination).first)
        let failed = try await fixture.terminal(id)
        #expect(failed.state == .failed)
        #expect(failed.effectiveUploadFilename == "shot.jpg")
        let stagedBytesBeforeRetry = try Data(contentsOf: fixture.store.stagingDirectory.appendingPathComponent(failed.stagedFileName))

        // Turn off imageOptions while fixing credentials and changing directory rules.
        _ = try await fixture.updateDestination { dest in
            dest.configuration["accessToken"] = "good-token"
            dest.imageOptions = ImageOptions()
            dest.fileSaveOptions = FileSaveOptions(directoryMode: .custom, nameMode: .original,
                                                   directoryTemplate: "recovered")
        }

        let generation = try await fixture.store.accountGeneration()
        try await fixture.coordinator.retry(id, useCurrentDestination: true, expectedGeneration: generation)
        let done = try await fixture.terminal(id)

        #expect(done.state == .succeeded)
        #expect(done.filename == "shot.heic")
        #expect(done.effectiveUploadFilename == "shot.jpg")
        #expect(done.objectKey == "recovered/shot.jpg")
        #expect(done.stagedFileName == failed.stagedFileName)

        let uploadEvent = try #require(try await fixture.server.events().last)
        #expect(uploadEvent.contentType == "image/jpeg")
        #expect(Data(base64Encoded: uploadEvent.bodyBase64) == stagedBytesBeforeRetry)
    }

    @Test func retryWithCurrentDestinationStillRequiresDuplicateAckForCancelledAndUncertain() async throws {
        let fixture = try await RetryFixture(); defer { fixture.close() }
        let generation = try await fixture.store.accountGeneration()

        var ids: [UploadState: UUID] = [:]
        for state in [UploadState.cancelled, .uncertain] {
            let id = UUID()
            let staged = try UploadFiles.stage(fixture.source, directory: fixture.store.stagingDirectory, id: id, options: .init())
            let job = UploadJob(id: id, destination: fixture.destination, pluginVersion: "1.0.0",
                                filename: "payload.bin", stagedFileName: staged.lastPathComponent,
                                objectKey: "old/payload.bin", state: state)
            try await fixture.store.saveJob(job, expectedGeneration: generation)
            ids[state] = id
        }

        _ = try await fixture.updateDestination { $0.configuration["accessToken"] = "good-token" }

        for state in [UploadState.cancelled, .uncertain] {
            let id = try #require(ids[state])
            await #expect(throws: (any Error).self) {
                try await fixture.coordinator.retry(id, acknowledgePossibleDuplicate: false,
                                                    useCurrentDestination: true, expectedGeneration: generation)
            }
            let untouched = try #require(await fixture.store.snapshot().jobs.first(where: { $0.id == id }))
            #expect(untouched.state == state)
            #expect(untouched.destination.configuration["accessToken"] == "bad-token")

            try await fixture.coordinator.retry(id, acknowledgePossibleDuplicate: true,
                                                useCurrentDestination: true, expectedGeneration: generation)
            let done = try await fixture.terminal(id)
            #expect(done.state == .succeeded)
            #expect(done.destination.configuration["accessToken"] == "good-token")
        }
    }

    @Test func retryWithCurrentDestinationGuardsDeletedIncompleteInvalidDisabledUntrustedAndStaleGeneration() async throws {
        let fixture = try await RetryFixture(); defer { fixture.close() }
        let id = try #require(try await fixture.coordinator.enqueue(files: [fixture.source], destination: fixture.destination).first)
        let failed = try await fixture.terminal(id)
        #expect(failed.state == .failed)
        let stagedPath = fixture.store.stagingDirectory.appendingPathComponent(failed.stagedFileName).path
        let generation = try await fixture.store.accountGeneration()

        // 1. Incomplete destination (missing required secret)
        _ = try await fixture.updateDestination { $0.configuration["accessToken"] = "" }
        await #expect(throws: (any Error).self) {
            try await fixture.coordinator.retry(id, useCurrentDestination: true, expectedGeneration: generation)
        }
        #expect(FileManager.default.fileExists(atPath: stagedPath))

        // 2. Invalid fileSaveOptions
        _ = try await fixture.updateDestination { dest in
            dest.configuration["accessToken"] = "good-token"
            dest.fileSaveOptions = FileSaveOptions(directoryMode: .root, nameMode: .custom, nameTemplate: "{unsupported}")
        }
        await #expect(throws: FileSaveRuleError.self) {
            try await fixture.coordinator.retry(id, useCurrentDestination: true, expectedGeneration: generation)
        }
        #expect(FileManager.default.fileExists(atPath: stagedPath))

        // Restore valid destination settings
        _ = try await fixture.updateDestination { dest in
            dest.fileSaveOptions = FileSaveOptions(directoryMode: .root, nameMode: .original)
        }

        // 3. Disabled plugin
        try await fixture.catalog.setEnabled(false, for: fixture.pluginID)
        await #expect(throws: PluginFailure.disabled) {
            try await fixture.coordinator.retry(id, useCurrentDestination: true, expectedGeneration: generation)
        }
        try await fixture.catalog.setEnabled(true, for: fixture.pluginID)

        // 4. Untrusted plugin
        let pkg = try await fixture.catalog.package(id: fixture.pluginID)
        try await fixture.catalog.setTrusted(pkg, trusted: false)
        await #expect(throws: PluginFailure.untrusted) {
            try await fixture.coordinator.retry(id, useCurrentDestination: true, expectedGeneration: generation)
        }
        try await fixture.catalog.setTrusted(pkg, trusted: true)

        // 5. Stale account generation
        await #expect(throws: LibraryError.accountChanged) {
            try await fixture.coordinator.retry(id, useCurrentDestination: true, expectedGeneration: UUID())
        }

        // 6. Deleted destination
        try await fixture.store.deleteDestination(id: fixture.destination.id, expectedGeneration: generation)
        await #expect(throws: (any Error).self) {
            try await fixture.coordinator.retry(id, useCurrentDestination: true, expectedGeneration: generation)
        }

        let afterGuards = try #require(await fixture.store.snapshot().jobs.first(where: { $0.id == id }))
        #expect(afterGuards == failed)
        #expect(FileManager.default.fileExists(atPath: stagedPath))
    }

    @Test func retryWithCurrentDestinationPreservesScopedAdmissionInShareScope() async throws {
        let fixture = try await RetryFixture(executionScope: .newJobsOnly); defer { fixture.close() }
        let id = try #require(try await fixture.coordinator.enqueue(files: [fixture.source], destination: fixture.destination).first)
        let failed = try await fixture.terminal(id)
        #expect(failed.state == .failed)

        _ = try await fixture.updateDestination { $0.configuration["accessToken"] = "good-token" }
        let generation = try await fixture.store.accountGeneration()
        try await fixture.coordinator.retry(id, useCurrentDestination: true, expectedGeneration: generation)
        let done = try await fixture.terminal(id)

        #expect(done.state == .succeeded)
        #expect(done.executionAttemptID != failed.executionAttemptID)
        let owned = await fixture.coordinator.ownedResultJobIDs(in: generation)
        #expect(owned.contains(id))
        let attempts = await fixture.coordinator.admittedAttemptIDs(in: generation)
        #expect(attempts[id] == done.executionAttemptID)
    }
}
#endif
