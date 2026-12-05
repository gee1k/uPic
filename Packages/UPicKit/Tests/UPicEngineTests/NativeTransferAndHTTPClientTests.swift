import Darwin
import Foundation
import Testing
@testable import UPicDomain
@testable import UPicEngine

private final class LockedArray<Element>: @unchecked Sendable {
    private let lock = NSLock()
    private var storage: [Element] = []

    func append(_ value: Element) {
        lock.withLock { storage.append(value) }
    }

    var values: [Element] {
        lock.withLock { storage }
    }
}

private final class AsyncSignal: @unchecked Sendable {
    private let lock = NSLock()
    private var signalled = false
    private var waiter: CheckedContinuation<Void, Never>?

    func signal() {
        let pending: CheckedContinuation<Void, Never>? = lock.withLock {
            signalled = true
            let w = waiter
            waiter = nil
            return w
        }
        pending?.resume()
    }

    func wait() async {
        await withCheckedContinuation { continuation in
            let alreadySignalled: Bool = lock.withLock {
                if signalled { return true }
                waiter = continuation
                return false
            }
            if alreadySignalled { continuation.resume() }
        }
    }
}

/// Minimal in-process HTTP/1.1 keep-alive loopback server for testing real
/// CFNetwork `NoRedirectHTTPClient.shared` behavior without external processes.
private final class LoopbackHTTPServer: @unchecked Sendable {
    private let listenFD: Int32
    let port: UInt16
    private let lock = NSLock()
    private var stopped = false
    private var recordedPaths: [String] = []
    private var acceptedConnections = 0

    var paths: [String] { lock.withLock { recordedPaths } }
    var connectionCount: Int { lock.withLock { acceptedConnections } }

    init() throws {
        let fd = socket(AF_INET, SOCK_STREAM, 0)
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
                bind(fd, $0, socklen_t(MemoryLayout<sockaddr_in>.size))
            }
        }
        guard bound == 0 else {
            let code = errno
            close(fd)
            throw POSIXError(POSIXErrorCode(rawValue: code) ?? .EIO)
        }
        guard listen(fd, 16) == 0 else {
            let code = errno
            close(fd)
            throw POSIXError(POSIXErrorCode(rawValue: code) ?? .EIO)
        }
        var boundAddr = sockaddr_in()
        var addrLen = socklen_t(MemoryLayout<sockaddr_in>.size)
        withUnsafeMutablePointer(to: &boundAddr) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                _ = getsockname(fd, $0, &addrLen)
            }
        }
        self.listenFD = fd
        self.port = UInt16(bigEndian: boundAddr.sin_port)

        Thread.detachNewThread { [weak self] in
            self?.acceptLoop()
        }
    }

    func stop() {
        lock.withLock { stopped = true }
        shutdown(listenFD, SHUT_RDWR)
        close(listenFD)
    }

    private func acceptLoop() {
        while !lock.withLock({ stopped }) {
            let clientFD = accept(listenFD, nil, nil)
            if clientFD < 0 { break }
            lock.withLock { acceptedConnections += 1 }
            Thread.detachNewThread { [weak self] in
                self?.serve(clientFD)
            }
        }
    }

    private func serve(_ fd: Int32) {
        defer { close(fd) }
        var buffer = Data()
        var scratch = [UInt8](repeating: 0, count: 4096)
        let headerDelimiter = Data("\r\n\r\n".utf8)

        while !lock.withLock({ stopped }) {
            while buffer.range(of: headerDelimiter) == nil {
                let n = read(fd, &scratch, scratch.count)
                if n <= 0 { return }
                buffer.append(scratch, count: n)
            }
            guard let range = buffer.range(of: headerDelimiter) else { return }
            let headerData = buffer.subdata(in: 0..<range.lowerBound)
            buffer.removeSubrange(0..<range.upperBound)
            let headerText = String(data: headerData, encoding: .utf8) ?? ""
            let firstLine = headerText.split(separator: "\r\n", maxSplits: 1).first.map(String.init) ?? ""
            let parts = firstLine.split(separator: " ")
            let path = parts.count >= 2 ? String(parts[1]) : "/"
            lock.withLock { recordedPaths.append(path) }

            let response: String
            if path == "/dav/redirect" {
                let body = "moved"
                response = "HTTP/1.1 301 Moved Permanently\r\n"
                    + "Location: http://127.0.0.1:\(port)/stolen-credentials\r\n"
                    + "Content-Length: \(body.utf8.count)\r\n"
                    + "Connection: keep-alive\r\n\r\n"
                    + body
            } else {
                let body = "ok:\(path)"
                response = "HTTP/1.1 201 Created\r\n"
                    + "X-Path: \(path)\r\n"
                    + "Content-Length: \(body.utf8.count)\r\n"
                    + "Connection: keep-alive\r\n\r\n"
                    + body
            }
            let bytes = Array(response.utf8)
            var sent = 0
            while sent < bytes.count {
                let w = bytes.withUnsafeBytes { ptr in
                    write(fd, ptr.baseAddress!.advanced(by: sent), bytes.count - sent)
                }
                if w <= 0 { return }
                sent += w
            }
        }
    }
}

private final class TransferTestURLProtocol: URLProtocol, @unchecked Sendable {
    nonisolated(unsafe) static var handler: (@Sendable (URLRequest) throws -> (HTTPURLResponse, [Data]))?

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        guard let handler = Self.handler else {
            client?.urlProtocol(self, didFailWithError: URLError(.badServerResponse))
            return
        }
        do {
            let (response, chunks) = try handler(request)
            client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
            for chunk in chunks {
                client?.urlProtocol(self, didLoad: chunk)
            }
            client?.urlProtocolDidFinishLoading(self)
        } catch {
            client?.urlProtocol(self, didFailWithError: error)
        }
    }

    override func stopLoading() {}
}

@Suite(.serialized)
struct NativeTransferAndHTTPClientTests {
    private func directory() throws -> URL {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("UPicTransferHTTPTests-\(UUID())")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        return root
    }

    @Test func nativeTransferThrottlesIntermediateProgressAndAlwaysDeliversCompletion() throws {
        let root = try directory(); defer { try? FileManager.default.removeItem(at: root) }
        let transfer = try NativeTransfer(directory: root.appendingPathComponent("receipts"))
        defer { transfer.finishTasksAndInvalidate() }

        let reported = LockedArray<(UUID, Double)>()
        transfer.setProgressHandler { id, progress in
            reported.append((id, progress))
        }

        let id = UUID()
        let t0 = ContinuousClock.now

        // Below 2% initial tick is suppressed.
        transfer.reportProgress(id: id, totalBytesSent: 1, totalBytesExpectedToSend: 100, now: t0)
        // First tick >= 2% emits.
        transfer.reportProgress(id: id, totalBytesSent: 5, totalBytesExpectedToSend: 100, now: t0.advanced(by: .milliseconds(5)))
        // Burst of 50 rapid chunk callbacks within < 100ms is suppressed.
        for sent in stride(from: 6, through: 55, by: 1) {
            transfer.reportProgress(id: id, totalBytesSent: Int64(sent), totalBytesExpectedToSend: 100,
                                    now: t0.advanced(by: .milliseconds(10 + sent)))
        }
        // >= 100ms elapsed AND >= 2% delta emits.
        transfer.reportProgress(id: id, totalBytesSent: 60, totalBytesExpectedToSend: 100,
                                now: t0.advanced(by: .milliseconds(120)))
        // >= 100ms elapsed BUT < 2% delta is suppressed.
        transfer.reportProgress(id: id, totalBytesSent: 61, totalBytesExpectedToSend: 100,
                                now: t0.advanced(by: .milliseconds(250)))
        // Progress == 1.0 ALWAYS emits even if < 100ms since last emission.
        transfer.reportProgress(id: id, totalBytesSent: 100, totalBytesExpectedToSend: 100,
                                now: t0.advanced(by: .milliseconds(255)))
        // Duplicate 1.0 emission is suppressed.
        transfer.reportProgress(id: id, totalBytesSent: 100, totalBytesExpectedToSend: 100,
                                now: t0.advanced(by: .milliseconds(400)))

        #expect(reported.values.map(\.1) == [0.05, 0.60, 1.0])
    }

    @Test func nativeTransferReleasesLockDuringCompletionPersistenceAndWaiterResume() async throws {
        let root = try directory(); defer { try? FileManager.default.removeItem(at: root) }
        let enteredPersistence = AsyncSignal()
        let allowFinish = DispatchSemaphore(value: 0)

        let transfer = try NativeTransfer(
            directory: root.appendingPathComponent("receipts"),
            fileActivity: { _ in
                enteredPersistence.signal()
                _ = allowFinish.wait(timeout: .now() + .seconds(5))
                return FileRuntimeActivity(granted: true)
            },
            protocolClasses: [TransferTestURLProtocol.self]
        )
        defer { transfer.finishTasksAndInvalidate() }

        TransferTestURLProtocol.handler = { request in
            let response = HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: "HTTP/1.1",
                                           headerFields: ["X-Test": "ok"])!
            return (response, [Data("{\"ok\":true}".utf8)])
        }
        defer { TransferTestURLProtocol.handler = nil }

        let payload = root.appendingPathComponent("upload.bin")
        try Data("hello-transfer".utf8).write(to: payload)
        var request = URLRequest(url: URL(string: "https://storage.example.invalid/upload")!)
        request.httpMethod = "PUT"
        let uploadID = UUID()

        let uploadTask = Task {
            await transfer.upload(id: uploadID, request: request, file: payload)
        }

        // Wait until didCompleteWithError has entered FileRuntimeActivity.critical.
        await enteredPersistence.wait()

        // While didCompleteWithError is blocked in persistence, other lock-acquiring
        // APIs must return immediately without stalling or deadlocking.
        let started = ContinuousClock.now
        let active = await transfer.activeIDs()
        #expect(active.contains(uploadID))
        transfer.cancelImmediately(UUID())
        transfer.reportProgress(id: UUID(), totalBytesSent: 50, totalBytesExpectedToSend: 100)
        #expect(started.duration(to: .now) < .milliseconds(500))

        // Unblock persistence and confirm the waiter resumes with the persisted receipt.
        allowFinish.signal()
        let receipt = await uploadTask.value
        #expect(receipt.error == nil)
        #expect(!receipt.cancelled)
        #expect(receipt.response?.status == 200)
        #expect(receipt.response?.body == "{\"ok\":true}")
        #expect(await transfer.activeIDs().isEmpty)
        let persisted = try #require(transfer.receipt(for: uploadID))
        #expect(persisted.response?.status == 200)
    }

    @Test func noRedirectHTTPClientReusesSharedSessionDeniesRedirectsAndIsolatesConcurrentTasks() async throws {
        // Default client exposes a single shared URLSession configured without cookies, cache, or credentials.
        let sharedSessionA = NoRedirectHTTPClient.shared.session
        let sharedSessionB = NoRedirectHTTPClient.shared.session
        #expect(sharedSessionA === sharedSessionB)
        #expect(sharedSessionA?.configuration.httpCookieStorage == nil)
        #expect(sharedSessionA?.configuration.httpShouldSetCookies == false)
        #expect(sharedSessionA?.configuration.urlCredentialStorage == nil)
        #expect(sharedSessionA?.configuration.urlCache == nil)

        // 1. Exercise real CFNetwork `NoRedirectHTTPClient.send(_:)` (shared session) against a
        //    keep-alive loopback server: 301 redirect must not be followed and subsequent MKCOL
        //    requests reuse the shared session's connection pool.
        let server = try LoopbackHTTPServer()
        defer { server.stop() }
        let origin = "http://127.0.0.1:\(server.port)"

        var redirectReq = URLRequest(url: URL(string: "\(origin)/dav/redirect")!)
        redirectReq.httpMethod = "MKCOL"
        redirectReq.setValue("Bearer secret-token", forHTTPHeaderField: "Authorization")
        let redirectResp = try await NoRedirectHTTPClient.send(redirectReq)
        #expect(redirectResp.status == 301)
        #expect(redirectResp.headers["location"] == "\(origin)/stolen-credentials")
        #expect(redirectResp.body == "moved")
        #expect(server.paths == ["/dav/redirect"])

        for step in ["a", "b", "c"] {
            var req = URLRequest(url: URL(string: "\(origin)/dav/\(step)/")!)
            req.httpMethod = "MKCOL"
            let resp = try await NoRedirectHTTPClient.send(req)
            #expect(resp.status == 201)
            #expect(resp.body == "ok:/dav/\(step)/")
        }
        #expect(server.paths == ["/dav/redirect", "/dav/a/", "/dav/b/", "/dav/c/"])
        #expect(!server.paths.contains("/stolen-credentials"))
        // Keep-alive on the shared session reuses the TCP connection across sequential requests.
        #expect(server.connectionCount == 1)

        // 2. Concurrent requests on a reusable multi-task client keep isolated per-task state.
        let client = NoRedirectHTTPClient(protocolClasses: [TransferTestURLProtocol.self], ownsSession: false)
        defer { client.invalidate() }

        TransferTestURLProtocol.handler = { request in
            let path = request.url?.path ?? ""
            let response = HTTPURLResponse(
                url: request.url!,
                statusCode: 201,
                httpVersion: "HTTP/1.1",
                headerFields: ["X-Path": path]
            )!
            if path == "/dav/oversized" {
                return (response, [Data(repeating: 0x41, count: 2 * 1024 * 1024 + 16)])
            }
            return (response, [Data("body:\(path)".utf8)])
        }
        defer { TransferTestURLProtocol.handler = nil }

        await #expect(throws: UPicError.self) {
            let req = URLRequest(url: URL(string: "https://dav.example.invalid/dav/oversized")!)
            _ = try await client.send(req)
        }

        let responses = try await withThrowingTaskGroup(of: (Int, PluginResponse).self) { group in
            for idx in 0..<6 {
                group.addTask {
                    var req = URLRequest(url: URL(string: "https://dav.example.invalid/dav/step-\(idx)")!)
                    req.httpMethod = "MKCOL"
                    return (idx, try await client.send(req))
                }
            }
            var collected: [Int: PluginResponse] = [:]
            for try await (idx, resp) in group {
                collected[idx] = resp
            }
            return collected
        }
        #expect(responses.count == 6)
        for idx in 0..<6 {
            let resp = try #require(responses[idx])
            #expect(resp.status == 201)
            #expect(resp.body == "body:/dav/step-\(idx)")
            #expect(resp.headers["x-path"] == "/dav/step-\(idx)")
        }
    }
}
