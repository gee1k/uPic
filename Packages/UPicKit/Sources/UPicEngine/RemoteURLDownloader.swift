import UPicLocalization
import Foundation
import UniformTypeIdentifiers
import UPicDomain
import Darwin

/// Downloads a public HTTP(S) resource into a local staging directory for re-hosting.
/// Sends no stored cookies or credentials, streams directly to disk, enforces a byte cap,
/// and sanitizes the resulting filename.
public enum RemoteURLDownloader {
    public static let defaultMaximumBytes: Int64 = 100 * 1024 * 1024
    private static let maximumRedirects = 5

    public static func download(from url: URL, into directory: URL,
                                maximumBytes: Int64 = defaultMaximumBytes) async throws -> URL {
        try await download(from: url, into: directory, maximumBytes: maximumBytes, protocolClasses: nil)
    }

    static func download(from url: URL, into directory: URL,
                         maximumBytes: Int64 = defaultMaximumBytes,
                         protocolClasses: [AnyClass]? = nil) async throws -> URL {
        try Task.checkCancellation()
        guard maximumBytes > 0 else {
            throw UPicError.message(L10n.tr("远程文件超过允许下载的大小限制。"))
        }
        try validateRemoteURL(url)
        guard directory.isFileURL,
              !directory.pathComponents.contains(".."),
              !directory.pathComponents.contains(".") else {
            throw UPicError.message(L10n.tr("待上传文件或暂存目录的路径无效。"))
        }
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let session = DownloadSession(url: url, directory: directory, maximumBytes: maximumBytes,
                                      protocolClasses: protocolClasses)
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                session.start(continuation: continuation)
            }
        } onCancel: {
            session.cancel()
        }
    }

    static func validateRemoteURL(_ url: URL) throws {
        guard let scheme = url.scheme?.lowercased(), scheme == "https" || scheme == "http",
              let host = url.host, !host.isEmpty,
              url.user == nil, url.password == nil,
              !url.absoluteString.contains("\\"),
              !url.absoluteString.unicodeScalars.contains(where: { $0.value < 33 || $0.value == 127 }) else {
            throw UPicError.message(L10n.tr("仅支持下载公开的 HTTP 或 HTTPS 网址。"))
        }
    }

    static func sanitizeFilename(contentDisposition: String?, url: URL?, contentType: String?) -> String {
        let mimeExtension = extensionForContentType(contentType)
        let rawCandidate = parseContentDispositionFilename(contentDisposition)
            ?? extractFilenameFromURL(url)
            ?? "download"

        let cleaned = sanitizeBasename(rawCandidate)
        let baseName = cleaned.isEmpty ? "download" : cleaned

        let nsName = baseName as NSString
        var stem = nsName.deletingPathExtension
        var ext = nsName.pathExtension

        if ext.isEmpty, let mimeExtension, !mimeExtension.isEmpty {
            ext = mimeExtension
        }
        if stem.isEmpty {
            stem = "download"
        }
        return boundedFilename(stem: stem, ext: ext, maximumBytes: 200)
    }

    private static func parseContentDispositionFilename(_ header: String?) -> String? {
        guard let header, !header.isEmpty else { return nil }
        let parts = header.split(separator: ";").map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
        // Prefer RFC 5987 filename*=charset'lang'percent-encoded-value
        for part in parts {
            let lower = part.lowercased()
            if lower.hasPrefix("filename*=") {
                var value = String(part.dropFirst("filename*=".count)).trimmingCharacters(in: .whitespacesAndNewlines)
                if value.hasPrefix("\""), value.hasSuffix("\""), value.count >= 2 {
                    value = String(value.dropFirst().dropLast())
                }
                if let firstQuote = value.firstIndex(of: "'"),
                   let secondQuote = value[value.index(after: firstQuote)...].firstIndex(of: "'") {
                    let encoded = String(value[value.index(after: secondQuote)...])
                    if let decoded = encoded.removingPercentEncoding, !decoded.isEmpty {
                        return decoded
                    }
                    if !encoded.isEmpty { return encoded }
                }
            }
        }
        for part in parts {
            let lower = part.lowercased()
            if lower.hasPrefix("filename=") {
                var value = String(part.dropFirst("filename=".count)).trimmingCharacters(in: .whitespacesAndNewlines)
                if value.hasPrefix("\""), value.hasSuffix("\""), value.count >= 2 {
                    value = String(value.dropFirst().dropLast())
                    value = value.replacingOccurrences(of: "\\\"", with: "\"")
                        .replacingOccurrences(of: "\\\\", with: "\\")
                }
                if !value.isEmpty { return value }
            }
        }
        return nil
    }

    private static func extractFilenameFromURL(_ url: URL?) -> String? {
        guard let url else { return nil }
        let path = url.path
        guard !path.isEmpty, path != "/" else { return nil }
        let candidate = (path as NSString).lastPathComponent
        guard !candidate.isEmpty, candidate != "/", candidate != ".", candidate != ".." else { return nil }
        return candidate
    }

    private static func sanitizeBasename(_ raw: String) -> String {
        // Strip any directory separators before filtering characters.
        let lastSegment = raw.split(whereSeparator: { $0 == "/" || $0 == "\\" }).last.map(String.init) ?? ""
        let forbidden: Set<Character> = [":", "*", "?", "\"", "<", ">", "|"]
        var filtered = String(lastSegment.unicodeScalars.filter { scalar in
            scalar.value >= 32 && scalar.value != 127
        })
        filtered = String(filtered.map { forbidden.contains($0) ? "_" : $0 })
        filtered = filtered.trimmingCharacters(in: .whitespacesAndNewlines)
        while filtered.hasPrefix(".") {
            filtered.removeFirst()
        }
        filtered = filtered.trimmingCharacters(in: .whitespacesAndNewlines)
        if filtered == "." || filtered == ".." { return "" }
        return filtered
    }

    private static func extensionForContentType(_ contentType: String?) -> String? {
        guard let contentType else { return nil }
        let mime = contentType.split(separator: ";").first?
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .lowercased() ?? ""
        guard !mime.isEmpty, mime != "application/octet-stream", mime != "binary/octet-stream" else { return nil }
        let known: [String: String] = [
            "image/jpeg": "jpg", "image/jpg": "jpg", "image/png": "png",
            "image/webp": "webp", "image/avif": "avif", "image/gif": "gif",
            "image/heic": "heic", "image/heif": "heif", "image/svg+xml": "svg",
            "image/tiff": "tiff", "image/bmp": "bmp", "image/x-icon": "ico",
            "video/mp4": "mp4", "video/quicktime": "mov", "video/webm": "webm",
            "audio/mpeg": "mp3", "audio/wav": "wav",
            "application/pdf": "pdf", "text/plain": "txt", "text/markdown": "md",
            "application/json": "json", "application/zip": "zip"
        ]
        if let mapped = known[mime] { return mapped }
        return UTType(mimeType: mime)?.preferredFilenameExtension
    }

    private static func boundedFilename(stem: String, ext: String, maximumBytes: Int) -> String {
        let safeExt = String(ext.unicodeScalars.filter { $0.isASCII && (Character($0).isLetter || Character($0).isNumber) }.prefix(16))
        let suffix = safeExt.isEmpty ? "" : "." + safeExt
        let maxStemBytes = max(1, maximumBytes - suffix.utf8.count)
        var truncatedStem = ""
        for character in stem {
            let next = truncatedStem + String(character)
            if next.utf8.count > maxStemBytes { break }
            truncatedStem = next
        }
        if truncatedStem.isEmpty { truncatedStem = "download" }
        return truncatedStem + suffix
    }

    private final class DownloadSession: NSObject, URLSessionDataDelegate, URLSessionTaskDelegate, @unchecked Sendable {
        private let lock = NSLock()
        private let sourceURL: URL
        private let directory: URL
        private let maximumBytes: Int64
        private let protocolClasses: [AnyClass]?
        private var continuation: CheckedContinuation<URL, any Error>?
        private var session: URLSession?
        private var task: URLSessionDataTask?
        private var fileHandle: FileHandle?
        private var outputURL: URL?
        private var bytesWritten: Int64 = 0
        private var redirectCount = 0
        private var terminalError: (any Error)?
        private var cancelled = false

        init(url: URL, directory: URL, maximumBytes: Int64, protocolClasses: [AnyClass]?) {
            self.sourceURL = url
            self.directory = directory
            self.maximumBytes = maximumBytes
            self.protocolClasses = protocolClasses
        }

        func start(continuation: CheckedContinuation<URL, any Error>) {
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
            configuration.timeoutIntervalForResource = 300
            if let protocolClasses { configuration.protocolClasses = protocolClasses }
            let session = URLSession(configuration: configuration, delegate: self, delegateQueue: nil)
            self.session = session
            var request = URLRequest(url: sourceURL)
            request.httpMethod = "GET"
            request.httpShouldHandleCookies = false
            let task = session.dataTask(with: request)
            self.task = task
            lock.unlock()
            task.resume()
        }

        func cancel() {
            let activeTask = lock.withLock { () -> URLSessionDataTask? in
                cancelled = true
                return task
            }
            activeTask?.cancel()
        }

        func urlSession(_ session: URLSession, task: URLSessionTask,
                        willPerformHTTPRedirection response: HTTPURLResponse, newRequest request: URLRequest,
                        completionHandler: @escaping @Sendable (URLRequest?) -> Void) {
            let decision: URLRequest? = lock.withLock {
                redirectCount += 1
                guard redirectCount <= RemoteURLDownloader.maximumRedirects,
                      let nextURL = request.url else {
                    if terminalError == nil {
                        terminalError = UPicError.message(L10n.tr("无法从该网址下载文件，请检查链接是否可公开访问。"))
                    }
                    return nil
                }
                do {
                    try RemoteURLDownloader.validateRemoteURL(nextURL)
                } catch {
                    if terminalError == nil { terminalError = error }
                    return nil
                }
                // Never silently downgrade an HTTPS request to plaintext HTTP on redirect.
                if response.url?.scheme?.lowercased() == "https", nextURL.scheme?.lowercased() != "https" {
                    if terminalError == nil {
                        terminalError = UPicError.message(L10n.tr("仅支持下载公开的 HTTP 或 HTTPS 网址。"))
                    }
                    return nil
                }
                var sanitized = URLRequest(url: nextURL)
                sanitized.httpMethod = "GET"
                sanitized.httpShouldHandleCookies = false
                return sanitized
            }
            if decision == nil {
                completionHandler(nil)
                task.cancel()
            } else {
                completionHandler(decision)
            }
        }

        func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive response: URLResponse,
                        completionHandler: @escaping @Sendable (URLSession.ResponseDisposition) -> Void) {
            let allow: Bool = lock.withLock {
                guard !cancelled, terminalError == nil else { return false }
                guard let http = response as? HTTPURLResponse else {
                    terminalError = UPicError.message(L10n.tr("无法从该网址下载文件，请检查链接是否可公开访问。"))
                    return false
                }
                guard (200...299).contains(http.statusCode) else {
                    terminalError = UPicError.message(L10n.tr("无法从该网址下载文件（HTTP \(http.statusCode)）。"))
                    return false
                }
                if response.expectedContentLength > 0 && response.expectedContentLength > maximumBytes {
                    terminalError = UPicError.message(L10n.tr("远程文件超过允许下载的大小限制。"))
                    return false
                }
                let filename = RemoteURLDownloader.sanitizeFilename(
                    contentDisposition: http.value(forHTTPHeaderField: "Content-Disposition"),
                    url: http.url ?? sourceURL,
                    contentType: http.value(forHTTPHeaderField: "Content-Type")
                )
                do {
                    let (url, handle) = try createUniqueOutputFile(named: filename, in: directory)
                    outputURL = url
                    fileHandle = handle
                    return true
                } catch {
                    terminalError = error
                    return false
                }
            }
            completionHandler(allow ? .allow : .cancel)
        }

        func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
            let shouldCancel: Bool = lock.withLock {
                guard !cancelled, terminalError == nil, let handle = fileHandle else { return true }
                if Int64(data.count) > maximumBytes - bytesWritten {
                    terminalError = UPicError.message(L10n.tr("远程文件超过允许下载的大小限制。"))
                    return true
                }
                do {
                    try handle.write(contentsOf: data)
                    bytesWritten += Int64(data.count)
                    return false
                } catch {
                    terminalError = error
                    return true
                }
            }
            if shouldCancel { dataTask.cancel() }
        }

        func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: (any Error)?) {
            let (continuation, outcome): (CheckedContinuation<URL, any Error>?, Result<URL, any Error>) = lock.withLock {
                let continuation = self.continuation
                self.continuation = nil
                self.session = nil
                self.task = nil
                let handle = self.fileHandle
                self.fileHandle = nil
                let createdURL = self.outputURL
                self.outputURL = nil

                var closeError: (any Error)?
                if let handle {
                    do {
                        if !cancelled && terminalError == nil && error == nil {
                            try handle.synchronize()
                        }
                        try handle.close()
                    } catch {
                        closeError = error
                    }
                }

                if cancelled || (error as? URLError)?.code == .cancelled && terminalError == nil {
                    if let createdURL { try? FileManager.default.removeItem(at: createdURL) }
                    return (continuation, .failure(CancellationError()))
                }
                if let failure = terminalError ?? closeError {
                    if let createdURL { try? FileManager.default.removeItem(at: createdURL) }
                    return (continuation, .failure(failure))
                }
                if error != nil {
                    if let createdURL { try? FileManager.default.removeItem(at: createdURL) }
                    return (continuation, .failure(UPicError.message(L10n.tr("无法从该网址下载文件，请检查链接是否可公开访问。"))))
                }
                guard let createdURL else {
                    return (continuation, .failure(UPicError.message(L10n.tr("无法从该网址下载文件，请检查链接是否可公开访问。"))))
                }
                return (continuation, .success(createdURL))
            }
            session.invalidateAndCancel()
            continuation?.resume(with: outcome)
        }

        private func createUniqueOutputFile(named filename: String, in directory: URL) throws -> (URL, FileHandle) {
            let dirFD = open(directory.path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
            guard dirFD >= 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
            defer { close(dirFD) }

            let nsName = filename as NSString
            let stem = nsName.deletingPathExtension
            let ext = nsName.pathExtension

            for attempt in 0..<8 {
                let candidate: String
                if attempt == 0 {
                    candidate = filename
                } else {
                    let unique = UUID().uuidString.prefix(8).lowercased()
                    candidate = RemoteURLDownloader.boundedFilename(stem: "\(stem)-\(unique)", ext: ext, maximumBytes: 200)
                }
                let fd = openat(dirFD, candidate, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, 0o600)
                if fd >= 0 {
                    return (directory.appendingPathComponent(candidate), FileHandle(fileDescriptor: fd, closeOnDealloc: true))
                }
                if errno != EEXIST {
                    throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
                }
            }
            throw CocoaError(.fileWriteFileExists)
        }
    }
}
