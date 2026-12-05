import UPicLocalization
import Darwin
import Foundation
import UPicDomain

/// Own short-lived copies from Photos and Shortcuts until the upload queue has
/// staged them. Each file keeps its name in a separate private directory.
public enum TemporaryUploadFiles {
    private static let prefix = "uPicImport-"
    private static let blockSize = 256 * 1024

    /// Always copies off the caller's actor, but returns only when the source is
    /// no longer needed. In a Transferable importer, await this before returning.
    @concurrent public static func copy(_ source: URL, filename: String? = nil) async throws -> URL {
        try copyFile(source, filename: filename, checkCancellation: Task.checkCancellation)
    }

    @concurrent public static func write(_ data: Data, filename: String) async throws -> URL {
        try writeData(data, filename: filename, checkCancellation: Task.checkCancellation)
    }

    /// Creates a new private `uPicImport-<UUID>` directory managed by `cleanUp(_:)`.
    public static func makeStagingDirectory() throws -> URL {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(prefix + UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        return root
    }

    public static func cleanUp(_ files: [URL]) {
        for root in Set(files.compactMap(ownedRoot)) { try? FileManager.default.removeItem(at: root) }
    }

    static func copyFile(_ source: URL, filename: String?, checkCancellation: () throws -> Void) throws -> URL {
        try checkCancellation()
        guard source.isFileURL else { throw UPicError.message(L10n.tr("请选择本机文件，不能直接上传网址。")) }
        let name = try checkedFilename(filename ?? source.lastPathComponent)
        let scoped = source.startAccessingSecurityScopedResource()
        defer { if scoped { source.stopAccessingSecurityScopedResource() } }
        let descriptor = open(source.path, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
        guard descriptor >= 0 else { throw posixError() }
        let reader = FileHandle(fileDescriptor: descriptor, closeOnDealloc: true)
        defer { try? reader.close() }
        var initial = stat()
        guard fstat(descriptor, &initial) == 0, initial.st_mode & S_IFMT == S_IFREG, initial.st_size >= 0 else {
            throw UPicError.message(L10n.tr("请选择普通文件，暂不支持文件夹、符号链接或特殊文件。"))
        }
        return try createFile(filename: name, checkCancellation: checkCancellation) { writer in
            var remaining = initial.st_size
            while remaining > 0 {
                try autoreleasepool {
                    try checkCancellation()
                    let block = try reader.read(upToCount: Int(min(remaining, Int64(blockSize)))) ?? Data()
                    guard !block.isEmpty else { throw UPicError.message(L10n.tr("文件在读取时发生变化，请重新选择。")) }
                    try checkCancellation()
                    try writer.write(contentsOf: block)
                    remaining -= Int64(block.count)
                }
            }
            var final = stat()
            guard fstat(descriptor, &final) == 0, final.st_size == initial.st_size,
                  final.st_mtimespec.tv_sec == initial.st_mtimespec.tv_sec,
                  final.st_mtimespec.tv_nsec == initial.st_mtimespec.tv_nsec else {
                throw UPicError.message(L10n.tr("文件在读取时发生变化，请重新选择。"))
            }
        }
    }

    static func writeData(_ data: Data, filename: String, checkCancellation: () throws -> Void) throws -> URL {
        try checkCancellation()
        let name = try checkedFilename(filename)
        return try createFile(filename: name, checkCancellation: checkCancellation) { writer in
            var offset = data.startIndex
            while offset < data.endIndex {
                try autoreleasepool {
                    try checkCancellation()
                    let end = min(offset + blockSize, data.endIndex)
                    try writer.write(contentsOf: data[offset..<end])
                    offset = end
                }
            }
        }
    }

    private static func createFile(filename: String, checkCancellation: () throws -> Void,
                                   write: (FileHandle) throws -> Void) throws -> URL {
        try checkCancellation()
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(prefix + UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        var completed = false
        defer { if !completed { try? FileManager.default.removeItem(at: root) } }
        let directoryDescriptor = open(root.path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        guard directoryDescriptor >= 0 else { throw posixError() }
        defer { close(directoryDescriptor) }
        let descriptor = openat(directoryDescriptor, filename, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, 0o600)
        guard descriptor >= 0 else { throw posixError() }
        let writer = FileHandle(fileDescriptor: descriptor, closeOnDealloc: true)
        defer { try? writer.close() }
        try write(writer)
        try checkCancellation()
        try writer.close()
        try checkCancellation()
        completed = true
        return root.appendingPathComponent(filename)
    }

    private static func checkedFilename(_ name: String) throws -> String {
        guard !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              name != ".", name != "..", !name.contains("/"), !name.contains("\\"),
              name.rangeOfCharacter(from: .controlCharacters) == nil, name.utf8.count <= 255 else {
            throw UPicError.message(L10n.tr("文件名无效，请重命名后再上传。"))
        }
        return name
    }

    private static func ownedRoot(_ file: URL) -> URL? {
        guard file.isFileURL, !file.pathComponents.contains(".."), !file.pathComponents.contains(".") else { return nil }
        let root = file.deletingLastPathComponent()
        let name = root.lastPathComponent
        guard name.hasPrefix(prefix), UUID(uuidString: String(name.dropFirst(prefix.count))) != nil,
              root.deletingLastPathComponent().standardizedFileURL.resolvingSymlinksInPath()
                == FileManager.default.temporaryDirectory.standardizedFileURL.resolvingSymlinksInPath() else { return nil }
        var attributes = stat()
        guard lstat(root.path, &attributes) == 0, attributes.st_mode & S_IFMT == S_IFDIR else { return nil }
        return root
    }

    private static func posixError() -> POSIXError { POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
}
