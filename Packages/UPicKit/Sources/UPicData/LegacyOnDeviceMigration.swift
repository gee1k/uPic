import UPicLocalization
import Foundation
import SQLite3

/// Redacted summary of legacy uPic 1.x data detected on the current device.
/// Never contains credentials, URLs, or file paths.
public struct LegacyOnDeviceSummary: Equatable, Sendable, CustomStringConvertible, CustomDebugStringConvertible, CustomReflectable {
    public let importableDestinationCount: Int
    public let unsupportedHostCount: Int
    public let historyCount: Int
    public let diskBytes: Int64

    public init(importableDestinationCount: Int, unsupportedHostCount: Int, historyCount: Int, diskBytes: Int64 = 0) {
        self.importableDestinationCount = importableDestinationCount
        self.unsupportedHostCount = unsupportedHostCount
        self.historyCount = historyCount
        self.diskBytes = max(0, diskBytes)
    }

    public var hasImportableData: Bool { importableDestinationCount > 0 || historyCount > 0 }
    public var hasAnyUserData: Bool { hasImportableData || unsupportedHostCount > 0 }

    public var description: String {
        "LegacyOnDeviceSummary(destinations: \(importableDestinationCount), unsupportedHosts: \(unsupportedHostCount), history: \(historyCount), diskBytes: \(diskBytes))"
    }
    public var debugDescription: String { description }
    public var customMirror: Mirror { Mirror(self, children: ["summary": description]) }
}

public struct LegacyOnDeviceCleanupReport: Equatable, Sendable {
    public let removedFileCount: Int
    public let reclaimedBytes: Int64
    public let clearedUserDefaultsKeys: Bool

    public init(removedFileCount: Int, reclaimedBytes: Int64, clearedUserDefaultsKeys: Bool) {
        self.removedFileCount = removedFileCount
        self.reclaimedBytes = max(0, reclaimedBytes)
        self.clearedUserDefaultsKeys = clearedUserDefaultsKeys
    }
}

public enum LegacyOnDeviceReadError: Error, LocalizedError, Sendable {
    case notFound
    case database(Int32)
    case invalidData
    case cleanupFailed

    public var errorDescription: String? {
        switch self {
        case .notFound: L10n.tr("未在本机找到可读取的旧版 uPic 数据。")
        case .database: L10n.tr("无法读取本机旧版资料库，原数据未更改。")
        case .invalidData: L10n.tr("本机旧版数据包含无法识别的内容，原数据未更改。")
        case .cleanupFailed: L10n.tr("无法清理本机旧版数据，请稍后重试。")
        }
    }
}

/// Strictly read-only detection and preview for legacy uPic 1.x data left inside the app's
/// sandbox after an App Store in-place upgrade.
///
/// Verified legacy layouts:
/// - iOS 1.4.5: `Documents/uPic.db` (WCDBSwift SQLite WAL) containing `hostTable` and `historyTable`
///   with `createdDate` stored as Unix epoch `REAL` (`timeIntervalSince1970`).
/// - macOS 1.4.9: `UserDefaults.standard` key `uPic_hostItems` (`[String]` of `Host.serialize()` JSON)
///   plus `Caches/<bundleIdentifier>/uPic.db` containing `historyTable` (Unix epoch `REAL`).
///
/// Connections always open with `SQLITE_OPEN_READONLY` and never mutate, checkpoint, or delete 1.x data.
public enum LegacyOnDeviceMigration {
    public static let macOSHostItemsKey = "uPic_hostItems"
    public static let macOSDefaultHostIDKey = "uPic_DefaultHostId"
    private static let maxRows = 50_000

    /// Probes the current app sandbox for readable uPic 1.x data. Returns `nil` when none exists,
    /// when running in an isolated test environment, or when only an untouched factory-default SMMS stub exists.
    public static func detectCurrentDevice() -> LegacyOnDeviceSummary? {
        guard !isIsolatedTestEnvironment else { return nil }
        #if os(iOS)
        guard let databaseURL = defaultIOSDatabaseURL() else { return nil }
        return detectIOSDatabase(at: databaseURL)
        #elseif os(macOS)
        let hostItemStrings = UserDefaults.standard.array(forKey: macOSHostItemsKey) as? [String] ?? []
        return detectMacOSLocal(hostItemStrings: hostItemStrings, historyDatabaseURL: defaultMacOSHistoryDatabaseURL())
        #else
        return nil
        #endif
    }

    /// Reads the current device's legacy 1.x data into a reviewed `LegacyImportPreview` using the
    /// exact allowlist, redaction, and deterministic UUID pipeline of `LegacyMigration`.
    public static func previewCurrentDevice() throws -> LegacyImportPreview {
        guard !isIsolatedTestEnvironment else { throw LegacyOnDeviceReadError.notFound }
        #if os(iOS)
        guard let databaseURL = defaultIOSDatabaseURL() else { throw LegacyOnDeviceReadError.notFound }
        return try previewIOSDatabase(at: databaseURL)
        #elseif os(macOS)
        let hostItemStrings = UserDefaults.standard.array(forKey: macOSHostItemsKey) as? [String] ?? []
        return try previewMacOSLocal(hostItemStrings: hostItemStrings, historyDatabaseURL: defaultMacOSHistoryDatabaseURL())
        #else
        throw LegacyOnDeviceReadError.notFound
        #endif
    }

    /// Explicitly removes legacy uPic 1.x files (and legacy macOS UserDefaults host keys) on the
    /// current device ONLY when requested by the user. Never touches uPic 2.0 storage or Keychain items.
    public static func removeCurrentDeviceData() throws -> LegacyOnDeviceCleanupReport {
        guard !isIsolatedTestEnvironment else { throw LegacyOnDeviceReadError.notFound }
        #if os(iOS)
        guard let databaseURL = defaultIOSDatabaseURL() else { throw LegacyOnDeviceReadError.notFound }
        return try removeIOSDatabase(at: databaseURL)
        #elseif os(macOS)
        return try removeMacOSLocal(historyDatabaseURL: defaultMacOSHistoryDatabaseURL()) {
            let defaults = UserDefaults.standard
            let hadHostItems = defaults.object(forKey: macOSHostItemsKey) != nil
            let hadDefaultHost = defaults.object(forKey: macOSDefaultHostIDKey) != nil
            if hadHostItems { defaults.removeObject(forKey: macOSHostItemsKey) }
            if hadDefaultHost { defaults.removeObject(forKey: macOSDefaultHostIDKey) }
            return hadHostItems || hadDefaultHost
        }
        #else
        throw LegacyOnDeviceReadError.notFound
        #endif
    }

    /// Testable seam for iOS 1.x `Documents/uPic.db`.
    public static func detectIOSDatabase(at databaseURL: URL) -> LegacyOnDeviceSummary? {
        guard let payload = try? readIOSPayload(at: databaseURL) else { return nil }
        return summarize(hosts: payload.hosts, history: payload.history, diskBytes: legacyDatabaseDiskBytes(at: databaseURL))
    }

    /// Testable seam for iOS 1.x `Documents/uPic.db`.
    public static func previewIOSDatabase(at databaseURL: URL) throws -> LegacyImportPreview {
        let payload = try readIOSPayload(at: databaseURL)
        guard !payload.hosts.isEmpty || !payload.history.isEmpty else { throw LegacyOnDeviceReadError.notFound }
        return try LegacyMigration.preview(hosts: payload.hosts, history: payload.history, numericDateEpoch: .unix)
    }

    /// Testable seam for explicit user-confirmed removal of iOS 1.x `Documents/uPic.db` and its SQLite sidecars.
    public static func removeIOSDatabase(at databaseURL: URL) throws -> LegacyOnDeviceCleanupReport {
        let (removedFiles, reclaimedBytes) = try removeLegacyDatabaseFiles(at: databaseURL)
        return LegacyOnDeviceCleanupReport(removedFileCount: removedFiles, reclaimedBytes: reclaimedBytes, clearedUserDefaultsKeys: false)
    }

    /// Testable seam for macOS 1.x `UserDefaults` (`uPic_hostItems`) + `Caches/<bundleID>/uPic.db`.
    public static func detectMacOSLocal(hostItemStrings: [String], historyDatabaseURL: URL?) -> LegacyOnDeviceSummary? {
        guard let payload = try? readMacOSPayload(hostItemStrings: hostItemStrings, historyDatabaseURL: historyDatabaseURL, lenientDatabase: true) else {
            return nil
        }
        let diskBytes = historyDatabaseURL.map(legacyDatabaseDiskBytes(at:)) ?? 0
        return summarize(hosts: payload.hosts, history: payload.history, diskBytes: diskBytes)
    }

    /// Testable seam for macOS 1.x `UserDefaults` (`uPic_hostItems`) + `Caches/<bundleID>/uPic.db`.
    public static func previewMacOSLocal(hostItemStrings: [String], historyDatabaseURL: URL?) throws -> LegacyImportPreview {
        let payload = try readMacOSPayload(hostItemStrings: hostItemStrings, historyDatabaseURL: historyDatabaseURL, lenientDatabase: false)
        guard !payload.hosts.isEmpty || !payload.history.isEmpty else { throw LegacyOnDeviceReadError.notFound }
        let preview = try LegacyMigration.preview(hosts: payload.hosts, history: payload.history, numericDateEpoch: .unix)
        guard !payload.extraWarnings.isEmpty else { return preview }
        return LegacyImportPreview(
            destinations: preview.destinations,
            records: preview.records,
            warnings: preview.warnings + payload.extraWarnings,
            credentialCount: preview.credentialCount
        )
    }

    /// Testable seam for explicit user-confirmed removal of macOS 1.x history SQLite sidecars and UserDefaults host keys.
    public static func removeMacOSLocal(historyDatabaseURL: URL?, removeUserDefaultsKeys: () -> Bool) throws -> LegacyOnDeviceCleanupReport {
        let (removedFiles, reclaimedBytes): (Int, Int64)
        if let historyDatabaseURL {
            (removedFiles, reclaimedBytes) = try removeLegacyDatabaseFiles(at: historyDatabaseURL)
        } else {
            (removedFiles, reclaimedBytes) = (0, 0)
        }
        let clearedDefaults = removeUserDefaultsKeys()
        return LegacyOnDeviceCleanupReport(removedFileCount: removedFiles, reclaimedBytes: reclaimedBytes, clearedUserDefaultsKeys: clearedDefaults)
    }

    // MARK: - Default Sandbox Locations

    private static var isIsolatedTestEnvironment: Bool {
        let environment = ProcessInfo.processInfo.environment
        return environment["UPIC_TEST_STORAGE_NAME"] != nil
            || environment["UPIC_TEST_DATA_DIR"] != nil
            || environment["UPIC_LIVE_ICLOUD_TEST"] != nil
    }

    private static func defaultIOSDatabaseURL() -> URL? {
        FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first?
            .appendingPathComponent("uPic.db", isDirectory: false)
    }

    private static func defaultMacOSHistoryDatabaseURL() -> URL? {
        guard let caches = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first else { return nil }
        let bundleID = Bundle.main.bundleIdentifier ?? "com.svend.uPic.macos"
        return caches
            .appendingPathComponent(bundleID, isDirectory: true)
            .appendingPathComponent("uPic.db", isDirectory: false)
    }

    // MARK: - Payload Extraction

    private struct RawLegacyPayload {
        let hosts: [[String: Any]]
        let history: [[String: Any]]
        let extraWarnings: [String]

        init(hosts: [[String: Any]], history: [[String: Any]], extraWarnings: [String] = []) {
            self.hosts = hosts
            self.history = history
            self.extraWarnings = extraWarnings
        }
    }

    private static func readIOSPayload(at databaseURL: URL) throws -> RawLegacyPayload {
        guard isReadableRegularFile(databaseURL) else { throw LegacyOnDeviceReadError.notFound }
        let database = try ReadOnlyLegacySQLite(file: databaseURL)
        return try database.read(includeHosts: true, includeHistory: true, maxRows: maxRows)
    }

    private static func readMacOSPayload(hostItemStrings: [String], historyDatabaseURL: URL?, lenientDatabase: Bool) throws -> RawLegacyPayload {
        guard hostItemStrings.count <= maxRows else { throw LegacyImportError.tooLarge }
        var hosts: [[String: Any]] = []
        hosts.reserveCapacity(hostItemStrings.count)
        for item in hostItemStrings {
            guard let host = LegacyMigration.dictionary(item) else { continue }
            if LegacyMigration.isUntouchedDefaultSMMS(host) { continue }
            hosts.append(host)
        }

        var history: [[String: Any]] = []
        var extraWarnings: [String] = []
        if let historyDatabaseURL, isReadableRegularFile(historyDatabaseURL) {
            let remaining = max(0, maxRows - hosts.count)
            do {
                let database = try ReadOnlyLegacySQLite(file: historyDatabaseURL)
                let dbPayload = try database.read(includeHosts: false, includeHistory: true, maxRows: remaining)
                history = dbPayload.history
            } catch {
                if !lenientDatabase {
                    if hosts.isEmpty { throw error }
                    extraWarnings.append(L10n.tr("无法读取本机旧版历史资料库，原数据未更改。"))
                }
            }
        }
        guard hosts.count + history.count <= maxRows else { throw LegacyImportError.tooLarge }
        return RawLegacyPayload(hosts: hosts, history: history, extraWarnings: extraWarnings)
    }

    private static func summarize(hosts: [[String: Any]], history: [[String: Any]], diskBytes: Int64) -> LegacyOnDeviceSummary? {
        var importableDestinations = 0
        var unsupportedHosts = 0
        var seenHostIDs = Set<String>()
        for host in hosts {
            guard let id = LegacyMigration.string(host["id"]), !id.isEmpty,
                  let type = LegacyMigration.hostType(host["type"]) else {
                unsupportedHosts += 1
                continue
            }
            if LegacyMigration.isSupportedHostType(type) {
                guard seenHostIDs.insert(id).inserted else { continue }
                if LegacyMigration.dictionary(host["data"]) != nil {
                    importableDestinations += 1
                } else {
                    unsupportedHosts += 1
                }
            } else {
                unsupportedHosts += 1
            }
        }

        var validHistory = 0
        var seenHistoryKeys = Set<String>()
        for item in history {
            guard let url = item["url"] as? String, LegacyMigration.validWebURL(url),
                  let date = LegacyMigration.date(item["createdDate"], numericEpoch: .unix) else {
                continue
            }
            let identifier = LegacyMigration.string(item["identifier"]) ?? ""
            let key = "\(identifier):\(url):\(date.timeIntervalSince1970)"
            if seenHistoryKeys.insert(key).inserted {
                validHistory += 1
            }
        }

        let summary = LegacyOnDeviceSummary(
            importableDestinationCount: importableDestinations,
            unsupportedHostCount: unsupportedHosts,
            historyCount: validHistory,
            diskBytes: diskBytes
        )
        return summary.hasAnyUserData ? summary : nil
    }

    private static func legacyDatabaseArtifactURLs(for databaseURL: URL) -> [URL] {
        guard databaseURL.lastPathComponent == "uPic.db" else { return [] }
        return [
            databaseURL,
            URL(fileURLWithPath: databaseURL.path + "-wal", isDirectory: false),
            URL(fileURLWithPath: databaseURL.path + "-shm", isDirectory: false),
            URL(fileURLWithPath: databaseURL.path + "-journal", isDirectory: false)
        ]
    }

    private static func legacyDatabaseDiskBytes(at databaseURL: URL) -> Int64 {
        var total: Int64 = 0
        for file in legacyDatabaseArtifactURLs(for: databaseURL) {
            guard let values = try? file.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey]),
                  values.isRegularFile == true, values.isSymbolicLink != true,
                  let size = values.fileSize else { continue }
            total += Int64(max(0, size))
        }
        return total
    }

    private static func removeLegacyDatabaseFiles(at databaseURL: URL) throws -> (removedFiles: Int, reclaimedBytes: Int64) {
        let artifacts = legacyDatabaseArtifactURLs(for: databaseURL)
        guard !artifacts.isEmpty else { return (0, 0) }
        var removedCount = 0
        var reclaimed: Int64 = 0
        for file in artifacts {
            guard FileManager.default.fileExists(atPath: file.path) else { continue }
            guard let values = try? file.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey]),
                  values.isRegularFile == true, values.isSymbolicLink != true else {
                continue
            }
            let size = Int64(max(0, values.fileSize ?? 0))
            do {
                try FileManager.default.removeItem(at: file)
                removedCount += 1
                reclaimed += size
            } catch let error as CocoaError where error.code == .fileNoSuchFile {
                continue
            } catch {
                throw LegacyOnDeviceReadError.cleanupFailed
            }
        }
        return (removedCount, reclaimed)
    }

    private static func isReadableRegularFile(_ url: URL) -> Bool {
        guard FileManager.default.fileExists(atPath: url.path) else { return false }
        return (try? url.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true
    }

    // MARK: - Read-Only SQLite Reader

    private final class ReadOnlyLegacySQLite {
        private let connection: OpaquePointer

        init(file: URL) throws {
            var opened: OpaquePointer?
            let status = sqlite3_open_v2(file.path, &opened, SQLITE_OPEN_READONLY | SQLITE_OPEN_FULLMUTEX, nil)
            guard status == SQLITE_OK, let opened else {
                if let opened { sqlite3_close(opened) }
                throw LegacyOnDeviceReadError.database(status)
            }
            connection = opened
            sqlite3_busy_timeout(connection, 5_000)
        }

        deinit { sqlite3_close(connection) }

        func read(includeHosts: Bool, includeHistory: Bool, maxRows: Int) throws -> RawLegacyPayload {
            try execute("BEGIN DEFERRED")
            defer { _ = sqlite3_exec(connection, "ROLLBACK", nil, nil, nil) }

            let tables = try existingTables()
            var hosts: [[String: Any]] = []
            if includeHosts, tables.contains("hostTable") {
                hosts = try readHosts(limit: maxRows)
            }

            var history: [[String: Any]] = []
            if includeHistory, tables.contains("historyTable") {
                let remaining = max(0, maxRows - hosts.count)
                history = try readHistory(limit: remaining)
            }

            return RawLegacyPayload(hosts: hosts, history: history)
        }

        private func existingTables() throws -> Set<String> {
            try statement("SELECT name FROM sqlite_master WHERE type = 'table' AND name IN ('hostTable', 'historyTable')") { query in
                var names = Set<String>()
                while true {
                    let status = sqlite3_step(query)
                    if status == SQLITE_DONE { break }
                    guard status == SQLITE_ROW else { throw LegacyOnDeviceReadError.database(status) }
                    if let name = text(query, column: 0) { names.insert(name) }
                }
                return names
            }
        }

        private func tableColumns(_ table: String) throws -> Set<String> {
            // Table names are fixed internal literals ("hostTable" / "historyTable"), never external input.
            try statement("PRAGMA table_info(\(table))") { query in
                var columns = Set<String>()
                while true {
                    let status = sqlite3_step(query)
                    if status == SQLITE_DONE { break }
                    guard status == SQLITE_ROW else { throw LegacyOnDeviceReadError.database(status) }
                    if let name = text(query, column: 1) { columns.insert(name) }
                }
                return columns
            }
        }

        private func readHosts(limit: Int) throws -> [[String: Any]] {
            let columns = try tableColumns("hostTable")
            guard columns.contains("id"), columns.contains("type") else { return [] }
            let nameExpr = columns.contains("name") ? "name" : "NULL"
            let dataExpr = columns.contains("data") ? "data" : "NULL"
            let sql = "SELECT id, \(nameExpr), type, \(dataExpr) FROM hostTable LIMIT \(limit + 1)"

            return try statement(sql) { query in
                var rows: [[String: Any]] = []
                var rawCount = 0
                while true {
                    let status = sqlite3_step(query)
                    if status == SQLITE_DONE { break }
                    guard status == SQLITE_ROW else { throw LegacyOnDeviceReadError.database(status) }
                    rawCount += 1
                    if rawCount > limit { throw LegacyImportError.tooLarge }

                    var host: [String: Any] = [:]
                    if let id = textOrNumber(query, column: 0) { host["id"] = id }
                    if let name = text(query, column: 1), !name.isEmpty { host["name"] = name }
                    if let type = textOrNumber(query, column: 2) { host["type"] = type }
                    if let data = text(query, column: 3) { host["data"] = data }
                    if LegacyMigration.isUntouchedDefaultSMMS(host) { continue }
                    rows.append(host)
                }
                return rows
            }
        }

        private func readHistory(limit: Int) throws -> [[String: Any]] {
            let columns = try tableColumns("historyTable")
            guard columns.contains("url"), columns.contains("createdDate") else { return [] }

            let idExpr = columns.contains("identifier") ? "identifier" : "rowid"
            let sizeExpr = columns.contains("size") ? "size" : "0"
            let filenameExpr = columns.contains("originalFilename") ? "originalFilename" : "NULL"
            let hostExpr = columns.contains("host") ? "host" : "NULL"
            let sql = """
            SELECT \(idExpr), url, createdDate, \(sizeExpr), \(filenameExpr), \(hostExpr)
            FROM historyTable
            ORDER BY createdDate DESC, \(idExpr) DESC
            LIMIT \(limit + 1)
            """

            return try statement(sql) { query in
                var rows: [[String: Any]] = []
                while true {
                    let status = sqlite3_step(query)
                    if status == SQLITE_DONE { break }
                    guard status == SQLITE_ROW else { throw LegacyOnDeviceReadError.database(status) }
                    if rows.count >= limit { throw LegacyImportError.tooLarge }

                    var item: [String: Any] = [:]
                    if let identifier = textOrNumber(query, column: 0) { item["identifier"] = identifier }
                    if let url = text(query, column: 1) { item["url"] = url }
                    if let createdDate = dateValue(query, column: 2) { item["createdDate"] = createdDate }
                    if sqlite3_column_type(query, 3) != SQLITE_NULL {
                        item["size"] = NSNumber(value: sqlite3_column_int64(query, 3))
                    }
                    if let originalFilename = text(query, column: 4), !originalFilename.isEmpty {
                        item["originalFilename"] = originalFilename
                    }
                    if let host = textOrNumber(query, column: 5) {
                        item["host"] = host
                    }
                    rows.append(item)
                }
                return rows
            }
        }

        private func text(_ query: OpaquePointer, column: Int32) -> String? {
            guard sqlite3_column_type(query, column) != SQLITE_NULL,
                  let pointer = sqlite3_column_text(query, column) else { return nil }
            return String(cString: pointer)
        }

        private func textOrNumber(_ query: OpaquePointer, column: Int32) -> Any? {
            switch sqlite3_column_type(query, column) {
            case SQLITE_TEXT:
                guard let pointer = sqlite3_column_text(query, column) else { return nil }
                return String(cString: pointer)
            case SQLITE_INTEGER:
                return NSNumber(value: sqlite3_column_int64(query, column))
            case SQLITE_FLOAT:
                return NSNumber(value: sqlite3_column_double(query, column))
            default:
                return nil
            }
        }

        private func dateValue(_ query: OpaquePointer, column: Int32) -> Any? {
            switch sqlite3_column_type(query, column) {
            case SQLITE_FLOAT:
                return NSNumber(value: sqlite3_column_double(query, column))
            case SQLITE_INTEGER:
                return NSNumber(value: sqlite3_column_int64(query, column))
            case SQLITE_TEXT:
                guard let pointer = sqlite3_column_text(query, column) else { return nil }
                return String(cString: pointer)
            default:
                return nil
            }
        }

        private func statement<T>(_ sql: String, _ body: (OpaquePointer) throws -> T) throws -> T {
            var prepared: OpaquePointer?
            let status = sqlite3_prepare_v2(connection, sql, -1, &prepared, nil)
            guard status == SQLITE_OK, let prepared else { throw LegacyOnDeviceReadError.database(status) }
            defer { sqlite3_finalize(prepared) }
            return try body(prepared)
        }

        private func execute(_ sql: String) throws {
            let status = sqlite3_exec(connection, sql, nil, nil, nil)
            guard status == SQLITE_OK else { throw LegacyOnDeviceReadError.database(status) }
        }
    }
}
