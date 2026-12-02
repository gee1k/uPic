import UPicLocalization
import Foundation
import CryptoKit
import SQLite3
import UPicDomain

public struct LegacyLibraryImport: Sendable {
    public let snapshot: LibrarySnapshot
    public let accountID: String?
    public let localStorageID: UUID
    /// Includes missing credentials in captured job destinations, which can refer
    /// to an older version than the current destination with the same identifier.
    public let missingCredentialDestinationIDs: Set<UUID>
    public let missingCurrentDestinationIDs: Set<UUID>
    /// Job identifiers, not the identifiers of their captured destinations.
    public let missingJobIDs: Set<UUID>
}

public enum LegacyLibraryReadError: Error, LocalizedError, Sendable {
    case database(Int32)
    case unsupportedSchema(Int)
    case invalidData

    public var errorDescription: String? {
        switch self {
        case .database: L10n.tr("无法读取旧资料库，原数据未更改。")
        case .unsupportedSchema: L10n.tr("旧资料库的版本暂不支持迁移，原数据未更改。")
        case .invalidData: L10n.tr("旧资料库包含无法识别的数据，原数据未更改。")
        }
    }
}

/// One-time input to the native persistence migration. Never opens a writable
/// connection, upgrades a schema, checkpoints a WAL, or deletes the source.
public enum LegacyLibraryReader {
    public static func read(directory: URL, vault: CredentialVault) throws -> LegacyLibraryImport? {
        try read(directory: directory, loadCredentials: vault.load(id:))
    }

    /// Archived accounts are imported only when explicitly selected. They must
    /// never be combined with the active account just because their files exist.
    public static func readAccountArchive(directory: URL, accountID: String, vault: CredentialVault) throws -> LegacyLibraryImport? {
        try readAccountArchive(directory: directory, accountID: accountID, loadCredentials: vault.load(id:))
    }

    // The lookup seam lets migration tests use synthetic credentials without
    // accessing either the user's Keychain or a CloudKit account.
    static func read(directory: URL, loadCredentials: (UUID) throws -> [String: String]?) throws -> LegacyLibraryImport? {
        let file = directory.appendingPathComponent("library.sqlite")
        guard FileManager.default.fileExists(atPath: file.path) else { return nil }
        let database = try ReadOnlyDatabase(file: file)
        let legacy = try database.read()
        return try legacy.importing(loadCredentials: loadCredentials)
    }

    static func readAccountArchive(directory: URL, accountID: String,
                                   loadCredentials: (UUID) throws -> [String: String]?) throws -> LegacyLibraryImport? {
        // This hash is the old archive filename convention, not data encryption.
        let name = SHA256.hash(data: Data(accountID.utf8)).map { String(format: "%02x", $0) }.joined()
        let file = directory.appendingPathComponent("Accounts/\(name).json")
        guard FileManager.default.fileExists(atPath: file.path) else { return nil }
        let legacy = try decode(LegacyLibrary.self, from: Data(contentsOf: file))
        guard legacy.accountID == accountID else { throw LegacyLibraryReadError.invalidData }
        return try legacy.importing(loadCredentials: loadCredentials)
    }

    private static func decode<T: Decodable>(_ type: T.Type, from data: Data) throws -> T {
        do { return try JSONDecoder().decode(type, from: data) }
        catch { throw LegacyLibraryReadError.invalidData }
    }

    private struct LegacyDestination: Decodable {
        var value: Destination
        let credentialID: UUID?
        private enum CodingKeys: String, CodingKey { case credentialID }
        init(from decoder: any Decoder) throws {
            value = try Destination(from: decoder)
            credentialID = try decoder.container(keyedBy: CodingKeys.self).decodeIfPresent(UUID.self, forKey: .credentialID)
        }
    }

    private struct LegacyJob: Decodable {
        var value: UploadJob
        let destination: LegacyDestination
        private enum CodingKeys: String, CodingKey { case destination }
        init(from decoder: any Decoder) throws {
            value = try UploadJob(from: decoder)
            destination = try decoder.container(keyedBy: CodingKeys.self).decode(LegacyDestination.self, forKey: .destination)
        }
    }

    private struct LegacySnapshot: Decodable {
        var destinations: [LegacyDestination]
        var records: [UploadRecord]
        var jobs: [LegacyJob]
        var preferences: AppPreferences
    }

    private struct LegacyMetadata: Decodable {
        let schemaVersion: Int
        let localStorageID: UUID
        let accountID: String?
    }

    private struct LegacyLibrary: Decodable {
        let schemaVersion: Int
        let localStorageID: UUID
        let accountID: String?
        var snapshot: LegacySnapshot

        func importing(loadCredentials: (UUID) throws -> [String: String]?) throws -> LegacyLibraryImport {
            guard schemaVersion == 1 else { throw LegacyLibraryReadError.unsupportedSchema(schemaVersion) }
            var cached: [UUID: [String: String]] = [:]
            var unavailable: Set<UUID> = []
            var missingDestinations: Set<UUID> = []
            var missingCurrentDestinations: Set<UUID> = []
            var missingJobs: Set<UUID> = []
            func destination(_ legacy: LegacyDestination) throws -> (value: Destination, missingCredentials: Bool) {
                var result = legacy.value
                guard let id = legacy.credentialID else { return (result, false) }
                if cached[id] == nil && !unavailable.contains(id) {
                    if let values = try loadCredentials(id) { cached[id] = values }
                    else { unavailable.insert(id) }
                }
                if let values = cached[id] {
                    result.configuration.merge(values) { _, secret in secret }
                    return (result, false)
                }
                return (result, true)
            }
            let destinations = try snapshot.destinations.map { legacy in
                let result = try destination(legacy)
                if result.missingCredentials {
                    missingCurrentDestinations.insert(result.value.id)
                    missingDestinations.insert(result.value.id)
                }
                return result.value
            }
            let jobs = try snapshot.jobs.map { legacy in
                var job = legacy.value
                let result = try destination(legacy.destination)
                job.destination = result.value
                if result.missingCredentials {
                    missingJobs.insert(job.id)
                    missingDestinations.insert(job.destination.id)
                }
                return job
            }
            return LegacyLibraryImport(snapshot: LibrarySnapshot(destinations: destinations, records: snapshot.records,
                jobs: jobs, preferences: snapshot.preferences), accountID: accountID, localStorageID: localStorageID,
                missingCredentialDestinationIDs: missingDestinations,
                missingCurrentDestinationIDs: missingCurrentDestinations, missingJobIDs: missingJobs)
        }
    }

    private final class ReadOnlyDatabase {
        private let connection: OpaquePointer
        init(file: URL) throws {
            var opened: OpaquePointer?
            let status = sqlite3_open_v2(file.path, &opened, SQLITE_OPEN_READONLY | SQLITE_OPEN_FULLMUTEX, nil)
            guard status == SQLITE_OK, let opened else {
                if let opened { sqlite3_close(opened) }
                throw LegacyLibraryReadError.database(status)
            }
            connection = opened
            sqlite3_busy_timeout(connection, 10_000)
        }
        deinit { sqlite3_close(connection) }

        func read() throws -> LegacyLibrary {
            try execute("BEGIN DEFERRED")
            defer { try? execute("ROLLBACK") }
            let version = try integer("PRAGMA user_version")
            if version == 2 { return try readRows() }
            guard version == 0 || version == 1 else { throw LegacyLibraryReadError.unsupportedSchema(Int(version)) }
            return try statement("SELECT payload FROM library_state WHERE id = 1") { query in
                guard sqlite3_step(query) == SQLITE_ROW, let bytes = blob(query, column: 0) else {
                    throw LegacyLibraryReadError.invalidData
                }
                return try decode(LegacyLibrary.self, from: bytes)
            }
        }

        private func readRows() throws -> LegacyLibrary {
            var metadata: LegacyMetadata?
            var preferences: AppPreferences?
            var destinations: [LegacyDestination] = []
            var records: [UploadRecord] = []
            var jobs: [LegacyJob] = []
            try statement("SELECT kind, key, payload FROM library_rows WHERE kind BETWEEN 0 AND 4 AND payload IS NOT NULL ORDER BY kind, key") { query in
                while true {
                    let status = sqlite3_step(query)
                    if status == SQLITE_DONE { break }
                    guard status == SQLITE_ROW, let keyBytes = sqlite3_column_text(query, 1), let data = blob(query, column: 2) else {
                        throw LegacyLibraryReadError.database(status)
                    }
                    let key = String(cString: keyBytes)
                    switch sqlite3_column_int(query, 0) {
                    case 0:
                        guard key.isEmpty, metadata == nil else { throw LegacyLibraryReadError.invalidData }
                        metadata = try decode(LegacyMetadata.self, from: data)
                    case 1:
                        let value = try decode(LegacyDestination.self, from: data)
                        guard UUID(uuidString: key) == value.value.id else { throw LegacyLibraryReadError.invalidData }
                        destinations.append(value)
                    case 2:
                        let value = try decode(UploadRecord.self, from: data)
                        guard UUID(uuidString: key) == value.id else { throw LegacyLibraryReadError.invalidData }
                        records.append(value)
                    case 3:
                        let value = try decode(LegacyJob.self, from: data)
                        guard UUID(uuidString: key) == value.value.id else { throw LegacyLibraryReadError.invalidData }
                        jobs.append(value)
                    case 4:
                        guard key.isEmpty, preferences == nil else { throw LegacyLibraryReadError.invalidData }
                        preferences = try decode(AppPreferences.self, from: data)
                    default: throw LegacyLibraryReadError.invalidData
                    }
                }
            }
            guard let metadata, let preferences else { throw LegacyLibraryReadError.invalidData }
            return LegacyLibrary(schemaVersion: metadata.schemaVersion, localStorageID: metadata.localStorageID,
                accountID: metadata.accountID, snapshot: LegacySnapshot(destinations: destinations, records: records,
                                                                      jobs: jobs, preferences: preferences))
        }

        private func blob(_ query: OpaquePointer, column: Int32) -> Data? {
            guard sqlite3_column_type(query, column) == SQLITE_BLOB else { return nil }
            let count = Int(sqlite3_column_bytes(query, column))
            guard let bytes = sqlite3_column_blob(query, column) else { return count == 0 ? Data() : nil }
            return Data(bytes: bytes, count: count)
        }
        private func integer(_ sql: String) throws -> Int64 {
            try statement(sql) { query in
                let result = sqlite3_step(query)
                guard result == SQLITE_ROW else { throw LegacyLibraryReadError.database(result) }
                return sqlite3_column_int64(query, 0)
            }
        }
        private func statement<T>(_ sql: String, _ body: (OpaquePointer) throws -> T) throws -> T {
            var prepared: OpaquePointer?
            let status = sqlite3_prepare_v2(connection, sql, -1, &prepared, nil)
            guard status == SQLITE_OK, let prepared else { throw LegacyLibraryReadError.database(status) }
            defer { sqlite3_finalize(prepared) }
            return try body(prepared)
        }
        private func execute(_ sql: String) throws {
            let status = sqlite3_exec(connection, sql, nil, nil, nil)
            guard status == SQLITE_OK else { throw LegacyLibraryReadError.database(status) }
        }
    }
}
