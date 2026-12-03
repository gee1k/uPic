import UPicLocalization
import Foundation

/// Safe HTTPS package/update downloader: allows up to 5 validated HTTPS→HTTPS
/// redirects (e.g. GitHub Releases → objects.githubusercontent.com) with no
/// cookies, credential storage, or cache. Limit incoming bytes while receiving
/// rather than after an unbounded data(for:) allocation.
final class PackageDownload: NSObject, URLSessionDataDelegate, @unchecked Sendable {
    static let maximumRedirects = 5
    private static let strippedRedirectHeaders: Set<String> = [
        "authorization", "cookie", "proxy-authorization"
    ]

    private let lock = NSLock()
    private let maximumBytes: Int
    private var continuation: CheckedContinuation<Data, any Error>?
    private var session: URLSession?
    private var task: URLSessionDataTask?
    private var buffer = Data()
    private var redirectCount = 0
    private var terminalError: (any Error)?
    private var cancelled = false
    private init(maximumBytes: Int) { self.maximumBytes = maximumBytes }

    static func fetch(_ url: URL, maximumBytes: Int,
                      protocolClasses: [AnyClass]? = nil) async throws -> Data {
        let validatedURL = try PluginNetworkPolicy.secureDownloadURL(url.absoluteString)
        let download = PackageDownload(maximumBytes: maximumBytes)
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                download.start(validatedURL, protocolClasses: protocolClasses, continuation: continuation)
            }
        } onCancel: { download.cancel() }
    }
    private func start(_ url: URL, protocolClasses: [AnyClass]?, continuation: CheckedContinuation<Data, any Error>) {
        lock.lock()
        if cancelled { lock.unlock(); continuation.resume(throwing: CancellationError()); return }
        self.continuation = continuation
        let configuration = URLSessionConfiguration.ephemeral
        configuration.httpCookieStorage = nil; configuration.urlCredentialStorage = nil; configuration.urlCache = nil
        configuration.httpShouldSetCookies = false
        configuration.timeoutIntervalForRequest = 30; configuration.timeoutIntervalForResource = 60
        if let protocolClasses { configuration.protocolClasses = protocolClasses }
        let session = URLSession(configuration: configuration, delegate: self, delegateQueue: nil)
        self.session = session
        var request = URLRequest(url: url)
        request.httpMethod = "GET"
        request.httpShouldHandleCookies = false
        task = session.dataTask(with: request)
        task?.resume()
        lock.unlock()
    }
    private func cancel() {
        lock.withLock { cancelled = true; task?.cancel() }
    }
    private static func validatedRedirectTarget(_ targetURL: URL, locationHeader: String?) throws -> URL {
        if let locationHeader {
            guard !locationHeader.isEmpty,
                  !locationHeader.contains("#"),
                  PluginNetworkPolicy.hasNoForbiddenRawURLCharacters(locationHeader) else {
                throw PluginFailure.networkDenied
            }
        }
        return try PluginNetworkPolicy.secureDownloadURL(targetURL.absoluteString)
    }
    func urlSession(_ session: URLSession, task: URLSessionTask,
                    willPerformHTTPRedirection response: HTTPURLResponse, newRequest request: URLRequest,
                    completionHandler: @escaping (URLRequest?) -> Void) {
        let nextRequest: URLRequest? = lock.withLock {
            guard terminalError == nil else { return nil }
            guard (300...399).contains(response.statusCode),
                  redirectCount < Self.maximumRedirects,
                  let targetURL = request.url,
                  let validatedURL = try? Self.validatedRedirectTarget(
                      targetURL,
                      locationHeader: response.value(forHTTPHeaderField: "Location")
                  ) else {
                terminalError = PluginFailure.networkDenied
                return nil
            }
            redirectCount += 1
            var sanitized = URLRequest(url: validatedURL)
            sanitized.httpMethod = "GET"
            sanitized.httpShouldHandleCookies = false
            if let headers = request.allHTTPHeaderFields {
                for (name, value) in headers where !Self.strippedRedirectHeaders.contains(name.lowercased()) {
                    sanitized.setValue(value, forHTTPHeaderField: name)
                }
            }
            sanitized.setValue(nil, forHTTPHeaderField: "Authorization")
            sanitized.setValue(nil, forHTTPHeaderField: "Cookie")
            sanitized.setValue(nil, forHTTPHeaderField: "Proxy-Authorization")
            return sanitized
        }
        if let nextRequest {
            completionHandler(nextRequest)
        } else {
            // Reject redirection and cancel immediately so the 3xx response cannot
            // flow into didReceive response and overwrite .networkDenied.
            completionHandler(nil)
            task.cancel()
        }
    }
    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive response: URLResponse,
                    completionHandler: @escaping (URLSession.ResponseDisposition) -> Void) {
        guard let http = response as? HTTPURLResponse, (200...299).contains(http.statusCode),
              response.expectedContentLength <= maximumBytes else {
            lock.withLock {
                if terminalError == nil {
                    terminalError = PluginFailure.invalidPackage(L10n.tr("插件下载响应无效或过大"))
                }
            }
            completionHandler(.cancel); return
        }
        completionHandler(.allow)
    }
    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
        lock.withLock {
            if data.count > maximumBytes - buffer.count { terminalError = PluginFailure.resourceLimit; dataTask.cancel() }
            else { buffer.append(data) }
        }
    }
    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: (any Error)?) {
        lock.lock()
        let continuation = self.continuation; self.continuation = nil
        let failure: (any Error)? = cancelled ? CancellationError() : terminalError ?? error
        let result = buffer; buffer = Data()
        self.session = nil; self.task = nil
        lock.unlock()
        session.invalidateAndCancel()
        if let failure { continuation?.resume(throwing: failure) }
        else { continuation?.resume(returning: result) }
    }
}
