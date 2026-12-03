import UPicLocalization
import Foundation
import UPicDomain

/// Executes one short-lived HTTP request without following redirects, cookies,
/// or shared credential storage. Used for WebDAV MKCOL preflight and remote delete.
final class NoRedirectHTTPClient: NSObject, URLSessionDataDelegate, URLSessionTaskDelegate, @unchecked Sendable {
    private static let maximumResponseBytes = 2 * 1024 * 1024
    private let lock = NSLock()
    private var continuation: CheckedContinuation<PluginResponse, any Error>?
    private var session: URLSession?
    private var task: URLSessionDataTask?
    private var buffer = Data()
    private var terminalError: (any Error)?
    private var cancelled = false

    static func send(_ request: URLRequest, protocolClasses: [AnyClass]? = nil) async throws -> PluginResponse {
        try Task.checkCancellation()
        let client = NoRedirectHTTPClient()
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                client.start(request, protocolClasses: protocolClasses, continuation: continuation)
            }
        } onCancel: {
            client.cancel()
        }
    }

    private func start(_ request: URLRequest, protocolClasses: [AnyClass]?,
                       continuation: CheckedContinuation<PluginResponse, any Error>) {
        lock.lock()
        if cancelled {
            lock.unlock()
            continuation.resume(throwing: CancellationError())
            return
        }
        self.continuation = continuation
        let configuration = URLSessionConfiguration.ephemeral
        configuration.httpCookieStorage = nil
        configuration.httpShouldSetCookies = false
        configuration.urlCredentialStorage = nil
        configuration.urlCache = nil
        configuration.timeoutIntervalForRequest = 30
        configuration.timeoutIntervalForResource = 120
        if let protocolClasses { configuration.protocolClasses = protocolClasses }
        let session = URLSession(configuration: configuration, delegate: self, delegateQueue: nil)
        self.session = session
        var sanitized = request
        sanitized.httpShouldHandleCookies = false
        let task = session.dataTask(with: sanitized)
        self.task = task
        lock.unlock()
        task.resume()
    }

    private func cancel() {
        let active = lock.withLock { () -> URLSessionDataTask? in
            cancelled = true
            return task
        }
        active?.cancel()
    }

    func urlSession(_ session: URLSession, task: URLSessionTask,
                    willPerformHTTPRedirection response: HTTPURLResponse, newRequest request: URLRequest,
                    completionHandler: @escaping @Sendable (URLRequest?) -> Void) {
        // Never forward provider credentials across redirects.
        completionHandler(nil)
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
        let oversized = lock.withLock { () -> Bool in
            guard buffer.count + data.count <= Self.maximumResponseBytes else {
                terminalError = UPicError.message(L10n.tr("存储服务响应超过允许的大小，无法确认上传结果。"))
                return true
            }
            buffer.append(data)
            return false
        }
        if oversized { dataTask.cancel() }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: (any Error)?) {
        let (continuation, outcome): (CheckedContinuation<PluginResponse, any Error>?, Result<PluginResponse, any Error>) = lock.withLock {
            let continuation = self.continuation
            self.continuation = nil
            self.session = nil
            self.task = nil
            let body = buffer
            buffer = Data()

            if cancelled || ((error as? URLError)?.code == .cancelled && terminalError == nil) {
                return (continuation, .failure(CancellationError()))
            }
            if let failure = terminalError ?? error {
                return (continuation, .failure(failure))
            }
            guard let http = task.response as? HTTPURLResponse else {
                return (continuation, .failure(UPicError.message(L10n.tr("未收到存储服务响应，请检查远端文件。"))))
            }
            let headers = http.allHeaderFields.reduce(into: [String: String]()) { partial, item in
                partial[String(describing: item.key).lowercased()] = String(describing: item.value)
            }
            return (continuation, .success(PluginResponse(status: http.statusCode, headers: headers,
                                                          body: String(data: body, encoding: .utf8) ?? "")))
        }
        session.invalidateAndCancel()
        continuation?.resume(with: outcome)
    }
}
