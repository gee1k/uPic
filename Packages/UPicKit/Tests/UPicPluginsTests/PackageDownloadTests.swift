import Foundation
import Testing
@testable import UPicPlugins

/// Tests PackageDownload across a real URLSession + URLProtocol seam without
/// touching the network. In particular, verifies redirects fail closed with
/// .networkDenied and never fall through to didReceive response.
@Suite(.serialized) struct PackageDownloadTests {
    @Test func validResponseReturnsExactBytesWithoutSendingCookiesOrCredentials() async throws {
        let payload = Data("fake-upic-plugin-archive-bytes".utf8)
        let captured = LockedBox<URLRequest?>(nil)
        StubDownloadProtocol.install { request in
            captured.set(request)
            let response = HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: "HTTP/1.1",
                                           headerFields: ["Content-Length": "\(payload.count)", "Set-Cookie": "sid=leak"])!
            return .chunks(response, [payload])
        }
        defer { StubDownloadProtocol.reset() }

        let url = URL(string: "https://plugins.example.invalid/releases/sample-1.0.0.upicplugin")!
        let bytes = try await PackageDownload.fetch(url, maximumBytes: 1024, protocolClasses: [StubDownloadProtocol.self])

        #expect(bytes == payload)
        let sent = try #require(captured.get())
        #expect(sent.value(forHTTPHeaderField: "Cookie") == nil)
        #expect(sent.value(forHTTPHeaderField: "Authorization") == nil)
    }

    @Test func redirectsFailClosedWithNetworkDeniedInsteadOfInvalidPackage() async throws {
        let target = URL(string: "https://mirror.example.invalid/hijack.upicplugin")!
        let followed = LockedBox(false)
        StubDownloadProtocol.install { request in
            if request.url == target {
                followed.set(true)
                let ok = HTTPURLResponse(url: target, statusCode: 200, httpVersion: "HTTP/1.1", headerFields: nil)!
                return .chunks(ok, [Data("hijacked".utf8)])
            }
            let redirect = HTTPURLResponse(url: request.url!, statusCode: 307, httpVersion: "HTTP/1.1",
                                           headerFields: ["Location": target.absoluteString])!
            return .redirect(redirect, URLRequest(url: target))
        }
        defer { StubDownloadProtocol.reset() }

        let url = URL(string: "https://plugins.example.invalid/releases/redirect.upicplugin")!
        await #expect(throws: PluginFailure.networkDenied) {
            _ = try await PackageDownload.fetch(url, maximumBytes: 1024, protocolClasses: [StubDownloadProtocol.self])
        }
        #expect(followed.get() == false)
    }

    @Test func nonSuccessHTTPStatusAndOversizedContentLengthFailWithInvalidPackage() async throws {
        StubDownloadProtocol.install { request in
            let status = request.url?.lastPathComponent == "missing" ? 404 : 200
            let length = request.url?.lastPathComponent == "missing" ? "0" : "4096"
            let response = HTTPURLResponse(url: request.url!, statusCode: status, httpVersion: "HTTP/1.1",
                                           headerFields: ["Content-Length": length])!
            return .chunks(response, [Data()])
        }
        defer { StubDownloadProtocol.reset() }

        for path in ["missing", "too-large"] {
            let url = URL(string: "https://plugins.example.invalid/\(path)")!
            do {
                _ = try await PackageDownload.fetch(url, maximumBytes: 1024, protocolClasses: [StubDownloadProtocol.self])
                Issue.record("Expected PackageDownload.fetch to reject \(path)")
            } catch let error as PluginFailure {
                if case .invalidPackage = error { }
                else { Issue.record("Expected .invalidPackage for \(path), got \(error)") }
            }
        }
    }

    @Test func streamedBodyExceedingLimitAbortsWithResourceLimit() async throws {
        StubDownloadProtocol.install { request in
            let response = HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: "HTTP/1.1",
                                           headerFields: nil)!
            return .chunks(response, [Data(repeating: 1, count: 600), Data(repeating: 2, count: 600)])
        }
        defer { StubDownloadProtocol.reset() }

        let url = URL(string: "https://plugins.example.invalid/streamed-oversize")!
        await #expect(throws: PluginFailure.resourceLimit) {
            _ = try await PackageDownload.fetch(url, maximumBytes: 1024, protocolClasses: [StubDownloadProtocol.self])
        }
    }

    @Test func taskCancellationAbortsDownloadWithCancellationError() async throws {
        let started = AsyncSignal()
        StubDownloadProtocol.install { _ in
            started.signal()
            return .hang
        }
        defer { StubDownloadProtocol.reset() }

        let url = URL(string: "https://plugins.example.invalid/slow")!
        let task = Task {
            try await PackageDownload.fetch(url, maximumBytes: 1024, protocolClasses: [StubDownloadProtocol.self])
        }
        await started.wait()
        task.cancel()
        await #expect(throws: CancellationError.self) {
            _ = try await task.value
        }
    }
}

private final class LockedBox<Value>: @unchecked Sendable {
    private let lock = NSLock()
    private var value: Value
    init(_ value: Value) { self.value = value }
    func get() -> Value { lock.withLock { value } }
    func set(_ newValue: Value) { lock.withLock { value = newValue } }
}

private final class AsyncSignal: @unchecked Sendable {
    private let lock = NSLock()
    private var signalled = false
    private var continuation: CheckedContinuation<Void, Never>?

    func signal() {
        let continuation: CheckedContinuation<Void, Never>? = lock.withLock {
            signalled = true
            let pending = self.continuation
            self.continuation = nil
            return pending
        }
        continuation?.resume()
    }

    func wait() async {
        await withCheckedContinuation { continuation in
            let immediate: Bool = lock.withLock {
                if signalled { return true }
                self.continuation = continuation
                return false
            }
            if immediate { continuation.resume() }
        }
    }
}

private final class StubDownloadProtocol: URLProtocol, @unchecked Sendable {
    enum Behavior {
        case chunks(HTTPURLResponse, [Data])
        case redirect(HTTPURLResponse, URLRequest)
        case hang
    }

    private static let lock = NSLock()
    nonisolated(unsafe) private static var handler: ((URLRequest) -> Behavior)?

    static func install(_ block: @escaping (URLRequest) -> Behavior) {
        lock.withLock { handler = block }
    }

    static func reset() {
        lock.withLock { handler = nil }
    }

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    private let stopLock = NSLock()
    private var stopped = false

    override func startLoading() {
        guard let handler = Self.lock.withLock({ Self.handler }) else {
            client?.urlProtocol(self, didFailWithError: URLError(.cannotConnectToHost))
            return
        }
        switch handler(request) {
        case let .chunks(response, chunks):
            client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
            for chunk in chunks {
                if stopLock.withLock({ stopped }) { return }
                client?.urlProtocol(self, didLoad: chunk)
            }
            if !stopLock.withLock({ stopped }) {
                client?.urlProtocolDidFinishLoading(self)
            }
        case let .redirect(response, nextRequest):
            client?.urlProtocol(self, wasRedirectedTo: nextRequest, redirectResponse: response)
        case .hang:
            break
        }
    }

    override func stopLoading() {
        stopLock.withLock { stopped = true }
    }
}
