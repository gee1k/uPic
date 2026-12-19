import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers
import UPicDomain

/// A public-link preview never uses a storage plugin, account credentials, or cookies.
/// Creating a request performs no I/O; the caller explicitly opens the preview before loading it.
struct HistoryPreviewRequest: Equatable, Sendable {
    let url: URL

    init(record: UploadRecord) throws {
        guard Self.supports(record) else { throw HistoryPreviewError.unsupportedImage }
        guard let url = URL(string: record.url), Self.isPublicLink(url) else {
            throw HistoryPreviewError.invalidURL
        }
        self.url = url
    }

    private static let supportedImageTypeIdentifiers: Set<String> = Set(
        (CGImageSourceCopyTypeIdentifiers() as? [String]) ?? []
    )

    static func supports(_ record: UploadRecord) -> Bool {
        let mime = record.mimeType.lowercased().split(separator: ";", omittingEmptySubsequences: false)
            .first.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) } ?? ""
        let declaredType = UTType(mimeType: mime)
        // Older records and some storage plugins return only a generic binary MIME.
        // Their suffix is useful; an explicit HTML/text/SVG declaration still takes precedence.
        let type = mime.isEmpty || mime == "application/octet-stream" || declaredType == .data
            ? UTType(filenameExtension: (record.filename as NSString).pathExtension.lowercased())
            : declaredType
        guard let type, type.conforms(to: .image) else { return false }
        return Self.supportedImageTypeIdentifiers.contains(type.identifier)
    }

    /// Respect filtering and sort order, stopping at the first previewable record on each side.
    static func neighbors(of id: UUID, in records: [UploadRecord]) -> (previous: UploadRecord?, next: UploadRecord?) {
        guard let index = records.firstIndex(where: { $0.id == id }) else { return (nil, nil) }
        let previous = records[..<index].last(where: supports)
        let next = records[(index + 1)...].first(where: supports)
        return (previous, next)
    }

    static func isPublicLink(_ url: URL) -> Bool {
        ["https", "http"].contains(url.scheme?.lowercased() ?? "")
            && url.host?.isEmpty == false && url.user == nil && url.password == nil
    }
}

enum HistoryPreviewError: Error, Equatable, Sendable {
    case invalidURL, unsupportedImage, invalidImage, tooLarge, invalidResponse, unexpectedContent, redirectRejected
    case httpStatus(Int)
}

/// Keep the validated source for explicit Save/Copy actions. The decoded frame can be
/// downsampled or the first frame of an animation, so it cannot replace the source.
struct HistoryPreviewSource: Sendable {
    let data: Data
    let type: UTType

    func filename(for name: String) -> String {
        let leaf = (name as NSString).lastPathComponent as NSString
        let stem = leaf.deletingPathExtension
        let safeStem = stem.isEmpty || stem == "." || stem == ".." ? "image" : stem
        return safeStem + "." + (type.preferredFilenameExtension ?? "img")
    }
}

/// Only one immutable CGImage is decoded. Both buffers count towards the cache limit.
struct HistoryPreviewImage: @unchecked Sendable {
    let image: CGImage
    let isAnimation: Bool
    let source: HistoryPreviewSource
    var cost: Int { image.bytesPerRow * image.height + source.data.count }
}

struct HistoryPreviewLimits: Sendable {
    var maximumDownloadBytes = 24 * 1024 * 1024
    var maximumPixelSize = 2048
    var maximumSourcePixels: Int64 = 100_000_000
    var timeout: TimeInterval = 20
}

/// Session-only, size-limited LRU cache. Original file bytes never persist on disk.
/// The UI clears this cache on memory pressure; explicit cache cleanup can also call `clear()`.
actor HistoryPreviewLoader {
    static let shared = HistoryPreviewLoader()
    private struct Entry {
        let image: HistoryPreviewImage
        let expires: Date
        var accessed: Date
    }
    private var cache: [URL: Entry] = [:]
    private let cacheBudget: Int
    private let limits: HistoryPreviewLimits
    private let configuration: (@Sendable () -> URLSessionConfiguration)?

    init(limits: HistoryPreviewLimits = .init(), cacheBudget: Int = 32 * 1024 * 1024,
         configuration: (@Sendable () -> URLSessionConfiguration)? = nil) {
        self.limits = limits
        self.cacheBudget = max(0, cacheBudget)
        self.configuration = configuration
    }

    func load(_ request: HistoryPreviewRequest, refresh: Bool = false) async throws -> HistoryPreviewImage {
        try Task.checkCancellation()
        prune()
        if !refresh, var entry = cache[request.url] {
            entry.accessed = .now; cache[request.url] = entry
            return entry.image
        }
        let router = HistoryPreviewSessionRouter.resolve(limits: limits, configuration: configuration)
        let operation = HistoryPreviewDownload(url: request.url, limits: limits, router: router)
        let bytes = try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in operation.start(continuation) }
        } onCancel: { operation.cancel() }
        try Task.checkCancellation()
        let image = try await Self.decode(bytes, limits: limits)
        try Task.checkCancellation()
        if image.cost <= cacheBudget {
            cache[request.url] = Entry(image: image, expires: .now.addingTimeInterval(5 * 60), accessed: .now)
            prune()
        }
        return image
    }

    func clear() { cache.removeAll() }
    var cachedImageCount: Int { cache.count }

    static func usesSharedSession(
        limits: HistoryPreviewLimits = .init(),
        configuration: (@Sendable () -> URLSessionConfiguration)? = nil
    ) -> Bool {
        HistoryPreviewSessionRouter.resolve(limits: limits, configuration: configuration) === HistoryPreviewSessionRouter.shared
    }

    /// Local thumbnails also decode away from MainActor and have a strict byte/pixel budget.
    static func thumbnail(_ data: Data) async -> HistoryPreviewImage? {
        guard data.count <= 2 * 1024 * 1024 else { return nil }
        return try? await decode(data, limits: .init(maximumPixelSize: 600))
    }

    static func decode(_ data: Data, limits: HistoryPreviewLimits) async throws -> HistoryPreviewImage {
        let decoding = Task.detached(priority: .userInitiated) { () throws -> HistoryPreviewImage in
            try Task.checkCancellation()
            guard data.count <= limits.maximumDownloadBytes else { throw HistoryPreviewError.tooLarge }
            guard let source = CGImageSourceCreateWithData(data as CFData, [kCGImageSourceShouldCache: false] as CFDictionary),
                  CGImageSourceGetStatus(source) == .statusComplete,
                  let identifier = CGImageSourceGetType(source) as String?,
                  let type = UTType(identifier), type.conforms(to: .image),
                  let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
                  let width = (properties[kCGImagePropertyPixelWidth] as? NSNumber)?.int64Value,
                  let height = (properties[kCGImagePropertyPixelHeight] as? NSNumber)?.int64Value,
                  width > 0, height > 0 else { throw HistoryPreviewError.invalidImage }
            guard width <= 30_000, height <= 30_000,
                  width <= limits.maximumSourcePixels / height else { throw HistoryPreviewError.tooLarge }
            try Task.checkCancellation()
            guard let image = CGImageSourceCreateThumbnailAtIndex(source, 0, [
                kCGImageSourceCreateThumbnailFromImageAlways: true,
                kCGImageSourceCreateThumbnailWithTransform: true,
                kCGImageSourceThumbnailMaxPixelSize: max(1, min(limits.maximumPixelSize, 2048)),
                kCGImageSourceShouldCacheImmediately: true
            ] as CFDictionary) else { throw HistoryPreviewError.invalidImage }
            try Task.checkCancellation()
            return HistoryPreviewImage(image: image, isAnimation: CGImageSourceGetCount(source) > 1,
                                       source: HistoryPreviewSource(data: data, type: type))
        }
        return try await withTaskCancellationHandler { try await decoding.value } onCancel: { decoding.cancel() }
    }

    private func prune() {
        let now = Date.now
        cache = cache.filter { $0.value.expires > now }
        var cost = cache.values.reduce(0) { $0 + $1.image.cost }
        for (url, entry) in cache.sorted(by: { $0.value.accessed < $1.value.accessed }) {
            guard cost > cacheBudget || cache.count > 6 else { break }
            cache.removeValue(forKey: url); cost -= entry.image.cost
        }
    }
}

/// Shares a single ephemeral `URLSession` across production preview downloads so
/// opening previews reuses connections instead of creating and tearing down a new
/// session per image. Custom `protocolClasses` (e.g. test harnesses) or non-default
/// resource timeouts receive an isolated session that invalidates on completion.
private final class HistoryPreviewSessionRouter: NSObject, URLSessionDataDelegate, @unchecked Sendable {
    private static let defaultTimeout = HistoryPreviewLimits().timeout
    private static let defaultProtocolClassNames: [String] =
        (URLSessionConfiguration.ephemeral.protocolClasses ?? []).map { NSStringFromClass($0) }

    static let shared = HistoryPreviewSessionRouter(
        configuration: .ephemeral,
        timeout: defaultTimeout,
        invalidatesOnFinish: false
    )

    static func resolve(
        limits: HistoryPreviewLimits,
        configuration: (@Sendable () -> URLSessionConfiguration)?
    ) -> HistoryPreviewSessionRouter {
        guard let configuration else {
            if limits.timeout == defaultTimeout {
                return .shared
            }
            return HistoryPreviewSessionRouter(
                configuration: .ephemeral,
                timeout: limits.timeout,
                invalidatesOnFinish: true
            )
        }
        let custom = configuration()
        let protocolNames = (custom.protocolClasses ?? []).map { NSStringFromClass($0) }
        if protocolNames == defaultProtocolClassNames && limits.timeout == defaultTimeout {
            return .shared
        }
        return HistoryPreviewSessionRouter(
            configuration: custom,
            timeout: limits.timeout,
            invalidatesOnFinish: true
        )
    }

    let invalidatesOnFinish: Bool
    private let lock = NSLock()
    private var downloads: [Int: HistoryPreviewDownload] = [:]
    private var session: URLSession!

    private init(configuration: URLSessionConfiguration, timeout: TimeInterval, invalidatesOnFinish: Bool) {
        self.invalidatesOnFinish = invalidatesOnFinish
        super.init()
        configuration.httpCookieStorage = nil
        configuration.httpShouldSetCookies = false
        configuration.urlCredentialStorage = nil
        configuration.urlCache = nil
        configuration.requestCachePolicy = .reloadIgnoringLocalCacheData
        configuration.timeoutIntervalForRequest = timeout
        configuration.timeoutIntervalForResource = timeout
        let queue = OperationQueue()
        queue.maxConcurrentOperationCount = 1
        self.session = URLSession(configuration: configuration, delegate: self, delegateQueue: queue)
    }

    func makeTask(for download: HistoryPreviewDownload, request: URLRequest) -> URLSessionDataTask {
        let task = session.dataTask(with: request)
        lock.withLock {
            downloads[task.taskIdentifier] = download
        }
        return task
    }

    func detach(taskIdentifier: Int) {
        _ = lock.withLock {
            downloads.removeValue(forKey: taskIdentifier)
        }
    }

    func invalidateAndCancel() {
        guard invalidatesOnFinish else { return }
        session.invalidateAndCancel()
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask,
                    didReceive response: URLResponse,
                    completionHandler: @escaping @Sendable (URLSession.ResponseDisposition) -> Void) {
        guard let download = lock.withLock({ downloads[dataTask.taskIdentifier] }) else {
            completionHandler(.cancel)
            return
        }
        download.handleResponse(response, completionHandler: completionHandler)
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
        guard let download = lock.withLock({ downloads[dataTask.taskIdentifier] }) else { return }
        download.handleData(data)
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: (any Error)?) {
        guard let download = lock.withLock({ downloads.removeValue(forKey: task.taskIdentifier) }) else { return }
        download.handleCompletion(error: error)
    }

    func urlSession(_ session: URLSession, task: URLSessionTask,
                    willPerformHTTPRedirection response: HTTPURLResponse, newRequest request: URLRequest,
                    completionHandler: @escaping @Sendable (URLRequest?) -> Void) {
        guard let download = lock.withLock({ downloads[task.taskIdentifier] }) else {
            completionHandler(nil)
            return
        }
        download.handleRedirect(response: response, newRequest: request, completionHandler: completionHandler)
    }

    func urlSession(_ session: URLSession, task: URLSessionTask,
                    didReceive challenge: URLAuthenticationChallenge,
                    completionHandler: @escaping @Sendable (URLSession.AuthChallengeDisposition, URLCredential?) -> Void) {
        guard let download = lock.withLock({ downloads[task.taskIdentifier] }) else {
            completionHandler(.rejectProtectionSpace, nil)
            return
        }
        download.handleChallenge(challenge, completionHandler: completionHandler)
    }
}

/// Collects URLSession chunks with a byte cap before appending them. Cancellation resumes the
/// awaiting task immediately and cancels the underlying data task (and invalidates isolated
/// custom-protocol sessions), including during setup.
private final class HistoryPreviewDownload: @unchecked Sendable {
    private let url: URL
    private let limits: HistoryPreviewLimits
    private let router: HistoryPreviewSessionRouter
    private let lock = NSLock()
    private var continuation: CheckedContinuation<Data, any Error>?
    private var task: URLSessionDataTask?
    private var buffer = Data()
    private var finished = false
    private var redirects = 0

    init(url: URL, limits: HistoryPreviewLimits, router: HistoryPreviewSessionRouter) {
        self.url = url
        self.limits = limits
        self.router = router
    }

    func start(_ continuation: CheckedContinuation<Data, any Error>) {
        var request = URLRequest(url: url)
        request.timeoutInterval = limits.timeout
        request.setValue("image/*, application/octet-stream;q=0.5", forHTTPHeaderField: "Accept")
        let task: URLSessionDataTask? = lock.withLock {
            guard !finished else { return nil }
            self.continuation = continuation
            let task = router.makeTask(for: self, request: request)
            self.task = task
            return task
        }
        if let task {
            task.resume()
        } else {
            router.invalidateAndCancel()
            continuation.resume(throwing: CancellationError())
        }
    }

    func cancel() { finish(.failure(CancellationError()), cancelTask: true) }

    func handleResponse(_ response: URLResponse,
                        completionHandler: @escaping @Sendable (URLSession.ResponseDisposition) -> Void) {
        guard let response = response as? HTTPURLResponse else {
            finish(.failure(HistoryPreviewError.invalidResponse), cancelTask: true); completionHandler(.cancel); return
        }
        guard (200...299).contains(response.statusCode) else {
            finish(.failure(HistoryPreviewError.httpStatus(response.statusCode)), cancelTask: true); completionHandler(.cancel); return
        }
        let mime = response.mimeType?.lowercased()
        guard mime == nil || mime?.hasPrefix("image/") == true || mime == "application/octet-stream" else {
            finish(.failure(HistoryPreviewError.unexpectedContent), cancelTask: true); completionHandler(.cancel); return
        }
        guard response.expectedContentLength <= Int64(limits.maximumDownloadBytes) else {
            finish(.failure(HistoryPreviewError.tooLarge), cancelTask: true); completionHandler(.cancel); return
        }
        completionHandler(lock.withLock { finished } ? .cancel : .allow)
    }

    func handleData(_ data: Data) {
        let oversized = lock.withLock {
            guard !finished else { return false }
            guard data.count <= limits.maximumDownloadBytes - buffer.count else { return true }
            buffer.append(data)
            return false
        }
        if oversized { finish(.failure(HistoryPreviewError.tooLarge), cancelTask: true) }
    }

    func handleCompletion(error: (any Error)?) {
        if let error { finish(.failure(error), cancelTask: false) }
        else { finish(.success(lock.withLock { buffer }), cancelTask: false) }
    }

    func handleRedirect(response: HTTPURLResponse, newRequest request: URLRequest,
                        completionHandler: @escaping @Sendable (URLRequest?) -> Void) {
        let allowed = lock.withLock {
            redirects += 1
            return !finished && redirects <= 3
                && request.url.map(HistoryPreviewRequest.isPublicLink) == true
                && !(response.url?.scheme == "https" && request.url?.scheme == "http")
        }
        if allowed { completionHandler(request) }
        else { finish(.failure(HistoryPreviewError.redirectRejected), cancelTask: true); completionHandler(nil) }
    }

    func handleChallenge(_ challenge: URLAuthenticationChallenge,
                         completionHandler: @escaping @Sendable (URLSession.AuthChallengeDisposition, URLCredential?) -> Void) {
        if challenge.protectionSpace.authenticationMethod == NSURLAuthenticationMethodServerTrust {
            completionHandler(.performDefaultHandling, nil)
        } else { completionHandler(.rejectProtectionSpace, nil) }
    }

    private func finish(_ result: Result<Data, any Error>, cancelTask: Bool) {
        let pending: (CheckedContinuation<Data, any Error>?, URLSessionDataTask?) = lock.withLock {
            guard !finished else { return (nil, nil) }
            finished = true
            let pending = (continuation, task)
            continuation = nil; task = nil; buffer = Data()
            return pending
        }
        if let task = pending.1 {
            router.detach(taskIdentifier: task.taskIdentifier)
            if cancelTask { task.cancel() }
        }
        router.invalidateAndCancel()
        pending.0?.resume(with: result)
    }
}
