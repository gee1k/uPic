import Foundation
import Testing
@testable import UPicPlugins

/// Tests PackageDownload across a real URLSession + URLProtocol seam without
/// touching the network. Verifies safe HTTPS→HTTPS redirect following (up to
/// 5 hops, stripping sensitive headers) while failing closed with
/// .networkDenied on HTTP downgrades, private/loopback hosts, credentials,
/// fragments, and redirect loops (> 5 hops).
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

    @Test func followsGitHubReleaseStyleHTTPSRedirectAndStripsSensitiveHeaders() async throws {
        let initialURL = URL(string: "https://github.com/gee1k/uPic/releases/download/plugins-v1.0.1/app.upic.s3-1.0.1.upicplugin")!
        let assetURL = URL(string: "https://objects.githubusercontent.com/github-production-release-asset/app.upic.s3-1.0.1.upicplugin?sig=abc")!
        let payload = Data("github-release-plugin-archive".utf8)
        let capturedRequests = LockedBox<[URLRequest]>([])

        StubDownloadProtocol.install { request in
            capturedRequests.mutate { $0.append(request) }
            if request.url == initialURL {
                let redirect = HTTPURLResponse(
                    url: initialURL,
                    statusCode: 302,
                    httpVersion: "HTTP/1.1",
                    headerFields: ["Location": assetURL.absoluteString]
                )!
                var next = URLRequest(url: assetURL)
                next.setValue("Bearer secret-token", forHTTPHeaderField: "Authorization")
                next.setValue("session=secret", forHTTPHeaderField: "Cookie")
                next.setValue("Basic proxy-secret", forHTTPHeaderField: "Proxy-Authorization")
                return .redirect(redirect, next)
            }
            let ok = HTTPURLResponse(
                url: assetURL,
                statusCode: 200,
                httpVersion: "HTTP/1.1",
                headerFields: ["Content-Length": "\(payload.count)"]
            )!
            return .chunks(ok, [payload])
        }
        defer { StubDownloadProtocol.reset() }

        let bytes = try await PackageDownload.fetch(initialURL, maximumBytes: 1024, protocolClasses: [StubDownloadProtocol.self])

        #expect(bytes == payload)
        let requests = capturedRequests.get()
        #expect(requests.count == 2)
        #expect(requests[0].url == initialURL)
        #expect(requests[1].url == assetURL)
        #expect(requests[1].value(forHTTPHeaderField: "Authorization") == nil)
        #expect(requests[1].value(forHTTPHeaderField: "Cookie") == nil)
        #expect(requests[1].value(forHTTPHeaderField: "Proxy-Authorization") == nil)
    }

    @Test func allowsUpToFiveHTTPSRedirectsAndRejectsSixthHop() async throws {
        let payload = Data("five-hops-ok".utf8)

        func runChain(hops: Int) async throws -> Data {
            StubDownloadProtocol.install { request in
                let step = Int(request.url?.lastPathComponent ?? "0") ?? 0
                if step < hops {
                    let nextURL = URL(string: "https://cdn\(step + 1).example.invalid/hop/\(step + 1)")!
                    let redirect = HTTPURLResponse(
                        url: request.url!,
                        statusCode: 302,
                        httpVersion: "HTTP/1.1",
                        headerFields: ["Location": nextURL.absoluteString]
                    )!
                    return .redirect(redirect, URLRequest(url: nextURL))
                }
                let ok = HTTPURLResponse(
                    url: request.url!,
                    statusCode: 200,
                    httpVersion: "HTTP/1.1",
                    headerFields: ["Content-Length": "\(payload.count)"]
                )!
                return .chunks(ok, [payload])
            }
            defer { StubDownloadProtocol.reset() }
            let startURL = URL(string: "https://cdn0.example.invalid/hop/0")!
            return try await PackageDownload.fetch(startURL, maximumBytes: 1024, protocolClasses: [StubDownloadProtocol.self])
        }

        // Exactly 5 redirects succeeds.
        #expect(try await runChain(hops: 5) == payload)

        // 6 redirects exceeds the 5-hop maximum and fails with .networkDenied.
        await #expect(throws: PluginFailure.networkDenied) {
            _ = try await runChain(hops: 6)
        }
    }

    @Test func redirectLoopFailsWithNetworkDeniedAfterFiveHops() async throws {
        let loopURL = URL(string: "https://plugins.example.invalid/releases/loop.upicplugin")!
        let hopsObserved = LockedBox(0)

        StubDownloadProtocol.install { request in
            hopsObserved.mutate { $0 += 1 }
            let redirect = HTTPURLResponse(
                url: request.url!,
                statusCode: 307,
                httpVersion: "HTTP/1.1",
                headerFields: ["Location": loopURL.absoluteString]
            )!
            return .redirect(redirect, URLRequest(url: loopURL))
        }
        defer { StubDownloadProtocol.reset() }

        await #expect(throws: PluginFailure.networkDenied) {
            _ = try await PackageDownload.fetch(loopURL, maximumBytes: 1024, protocolClasses: [StubDownloadProtocol.self])
        }
        // Initial request + 5 followed redirects = 6 total requests before rejecting the 6th redirect.
        #expect(hopsObserved.get() == PackageDownload.maximumRedirects + 1)
    }

    @Test(arguments: [
        "http://objects.githubusercontent.com/downgrade.upicplugin",
        "https://user:pass@objects.githubusercontent.com/creds.upicplugin",
        "https://objects.githubusercontent.com/fragment.upicplugin#section",
        "https://localhost/internal.upicplugin",
        "https://sub.localhost/internal.upicplugin",
        "https://localhost./internal.upicplugin",
        "https://127.0.0.1/internal.upicplugin",
        "https://127.1/internal.upicplugin",
        "https://0x7f000001/internal.upicplugin",
        "https://0.0.0.0/internal.upicplugin",
        "https://[::1]/internal.upicplugin",
        "https://[::]/internal.upicplugin",
        "https://[::ffff:127.0.0.1]/internal.upicplugin",
        "https://[::ffff:10.0.0.1]/internal.upicplugin",
        "https://169.254.169.254/latest/meta-data",
        "https://10.0.0.5/private.upicplugin",
        "https://172.16.0.1/private.upicplugin",
        "https://192.168.1.1/private.upicplugin",
        "https://100.64.0.1/cgnat.upicplugin",
        "https://[fc00::1]/ula.upicplugin",
        "https://[fe80::1]/linklocal.upicplugin",
        "https://nas.local/lan.upicplugin",
        "file:///etc/passwd"
    ])
    func unsafeRedirectTargetsFailClosedWithNetworkDenied(targetString: String) async throws {
        let target = try #require(URL(string: targetString))
        let followed = LockedBox(false)
        StubDownloadProtocol.install { request in
            if request.url == target {
                followed.set(true)
                let ok = HTTPURLResponse(url: target, statusCode: 200, httpVersion: "HTTP/1.1", headerFields: nil)!
                return .chunks(ok, [Data("hijacked".utf8)])
            }
            let redirect = HTTPURLResponse(url: request.url!, statusCode: 302, httpVersion: "HTTP/1.1",
                                           headerFields: ["Location": targetString])!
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

    @Test func streamedBodyExceedingLimitAfterRedirectAbortsWithResourceLimit() async throws {
        let startURL = URL(string: "https://github.com/gee1k/uPic/releases/download/v1.0.1/big.upicplugin")!
        let assetURL = URL(string: "https://objects.githubusercontent.com/big.upicplugin")!
        StubDownloadProtocol.install { request in
            if request.url == startURL {
                let redirect = HTTPURLResponse(
                    url: startURL,
                    statusCode: 302,
                    httpVersion: "HTTP/1.1",
                    headerFields: ["Location": assetURL.absoluteString]
                )!
                return .redirect(redirect, URLRequest(url: assetURL))
            }
            let response = HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: "HTTP/1.1",
                                           headerFields: nil)!
            return .chunks(response, [Data(repeating: 1, count: 600), Data(repeating: 2, count: 600)])
        }
        defer { StubDownloadProtocol.reset() }

        await #expect(throws: PluginFailure.resourceLimit) {
            _ = try await PackageDownload.fetch(startURL, maximumBytes: 1024, protocolClasses: [StubDownloadProtocol.self])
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
    func mutate(_ transform: (inout Value) -> Void) { lock.withLock { transform(&value) } }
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
