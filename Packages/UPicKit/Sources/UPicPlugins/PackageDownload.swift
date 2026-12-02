import UPicLocalization
import Foundation

/// No redirects, cookies, credential storage or cache. Limit incoming bytes
/// while receiving rather than after an unbounded data(for:) allocation.
final class PackageDownload: NSObject, URLSessionDataDelegate, @unchecked Sendable {
    private let lock = NSLock()
    private let maximumBytes: Int
    private var continuation: CheckedContinuation<Data, any Error>?
    private var session: URLSession?
    private var task: URLSessionDataTask?
    private var buffer = Data()
    private var terminalError: (any Error)?
    private var cancelled = false
    private init(maximumBytes: Int) { self.maximumBytes = maximumBytes }

    static func fetch(_ url: URL, maximumBytes: Int,
                      protocolClasses: [AnyClass]? = nil) async throws -> Data {
        let download = PackageDownload(maximumBytes: maximumBytes)
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                download.start(url, protocolClasses: protocolClasses, continuation: continuation)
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
        task = session.dataTask(with: url)
        task?.resume()
        lock.unlock()
    }
    private func cancel() {
        lock.withLock { cancelled = true; task?.cancel() }
    }
    func urlSession(_ session: URLSession, task: URLSessionTask,
                    willPerformHTTPRedirection response: HTTPURLResponse, newRequest request: URLRequest,
                    completionHandler: @escaping (URLRequest?) -> Void) {
        lock.withLock {
            if terminalError == nil { terminalError = PluginFailure.networkDenied }
        }
        // Reject redirection and cancel immediately so the 3xx response cannot
        // flow into didReceive response and overwrite .networkDenied.
        completionHandler(nil)
        task.cancel()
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
