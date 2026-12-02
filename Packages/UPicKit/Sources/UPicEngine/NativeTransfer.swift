import UPicLocalization
import Foundation
import UPicDomain

public struct TransferReceipt: Codable, Sendable {
    public var response: PluginResponse?
    public var error: String?
    public var cancelled: Bool
}

/// A URLSession owns file transfers, not the JavaScript VM. Receipts survive process termination.
public final class NativeTransfer: NSObject, URLSessionDataDelegate, URLSessionTaskDelegate, @unchecked Sendable {
    public let identifier: String?
    private let directory: URL
    private let lock = NSLock()
    private var buffers: [Int: Data] = [:]
    private var waiters: [UUID: [CheckedContinuation<TransferReceipt, Never>]] = [:]
    private var tasks: [UUID: URLSessionUploadTask] = [:]
    private var completed: [UUID: TransferReceipt] = [:]
    private var cancellations: Set<UUID> = []
    private var responseErrors: [Int: String] = [:]
    private var progressHandler: (@Sendable (UUID, Double) -> Void)?
    private var session: URLSession!

    public init(directory: URL, identifier: String? = nil, sharedContainerIdentifier: String? = nil) throws {
        self.directory = directory; self.identifier = identifier
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true,
                                                attributes: [.posixPermissions: 0o700])
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: directory.path)
        super.init()
        // Background URLSession follows redirects without consulting the delegate.
        // Use a default session plus iOS 26 continued-processing tasks so every
        // redirect is denied before provider credentials can leave an approved origin.
        let configuration = URLSessionConfiguration.default
        configuration.httpCookieStorage = nil; configuration.httpShouldSetCookies = false
        configuration.urlCredentialStorage = nil; configuration.urlCache = nil
        configuration.timeoutIntervalForRequest = 90
        configuration.timeoutIntervalForResource = 24 * 3600
        session = URLSession(configuration: configuration, delegate: self, delegateQueue: nil)
    }

    public func setProgressHandler(_ handler: @escaping @Sendable (UUID, Double) -> Void) {
        lock.withLock { progressHandler = handler }
    }
    /// A short-lived invocation owns this session exclusively. Allow any final
    /// cancellation callbacks to finish, then release URLSession's delegate.
    func finishTasksAndInvalidate() {
        session.finishTasksAndInvalidate()
    }
    public func receipt(for id: UUID) -> TransferReceipt? {
        lock.withLock { completed[id] ?? persistedReceipt(for: id) }
    }
    private func persistedReceipt(for id: UUID) -> TransferReceipt? {
        guard let data = try? Data(contentsOf: receiptURL(id)) else { return nil }
        return try? JSONDecoder().decode(TransferReceipt.self, from: data)
    }
    public func forget(_ id: UUID) throws {
        try lock.withLock {
            guard tasks[id] == nil else { throw UPicError.message(L10n.tr("原传输尚未停止，请稍后重试。")) }
            if FileManager.default.fileExists(atPath: receiptURL(id).path) {
                try FileManager.default.removeItem(at: receiptURL(id))
            }
            completed.removeValue(forKey: id); cancellations.remove(id)
        }
    }
    private func receiptURL(_ id: UUID) -> URL { directory.appendingPathComponent(id.uuidString + ".json") }

    public func activeIDs() async -> Set<UUID> {
        lock.withLock { Set(tasks.keys) }
    }
    public func cancel(_ id: UUID) async {
        cancelImmediately(id)
    }
    /// No executor hop between the coordinator's generation check and native
    /// cancellation. Queuing a separate Task could cancel a later reused ID.
    func cancelImmediately(_ id: UUID) {
        let task = lock.withLock { cancellations.insert(id); return tasks[id] }
        task?.cancel()
    }
    public func upload(id: UUID, request: URLRequest, file: URL) async -> TransferReceipt {
        await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                let task: URLSessionUploadTask? = lock.withLock {
                    guard !Task.isCancelled, !cancellations.contains(id) else {
                        continuation.resume(returning: TransferReceipt(response: nil, error: nil, cancelled: true))
                        return nil
                    }
                    if let receipt = completed[id] ?? persistedReceipt(for: id) {
                        continuation.resume(returning: receipt)
                        return nil // Reusing an ID requires an explicit forget/retry.
                    }
                    guard tasks[id] == nil else {
                        continuation.resume(returning: TransferReceipt(response: nil, error: L10n.tr("此任务已有正在运行的传输。"), cancelled: false))
                        return nil
                    }
                    let task = session.uploadTask(with: request, fromFile: file)
                    task.taskDescription = id.uuidString
                    completed.removeValue(forKey: id)
                    waiters[id, default: []].append(continuation)
                    tasks[id] = task
                    return task
                }
                task?.resume()
            }
        } onCancel: { self.cancelImmediately(id) }
    }
    public func waitForExisting(_ id: UUID) async -> TransferReceipt {
        await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                lock.withLock {
                    if let receipt = completed[id] ?? persistedReceipt(for: id) { continuation.resume(returning: receipt) }
                    else if tasks[id] != nil { waiters[id, default: []].append(continuation) }
                    else {
                        continuation.resume(returning: TransferReceipt(response: nil,
                            error: L10n.tr("原传输已不在运行，且没有可恢复的结果。"), cancelled: false))
                    }
                }
            }
        } onCancel: { self.cancelImmediately(id) }
    }
    public func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
        let oversized = lock.withLock {
            var buffer = buffers[dataTask.taskIdentifier] ?? Data()
            guard buffer.count + data.count <= 2 * 1024 * 1024 else {
                responseErrors[dataTask.taskIdentifier] = L10n.tr("存储服务响应超过允许的大小，无法确认上传结果。")
                return true
            }
            buffer.append(data); buffers[dataTask.taskIdentifier] = buffer; return false
        }
        if oversized { dataTask.cancel() }
    }
    public func urlSession(_ session: URLSession, task: URLSessionTask, didSendBodyData bytesSent: Int64,
                           totalBytesSent: Int64, totalBytesExpectedToSend: Int64) {
        guard let id = task.taskDescription.flatMap(UUID.init(uuidString:)), totalBytesExpectedToSend > 0 else { return }
        lock.withLock { progressHandler }?(id, min(1, Double(totalBytesSent) / Double(totalBytesExpectedToSend)))
    }
    public func urlSession(_ session: URLSession, task: URLSessionTask,
                           willPerformHTTPRedirection response: HTTPURLResponse, newRequest request: URLRequest,
                           completionHandler: @escaping @Sendable (URLRequest?) -> Void) {
        completionHandler(nil) // Never forward provider credentials through redirects.
    }
    public func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: (any Error)?) {
        guard let id = task.taskDescription.flatMap(UUID.init(uuidString:)) else { return }
        lock.withLock {
            let body = buffers.removeValue(forKey: task.taskIdentifier) ?? Data()
            let responseError = responseErrors.removeValue(forKey: task.taskIdentifier)
            let http = task.response as? HTTPURLResponse
            let response = http.map { response in
                PluginResponse(status: response.statusCode,
                    headers: response.allHeaderFields.reduce(into: [:]) { $0[String(describing: $1.key).lowercased()] = String(describing: $1.value) },
                    body: String(data: body, encoding: .utf8) ?? "")
            }
            var receipt = TransferReceipt(response: response, error: responseError ?? error?.localizedDescription,
                                          cancelled: responseError == nil && (error as? URLError)?.code == .cancelled)
            do {
                try FileRuntimeActivity.critical(reason: "uPic Transfer Receipt") { activity in
                    try activity.check()
                    try JSONEncoder().encode(receipt).write(to: receiptURL(id), options: .atomic)
                    try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: receiptURL(id).path)
                }
                completed.removeValue(forKey: id)
            } catch {
                receipt.response = nil
                receipt.error = L10n.tr("无法保存传输结果，请检查本机存储空间。远端文件可能已经存在。")
                // Retain only the small failure receipt if persistence fails, so a
                // late observer still completes without retaining response bodies.
                completed[id] = receipt
            }
            tasks.removeValue(forKey: id)
            for waiter in waiters.removeValue(forKey: id) ?? [] { waiter.resume(returning: receipt) }
        }
    }
}
