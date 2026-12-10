import Foundation
import Security

/// Persists local AI & CLI automation settings, bearer token, authorized folder
/// bookmarks, audit log, and the App Group live connection descriptor (`0600`).
public final class AutomationStore: @unchecked Sendable {
    public static let appGroupIdentifier = "group.svend.uPic"
    public static let maxAuditEntries = 100

    private let directory: URL
    private let connectionFileURL: URL?
    private let lock = NSLock()

    private var cachedConfiguration: AutomationConfiguration?
    private var cachedToken: String?
    private var cachedFolders: [AutomationAuthorizedFolder]?
    private var cachedAuditEntries: [AutomationAuditEntry]?

    public init(directory: URL, connectionFileURL: URL? = nil) {
        self.directory = directory
        self.connectionFileURL = connectionFileURL
    }

    public static func liveDefault() -> AutomationStore {
        let fm = FileManager.default
        let appSupport = fm.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? fm.temporaryDirectory
        let baseDir = appSupport.appendingPathComponent("uPic/Automation", isDirectory: true)
        let connectionURL = fm.containerURL(forSecurityApplicationGroupIdentifier: appGroupIdentifier)?
            .appendingPathComponent("Automation/connection.json")
        return AutomationStore(directory: baseDir, connectionFileURL: connectionURL)
    }

    // MARK: - Configuration

    public func configuration() -> AutomationConfiguration {
        lock.withLock {
            if let cachedConfiguration { return cachedConfiguration }
            let loaded: AutomationConfiguration = readJSON(from: configURL) ?? AutomationConfiguration()
            cachedConfiguration = loaded
            return loaded
        }
    }

    public func saveConfiguration(_ configuration: AutomationConfiguration) throws {
        try lock.withLock {
            try writeJSON(configuration, to: configURL, permissions: 0o600)
            cachedConfiguration = configuration
        }
    }

    // MARK: - Bearer Token

    public func bearerToken() -> String {
        lock.withLock {
            if let cachedToken, !cachedToken.isEmpty { return cachedToken }
            if let existing = try? String(contentsOf: tokenURL, encoding: .utf8)
                .trimmingCharacters(in: .whitespacesAndNewlines),
               !existing.isEmpty {
                cachedToken = existing
                return existing
            }
            let generated = Self.generateToken()
            try? writePrivateString(generated, to: tokenURL)
            cachedToken = generated
            return generated
        }
    }

    @discardableResult
    public func rotateBearerToken() throws -> String {
        try lock.withLock {
            let generated = Self.generateToken()
            try writePrivateString(generated, to: tokenURL)
            cachedToken = generated
            return generated
        }
    }

    public static func generateToken() -> String {
        var bytes = [UInt8](repeating: 0, count: 32)
        let status = SecRandomCopyBytes(kSecRandomDefault, bytes.count, &bytes)
        if status != errSecSuccess {
            for i in bytes.indices {
                bytes[i] = UInt8.random(in: 0...255)
            }
        }
        let hex = bytes.map { String(format: "%02x", $0) }.joined()
        return "upic_mcp_\(hex)"
    }

    /// Constant-time comparison preventing timing side-channel token leaks.
    public static func constantTimeEquals(_ lhs: String, _ rhs: String) -> Bool {
        let a = Array(lhs.utf8)
        let b = Array(rhs.utf8)
        let maxCount = max(a.count, b.count)
        var diff: UInt8 = a.count == b.count ? 0 : 1
        for index in 0..<maxCount {
            let byteA = index < a.count ? a[index] : 0
            let byteB = index < b.count ? b[index] : 0
            diff |= byteA ^ byteB
        }
        return diff == 0
    }

    // MARK: - Authorized Folders

    public func authorizedFolders() -> [AutomationAuthorizedFolder] {
        lock.withLock {
            if let cachedFolders { return cachedFolders }
            let loaded: [AutomationAuthorizedFolder] = readJSON(from: foldersURL) ?? []
            cachedFolders = loaded
            return loaded
        }
    }

    public func saveAuthorizedFolders(_ folders: [AutomationAuthorizedFolder]) throws {
        try lock.withLock {
            try writeJSON(folders, to: foldersURL, permissions: 0o600)
            cachedFolders = folders
        }
    }

    public func addAuthorizedFolder(_ folder: AutomationAuthorizedFolder) throws -> [AutomationAuthorizedFolder] {
        try lock.withLock {
            var current = cachedFolders ?? (readJSON(from: foldersURL) ?? [])
            current.removeAll { $0.path == folder.path }
            current.append(folder)
            current.sort { $0.path.localizedStandardCompare($1.path) == .orderedAscending }
            try writeJSON(current, to: foldersURL, permissions: 0o600)
            cachedFolders = current
            return current
        }
    }

    public func removeAuthorizedFolder(id: UUID) throws -> [AutomationAuthorizedFolder] {
        try lock.withLock {
            var current = cachedFolders ?? (readJSON(from: foldersURL) ?? [])
            current.removeAll { $0.id == id }
            try writeJSON(current, to: foldersURL, permissions: 0o600)
            cachedFolders = current
            return current
        }
    }

    // MARK: - Audit Log

    public func auditEntries() -> [AutomationAuditEntry] {
        lock.withLock {
            if let cachedAuditEntries { return cachedAuditEntries }
            let loaded: [AutomationAuditEntry] = readJSON(from: auditURL) ?? []
            cachedAuditEntries = loaded
            return loaded
        }
    }

    public func appendAuditEntry(_ entry: AutomationAuditEntry) {
        lock.withLock {
            var current = cachedAuditEntries ?? (readJSON(from: auditURL) ?? [])
            current.insert(entry, at: 0)
            if current.count > Self.maxAuditEntries {
                current = Array(current.prefix(Self.maxAuditEntries))
            }
            cachedAuditEntries = current
            try? writeJSON(current, to: auditURL, permissions: 0o600)
        }
    }

    public func clearAuditEntries() {
        lock.withLock {
            cachedAuditEntries = []
            try? writeJSON([AutomationAuditEntry](), to: auditURL, permissions: 0o600)
        }
    }

    // MARK: - Live App Group Connection Descriptor

    public func publishLiveConnection(port: UInt16, token: String) {
        guard let connectionFileURL else { return }
        let descriptor = AutomationConnectionInfo(
            enabled: true,
            host: "127.0.0.1",
            port: port,
            token: token
        )
        lock.withLock {
            try? writeJSON(descriptor, to: connectionFileURL, permissions: 0o600)
        }
    }

    public func clearLiveConnection(port: UInt16) {
        guard let connectionFileURL else { return }
        let descriptor = AutomationConnectionInfo(
            enabled: false,
            host: "127.0.0.1",
            port: port,
            token: nil
        )
        lock.withLock {
            try? writeJSON(descriptor, to: connectionFileURL, permissions: 0o600)
        }
    }

    // MARK: - Paths & Private Helpers

    private var configURL: URL { directory.appendingPathComponent("config.json") }
    private var tokenURL: URL { directory.appendingPathComponent("token.secret") }
    private var foldersURL: URL { directory.appendingPathComponent("authorized-folders.json") }
    private var auditURL: URL { directory.appendingPathComponent("audit-log.json") }

    private func ensureParentDirectory(for fileURL: URL) throws {
        let parent = fileURL.deletingLastPathComponent()
        try FileManager.default.createDirectory(
            at: parent,
            withIntermediateDirectories: true,
            attributes: [.posixPermissions: 0o700]
        )
    }

    private func readJSON<T: Decodable>(from url: URL) -> T? {
        guard let data = try? Data(contentsOf: url) else { return nil }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return try? decoder.decode(T.self, from: data)
    }

    private func writeJSON<T: Encodable>(_ value: T, to url: URL, permissions: Int) throws {
        try ensureParentDirectory(for: url)
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        let data = try encoder.encode(value)
        try data.write(to: url, options: .atomic)
        try FileManager.default.setAttributes([.posixPermissions: permissions], ofItemAtPath: url.path)
    }

    private func writePrivateString(_ value: String, to url: URL) throws {
        try ensureParentDirectory(for: url)
        try Data(value.utf8).write(to: url, options: .atomic)
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
    }
}
