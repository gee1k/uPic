import UPicLocalization
import Foundation
import UniformTypeIdentifiers
import UPicDomain
import Darwin

@MainActor public enum SharedFiles {
    public static func cleanUp(_ files: [URL]) {
        for root in Set(files.compactMap({ SharedFileCopy.root(containing: $0) })) {
            SharedFileCopy.removeRoot(root)
        }
    }

    public static func receive(_ items: [Any]) async throws -> [URL] {
        try Task.checkCancellation()
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("uPicShare-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        var completed = false
        defer { if !completed { SharedFileCopy.removeRoot(root) } }
        var files: [URL] = []
        for item in items.compactMap({ $0 as? NSExtensionItem }) {
            for provider in item.attachments ?? [] {
                try Task.checkCancellation()
                files.append(try await receive(provider, root: root))
            }
        }
        guard !files.isEmpty else { throw UPicError.message(L10n.tr("没有收到可上传的文件。")) }
        try Task.checkCancellation()
        completed = true
        return files
    }

    private static func receive(_ provider: NSItemProvider, root: URL) async throws -> URL {
        let isFileURL = provider.hasItemConformingToTypeIdentifier(UTType.fileURL.identifier)
        let type = isFileURL ? UTType.fileURL.identifier : provider.registeredTypeIdentifiers.first {
            UTType($0)?.conforms(to: .data) == true
        }
        guard let type else { throw UPicError.message(L10n.tr("此分享项不是受支持的文件或图片。")) }
        let suggestedName = provider.suggestedName
        let request = SharedFileRequest()
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                guard request.begin(continuation) else { return }
                let completion: @Sendable (URL?, (any Error)?) -> Void = { source, error in
                    request.receive {
                        if let error { throw error }
                        guard let source else { throw UPicError.message(L10n.tr("分享内容没有提供可读取的文件。")) }
                        // NSItemProvider calls its completion on an internal queue.
                        // Copy outside MainActor before the callback returns and
                        // the provider is allowed to remove its temporary file.
                        return try SharedFileCopy.copy(source, to: root, suggestedName: suggestedName,
                                                       type: type, prefersSourceName: isFileURL,
                                                       checkCancellation: request.checkCancellation)
                    }
                }
                if isFileURL {
                    if provider.canLoadObject(ofClass: NSURL.self) {
                        let progress = provider.loadObject(ofClass: NSURL.self) { item, error in
                            completion(item as? URL, error)
                        }
                        request.setProgress(progress)
                    } else {
                        // Legacy URL items have no Progress. Our waiter still
                        // cancels promptly and refuses any late callback.
                        provider.loadItem(forTypeIdentifier: type) { item, error in
                            let url = (item as? URL) ?? (item as? Data).flatMap { URL(dataRepresentation: $0, relativeTo: nil) }
                            completion(url, error)
                        }
                    }
                } else {
                    request.setProgress(provider.loadFileRepresentation(forTypeIdentifier: type, completionHandler: completion))
                }
            }
        } onCancel: { request.cancel() }
    }
}

/// Cancellation during a copy resumes only after partial output is removed.
/// Waiting can be cancelled immediately; late or duplicate callbacks do no work.
final class SharedFileRequest: @unchecked Sendable {
    private enum Phase { case waiting, copying, finished }
    private let lock = NSLock()
    private var phase = Phase.waiting
    private var cancelled = false
    private var continuation: CheckedContinuation<URL, any Error>?
    private var progress: Progress?

    func begin(_ continuation: CheckedContinuation<URL, any Error>) -> Bool {
        lock.lock()
        if cancelled { lock.unlock(); continuation.resume(throwing: CancellationError()); return false }
        self.continuation = continuation
        lock.unlock()
        return true
    }

    func setProgress(_ value: Progress) {
        lock.lock()
        let shouldCancel = cancelled
        if phase != .finished { progress = value }
        lock.unlock()
        if shouldCancel { value.cancel() }
    }

    func checkCancellation() throws {
        if lock.withLock({ cancelled }) { throw CancellationError() }
    }

    func cancel() {
        lock.lock()
        cancelled = true
        let progress = self.progress; self.progress = nil
        let continuation: CheckedContinuation<URL, any Error>?
        if phase == .waiting {
            phase = .finished
            continuation = self.continuation; self.continuation = nil
        } else { continuation = nil }
        lock.unlock()
        progress?.cancel()
        continuation?.resume(throwing: CancellationError())
    }

    func receive(_ copy: () throws -> URL) {
        lock.lock()
        guard phase == .waiting, !cancelled, continuation != nil else { lock.unlock(); return }
        phase = .copying
        lock.unlock()
        let result = Result(catching: copy)
        lock.lock()
        let cancelled = self.cancelled
        phase = .finished
        let continuation = self.continuation; self.continuation = nil; progress = nil
        lock.unlock()
        if cancelled {
            if case .success(let file) = result { try? FileManager.default.removeItem(at: file.deletingLastPathComponent()) }
            continuation?.resume(throwing: CancellationError())
        } else { continuation?.resume(with: result) }
    }
}

// Descriptor checks and exclusive destinations also protect against a source
// being replaced between metadata inspection and opening the actual file.
enum SharedFileCopy {
    /// Materializes an in-memory provider representation without decoding an
    /// image. Each item has a private directory and exclusive file descriptor.
    static func write(_ data: Data, to root: URL, suggestedName: String?, type: String,
                      checkCancellation: () throws -> Void) throws -> URL {
        try checkCancellation()
        let rootDescriptor = open(root.path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        guard rootDescriptor >= 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
        defer { close(rootDescriptor) }
        let itemID = UUID().uuidString
        guard mkdirat(rootDescriptor, itemID, 0o700) == 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
        let itemDirectory = root.appendingPathComponent(itemID, isDirectory: true)
        var completed = false
        defer { if !completed { try? FileManager.default.removeItem(at: itemDirectory) } }
        let itemDescriptor = openat(rootDescriptor, itemID, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        guard itemDescriptor >= 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
        defer { close(itemDescriptor) }
        let fallbackName = L10n.tr("共享文件")
        let filename = filename(source: root.appendingPathComponent(fallbackName), suggestedName: suggestedName,
                                type: type, prefersSourceName: false)
        let descriptor = openat(itemDescriptor, filename, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, 0o600)
        guard descriptor >= 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
        let writer = FileHandle(fileDescriptor: descriptor, closeOnDealloc: true)
        defer { try? writer.close() }
        var offset = data.startIndex
        while offset < data.endIndex {
            try autoreleasepool {
                try checkCancellation()
                let end = min(offset + 256 * 1024, data.endIndex)
                try writer.write(contentsOf: data[offset..<end])
                offset = end
            }
        }
        try checkCancellation()
        try writer.close()
        completed = true
        return itemDirectory.appendingPathComponent(filename)
    }

    static func copy(_ source: URL, to root: URL, suggestedName: String?, type: String,
                     prefersSourceName: Bool, checkCancellation: () throws -> Void) throws -> URL {
        try checkCancellation()
        guard source.isFileURL else { throw UPicError.message(L10n.tr("请选择本机文件，不能直接上传网址。")) }
        let scoped = source.startAccessingSecurityScopedResource()
        defer { if scoped { source.stopAccessingSecurityScopedResource() } }
        let input = open(source.path, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
        guard input >= 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
        let reader = FileHandle(fileDescriptor: input, closeOnDealloc: true)
        defer { try? reader.close() }
        var attributes = stat()
        guard fstat(input, &attributes) == 0, attributes.st_mode & S_IFMT == S_IFREG, attributes.st_size >= 0 else {
            throw UPicError.message(L10n.tr("请选择普通文件，暂不支持文件夹、符号链接或特殊文件。"))
        }
        let rootDescriptor = open(root.path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        guard rootDescriptor >= 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
        defer { close(rootDescriptor) }
        try checkCancellation()
        let itemID = UUID().uuidString
        guard mkdirat(rootDescriptor, itemID, 0o700) == 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
        let itemDirectory = root.appendingPathComponent(itemID, isDirectory: true)
        var completed = false
        defer { if !completed { try? FileManager.default.removeItem(at: itemDirectory) } }
        let itemDescriptor = openat(rootDescriptor, itemID, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        guard itemDescriptor >= 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
        defer { close(itemDescriptor) }
        let filename = filename(source: source, suggestedName: suggestedName, type: type, prefersSourceName: prefersSourceName)
        let output = openat(itemDescriptor, filename, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, 0o600)
        guard output >= 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
        let writer = FileHandle(fileDescriptor: output, closeOnDealloc: true)
        defer { try? writer.close() }
        var remaining = attributes.st_size
        while remaining > 0 {
            try autoreleasepool {
                try checkCancellation()
                let block = try reader.read(upToCount: Int(min(remaining, 256 * 1024))) ?? Data()
                guard !block.isEmpty else { throw UPicError.message(L10n.tr("分享的文件在读取时发生变化，请重新选择。")) }
                try writer.write(contentsOf: block)
                remaining -= Int64(block.count)
            }
        }
        try checkCancellation()
        var finalAttributes = stat()
        guard fstat(input, &finalAttributes) == 0, finalAttributes.st_size == attributes.st_size else {
            throw UPicError.message(L10n.tr("分享的文件在读取时发生变化，请重新选择。"))
        }
        try writer.close()
        completed = true
        return itemDirectory.appendingPathComponent(filename)
    }

    private static func filename(source: URL, suggestedName: String?, type: String, prefersSourceName: Bool) -> String {
        let fallbackName = L10n.tr("共享文件")
        let candidates = prefersSourceName ? [source.lastPathComponent, suggestedName] : [suggestedName, source.lastPathComponent]
        var name = candidates.compactMap { $0 }.first(where: safeName) ?? fallbackName
        // A provider may preserve the original HEIC name while vending PNG or
        // JPEG bytes. Name concrete media for the representation we requested,
        // so the normal upload path derives an accurate extension and MIME.
        // Actual file URLs and abstract data/text types keep their given names.
        if !prefersSourceName, let representation = UTType(type),
           representation.conforms(to: .image) || representation.conforms(to: .movie) || representation.conforms(to: .audio),
           let suffix = representation.preferredFilenameExtension, safeName(suffix), suffix.utf8.count <= 32 {
            let currentSuffix = (name as NSString).pathExtension
            // Resolve UTType rather than compare strings, preserving equivalent
            // extensions such as jpg/jpeg and the provider's original casing.
            if currentSuffix.isEmpty || UTType(filenameExtension: currentSuffix) != representation {
                let stem = (name as NSString).deletingPathExtension
                let corrected = stem + "." + suffix
                name = safeName(corrected) ? corrected : fallbackName + "." + suffix
            }
        }
        if (name as NSString).pathExtension.isEmpty, !prefersSourceName {
            let suffixes = [UTType(type)?.preferredFilenameExtension, source.pathExtension]
            if let suffix = suffixes.compactMap({ $0 }).first(where: { !$0.isEmpty && safeName($0) && $0.utf8.count <= 32 }),
               name.utf8.count + suffix.utf8.count < 255 { name += "." + suffix }
        }
        return name
    }

    private static func safeName(_ value: String) -> Bool {
        !value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && value != "." && value != ".."
            && !value.contains("/") && !value.contains("\\")
            && value.rangeOfCharacter(from: .controlCharacters) == nil && value.utf8.count <= 255
    }

    static func root(containing file: URL) -> URL? {
        guard file.isFileURL, !file.pathComponents.contains(".."), !file.pathComponents.contains(".") else { return nil }
        let item = file.deletingLastPathComponent()
        guard UUID(uuidString: item.lastPathComponent) != nil else { return nil }
        let root = item.deletingLastPathComponent()
        guard ownedRoot(root), isOrdinaryDirectory(item) else { return nil }
        return root
    }

    static func removeRoot(_ root: URL) {
        guard ownedRoot(root) else { return }
        try? FileManager.default.removeItem(at: root)
    }

    private static func ownedRoot(_ root: URL) -> Bool {
        let name = root.lastPathComponent
        guard root.isFileURL, name.hasPrefix("uPicShare-"), UUID(uuidString: String(name.dropFirst("uPicShare-".count))) != nil,
              root.deletingLastPathComponent().standardizedFileURL.resolvingSymlinksInPath() == FileManager.default.temporaryDirectory.standardizedFileURL.resolvingSymlinksInPath()
        else { return false }
        return isOrdinaryDirectory(root)
    }

    private static func isOrdinaryDirectory(_ url: URL) -> Bool {
        var attributes = stat()
        return lstat(url.path, &attributes) == 0 && attributes.st_mode & S_IFMT == S_IFDIR
    }
}
