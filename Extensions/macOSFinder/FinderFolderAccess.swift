import UPicLocalization
import Darwin
import Foundation

/// Grants cover only the immediate folders of the current native selection.
/// Never broaden to a common ancestor, volume, or filesystem root.
enum FinderFolderAuthorization {
    static func canonical(_ url: URL) -> URL { url.standardizedFileURL.resolvingSymlinksInPath() }

    static func folders(for files: [URL]) throws -> [URL] {
        let files = try FinderUploadSelection.files(from: files)
        var seen = Set<URL>()
        return try files.compactMap { file in
            let folder = canonical(file.deletingLastPathComponent())
            guard folder.path != "/" else { throw AccessError.rootFolder }
            return seen.insert(folder).inserted ? folder : nil
        }
    }

    static func accepts(_ chosen: URL, expected: URL) -> Bool {
        isLocal(chosen) && isLocal(expected) && canonical(expected).path != "/"
            && canonical(chosen) == canonical(expected)
    }

    private static func isLocal(_ url: URL) -> Bool {
        url.isFileURL && (url.host == nil || url.host == "" || url.host == "localhost")
            && url.query == nil && url.fragment == nil
    }

    static func validateRegularFiles(_ files: [URL]) throws {
        for file in try FinderUploadSelection.files(from: files) {
            let value = try file.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey])
            guard value.isRegularFile == true, value.isSymbolicLink != true else { throw AccessError.invalidFile }
        }
    }

    enum AccessError: LocalizedError {
        case rootFolder, wrongFolder, unavailable, invalidFile
        var errorDescription: String? {
            switch self {
            case .rootFolder: L10n.tr("请将文件移入子文件夹后再上传。")
            case .wrongFolder: L10n.tr("请选择刚才所选文件所在的文件夹。")
            case .unavailable: L10n.tr("无法读取所选文件夹，请重新允许访问后再试。")
            case .invalidFile: L10n.tr("请选择文件，暂不支持上传文件夹或符号链接。")
            }
        }
    }
}

/// Balanced lifetime for native scopes. A cancelled batch and every completion
/// release the same scopes; repeated cleanup is safe across callback queues.
final class FinderAccessLease: @unchecked Sendable {
    private let lock = NSLock()
    private var cleanup: (@Sendable () -> Void)?
    // NSWorkspace completes on a background queue. A Sendable closure must
    // not inherit the picker actor, including when deinit performs cleanup.
    init(cleanup: @escaping @Sendable () -> Void) { self.cleanup = cleanup }
    func release() {
        lock.lock(); let action = cleanup; cleanup = nil; lock.unlock()
        action?()
    }
    deinit { release() }
}

/// The containing application's sandbox holds read-only bookmarks. The Finder
/// extension sends selection metadata only; it does not lend its file access to
/// the host. Resolved bookmarks must still match the exact folder derived from
/// a fresh Finder selection before their scope is activated.
final class FinderFolderAccess {
    struct Bookmark: Sendable {
        let url: URL
        let stale: Bool
    }
    struct Operations: Sendable {
        var create: @Sendable (URL) throws -> Data
        var resolve: @Sendable (Data) throws -> Bookmark
        var start: @Sendable (URL) -> Bool
        var stop: @Sendable (URL) -> Void
        static var native: Operations { Operations(create: {
            try $0.bookmarkData(options: [.withSecurityScope, .securityScopeAllowOnlyReadAccess],
                               includingResourceValuesForKeys: nil, relativeTo: nil)
        }, resolve: {
            var stale = false
            let url = try URL(resolvingBookmarkData: $0, options: [.withSecurityScope, .withoutUI],
                              relativeTo: nil, bookmarkDataIsStale: &stale)
            return Bookmark(url: url, stale: stale)
        }, start: { $0.startAccessingSecurityScopedResource() }, stop: { $0.stopAccessingSecurityScopedResource() }) }
    }
    private struct FileStamp: Equatable {
        let inode: UInt64
        let size: Int64
        let mtimeSec: Int
        let mtimeNsec: Int
    }

    private let storage: URL
    private let operations: Operations
    private let lock = NSLock()
    private var cachedStamp: FileStamp?
    private var cachedGrants: [String: Data]?

    init(storage: URL, operations: Operations = .native) {
        self.storage = storage; self.operations = operations
    }

    func acquire(folder: URL) -> FinderAccessLease? {
        let expected = FinderFolderAuthorization.canonical(folder)
        guard FinderFolderAuthorization.accepts(folder, expected: expected),
              let data = read()[expected.path] else { return nil }
        return acquire(expected: expected, bookmarkData: data)
    }

    private func acquire(expected: URL, bookmarkData: Data) -> FinderAccessLease? {
        guard let bookmark = try? operations.resolve(bookmarkData),
              FinderFolderAuthorization.accepts(bookmark.url, expected: expected),
              operations.start(bookmark.url) else { return nil }
        let lease = FinderAccessLease { [operations] in operations.stop(bookmark.url) }
        if bookmark.stale {
            do { try persist(operations.create(bookmark.url), folder: expected) }
            catch { lease.release(); return nil }
        }
        return lease
    }

    /// Only call with a URL returned by the system permission picker. The
    /// caller's exact-directory check is repeated here before any persistence.
    func saveGrant(_ chosen: URL, expected: URL) throws -> FinderAccessLease {
        guard FinderFolderAuthorization.accepts(chosen, expected: expected) else {
            throw FinderFolderAuthorization.AccessError.wrongFolder
        }
        let canonicalExpected = FinderFolderAuthorization.canonical(expected)
        let scope = operations.start(chosen)
        defer { if scope { operations.stop(chosen) } }
        let bookmarkData = try operations.create(chosen)
        try persist(bookmarkData, folder: canonicalExpected)
        guard let lease = acquire(expected: canonicalExpected, bookmarkData: bookmarkData) else {
            throw FinderFolderAuthorization.AccessError.unavailable
        }
        return lease
    }

    private func currentFileStamp() -> FileStamp? {
        var info = stat()
        guard stat(storage.path, &info) == 0 else { return nil }
        return FileStamp(
            inode: info.st_ino,
            size: info.st_size,
            mtimeSec: info.st_mtimespec.tv_sec,
            mtimeNsec: info.st_mtimespec.tv_nsec
        )
    }

    private func read() -> [String: Data] {
        lock.lock()
        defer { lock.unlock() }
        return readLocked()
    }

    private func readLocked() -> [String: Data] {
        guard let stamp = currentFileStamp() else {
            cachedStamp = nil
            cachedGrants = nil
            return [:]
        }
        if let cachedGrants, cachedStamp == stamp {
            return cachedGrants
        }
        guard let data = try? Data(contentsOf: storage),
              let decoded = try? JSONDecoder().decode([String: Data].self, from: data) else {
            cachedStamp = nil
            cachedGrants = nil
            return [:]
        }
        cachedStamp = stamp
        cachedGrants = decoded
        return decoded
    }

    private func persist(_ data: Data, folder: URL) throws {
        lock.lock()
        defer { lock.unlock() }
        var grants = readLocked()
        // Bound the stored permission index; no automatic grants are created.
        let key = FinderFolderAuthorization.canonical(folder).path
        if grants[key] == nil && grants.count >= 256, let evictedKey = grants.keys.sorted().first {
            grants.removeValue(forKey: evictedKey)
        }
        grants[key] = data
        try FileManager.default.createDirectory(at: storage.deletingLastPathComponent(), withIntermediateDirectories: true,
                                                attributes: [.posixPermissions: 0o700])
        try JSONEncoder().encode(grants).write(to: storage, options: .atomic)
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: storage.path)
        cachedGrants = grants
        cachedStamp = currentFileStamp()
    }
}
