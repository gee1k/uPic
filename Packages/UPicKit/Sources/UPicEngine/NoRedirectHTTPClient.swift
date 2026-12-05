import UPicLocalization
import Foundation
import UPicDomain

/// Executes short-lived HTTP requests without following redirects, cookies,
/// or shared credential storage. Used for WebDAV MKCOL preflight and remote delete.
/// Reuses a shared `URLSession` for default requests so connection pools stay warm.
final class NoRedirectHTTPClient: NSObject, URLSessionDataDelegate, URLSessionTaskDelegate, @unchecked Sendable {
    private static let maximumResponseBytes = 2 * 1024 * 1024
    static let shared = NoRedirectHTTPClient(protocolClasses: nil, ownsSession: false)

    private struct TaskState {
        var continuation: CheckedContinuation<PluginResponse, any Error>
        var task: URLSessionDataTask
        var buffer = Data()
        var terminalError: (any Error)?
        var cancelled = false
        var redirectDenied = false
    }

    private final class CancellationHandle: @unchecked Sendable {
        private let lock = NSLock()
        private var cancelled = false
        private weak var client: NoRedirectHTTPClient?
        private var taskID: Int?

        func attach(client: NoRedirectHTTPClient, taskID: Int) -> Bool {
            lock.withLock {
                if cancelled { return false }
                self.client = client
                self.taskID = taskID
                return true
            }
        }

        func cancel() {
            let target: (NoRedirectHTTPClient, Int)? = lock.withLock {
                cancelled = true
                guard let client, let taskID else { return nil }
                return (client, taskID)
            }
            if let (client, taskID) = target {
                client.cancelTask(id: taskID)
            }
        }
    }

    private let lock = NSLock()
    private let ownsSession: Bool
    private var tasks: [Int: TaskState] = [:]
    private(set) var session: URLSession!

    init(protocolClasses: [AnyClass]? = nil, ownsSession: Bool = true) {
        self.ownsSession = ownsSession
        super.init()
        let configuration = URLSessionConfiguration.ephemeral
        configuration.httpCookieStorage = nil
        configuration.httpShouldSetCookies = false
        configuration.urlCredentialStorage = nil
        configuration.urlCache = nil
        configuration.timeoutIntervalForRequest = 30
        configuration.timeoutIntervalForResource = 120
        if let protocolClasses { configuration.protocolClasses = protocolClasses }
        self.session = URLSession(configuration: configuration, delegate: self, delegateQueue: nil)
    }

    static func send(_ request: URLRequest, protocolClasses: [AnyClass]? = nil) async throws -> PluginResponse {
        try Task.checkCancellation()
        if let protocolClasses {
            let client = NoRedirectHTTPClient(protocolClasses: protocolClasses, ownsSession: true)
            return try await client.send(request)
        }
        return try await shared.send(request)
    }

    func send(_ request: URLRequest) async throws -> PluginResponse {
        try Task.checkCancellation()
        let cancellation = CancellationHandle()
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                start(request, cancellation: cancellation, continuation: continuation)
            }
        } onCancel: {
            cancellation.cancel()
        }
    }

    func invalidate() {
        session.invalidateAndCancel()
    }

    private func start(_ request: URLRequest, cancellation: CancellationHandle,
                       continuation: CheckedContinuation<PluginResponse, any Error>) {
        var sanitized = request
        sanitized.httpShouldHandleCookies = false
        let task = session.dataTask(with: sanitized)
        let taskID = task.taskIdentifier
        lock.withLock {
            tasks[taskID] = TaskState(continuation: continuation, task: task)
        }
        guard cancellation.attach(client: self, taskID: taskID) else {
            let removed = lock.withLock { tasks.removeValue(forKey: taskID) }
            if ownsSession { session.invalidateAndCancel() }
            removed?.continuation.resume(throwing: CancellationError())
            return
        }
        task.resume()
    }

    private func cancelTask(id taskID: Int) {
        let active: URLSessionDataTask? = lock.withLock {
            guard var state = tasks[taskID] else { return nil }
            state.cancelled = true
            tasks[taskID] = state
            return state.task
        }
        active?.cancel()
    }

    func urlSession(_ session: URLSession, task: URLSessionTask,
                    willPerformHTTPRedirection response: HTTPURLResponse, newRequest request: URLRequest,
                    completionHandler: @escaping @Sendable (URLRequest?) -> Void) {
        lock.withLock {
            tasks[task.taskIdentifier]?.redirectDenied = true
        }
        // Never forward provider credentials across redirects.
        completionHandler(nil)
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
        let oversized = lock.withLock { () -> Bool in
            guard var state = tasks[dataTask.taskIdentifier] else { return false }
            guard state.buffer.count + data.count <= Self.maximumResponseBytes else {
                state.terminalError = UPicError.message(L10n.tr("存储服务响应超过允许的大小，无法确认上传结果。"))
                tasks[dataTask.taskIdentifier] = state
                return true
            }
            state.buffer.append(data)
            tasks[dataTask.taskIdentifier] = state
            return false
        }
        if oversized { dataTask.cancel() }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: (any Error)?) {
        let completed: (CheckedContinuation<PluginResponse, any Error>, Result<PluginResponse, any Error>)? = lock.withLock {
            guard let state = tasks.removeValue(forKey: task.taskIdentifier) else { return nil }

            if state.cancelled || ((error as? URLError)?.code == .cancelled && state.terminalError == nil) {
                return (state.continuation, .failure(CancellationError()))
            }
            if let failure = state.terminalError ?? error {
                return (state.continuation, .failure(failure))
            }
            guard let http = task.response as? HTTPURLResponse else {
                return (state.continuation, .failure(UPicError.message(L10n.tr("未收到存储服务响应，请检查远端文件。"))))
            }
            let headers = http.allHeaderFields.reduce(into: [String: String]()) { partial, item in
                partial[String(describing: item.key).lowercased()] = String(describing: item.value)
            }
            return (state.continuation, .success(PluginResponse(status: http.statusCode, headers: headers,
                                                                body: String(data: state.buffer, encoding: .utf8) ?? "")))
        }
        if ownsSession {
            session.invalidateAndCancel()
        }
        if let (continuation, outcome) = completed {
            continuation.resume(with: outcome)
        }
    }
}
