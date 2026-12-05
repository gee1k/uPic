import Darwin
import Foundation
import Testing
@testable import UPicData
@testable import UPicDomain
@testable import UPicEngine
@testable import UPicPlugins

private final class StubUploadURLProtocol: URLProtocol, @unchecked Sendable {
    private static let lock = NSLock()
    private nonisolated(unsafe) static var handler: (@Sendable (URLRequest) -> (status: Int, body: Data))?

    static func install(_ handler: @escaping @Sendable (URLRequest) -> (status: Int, body: Data)) {
        lock.withLock { self.handler = handler }
    }

    static func reset() {
        lock.withLock { self.handler = nil }
    }

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        let currentHandler = Self.lock.withLock { Self.handler }
        let req = request
        let result: (status: Int, body: Data) = currentHandler?(req) ?? (status: 200, body: Data(#"{"url":"https://cdn.example.invalid/ok"}"#.utf8))
        guard let url = req.url,
              let response = HTTPURLResponse(url: url, statusCode: result.status, httpVersion: "HTTP/1.1",
                                             headerFields: ["Content-Type": "application/json"]) else {
            client?.urlProtocol(self, didFailWithError: URLError(.badURL))
            return
        }
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: result.body)
        client?.urlProtocolDidFinishLoading(self)
    }

    override func stopLoading() {}
}

private actor CountingCheckpointStore: UploadCheckpointing {
    private let backing = MemoryUploadCheckpointStore()
    private let lock = NSLock()
    private nonisolated(unsafe) var _loadCount = 0
    private nonisolated(unsafe) var _saveCount = 0
    private nonisolated(unsafe) var _removeCount = 0
    private nonisolated(unsafe) var _loadedIDs: [UUID] = []

    nonisolated var loadCount: Int { lock.withLock { _loadCount } }
    nonisolated var saveCount: Int { lock.withLock { _saveCount } }
    nonisolated var removeCount: Int { lock.withLock { _removeCount } }
    nonisolated var loadedIDs: [UUID] { lock.withLock { _loadedIDs } }

    nonisolated func save(_ checkpoint: UploadCheckpoint, id: UUID) throws {
        try backing.save(checkpoint, id: id)
        lock.withLock { _saveCount += 1 }
    }

    nonisolated func load(id: UUID) throws -> UploadCheckpoint? {
        lock.withLock {
            _loadCount += 1
            _loadedIDs.append(id)
        }
        return try backing.load(id: id)
    }

    nonisolated func remove(id: UUID) throws {
        try backing.remove(id: id)
        lock.withLock { _removeCount += 1 }
    }

    nonisolated func seed(_ checkpoint: UploadCheckpoint, id: UUID) throws {
        try backing.save(checkpoint, id: id)
    }
}

/// Captures `PluginContext` and optionally synchronizes concurrent calls at a barrier.
private actor BarrierPluginRuntime: PluginExecuting {
    private let barrierTarget: Int
    private let failPrepare: Bool
    private let uploadURL: String
    private(set) var activePrepare = 0
    private(set) var maxObservedConcurrency = 0
    private(set) var prepareCalls = 0
    private(set) var capturedContexts: [PluginContext] = []
    private var barrierWaiters: [CheckedContinuation<Void, Never>] = []
    private var barrierReleased = false

    init(barrierTarget: Int = 0, failPrepare: Bool = false, uploadURL: String = "https://upload.example.invalid/item") {
        self.barrierTarget = barrierTarget
        self.failPrepare = failPrepare
        self.uploadURL = uploadURL
    }

    func prepare(plugin: PluginPackage, context: PluginContext) async throws -> PreparedUpload {
        prepareCalls += 1
        capturedContexts.append(context)
        activePrepare += 1
        if activePrepare > maxObservedConcurrency {
            maxObservedConcurrency = activePrepare
        }
        defer { activePrepare -= 1 }

        if barrierTarget > 0 && !barrierReleased {
            if activePrepare >= barrierTarget {
                barrierReleased = true
                let waiters = barrierWaiters
                barrierWaiters.removeAll()
                for waiter in waiters { waiter.resume() }
            } else {
                await withCheckedContinuation { continuation in
                    if barrierReleased {
                        continuation.resume()
                    } else {
                        barrierWaiters.append(continuation)
                    }
                }
            }
        }

        if failPrepare {
            throw UPicError.message("Synthetic stop after prepare capture")
        }
        return PreparedUpload(
            url: uploadURL + "/" + context.objectKey,
            method: "PUT",
            headers: ["Authorization": "Bearer synthetic-token"],
            body: UploadBody(kind: .file),
            idempotent: true
        )
    }

    func release() {
        barrierReleased = true
        let waiters = barrierWaiters
        barrierWaiters.removeAll()
        for waiter in waiters { waiter.resume() }
    }

    func finish(plugin: PluginPackage, context: PluginContext, prepared: PreparedUpload,
                response: PluginResponse) async throws -> UploadResult {
        guard response.status == 200 else { throw PluginFailure.executionFailed }
        return UploadResult(url: "https://cdn.example.invalid/" + context.objectKey, remoteID: context.file.sha256)
    }
}

/// Minimal in-process HTTP/1.1 loopback server supporting `/hold` + `release()` for
/// deterministic event-driven `UploadInvocation` latency and observer-cleanup testing.
private final class HoldableLoopbackServer: @unchecked Sendable {
    private let listenFD: Int32
    let origin: String
    private let lock = NSLock()
    private var stopped = false
    private var requestCount = 0
    private var holdSemaphore = DispatchSemaphore(value: 0)
    private var holdReleased = false
    private let acceptQueue = DispatchQueue(label: "test.holdable-loopback.accept")

    init() throws {
        let fd = Darwin.socket(AF_INET, SOCK_STREAM, 0)
        guard fd >= 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
        var reuse: Int32 = 1
        setsockopt(fd, SOL_SOCKET, SO_REUSEADDR, &reuse, socklen_t(MemoryLayout<Int32>.size))
        var addr = sockaddr_in()
        addr.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        addr.sin_family = sa_family_t(AF_INET)
        addr.sin_port = 0
        addr.sin_addr = in_addr(s_addr: inet_addr("127.0.0.1"))
        let bound = withUnsafePointer(to: &addr) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                Darwin.bind(fd, $0, socklen_t(MemoryLayout<sockaddr_in>.size))
            }
        }
        guard bound == 0, Darwin.listen(fd, 16) == 0 else {
            let code = errno
            Darwin.close(fd)
            throw POSIXError(POSIXErrorCode(rawValue: code) ?? .EIO)
        }
        var boundAddr = sockaddr_in()
        var addrLen = socklen_t(MemoryLayout<sockaddr_in>.size)
        let gotName = withUnsafeMutablePointer(to: &boundAddr) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                Darwin.getsockname(fd, $0, &addrLen)
            }
        }
        guard gotName == 0 else {
            let code = errno
            Darwin.close(fd)
            throw POSIXError(POSIXErrorCode(rawValue: code) ?? .EIO)
        }
        listenFD = fd
        origin = "http://127.0.0.1:\(UInt16(bigEndian: boundAddr.sin_port))"
        acceptQueue.async { [weak self] in self?.acceptLoop() }
    }

    var receivedRequests: Int { lock.withLock { requestCount } }

    func release() {
        let shouldSignal = lock.withLock { () -> Bool in
            guard !holdReleased else { return false }
            holdReleased = true
            return true
        }
        if shouldSignal {
            for _ in 0..<16 { holdSemaphore.signal() }
        }
    }

    func stop() {
        release()
        let shouldClose = lock.withLock { () -> Bool in
            guard !stopped else { return false }
            stopped = true
            return true
        }
        if shouldClose {
            Darwin.shutdown(listenFD, SHUT_RDWR)
            Darwin.close(listenFD)
        }
    }

    private func acceptLoop() {
        while !lock.withLock({ stopped }) {
            let client = Darwin.accept(listenFD, nil, nil)
            if client < 0 { continue }
            DispatchQueue.global(qos: .userInitiated).async { [weak self] in
                self?.handle(client: client)
            }
        }
    }

    private func handle(client: Int32) {
        defer { Darwin.close(client) }
        var headerData = Data()
        var buffer = [UInt8](repeating: 0, count: 4096)
        let delimiter = Data("\r\n\r\n".utf8)
        while headerData.range(of: delimiter) == nil {
            let n = Darwin.read(client, &buffer, buffer.count)
            if n <= 0 { return }
            headerData.append(buffer, count: n)
            if headerData.count > 64 * 1024 { return }
        }
        guard let headerEnd = headerData.range(of: delimiter) else { return }
        let headerText = String(decoding: headerData[..<headerEnd.lowerBound], as: UTF8.self)
        let lines = headerText.components(separatedBy: "\r\n")
        let requestPath = lines.first?.split(separator: " ").dropFirst().first.map(String.init) ?? "/"
        var contentLength = 0
        for line in lines.dropFirst() {
            let parts = line.split(separator: ":", maxSplits: 1)
            if parts.count == 2, parts[0].lowercased() == "content-length",
               let parsed = Int(parts[1].trimmingCharacters(in: .whitespaces)) {
                contentLength = parsed
            }
        }
        var bodyReceived = headerData.count - headerEnd.upperBound
        while bodyReceived < contentLength {
            let n = Darwin.read(client, &buffer, min(buffer.count, contentLength - bodyReceived))
            if n <= 0 { break }
            bodyReceived += n
        }
        lock.withLock { requestCount += 1 }
        if requestPath.hasPrefix("/hold") {
            let alreadyReleased = lock.withLock { holdReleased }
            if !alreadyReleased {
                _ = holdSemaphore.wait(timeout: .now() + .seconds(10))
            }
        }
        let responseBody = #"{"url":"https://cdn.example.invalid/uploaded"}"#
        let rawResponse = "HTTP/1.1 200 OK\r\nContent-Type: application/json\r\nContent-Length: \(responseBody.utf8.count)\r\nConnection: close\r\n\r\n\(responseBody)"
        rawResponse.withCString { ptr in
            var sent = 0
            let total = strlen(ptr)
            while sent < total {
                let n = Darwin.write(client, ptr.advanced(by: sent), total - sent)
                if n <= 0 { break }
                sent += n
            }
        }
    }
}

private struct PerfFixture: Sendable {
    let root: URL
    let store: LibraryStore
    let catalog: PluginCatalog
    let package: PluginPackage
    let destination: Destination
    let generation: UUID

    static func make(endpoint: String = "https://upload.example.invalid",
                     allowInsecureHTTP: Bool = false) async throws -> PerfFixture {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("UPicCoordPerf-\(UUID())")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        do {
            let store = try LibraryStore(directory: root.appendingPathComponent("library"))
            let catalog = try PluginCatalog(rootDirectory: root.appendingPathComponent("plugins"))
            let pkgDir = root.appendingPathComponent("pkg")
            try FileManager.default.createDirectory(at: pkgDir, withIntermediateDirectories: true)
            let manifest = PluginManifest(
                id: "test.perf-coord",
                name: "Coordinator Perf Fixture",
                version: "1.0.0",
                sdkVersion: 2,
                publisher: "Tests",
                description: "Synthetic plugin for coordinator performance tests",
                endpointFields: ["endpoint"],
                fields: [
                    .init(id: "endpoint", label: "Endpoint", required: true),
                    .init(id: "token", label: "Token", type: .secret, required: true)
                ],
                requiredCapabilities: ["upload.naming"],
                fileSaveCapability: .objectKey
            )
            try JSONEncoder().encode(manifest).write(to: pkgDir.appendingPathComponent("manifest.json"))
            let script = #"""
            function prepareUpload(ctx) {
              return {
                url: ctx.config.endpoint + (ctx.config.path || '/upload') + '/' + encodeURIComponent(ctx.objectKey),
                method: 'PUT',
                headers: { Authorization: 'Bearer ' + ctx.secrets.token },
                body: { kind: 'file' },
                idempotent: true
              };
            }
            function finishUpload(ctx) {
              if (ctx.response.status !== 200) throw new Error('HTTP ' + ctx.response.status);
              var parsed = JSON.parse(ctx.response.body);
              return { url: parsed.url, remoteID: ctx.file.sha256 };
            }
            """#
            try Data(script.utf8).write(to: pkgDir.appendingPathComponent("plugin.js"))
            let package = try await catalog.install(from: pkgDir, trust: true)
            let generation = try await store.accountGeneration()
            var config = ["endpoint": endpoint, "token": "synthetic-secret"]
            if allowInsecureHTTP { config["allowInsecureHTTP"] = "true" }
            let destination = try await store.saveDestination(
                Destination(name: "Perf Target", pluginID: manifest.id, configuration: config),
                intent: .create,
                expectedGeneration: generation
            )
            return PerfFixture(root: root, store: store, catalog: catalog, package: package,
                               destination: destination, generation: generation)
        } catch {
            try? FileManager.default.removeItem(at: root)
            throw error
        }
    }

    func makeFile(_ name: String, data: Data) throws -> URL {
        let url = root.appendingPathComponent(name)
        try data.write(to: url)
        return url
    }

    func cleanup() {
        try? FileManager.default.removeItem(at: root)
    }
}

@Suite(.serialized)
struct UploadCoordinatorPerformanceTests {
    @Test func runPendingExecutesThreeJobsConcurrentlyAndBackfillsFiveJobBatchWithoutExternalTimer() async throws {
        let fixture = try await PerfFixture.make()
        defer {
            StubUploadURLProtocol.reset()
            fixture.cleanup()
        }
        StubUploadURLProtocol.install { _ in
            (200, Data(#"{"url":"https://cdn.example.invalid/ok"}"#.utf8))
        }
        let runtime = BarrierPluginRuntime(barrierTarget: 3)
        let transfer = try NativeTransfer(
            directory: fixture.root.appendingPathComponent("receipts"),
            fileActivity: FileRuntimeActivity.begin,
            protocolClasses: [StubUploadURLProtocol.self]
        )
        defer { transfer.finishTasksAndInvalidate() }
        let coordinator = UploadCoordinator(
            store: fixture.store,
            catalog: fixture.catalog,
            runtime: runtime,
            transfer: transfer
        )

        let files = try (0..<5).map { idx in
            try fixture.makeFile("batch-\(idx).bin", data: Data("payload-\(idx)".utf8))
        }
        let ids = try await coordinator.enqueue(files: files, destination: fixture.destination,
                                                expectedGeneration: fixture.generation)
        #expect(ids.count == 5)

        let deadline = ContinuousClock.now.advanced(by: .seconds(8))
        while ContinuousClock.now < deadline {
            let jobs = try await fixture.store.jobs(expectedGeneration: fixture.generation)
            if jobs.count == 5 && jobs.allSatisfy({ $0.state == .succeeded }) { break }
            try await Task.sleep(for: .milliseconds(15))
        }

        let finalJobs = try await fixture.store.jobs(expectedGeneration: fixture.generation)
        #expect(finalJobs.count == 5)
        #expect(finalJobs.allSatisfy { $0.state == .succeeded })
        #expect(await runtime.maxObservedConcurrency == 3,
                "A single batch must saturate all 3 concurrent upload slots without any external timer.")
        #expect(await runtime.prepareCalls == 5)
    }

    @Test func updateProgressThrottlesInMemoryAndUsesSingleRowUpdateWithoutFullSnapshot() async throws {
        let server = try HoldableLoopbackServer()
        defer { server.stop() }
        let fixture = try await PerfFixture.make(endpoint: server.origin, allowInsecureHTTP: true)
        defer { fixture.cleanup() }

        // Seed history records so any accidental full-snapshot read would decode them.
        for idx in 0..<25 {
            try await fixture.store.saveRecord(UploadRecord(
                destinationID: fixture.destination.id,
                destinationName: fixture.destination.name,
                pluginID: fixture.destination.pluginID,
                filename: "hist-\(idx).bin",
                mimeType: "application/octet-stream",
                byteCount: 16,
                url: "https://cdn.example.invalid/hist-\(idx)"
            ), expectedGeneration: fixture.generation)
        }
        var holdDest = fixture.destination
        holdDest.configuration["path"] = "/hold"
        let savedDest = try await fixture.store.saveDestination(
            holdDest,
            intent: .update(expectedRevision: holdDest.revision),
            expectedGeneration: fixture.generation
        )

        let transfer = try NativeTransfer(directory: fixture.root.appendingPathComponent("receipts"))
        defer { transfer.finishTasksAndInvalidate() }
        let coordinator = UploadCoordinator(
            store: fixture.store,
            catalog: fixture.catalog,
            runtime: QuickJSPluginRuntime(catalog: fixture.catalog),
            transfer: transfer
        )
        let source = try fixture.makeFile("progress.bin", data: Data(repeating: 0x42, count: 1024))
        let id = try #require(await coordinator.enqueue(files: [source], destination: savedDest,
                                                        expectedGeneration: fixture.generation).first)

        // Wait until the job is genuinely in `.uploading` state at the loopback server.
        let deadline = ContinuousClock.now.advanced(by: .seconds(5))
        while server.receivedRequests < 1, ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(10))
        }
        #expect(server.receivedRequests == 1)
        // Wait for any initial didSendBodyData progress callback to settle.
        try await Task.sleep(for: .milliseconds(50))

        // Reset baseline after initial 1.0 or 0.0 transfer progress: use a second queued job
        // paused in `prepare`? No — `didSendBodyData` for a 1 KB body already sent 1.0!
        // Instead, hold a job before transfer completes OR verify direct gating on an active job
        // whose progress has not reached 1.0 yet. Let's inspect its current progress first.
        let currentBefore = try #require(await fixture.store.job(id: id, expectedGeneration: fixture.generation))
        #expect(currentBefore.state == .uploading)

        // Start a second job held inside BarrierPluginRuntime.prepare (before transfer sends body)
        // so we control every progress value deterministically from 0.0 to 1.0.
        let gateRuntime = BarrierPluginRuntime(barrierTarget: 2, uploadURL: server.origin + "/upload")
        let controlledTransfer = try NativeTransfer(
            directory: fixture.root.appendingPathComponent("receipts-controlled"),
            fileActivity: FileRuntimeActivity.begin,
            protocolClasses: [StubUploadURLProtocol.self]
        )
        defer { controlledTransfer.finishTasksAndInvalidate() }
        StubUploadURLProtocol.install { _ in (200, Data(#"{"url":"https://cdn.example.invalid/ok"}"#.utf8)) }
        defer { StubUploadURLProtocol.reset() }
        let controlledCoordinator = UploadCoordinator(
            store: fixture.store,
            catalog: fixture.catalog,
            runtime: gateRuntime,
            transfer: controlledTransfer
        )
        let controlledID = try #require(await controlledCoordinator.enqueue(
            files: [source],
            destination: savedDest,
            expectedGeneration: fixture.generation
        ).first)
        let enterDeadline = ContinuousClock.now.advanced(by: .seconds(5))
        while (await gateRuntime.prepareCalls) < 1, ContinuousClock.now < enterDeadline {
            try await Task.sleep(for: .milliseconds(10))
        }
        #expect(await gateRuntime.prepareCalls == 1)

        let tx0 = fixture.store.nativePersistence.transactionCount
        // Sub-2% increments must be dropped purely in memory with ZERO store transactions.
        for p in [0.001, 0.005, 0.01, 0.019, Double.nan, Double.infinity] {
            await controlledCoordinator.updateProgress(controlledID, p)
        }
        #expect(fixture.store.nativePersistence.transactionCount == tx0,
                "Sub-2% and non-finite progress values must not touch LibraryStore.")

        // First >= 2% update writes exactly 1 targeted transaction.
        await controlledCoordinator.updateProgress(controlledID, 0.05)
        #expect(fixture.store.nativePersistence.transactionCount == tx0 + 1)
        #expect(try await fixture.store.job(id: controlledID, expectedGeneration: fixture.generation)?.progress == 0.05)

        let tx1 = fixture.store.nativePersistence.transactionCount
        // Tiny increments above 0.05 and backward regression must hit 0 store transactions.
        for p in [0.03, 0.05, 0.055, 0.06, 0.069] {
            await controlledCoordinator.updateProgress(controlledID, p)
        }
        #expect(fixture.store.nativePersistence.transactionCount == tx1)

        // Jump to 0.99 (1 transaction), then 1.0 (+0.01 but >= 1.0 -> 1 transaction), then duplicate 1.0 (0 transactions).
        await controlledCoordinator.updateProgress(controlledID, 0.99)
        await controlledCoordinator.updateProgress(controlledID, 1.0)
        await controlledCoordinator.updateProgress(controlledID, 1.0)
        #expect(fixture.store.nativePersistence.transactionCount == tx1 + 2)
        #expect(try await fixture.store.job(id: controlledID, expectedGeneration: fixture.generation)?.progress == 1.0)

        // Release both uploads cleanly.
        try await controlledCoordinator.cancel(controlledID, expectedGeneration: fixture.generation)
        await gateRuntime.release()
        server.release()
        let finishDeadline = ContinuousClock.now.advanced(by: .seconds(5))
        while ContinuousClock.now < finishDeadline {
            if let done = try await fixture.store.job(id: id, expectedGeneration: fixture.generation), done.state.isTerminal {
                break
            }
            try await Task.sleep(for: .milliseconds(15))
        }
    }

    @Test func stagedSHA256SkipsDuplicateFullFileHashAndFallsBackWhenMissingOrResized() async throws {
        let fixture = try await PerfFixture.make()
        defer { fixture.cleanup() }
        let runtime = BarrierPluginRuntime(failPrepare: true)
        let transfer = try NativeTransfer(directory: fixture.root.appendingPathComponent("receipts"))
        defer { transfer.finishTasksAndInvalidate() }
        let coordinator = UploadCoordinator(
            store: fixture.store,
            catalog: fixture.catalog,
            runtime: runtime,
            transfer: transfer
        )

        // 1. Real enqueue persists stagedSHA256, stagedMD5, and hasCheckpoint == false.
        let smallData = Data("hello-wave-2-digest".utf8)
        let smallFile = try fixture.makeFile("sample.png", data: smallData)
        let expectedInfo = try UploadFiles.describe(smallFile, name: "sample.png")
        let enqueuedID = try #require(await coordinator.enqueue(
            files: [smallFile],
            destination: fixture.destination,
            expectedGeneration: fixture.generation
        ).first)
        let enqueueDeadline = ContinuousClock.now.advanced(by: .seconds(5))
        while ContinuousClock.now < enqueueDeadline {
            if let job = try await fixture.store.job(id: enqueuedID, expectedGeneration: fixture.generation),
               job.state == .failed { break }
            try await Task.sleep(for: .milliseconds(10))
        }
        let enqueuedJob = try #require(await fixture.store.job(id: enqueuedID, expectedGeneration: fixture.generation))
        #expect(enqueuedJob.stagedSHA256 == expectedInfo.sha256)
        #expect(enqueuedJob.stagedMD5 == expectedInfo.md5)
        #expect(enqueuedJob.hasCheckpoint == false)
        let firstContext = try #require((await runtime.capturedContexts).first)
        #expect(firstContext.file == UploadFileInfo(
            name: enqueuedJob.effectiveUploadFilename,
            size: expectedInfo.size,
            mimeType: expectedInfo.mimeType,
            sha256: expectedInfo.sha256,
            md5: expectedInfo.md5
        ))

        // 2. A 1 GiB sparse file with valid stagedSHA256/stagedMD5/uploadedByteCount skips
        //    reading the file via UploadPreparation.describe and reaches prepare immediately.
        let sparseID = UUID()
        let sparseSize: Int64 = 1024 * 1024 * 1024
        let sparseURL = fixture.store.stagingDirectory.appendingPathComponent("\(sparseID.uuidString).jpg")
        FileManager.default.createFile(atPath: sparseURL.path, contents: nil)
        let sparseHandle = try FileHandle(forWritingTo: sparseURL)
        try sparseHandle.truncate(atOffset: UInt64(sparseSize))
        try sparseHandle.close()
        let syntheticSHA = String(repeating: "a", count: 64)
        let syntheticMD5 = String(repeating: "b", count: 32)
        let fastJob = UploadJob(
            id: sparseID,
            destination: fixture.destination,
            pluginVersion: fixture.package.manifest.version,
            filename: "huge.jpg",
            stagedFileName: sparseURL.lastPathComponent,
            objectKey: "huge.jpg",
            uploadedByteCount: sparseSize,
            stagedSHA256: syntheticSHA,
            stagedMD5: syntheticMD5,
            hasCheckpoint: false
        )
        try await fixture.store.saveJob(fastJob, expectedGeneration: fixture.generation)

        let fastStart = ContinuousClock.now
        await coordinator.runPending()
        let fastElapsed = fastStart.duration(to: .now)
        #expect(fastElapsed < .milliseconds(500),
                "Cached stagedSHA256/stagedMD5 must skip full-file hashing of the 1 GiB sparse file.")
        let sparseContext = try #require((await runtime.capturedContexts).first { $0.objectKey == "huge.jpg" })
        #expect(sparseContext.file.sha256 == syntheticSHA)
        #expect(sparseContext.file.md5 == syntheticMD5)
        #expect(sparseContext.file.size == sparseSize)
        #expect(sparseContext.file.mimeType == "image/jpeg")

        // 3. Fallback: missing stagedSHA256 (pre-upgrade job) OR changed byte count re-hashes from disk.
        let fallbackPayload = Data("actual-disk-bytes".utf8)
        let fallbackID = UUID()
        let fallbackURL = fixture.store.stagingDirectory.appendingPathComponent("\(fallbackID.uuidString).txt")
        try fallbackPayload.write(to: fallbackURL)
        let expectedFallback = try UploadFiles.describe(fallbackURL, name: "note.txt")

        let mismatchedSizeJob = UploadJob(
            id: fallbackID,
            destination: fixture.destination,
            pluginVersion: fixture.package.manifest.version,
            filename: "note.txt",
            stagedFileName: fallbackURL.lastPathComponent,
            objectKey: "note.txt",
            uploadedByteCount: 9999,
            stagedSHA256: syntheticSHA,
            stagedMD5: syntheticMD5,
            hasCheckpoint: false
        )
        try await fixture.store.saveJob(mismatchedSizeJob, expectedGeneration: fixture.generation)
        await coordinator.runPending()
        let fallbackContext = try #require((await runtime.capturedContexts).first { $0.objectKey == "note.txt" })
        #expect(fallbackContext.file == expectedFallback)

        // 4. Backwards-compatible Codable: legacy JSON without the new optional fields decodes with nil.
        let encoded = try JSONEncoder().encode(fastJob)
        var raw = try #require(JSONSerialization.jsonObject(with: encoded) as? [String: Any])
        raw.removeValue(forKey: "stagedSHA256")
        raw.removeValue(forKey: "stagedMD5")
        raw.removeValue(forKey: "hasCheckpoint")
        let legacyData = try JSONSerialization.data(withJSONObject: raw)
        let decodedLegacy = try JSONDecoder().decode(UploadJob.self, from: legacyData)
        #expect(decodedLegacy.stagedSHA256 == nil)
        #expect(decodedLegacy.stagedMD5 == nil)
        #expect(decodedLegacy.hasCheckpoint == nil)
    }

    @Test func freshQueuedAndRetriedJobsSkipCheckpointLoadWhileInterruptedAndLegacyJobsRecover() async throws {
        let fixture = try await PerfFixture.make()
        defer {
            StubUploadURLProtocol.reset()
            fixture.cleanup()
        }
        let checkpoints = CountingCheckpointStore()
        let runtime = BarrierPluginRuntime()
        let transfer = try NativeTransfer(
            directory: fixture.root.appendingPathComponent("receipts"),
            fileActivity: FileRuntimeActivity.begin,
            protocolClasses: [StubUploadURLProtocol.self]
        )
        defer { transfer.finishTasksAndInvalidate() }
        let coordinator = UploadCoordinator(
            store: fixture.store,
            catalog: fixture.catalog,
            runtime: runtime,
            transfer: transfer,
            checkpoints: checkpoints
        )

        // Case A: Fresh enqueued job skips Keychain checkpoints.load completely.
        StubUploadURLProtocol.install { _ in (200, Data(#"{"url":"https://cdn.example.invalid/fresh"}"#.utf8)) }
        let source = try fixture.makeFile("fresh.bin", data: Data("fresh-bytes".utf8))
        let freshID = try #require(await coordinator.enqueue(
            files: [source],
            destination: fixture.destination,
            expectedGeneration: fixture.generation
        ).first)
        let deadlineA = ContinuousClock.now.advanced(by: .seconds(5))
        while ContinuousClock.now < deadlineA {
            if try await fixture.store.job(id: freshID, expectedGeneration: fixture.generation)?.state == .succeeded,
               checkpoints.removeCount >= 1 { break }
            try await Task.sleep(for: .milliseconds(10))
        }
        #expect(try await fixture.store.job(id: freshID, expectedGeneration: fixture.generation)?.state == .succeeded)
        #expect(checkpoints.loadCount == 0, "Fresh queued uploads must skip checkpoints.load.")
        #expect(checkpoints.saveCount == 1)
        #expect(checkpoints.removeCount == 1)

        // Case B: Failed job -> explicit retry also clears checkpoint and skips checkpoints.load.
        StubUploadURLProtocol.install { _ in (403, Data(#"{"error":"denied"}"#.utf8)) }
        let retryID = try #require(await coordinator.enqueue(
            files: [source],
            destination: fixture.destination,
            expectedGeneration: fixture.generation
        ).first)
        let retryLockPath = fixture.store.directory
            .appendingPathComponent("TaskLocks/\(retryID.uuidString)").path
        let deadlineB1 = ContinuousClock.now.advanced(by: .seconds(5))
        while ContinuousClock.now < deadlineB1 {
            if try await fixture.store.job(id: retryID, expectedGeneration: fixture.generation)?.state == .failed,
               !FileManager.default.fileExists(atPath: retryLockPath) { break }
            try await Task.sleep(for: .milliseconds(10))
        }
        #expect(try await fixture.store.job(id: retryID, expectedGeneration: fixture.generation)?.hasCheckpoint == true)
        #expect(checkpoints.loadCount == 0)

        StubUploadURLProtocol.install { _ in (200, Data(#"{"url":"https://cdn.example.invalid/retried"}"#.utf8)) }
        try await coordinator.retry(retryID, expectedGeneration: fixture.generation)
        let deadlineB2 = ContinuousClock.now.advanced(by: .seconds(5))
        while ContinuousClock.now < deadlineB2 {
            if try await fixture.store.job(id: retryID, expectedGeneration: fixture.generation)?.state == .succeeded,
               checkpoints.removeCount >= 3 { break }
            try await Task.sleep(for: .milliseconds(10))
        }
        #expect(try await fixture.store.job(id: retryID, expectedGeneration: fixture.generation)?.state == .succeeded)
        #expect(checkpoints.loadCount == 0, "Explicitly retried jobs must also skip checkpoints.load.")

        // Case C: Interrupted `.preparing` job with hasCheckpoint == true MUST load checkpoint and skip re-prepare.
        let interruptedID = UUID()
        let interruptedFile = try UploadFiles.stage(source, directory: fixture.store.stagingDirectory,
                                                    id: interruptedID, options: .init())
        let interruptedInfo = try UploadFiles.describe(interruptedFile, name: "interrupted.bin")
        let interruptedJob = UploadJob(
            id: interruptedID,
            destination: fixture.destination,
            pluginVersion: fixture.package.manifest.version,
            filename: "interrupted.bin",
            stagedFileName: interruptedFile.lastPathComponent,
            objectKey: "interrupted.bin",
            state: .preparing,
            uploadedByteCount: interruptedInfo.size,
            stagedSHA256: interruptedInfo.sha256,
            stagedMD5: interruptedInfo.md5,
            hasCheckpoint: true
        )
        let savedPrepared = PreparedUpload(
            url: "https://upload.example.invalid/checkpointed",
            method: "PUT",
            headers: ["Authorization": "Bearer checkpoint-token"],
            body: UploadBody(kind: .file),
            idempotent: true
        )
        let savedContext = PluginContext(
            config: ["endpoint": "https://upload.example.invalid"],
            secrets: [:],
            file: interruptedInfo,
            objectKey: "interrupted.bin"
        )
        try checkpoints.seed(UploadCheckpoint(prepared: savedPrepared, context: savedContext), id: interruptedID)
        try await fixture.store.saveJob(interruptedJob, expectedGeneration: fixture.generation)

        let prepareCallsBefore = await runtime.prepareCalls
        await coordinator.runPending()
        #expect(try await fixture.store.job(id: interruptedID, expectedGeneration: fixture.generation)?.state == .succeeded)
        #expect(checkpoints.loadCount == 1)
        #expect(checkpoints.loadedIDs == [interruptedID])
        #expect(await runtime.prepareCalls == prepareCallsBefore,
                "Interrupted job must recover its saved checkpoint without calling runtime.prepare again.")

        // Case D: Pre-upgrade legacy `.queued` job (`hasCheckpoint == nil`) still checks and recovers checkpoint.
        let legacyID = UUID()
        let legacyFile = try UploadFiles.stage(source, directory: fixture.store.stagingDirectory,
                                               id: legacyID, options: .init())
        let legacyInfo = try UploadFiles.describe(legacyFile, name: "legacy.bin")
        let legacyJob = UploadJob(
            id: legacyID,
            destination: fixture.destination,
            pluginVersion: fixture.package.manifest.version,
            filename: "legacy.bin",
            stagedFileName: legacyFile.lastPathComponent,
            objectKey: "legacy.bin",
            state: .queued
        )
        #expect(legacyJob.hasCheckpoint == nil)
        let legacyContext = PluginContext(
            config: ["endpoint": "https://upload.example.invalid"],
            secrets: [:],
            file: legacyInfo,
            objectKey: "legacy.bin"
        )
        try checkpoints.seed(UploadCheckpoint(prepared: savedPrepared, context: legacyContext), id: legacyID)
        try await fixture.store.saveJob(legacyJob, expectedGeneration: fixture.generation)

        let prepareCallsBeforeLegacy = await runtime.prepareCalls
        await coordinator.runPending()
        #expect(try await fixture.store.job(id: legacyID, expectedGeneration: fixture.generation)?.state == .succeeded)
        #expect(checkpoints.loadCount == 2)
        #expect(checkpoints.loadedIDs == [interruptedID, legacyID])
        #expect(await runtime.prepareCalls == prepareCallsBeforeLegacy)
    }

    @Test func taskLocksAreCleanedUpOnCompletionDiscardAndOrphanPruneWithoutTouchingActiveLocks() async throws {
        let fixture = try await PerfFixture.make()
        defer {
            StubUploadURLProtocol.reset()
            fixture.cleanup()
        }
        let transfer = try NativeTransfer(
            directory: fixture.root.appendingPathComponent("receipts"),
            fileActivity: FileRuntimeActivity.begin,
            protocolClasses: [StubUploadURLProtocol.self]
        )
        defer { transfer.finishTasksAndInvalidate() }
        let coordinator = UploadCoordinator(
            store: fixture.store,
            catalog: fixture.catalog,
            runtime: BarrierPluginRuntime(),
            transfer: transfer
        )
        let locksDir = fixture.store.directory.appendingPathComponent("TaskLocks", isDirectory: true)
        let source = try fixture.makeFile("lock-test.bin", data: Data("lock-bytes".utf8))

        // 1. Successful completion unlinks its TaskLocks/<id> file.
        StubUploadURLProtocol.install { _ in (200, Data(#"{"url":"https://cdn.example.invalid/ok"}"#.utf8)) }
        let succeededID = try #require(await coordinator.enqueue(
            files: [source],
            destination: fixture.destination,
            expectedGeneration: fixture.generation
        ).first)
        let deadline1 = ContinuousClock.now.advanced(by: .seconds(5))
        while ContinuousClock.now < deadline1 {
            if try await fixture.store.job(id: succeededID, expectedGeneration: fixture.generation)?.state == .succeeded { break }
            try await Task.sleep(for: .milliseconds(10))
        }
        // Wait briefly for processWithRuntime's defer to finish unlinking.
        let unlinkDeadline = ContinuousClock.now.advanced(by: .seconds(2))
        let succeededLock = locksDir.appendingPathComponent(succeededID.uuidString)
        while FileManager.default.fileExists(atPath: succeededLock.path), ContinuousClock.now < unlinkDeadline {
            try await Task.sleep(for: .milliseconds(5))
        }
        #expect(!FileManager.default.fileExists(atPath: succeededLock.path))

        // 2. Discard unlinks any existing TaskLocks/<id> file cleanly.
        StubUploadURLProtocol.install { _ in (403, Data(#"{"error":"denied"}"#.utf8)) }
        let failedID = try #require(await coordinator.enqueue(
            files: [source],
            destination: fixture.destination,
            expectedGeneration: fixture.generation
        ).first)
        let deadline2 = ContinuousClock.now.advanced(by: .seconds(5))
        while ContinuousClock.now < deadline2 {
            if try await fixture.store.job(id: failedID, expectedGeneration: fixture.generation)?.state == .failed { break }
            try await Task.sleep(for: .milliseconds(10))
        }
        let failedLock = locksDir.appendingPathComponent(failedID.uuidString)
        let failedUnlinkDeadline = ContinuousClock.now.advanced(by: .seconds(2))
        while FileManager.default.fileExists(atPath: failedLock.path), ContinuousClock.now < failedUnlinkDeadline {
            try await Task.sleep(for: .milliseconds(5))
        }
        #expect(!FileManager.default.fileExists(atPath: failedLock.path))
        // Simulate a legacy leftover lock file before discard.
        try FileManager.default.createDirectory(at: locksDir, withIntermediateDirectories: true)
        FileManager.default.createFile(atPath: failedLock.path, contents: nil)
        #expect(FileManager.default.fileExists(atPath: failedLock.path))
        try await coordinator.discard(failedID, expectedGeneration: fixture.generation)
        #expect(!FileManager.default.fileExists(atPath: failedLock.path))

        // 3. Startup orphan pruning removes unlocked stale TaskLocks while preserving actively locked files.
        let orphanID = UUID()
        let activeLockID = UUID()
        let orphanLock = locksDir.appendingPathComponent(orphanID.uuidString)
        let activeLock = locksDir.appendingPathComponent(activeLockID.uuidString)
        FileManager.default.createFile(atPath: orphanLock.path, contents: nil)
        let heldFD = Darwin.open(activeLock.path, O_CREAT | O_RDWR | O_CLOEXEC, S_IRUSR | S_IWUSR)
        #expect(heldFD >= 0)
        defer {
            if heldFD >= 0 {
                flock(heldFD, LOCK_UN)
                Darwin.close(heldFD)
            }
        }
        #expect(flock(heldFD, LOCK_EX | LOCK_NB) == 0)

        let freshCoordinator = UploadCoordinator(
            store: fixture.store,
            catalog: fixture.catalog,
            runtime: BarrierPluginRuntime(),
            transfer: transfer
        )
        await freshCoordinator.runPending()

        #expect(!FileManager.default.fileExists(atPath: orphanLock.path),
                "Unlocked orphaned TaskLocks entry must be pruned.")
        #expect(FileManager.default.fileExists(atPath: activeLock.path),
                "Actively locked TaskLocks entry must never be unlinked by pruning.")
    }

    @Test func uploadInvocationCompletesPromptlyViaChangeEventsAndUnregistersObservers() async throws {
        let server = try HoldableLoopbackServer()
        defer { server.stop() }
        let fixture = try await PerfFixture.make(endpoint: server.origin, allowInsecureHTTP: true)
        defer { fixture.cleanup() }

        // Seed history records to ensure UploadInvocation never needs full snapshots.
        for idx in 0..<20 {
            try await fixture.store.saveRecord(UploadRecord(
                destinationID: fixture.destination.id,
                destinationName: fixture.destination.name,
                pluginID: fixture.destination.pluginID,
                filename: "existing-\(idx).bin",
                mimeType: "application/octet-stream",
                byteCount: 16,
                url: "https://cdn.example.invalid/existing-\(idx)"
            ), expectedGeneration: fixture.generation)
        }
        var holdDest = fixture.destination
        holdDest.configuration["path"] = "/hold"
        let savedDest = try await fixture.store.saveDestination(
            holdDest,
            intent: .update(expectedRevision: holdDest.revision),
            expectedGeneration: fixture.generation
        )
        let source = try fixture.makeFile("event-driven.bin", data: Data("event-driven-payload".utf8))
        let initialSubscribers = fixture.store.nativePersistence.activeChangeSubscriberCount
        let invocation = UploadInvocation(
            store: fixture.store,
            catalog: fixture.catalog,
            checkpoints: MemoryUploadCheckpointStore()
        )

        let uploadTask = Task {
            try await invocation.upload(
                files: [source],
                destination: savedDest,
                expectedGeneration: fixture.generation
            )
        }
        defer { uploadTask.cancel() }

        // Wait until the upload reaches the held loopback server so UploadInvocation is
        // parked inside its event-driven wait (past its initial check).
        let holdDeadline = ContinuousClock.now.advanced(by: .seconds(5))
        while server.receivedRequests < 1, ContinuousClock.now < holdDeadline {
            try await Task.sleep(for: .milliseconds(10))
        }
        #expect(server.receivedRequests == 1)
        // Give observerTask a moment to register and settle.
        try await Task.sleep(for: .milliseconds(40))
        #expect(fixture.store.nativePersistence.activeChangeSubscriberCount == initialSubscribers + 1)

        let releaseStart = ContinuousClock.now
        server.release()
        let links = try await uploadTask.value
        let wakeupLatency = releaseStart.duration(to: .now)

        #expect(links == ["https://cdn.example.invalid/uploaded"])
        #expect(wakeupLatency < .milliseconds(350),
                "Event-driven UploadInvocation must return promptly after completion instead of waiting on 400ms/2s polling (took \(wakeupLatency)).")

        // Verify observerTask cancellation cleaned up the changeEvents subscription cleanly.
        let cleanupDeadline = ContinuousClock.now.advanced(by: .seconds(2))
        while fixture.store.nativePersistence.activeChangeSubscriberCount != initialSubscribers,
              ContinuousClock.now < cleanupDeadline {
            try await Task.sleep(for: .milliseconds(10))
        }
        #expect(fixture.store.nativePersistence.activeChangeSubscriberCount == initialSubscribers)
    }
}
