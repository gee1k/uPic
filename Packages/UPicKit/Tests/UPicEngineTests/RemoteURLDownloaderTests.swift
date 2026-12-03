import Foundation
import Testing
import UPicDomain
@testable import UPicEngine

private final class StubURLProtocol: URLProtocol, @unchecked Sendable {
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
            if (300...399).contains(response.statusCode),
               let location = response.value(forHTTPHeaderField: "Location"),
               let nextURL = URL(string: location, relativeTo: request.url)?.absoluteURL {
                var redirected = URLRequest(url: nextURL)
                redirected.httpMethod = "GET"
                client?.urlProtocol(self, wasRedirectedTo: redirected, redirectResponse: response)
                return
            }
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
struct RemoteURLDownloaderTests {
    private func directory() throws -> URL {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("UPicRemoteDownload-\(UUID())")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        return root
    }

    @Test func rejectsUnsafeSchemesCredentialsAndMalformedURLs() async throws {
        let root = try directory(); defer { try? FileManager.default.removeItem(at: root) }
        let badURLs = [
            URL(string: "file:///etc/passwd")!,
            URL(string: "ftp://example.com/file.png")!,
            URL(string: "data:text/plain;base64,SGVsbG8=")!,
            URL(string: "https://user:pass@example.com/secret.png")!,
            URL(string: "https://user@example.com/secret.png")!,
            URL(string: "https:///missing-host.png")!
        ]
        for bad in badURLs {
            await #expect(throws: UPicError.self) {
                try await RemoteURLDownloader.download(from: bad, into: root, protocolClasses: [StubURLProtocol.self])
            }
        }
        #expect(try FileManager.default.contentsOfDirectory(atPath: root.path).isEmpty)
    }

    @Test func sanitizesFilenamesFromContentDispositionURLAndContentType() {
        #expect(RemoteURLDownloader.sanitizeFilename(
            contentDisposition: "attachment; filename*=UTF-8''%E6%97%85%E8%A1%8C%20%E7%85%A7%E7%89%87.jpg",
            url: URL(string: "https://example.com/ignored"),
            contentType: "image/jpeg"
        ) == "旅行 照片.jpg")

        #expect(RemoteURLDownloader.sanitizeFilename(
            contentDisposition: #"attachment; filename="../../etc/passwd""#,
            url: URL(string: "https://example.com/a"),
            contentType: "image/png"
        ) == "passwd.png")

        #expect(RemoteURLDownloader.sanitizeFilename(
            contentDisposition: nil,
            url: URL(string: "https://images.example.com/photo-123?auto=format&w=800"),
            contentType: "image/webp; charset=binary"
        ) == "photo-123.webp")

        #expect(RemoteURLDownloader.sanitizeFilename(
            contentDisposition: nil,
            url: URL(string: "https://images.example.com/"),
            contentType: "image/avif"
        ) == "download.avif")

        #expect(RemoteURLDownloader.sanitizeFilename(
            contentDisposition: #"inline; filename=".hidden""#,
            url: nil,
            contentType: "image/png"
        ) == "hidden.png")
    }

    @Test func downloadsStreamsToDiskAvoidsCollisionsAndSendsNoCookies() async throws {
        let root = try directory(); defer { try? FileManager.default.removeItem(at: root) }
        let payload = Data([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A, 1, 2, 3, 4])
        StubURLProtocol.handler = { request in
            #expect(request.value(forHTTPHeaderField: "Cookie") == nil)
            #expect(request.value(forHTTPHeaderField: "Authorization") == nil)
            let response = HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: "HTTP/1.1", headerFields: [
                "Content-Type": "image/png",
                "Content-Disposition": #"inline; filename="banner.png""#
            ])!
            return (response, [payload.prefix(4), payload.suffix(payload.count - 4)])
        }
        defer { StubURLProtocol.handler = nil }

        let url = URL(string: "https://cdn.example.invalid/asset")!
        let first = try await RemoteURLDownloader.download(from: url, into: root, protocolClasses: [StubURLProtocol.self])
        #expect(first.lastPathComponent == "banner.png")
        #expect(try Data(contentsOf: first) == payload)

        // Second download of same filename must not overwrite first file
        let second = try await RemoteURLDownloader.download(from: url, into: root, protocolClasses: [StubURLProtocol.self])
        #expect(second != first)
        #expect(second.pathExtension == "png")
        #expect(try Data(contentsOf: second) == payload)
        #expect(try FileManager.default.contentsOfDirectory(atPath: root.path).count == 2)
    }

    @Test func enforcesSizeLimitsRejectsHTTPFailuresAndLeavesNoLeftovers() async throws {
        let root = try directory(); defer { try? FileManager.default.removeItem(at: root) }
        let url = URL(string: "https://cdn.example.invalid/huge.bin")!

        // Exceeds limit via streaming chunks without Content-Length
        StubURLProtocol.handler = { request in
            let response = HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: "HTTP/1.1", headerFields: [
                "Content-Type": "application/octet-stream"
            ])!
            return (response, [Data(repeating: 0xAA, count: 64), Data(repeating: 0xBB, count: 64)])
        }
        await #expect(throws: UPicError.self) {
            try await RemoteURLDownloader.download(from: url, into: root, maximumBytes: 100, protocolClasses: [StubURLProtocol.self])
        }
        #expect(try FileManager.default.contentsOfDirectory(atPath: root.path).isEmpty)

        // Non-2xx HTTP status rejected
        StubURLProtocol.handler = { request in
            let response = HTTPURLResponse(url: request.url!, statusCode: 404, httpVersion: "HTTP/1.1", headerFields: nil)!
            return (response, [Data("not found".utf8)])
        }
        await #expect(throws: UPicError.self) {
            try await RemoteURLDownloader.download(from: url, into: root, protocolClasses: [StubURLProtocol.self])
        }
        #expect(try FileManager.default.contentsOfDirectory(atPath: root.path).isEmpty)

        // Rejects HTTPS -> HTTP downgrade redirect
        StubURLProtocol.handler = { request in
            let response = HTTPURLResponse(url: request.url!, statusCode: 302, httpVersion: "HTTP/1.1", headerFields: [
                "Location": "http://insecure.example.invalid/file.png"
            ])!
            return (response, [])
        }
        await #expect(throws: UPicError.self) {
            try await RemoteURLDownloader.download(from: url, into: root, protocolClasses: [StubURLProtocol.self])
        }
        #expect(try FileManager.default.contentsOfDirectory(atPath: root.path).isEmpty)

        // Follows safe HTTPS -> HTTPS redirect
        StubURLProtocol.handler = { request in
            if request.url?.path == "/start" {
                let response = HTTPURLResponse(url: request.url!, statusCode: 302, httpVersion: "HTTP/1.1", headerFields: [
                    "Location": "https://edge.example.invalid/final-image"
                ])!
                return (response, [])
            }
            let response = HTTPURLResponse(url: request.url!, statusCode: 200, httpVersion: "HTTP/1.1", headerFields: [
                "Content-Type": "image/jpeg"
            ])!
            return (response, [Data([0xFF, 0xD8, 0xFF, 0xD9])])
        }
        let redirected = try await RemoteURLDownloader.download(
            from: URL(string: "https://cdn.example.invalid/start")!, into: root, protocolClasses: [StubURLProtocol.self])
        #expect(redirected.lastPathComponent == "final-image.jpg")
        #expect(try Data(contentsOf: redirected) == Data([0xFF, 0xD8, 0xFF, 0xD9]))
        StubURLProtocol.handler = nil
    }
}
