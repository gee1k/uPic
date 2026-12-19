import Foundation
import UPicLocalization
#if os(macOS)
import Darwin
#endif

/// Built-in defense-in-depth blocklist preventing prompt-injected agents from
/// uploading credentials, private keys, environment secrets, or system keychains.
public enum SensitivePathGuard {
    private static let blockedDirectorySegments: Set<String> = [
        ".ssh",
        ".aws",
        ".gnupg",
        ".gpg",
        ".kube",
        ".docker",
        ".azure",
        ".gcloud",
        ".password-store",
        ".1password"
    ]

    private static let blockedLibrarySubpaths: [String] = [
        "/library/keychains",
        "/library/cookies",
        "/library/mail",
        "/library/messages",
        "/library/safari",
        "/library/application support/1password",
        "/library/application support/bitwarden"
    ]

    private static let blockedExactFilenames: Set<String> = [
        ".env",
        ".npmrc",
        ".netrc",
        ".pypirc",
        ".git-credentials",
        ".htpasswd",
        "id_rsa",
        "id_dsa",
        "id_ecdsa",
        "id_ed25519",
        "authorized_keys",
        "known_hosts",
        "credentials",
        "credentials.json",
        "secrets.json",
        "secrets.yaml",
        "secrets.yml",
        "passwd",
        "shadow",
        "master.key"
    ]

    private static let allowedEnvSuffixes: Set<String> = [
        ".env.example",
        ".env.sample",
        ".env.template",
        ".env.dist"
    ]

    private static let blockedExtensions: Set<String> = [
        "pem",
        "key",
        "p12",
        "pfx",
        "jks",
        "keystore",
        "kdbx",
        "keychain",
        "keychain-db",
        "mobileprovision",
        "provisionprofile",
        "ovpn"
    ]

    /// Returns a human-readable localized reason when `pathOrFilename` matches a
    /// sensitive credential location or filename, or `nil` when safe.
    public static func blockedReason(for pathOrFilename: String) -> String? {
        let normalized = pathOrFilename
            .replacingOccurrences(of: "\\", with: "/")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard !normalized.isEmpty else { return nil }

        let lowerPath = normalized.lowercased()
        let components = lowerPath.split(separator: "/", omittingEmptySubsequences: true).map(String.init)
        guard let basename = components.last else { return nil }

        for segment in components.dropLast() {
            if blockedDirectorySegments.contains(segment) {
                return L10n.tr("出于安全保护，禁止通过 AI 或命令行上传位于敏感目录“\(segment)”中的文件。")
            }
        }

        if blockedDirectorySegments.contains(basename) {
            return L10n.tr("出于安全保护，禁止通过 AI 或命令行上传敏感路径“\(basename)”。")
        }

        for subpath in blockedLibrarySubpaths {
            if lowerPath.contains(subpath) {
                return L10n.tr("出于安全保护，禁止通过 AI 或命令行上传系统钥匙串或私密应用目录中的文件。")
            }
        }

        if lowerPath == "/etc/passwd" || lowerPath == "/etc/shadow" || lowerPath.hasPrefix("/private/etc/master.passwd") {
            return L10n.tr("出于安全保护，禁止上传系统凭据文件。")
        }

        if blockedExactFilenames.contains(basename) {
            return L10n.tr("出于安全保护，禁止通过 AI 或命令行上传敏感凭据文件“\(basename)”。")
        }

        if basename.hasPrefix(".env.") && !allowedEnvSuffixes.contains(basename) {
            return L10n.tr("出于安全保护，禁止通过 AI 或命令行上传环境密钥文件“\(basename)”。")
        }

        if let dot = basename.lastIndex(of: ".") {
            let ext = String(basename[basename.index(after: dot)...])
            if blockedExtensions.contains(ext) {
                return L10n.tr("出于安全保护，禁止通过 AI 或命令行上传密钥或证书文件“\(basename)”。")
            }
        }

        return nil
    }
}

/// Manages active security-scoped folder leases for authorized local paths.
public final class AuthorizedFileLease: @unchecked Sendable {
    public let fileURL: URL
    public let filename: String
    private let lock = NSLock()
    private var cleanup: (@Sendable () -> Void)?

    public init(fileURL: URL, filename: String, cleanup: @escaping @Sendable () -> Void) {
        self.fileURL = fileURL
        self.filename = filename
        self.cleanup = cleanup
    }

    public func release() {
        let action: (@Sendable () -> Void)? = lock.withLock {
            let pending = cleanup
            cleanup = nil
            return pending
        }
        action?()
    }

    deinit {
        release()
    }
}

public struct BookmarkOperations: Sendable {
    public struct Resolved: Sendable {
        public let url: URL
        public let stale: Bool

        public init(url: URL, stale: Bool) {
            self.url = url
            self.stale = stale
        }
    }

    public var create: @Sendable (URL) throws -> Data
    public var resolve: @Sendable (Data) throws -> Resolved
    public var start: @Sendable (URL) -> Bool
    public var stop: @Sendable (URL) -> Void

    public init(
        create: @escaping @Sendable (URL) throws -> Data,
        resolve: @escaping @Sendable (Data) throws -> Resolved,
        start: @escaping @Sendable (URL) -> Bool,
        stop: @escaping @Sendable (URL) -> Void
    ) {
        self.create = create
        self.resolve = resolve
        self.start = start
        self.stop = stop
    }

    public static var native: BookmarkOperations {
        #if os(macOS)
        BookmarkOperations(
            create: { url in
                try url.bookmarkData(
                    options: [.withSecurityScope, .securityScopeAllowOnlyReadAccess],
                    includingResourceValuesForKeys: nil,
                    relativeTo: nil
                )
            },
            resolve: { data in
                var stale = false
                let url = try URL(
                    resolvingBookmarkData: data,
                    options: [.withSecurityScope, .withoutUI],
                    relativeTo: nil,
                    bookmarkDataIsStale: &stale
                )
                return Resolved(url: url, stale: stale)
            },
            start: { $0.startAccessingSecurityScopedResource() },
            stop: { $0.stopAccessingSecurityScopedResource() }
        )
        #else
        BookmarkOperations(
            create: { url in Data(url.path.utf8) },
            resolve: { data in
                let path = String(decoding: data, as: UTF8.self)
                return Resolved(url: URL(fileURLWithPath: path), stale: false)
            },
            start: { _ in true },
            stop: { _ in }
        )
        #endif
    }
}

/// Validates and activates security-scoped access for local file paths under
/// user-authorized directories. Rejects root grants, symlink escapes, and
/// sensitive credential paths.
public final class AuthorizedFolderAccess: Sendable {
    private let operations: BookmarkOperations

    public init(operations: BookmarkOperations = .native) {
        self.operations = operations
    }

    public static func canonical(_ url: URL) -> URL {
        url.standardizedFileURL.resolvingSymlinksInPath()
    }

    // CLI paths refer to the account's home, even in a sandboxed host.
    private static let userHome: String = {
        #if os(macOS)
        if let directory = getpwuid(getuid())?.pointee.pw_dir,
           let path = String(validatingCString: directory), path.hasPrefix("/") {
            return path
        }
        #endif
        return NSHomeDirectory()
    }()

    static func expandHome(_ path: String) -> String {
        guard path == "~" || path.hasPrefix("~/") else { return path }
        return userHome + path.dropFirst()
    }

    public func makeFolderRecord(for chosenURL: URL) throws -> AutomationAuthorizedFolder {
        let started = operations.start(chosenURL)
        defer { if started { operations.stop(chosenURL) } }
        let canonicalFolder = Self.canonical(chosenURL)
        guard canonicalFolder.isFileURL, canonicalFolder.path != "/" else {
            throw AutomationError(.invalidArgument, L10n.tr("不支持将系统根目录设为授权目录，请选择具体工作文件夹。"))
        }
        let bookmark = try operations.create(chosenURL)
        return AutomationAuthorizedFolder(
            path: canonicalFolder.path,
            displayName: chosenURL.lastPathComponent,
            bookmarkData: bookmark
        )
    }

    /// Acquires read access to `rawPath` using the longest matching authorized
    /// folder bookmark. Rejects symlink escapes and sensitive paths.
    public func acquireReadLease(
        for rawPath: String,
        folders: [AutomationAuthorizedFolder]
    ) throws -> AuthorizedFileLease {
        let trimmed = rawPath.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            throw AutomationError(.invalidArgument, L10n.tr("文件路径不能为空。"))
        }

        let expanded = Self.expandHome(trimmed)
        guard expanded.hasPrefix("/") else {
            throw AutomationError(.invalidArgument, L10n.tr("请提供绝对文件路径：\(rawPath)"))
        }

        if let reason = SensitivePathGuard.blockedReason(for: expanded) {
            throw AutomationError(.sensitivePathBlocked, reason)
        }

        let inputURL = URL(fileURLWithPath: expanded, isDirectory: false)
        // Sort longest path first so the most specific authorized folder wins.
        let orderedFolders = folders.sorted { $0.path.count > $1.path.count }

        for folder in orderedFolders {
            guard let resolved = try? operations.resolve(folder.bookmarkData),
                  operations.start(resolved.url) else { continue }
            var transferredToLease = false
            defer { if !transferredToLease { operations.stop(resolved.url) } }
            let resolvedFolder = Self.canonical(resolved.url)
            guard resolvedFolder.path != "/" else { continue }

            let folderPrefix = resolvedFolder.path.hasSuffix("/") ? resolvedFolder.path : resolvedFolder.path + "/"
            // Resolve symlinks only while the folder scope is active so macOS
            // sandbox permits stat/realpath inside the authorized folder.
            let canonicalFile = Self.canonical(inputURL)
            if canonicalFile.path.hasPrefix(folderPrefix) {
                if let reason = SensitivePathGuard.blockedReason(for: canonicalFile.path) {
                    throw AutomationError(.sensitivePathBlocked, reason)
                }
                let values = try? canonicalFile.resourceValues(forKeys: [.isRegularFileKey, .isDirectoryKey])
                guard values?.isRegularFile == true, values?.isDirectory != true else {
                    throw AutomationError(.invalidArgument, L10n.tr("文件不存在或不是普通文件：\(rawPath)"))
                }
                let stop = operations.stop
                let scopedURL = resolved.url
                transferredToLease = true
                return AuthorizedFileLease(
                    fileURL: canonicalFile,
                    filename: inputURL.lastPathComponent,
                    cleanup: { stop(scopedURL) }
                )
            }
        }

        throw AutomationError(
            .pathNotAuthorized,
            L10n.tr("文件不在 uPic 已授权目录中：“\(rawPath)”。请在“设置 → 集成 → AI 与 CLI”中添加对应文件夹，或改用 upic 命令行上传。")
        )
    }
}
