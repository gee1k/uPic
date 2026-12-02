import UPicLocalization
import CryptoKit
import Foundation
import SQLite3
import SwiftData
import Testing
import UPicDomain
@testable import UPicData

struct LibraryMigrationTests {
    private struct Fixture {
        let account = "migration-account-A"
        let storageID = UUID()
        let credentialID = UUID()
        let capturedCredentialID = UUID()
        let complete = Destination(name: "Complete", pluginID: "synthetic", configuration: ["token": "synthetic-complete"])
        let incomplete = Destination(name: "Unavailable", pluginID: "synthetic", configuration: ["endpoint": "https://example.test"])
        func state(needsCredentials: Bool = true) throws -> Data {
            var missing = try object(incomplete)
            if needsCredentials { missing["credentialID"] = credentialID.uuidString }
            let jobs = [complete, incomplete].map {
                UploadJob(destination: $0, pluginVersion: "1.0.0", filename: "photo.png", stagedFileName: "\($0.id).input", objectKey: "photo.png")
            }
            var captured = try object(incomplete)
            if needsCredentials { captured["credentialID"] = capturedCredentialID.uuidString }
            var missingJob = try object(jobs[1]); missingJob["destination"] = captured
            let record = UploadRecord(destinationID: incomplete.id, destinationName: incomplete.name, pluginID: incomplete.pluginID,
                filename: "photo.png", mimeType: "image/png", byteCount: 10, url: "https://example.test/photo.png")
            return try JSONSerialization.data(withJSONObject: ["schemaVersion": 1, "accountID": account,
                "localStorageID": storageID.uuidString, "snapshot": ["destinations": [try object(complete), missing],
                "jobs": [try object(jobs[0]), missingJob], "records": [try object(record)],
                "preferences": try object(AppPreferences(defaultDestinationID: incomplete.id))]], options: [.sortedKeys])
        }
        private func object<T: Encodable>(_ value: T) throws -> [String: Any] {
            try #require(JSONSerialization.jsonObject(with: JSONEncoder().encode(value)) as? [String: Any])
        }
    }

    private func directory() throws -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("UPicMigrationHardening-\(UUID())")
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }
    private func native(_ directory: URL) throws -> NativePersistence {
        try NativePersistence.open(directory: directory, cloudContainerIdentifier: nil, allowsCloudSync: true)
    }
    private func markerKeys(_ persistence: NativePersistence) throws -> Set<String> {
        try persistence.transaction { context, _ in Set(try context.fetch(FetchDescriptor<NativeMetadata>()).compactMap(\.key)) }
    }
    private func writeLegacy(_ bytes: Data?, to directory: URL, version: Int = 0) throws {
        var database: OpaquePointer?
        guard sqlite3_open(directory.appendingPathComponent("library.sqlite").path, &database) == SQLITE_OK, let database else {
            throw LegacyLibraryReadError.database(SQLITE_ERROR)
        }
        defer { sqlite3_close(database) }
        guard sqlite3_exec(database, "PRAGMA user_version = \(version)", nil, nil, nil) == SQLITE_OK else { throw LegacyLibraryReadError.database(SQLITE_ERROR) }
        guard let bytes else { return }
        guard sqlite3_exec(database, "CREATE TABLE library_state (id INTEGER PRIMARY KEY, payload BLOB NOT NULL)", nil, nil, nil) == SQLITE_OK else { throw LegacyLibraryReadError.database(SQLITE_ERROR) }
        var query: OpaquePointer?
        guard sqlite3_prepare_v2(database, "INSERT INTO library_state VALUES (1, ?)", -1, &query, nil) == SQLITE_OK, let query else { throw LegacyLibraryReadError.database(SQLITE_ERROR) }
        defer { sqlite3_finalize(query) }
        let bound = bytes.withUnsafeBytes { sqlite3_bind_blob64(query, 1, $0.baseAddress, UInt64($0.count), unsafeBitCast(-1, to: sqlite3_destructor_type.self)) }
        guard bound == SQLITE_OK, sqlite3_step(query) == SQLITE_DONE else { throw LegacyLibraryReadError.database(SQLITE_ERROR) }
    }

    @Test func missingCredentialsKeepSafeSubsetUsableAndNeverOverwriteCompleteNativeConfiguration() async throws {
        let directory = try directory(); defer { try? FileManager.default.removeItem(at: directory) }
        let fixture = Fixture(); try writeLegacy(fixture.state(), to: directory)
        let source = directory.appendingPathComponent("library.sqlite"), original = try Data(contentsOf: source)
        let store = try LibraryStore(directory: directory)
        let partial = try await store.snapshot()
        #expect(partial.destinations.map(\.id) == [fixture.complete.id])
        #expect(partial.jobs.map(\.destination.id) == [fixture.complete.id])
        #expect(partial.records.count == 1)
        #expect(partial.preferences.defaultDestinationID == nil)
        let persistence = try native(directory)
        #expect(try markerKeys(persistence) == ["legacy-sqlite-v2-ready"])
        #expect(await store.syncStatus().message?.contains(L10n.tr("部分旧目标或任务的访问凭据暂不可用，其余数据已迁入。原资料库仍保留；请在原设备打开新版 uPic，等待完整配置自动同步。")) == true)
        let share = try LibraryStore(directory: directory, allowsCloudSync: false)
        #expect(try await share.snapshot().destinations.count == 1)
        // A complete value arriving from another device must win over the old partial source.
        var completeRemote = fixture.incomplete; completeRemote.name = "Received from other device"
        completeRemote.configuration["token"] = "synthetic-remote"
        try await store.saveDestination(completeRemote)
        let savedRemote = try #require(try await store.snapshot().destinations.first { $0.id == fixture.incomplete.id })
        try await store.prepareAutomaticSync()
        #expect(try !markerKeys(persistence).contains("legacy-sqlite-v2"))
        let recovered = try await store.snapshot()
        #expect(recovered.destinations.first { $0.id == fixture.incomplete.id } == savedRemote)
        #expect(recovered.jobs.count == 1)
        // The old job still needs its own captured credential, even when the
        // current destination has arrived intact from another device.
        #expect(try LibraryStore.migrateLegacy(directory: directory, persistence: persistence) { _ in ["token": "synthetic-old"] } == 0)
        try await store.prepareAutomaticSync()
        #expect(try markerKeys(persistence).contains("legacy-sqlite-v2"))
        let final = try await store.snapshot()
        #expect(final.destinations.first { $0.id == fixture.incomplete.id } == savedRemote)
        #expect(final.jobs.count == 2)
        #expect(await store.syncStatus().message == nil)
        #expect(try Data(contentsOf: source) == original)
    }

    @Test func newAccountWithoutLegacyArchiveIsReadyForExtensionsAndKeepsAccountASeparate() async throws {
        let directory = try directory(); defer { try? FileManager.default.removeItem(at: directory) }
        let fixture = Fixture(); try writeLegacy(fixture.state(needsCredentials: false), to: directory)
        let store = try LibraryStore(directory: directory)
        let oldGeneration = try await store.accountGeneration()
        try await store.activateCloudAccount("migration-account-B")
        #expect(try await store.accountGeneration() != oldGeneration)
        #expect(try markerKeys(native(directory)).contains("legacy-sqlite-v2"))
        let share = try LibraryStore(directory: directory, allowsCloudSync: false)
        #expect(try await share.snapshot().destinations.isEmpty)
        try await store.activateCloudAccount(fixture.account)
        #expect(try await store.snapshot().destinations.count == 2)
    }

    @Test func firstAccountReevaluatesAnonymousMarkerAndImportsOnlyItsArchive() async throws {
        let directory = try directory(); defer { try? FileManager.default.removeItem(at: directory) }
        let fixture = Fixture(), archives = directory.appendingPathComponent("Accounts")
        try FileManager.default.createDirectory(at: archives, withIntermediateDirectories: true)
        let filename = SHA256.hash(data: Data(fixture.account.utf8)).map { String(format: "%02x", $0) }.joined() + ".json"
        let source = archives.appendingPathComponent(filename), bytes = try fixture.state(needsCredentials: false)
        try bytes.write(to: source)
        let store = try LibraryStore(directory: directory)
        #expect(try await store.snapshot().destinations.isEmpty)
        let anonymousGeneration = try await store.accountGeneration()
        try await store.activateCloudAccount(fixture.account)
        #expect(try await store.accountGeneration() != anonymousGeneration)
        #expect(try await store.snapshot().destinations.count == 2)
        #expect(try Data(contentsOf: source) == bytes)
    }

    @Test func migrationIdentityAdoptionRotatesGenerationAndRejectsStaleCallers() throws {
        let directory = try directory(); defer { try? FileManager.default.removeItem(at: directory) }
        let persistence = try native(directory), old = try persistence.withSelection { $0.generation }
        let current = try persistence.adoptLegacyIdentity(accountID: "migration-account-A", thumbnailID: UUID(), expectedGeneration: old)
        #expect(current != old)
        #expect(throws: LibraryError.accountChanged) {
            try persistence.adoptLegacyIdentity(accountID: "migration-account-B", thumbnailID: UUID(), expectedGeneration: old)
        }
        #expect(throws: LibraryError.accountChanged) { try persistence.transaction(expectedGeneration: old) { _, _ in () } }
    }

    @Test func accountChangingDuringCredentialReadCannotPublishOrMarkAnotherPartition() throws {
        let directory = try directory(); defer { try? FileManager.default.removeItem(at: directory) }
        let fixture = Fixture(); try writeLegacy(fixture.state(), to: directory)
        let persistence = try native(directory)
        #expect(throws: LibraryError.accountChanged) {
            try LibraryStore.migrateLegacy(directory: directory, persistence: persistence) { _ in
                try persistence.activateAccount("migration-account-B")
                return ["token": "synthetic-migrated"]
            }
        }
        #expect(try persistence.withSelection { $0.current.accountID } == "migration-account-B")
        #expect(try markerKeys(persistence).isEmpty)
        #expect(try persistence.transaction { context, _ in try context.fetchCount(FetchDescriptor<NativeDestination>()) } == 0)
    }

    @Test func inaccessibleCredentialIsRecoverableButStillDoesNotCompleteMigration() throws {
        let directory = try directory(); defer { try? FileManager.default.removeItem(at: directory) }
        try writeLegacy(Fixture().state(), to: directory)
        let persistence = try native(directory)
        let unresolved = try LibraryStore.migrateLegacy(directory: directory, persistence: persistence) { _ in throw CredentialError.invalidData }
        #expect(unresolved == 2)
        #expect(try markerKeys(persistence) == ["legacy-sqlite-v2-ready"])
    }

    @Test(arguments: [true, false]) func currentDestinationAndCapturedJobMigrateIndependently(currentMissing: Bool) async throws {
        let directory = try directory(); defer { try? FileManager.default.removeItem(at: directory) }
        let fixture = Fixture(); try writeLegacy(fixture.state(), to: directory)
        let persistence = try native(directory)
        let unresolved = try LibraryStore.migrateLegacy(directory: directory, persistence: persistence) { id in
            let available = currentMissing ? fixture.capturedCredentialID : fixture.credentialID
            return id == available ? ["token": "synthetic-available"] : nil
        }
        #expect(unresolved == 1)
        let extensionStore = try LibraryStore(directory: directory, allowsCloudSync: false)
        let values = try await extensionStore.snapshot()
        #expect(values.destinations.count == (currentMissing ? 1 : 2))
        #expect(values.jobs.count == (currentMissing ? 2 : 1))
        #expect(try !markerKeys(persistence).contains("legacy-sqlite-v2"))
    }

    @Test(arguments: [0, 99]) func unknownLegacySchemaPropagatesWithoutMarkingOrChangingSource(version: Int) throws {
        let directory = try directory(); defer { try? FileManager.default.removeItem(at: directory) }
        try writeLegacy(nil, to: directory, version: version)
        let file = directory.appendingPathComponent("library.sqlite"), before = try Data(contentsOf: file)
        #expect(throws: LegacyLibraryReadError.self) { try LibraryStore(directory: directory) }
        #expect(try Data(contentsOf: file) == before)
        #expect(try markerKeys(native(directory)).isEmpty)
    }
}
