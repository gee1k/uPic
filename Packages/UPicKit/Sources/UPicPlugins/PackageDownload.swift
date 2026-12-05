import UPicLocalization
import Foundation

/// Safe HTTPS package/update downloader: allows up to 5 validated HTTPS→HTTPS
/// redirects (e.g. GitHub Releases → objects.githubusercontent.com) with no
/// cookies, credential storage, or cache. Limit incoming bytes while receiving
/// rather than after an unbounded data(for:) allocation.
///
/// Reuses one shared ephemeral `URLSession` when `protocolClasses == nil` so
/// batch update checks multiplex over pooled HTTP/2 connections.
enum PackageDownload {
    static let maximumRedirects = 5
    private static let strippedRedirectHeaders: Set<String> = [
        "authorization", "cookie", "proxy-authorization"
    ]

    private static let sharedDriver = PackageDownloadSessionDriver(
        protocolClasses: nil,
        invalidateOnComplete: false
    )

    static func fetch(_ url: URL, maximumBytes: Int,
                      protocolClasses: [AnyClass]? = nil) async throws -> Data {
        let driver: PackageDownloadSessionDriver
        if let protocolClasses {
            driver = PackageDownloadSessionDriver(protocolClasses: protocolClasses, invalidateOnComplete: true)
        } else {
            driver = sharedDriver
        }
        return try await fetch(url, maximumBytes: maximumBytes, driver: driver)
    }

    static func fetch(_ url: URL, maximumBytes: Int,
                      driver: PackageDownloadSessionDriver) async throws -> Data {
        let validatedURL = try PluginNetworkPolicy.secureDownloadURL(url.absoluteString)
        let handle = PackageDownloadRequestHandle()
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                driver.start(validatedURL, maximumBytes: maximumBytes, handle: handle, continuation: continuation)
            }
        } onCancel: {
            handle.cancel()
        }
    }

    fileprivate static func validatedRedirectTarget(_ targetURL: URL, locationHeader: String?) throws -> URL {
        if let locationHeader {
            guard !locationHeader.isEmpty,
                  !locationHeader.contains("#"),
                  PluginNetworkPolicy.hasNoForbiddenRawURLCharacters(locationHeader) else {
                throw PluginFailure.networkDenied
            }
        }
        return try PluginNetworkPolicy.secureDownloadURL(targetURL.absoluteString)
    }

    fileprivate static func sanitizedRedirectRequest(url: URL, original: URLRequest) -> URLRequest {
        var sanitized = URLRequest(url: url)
        sanitized.httpMethod = "GET"
        sanitized.httpShouldHandleCookies = false
        if let headers = original.allHTTPHeaderFields {
            for (name, value) in headers where !strippedRedirectHeaders.contains(name.lowercased()) {
                sanitized.setValue(value, forHTTPHeaderField: name)
            }
        }
        sanitized.setValue(nil, forHTTPHeaderField: "Authorization")
        sanitized.setValue(nil, forHTTPHeaderField: "Cookie")
        sanitized.setValue(nil, forHTTPHeaderField: "Proxy-Authorization")
        return sanitized
    }
}

private final class PackageDownloadRequestHandle: @unchecked Sendable {
    private let lock = NSLock()
    private var cancelled = false
    private var task: URLSessionDataTask?
    private weak var driver: PackageDownloadSessionDriver?

    func attach(task: URLSessionDataTask, driver: PackageDownloadSessionDriver) -> Bool {
        lock.lock()
        let wasCancelled = cancelled
        if !wasCancelled {
            self.task = task
            self.driver = driver
        }
        lock.unlock()
        return !wasCancelled
    }

    func cancel() {
        lock.lock()
        cancelled = true
        let activeTask = task
        let activeDriver = driver
        task = nil
        driver = nil
        lock.unlock()
        if let activeTask, let activeDriver {
            activeDriver.cancelTask(activeTask)
        }
    }

    func clear() {
        lock.lock()
        task = nil
        driver = nil
        lock.unlock()
    }
}

final class PackageDownloadSessionDriver: NSObject, URLSessionDataDelegate, @unchecked Sendable {
    private struct TaskState {
        let maximumBytes: Int
        let handle: PackageDownloadRequestHandle
        var continuation: CheckedContinuation<Data, any Error>?
        var buffer = Data()
        var redirectCount = 0
        var terminalError: (any Error)?
        var cancelled = false
    }

    private let lock = NSLock()
    private let invalidateOnComplete: Bool
    private var tasks: [Int: TaskState] = [:]
    private var session: URLSession!

    init(protocolClasses: [AnyClass]?, invalidateOnComplete: Bool) {
        self.invalidateOnComplete = invalidateOnComplete
        super.init()
        let configuration = URLSessionConfiguration.ephemeral
        configuration.httpCookieStorage = nil
        configuration.urlCredentialStorage = nil
        configuration.urlCache = nil
        configuration.httpShouldSetCookies = false
        configuration.timeoutIntervalForRequest = 30
        configuration.timeoutIntervalForResource = 60
        if let protocolClasses { configuration.protocolClasses = protocolClasses }
        self.session = URLSession(configuration: configuration, delegate: self, delegateQueue: nil)
    }

    func finishTasksAndInvalidate() {
        session.finishTasksAndInvalidate()
    }

    fileprivate func start(_ url: URL, maximumBytes: Int, handle: PackageDownloadRequestHandle,
                           continuation: CheckedContinuation<Data, any Error>) {
        var request = URLRequest(url: url)
        request.httpMethod = "GET"
        request.httpShouldHandleCookies = false
        let dataTask = session.dataTask(with: request)
        let id = dataTask.taskIdentifier
        lock.withLock {
            tasks[id] = TaskState(maximumBytes: maximumBytes, handle: handle, continuation: continuation)
        }
        if handle.attach(task: dataTask, driver: self) {
            dataTask.resume()
        } else {
            let removed = lock.withLock { tasks.removeValue(forKey: id) }
            if invalidateOnComplete { session.invalidateAndCancel() }
            removed?.continuation?.resume(throwing: CancellationError())
        }
    }

    fileprivate func cancelTask(_ task: URLSessionTask) {
        lock.withLock { tasks[task.taskIdentifier]?.cancelled = true }
        task.cancel()
    }

    func urlSession(_ session: URLSession, task: URLSessionTask,
                    willPerformHTTPRedirection response: HTTPURLResponse, newRequest request: URLRequest,
                    completionHandler: @escaping (URLRequest?) -> Void) {
        let id = task.taskIdentifier
        let nextRequest: URLRequest? = lock.withLock {
            guard var state = tasks[id], state.terminalError == nil else { return nil }
            guard (300...399).contains(response.statusCode),
                  state.redirectCount < PackageDownload.maximumRedirects,
                  let targetURL = request.url,
                  let validatedURL = try? PackageDownload.validatedRedirectTarget(
                      targetURL,
                      locationHeader: response.value(forHTTPHeaderField: "Location")
                  ) else {
                state.terminalError = PluginFailure.networkDenied
                tasks[id] = state
                return nil
            }
            state.redirectCount += 1
            tasks[id] = state
            return PackageDownload.sanitizedRedirectRequest(url: validatedURL, original: request)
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
        let id = dataTask.taskIdentifier
        let allowed: Bool = lock.withLock {
            guard var state = tasks[id] else { return false }
            guard let http = response as? HTTPURLResponse, (200...299).contains(http.statusCode),
                  response.expectedContentLength <= state.maximumBytes else {
                if state.terminalError == nil {
                    state.terminalError = PluginFailure.invalidPackage(L10n.tr("插件下载响应无效或过大"))
                    tasks[id] = state
                }
                return false
            }
            return true
        }
        completionHandler(allowed ? .allow : .cancel)
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
        let id = dataTask.taskIdentifier
        let shouldCancel: Bool = lock.withLock {
            guard var state = tasks[id] else { return true }
            if data.count > state.maximumBytes - state.buffer.count {
                state.terminalError = PluginFailure.resourceLimit
                tasks[id] = state
                return true
            }
            state.buffer.append(data)
            tasks[id] = state
            return false
        }
        if shouldCancel {
            dataTask.cancel()
        }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: (any Error)?) {
        let state = lock.withLock { tasks.removeValue(forKey: task.taskIdentifier) }
        state?.handle.clear()
        if invalidateOnComplete {
            session.invalidateAndCancel()
        }
        guard let state else { return }
        let failure: (any Error)? = state.cancelled ? CancellationError() : (state.terminalError ?? error)
        if let failure {
            state.continuation?.resume(throwing: failure)
        } else {
            state.continuation?.resume(returning: state.buffer)
        }
    }
}
