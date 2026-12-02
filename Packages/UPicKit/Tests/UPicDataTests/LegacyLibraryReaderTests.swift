import Foundation
import CryptoKit
import SQLite3
import Testing
import UPicDomain
@testable import UPicData

struct LegacyLibraryReaderTests {
    private struct Fixture {
        let accountID = "synthetic-legacy-account"
        let localStorageID = UUID()
        let currentCredentialID = UUID()
        let capturedCredentialID = UUID()
        let destination: Destination
        let record: UploadRecord
        let job: UploadJob
        let preferences: AppPreferences

        init() {
            let timestamp = Date(timeIntervalSince1970: 1_700_000_000)
            destination = Destination(name: "Preserved R2", pluginID: "app.upic.s3",
                configuration: ["endpoint": "https://account.example.test/bucket", "region": "auto", "accessKey": "obsolete-config-value"],
                imageOptions: .init(maximumDimension: 2048, jpegQuality: 0.8, convertHEICToJPEG: true, removeLocation: true),
                createdAt: timestamp, updatedAt: timestamp.addingTimeInterval(1), pluginSourceURL: "https://example.test/plugin.zip",
                configuredPluginVersion: "1.2.3")
            record = UploadRecord(destinationID: destination.id, destinationName: destination.name, pluginID: destination.pluginID,
                filename: "photo.png", mimeType: "image/png", byteCount: 1234, url: "https://images.example.test/photo.png",
                remoteID: "remote-object", thumbnailName: "kept.thumbnail", createdAt: timestamp, updatedAt: timestamp)
            var captured = destination
            captured.name = "Original R2 at admission"
            captured.configuration["endpoint"] = "https://old-account.example.test/old-bucket"
            captured.configuration.removeValue(forKey: "accessKey")
            job = UploadJob(batchID: UUID(), position: 7, destination: captured, pluginVersion: "1.0.0", filename: "pending.png",
                stagedFileName: "existing-file.png", objectKey: "original-object-key", state: .uncertain, progress: 0.4,
                errorMessage: "Existing diagnostic", resultURL: nil, createdAt: timestamp, updatedAt: timestamp,
                transferSessionID: "legacy-session")
            preferences = AppPreferences(defaultDestinationID: destination.id, outputFormat: .custom,
                outputTemplate: "{filename}: {url}", copyAfterUpload: false, thumbnailBudgetBytes: 987654, updatedAt: timestamp)
        }

        func credential(_ id: UUID) -> [String: String]? {
            if id == currentCredentialID { return ["accessKey": "synthetic-current-access", "secretKey": "synthetic-current-secret"] }
            if id == capturedCredentialID { return ["accessKey": "synthetic-old-access", "secretKey": "synthetic-old-secret"] }
            return nil
        }

        var metadata: [String: Any] { ["schemaVersion": 1, "localStorageID": localStorageID.uuidString, "accountID": accountID] }

        func destinationJSON() throws -> [String: Any] {
            var value = try object(destination)
            value["credentialID"] = currentCredentialID.uuidString
            return value
        }
        func jobJSON() throws -> [String: Any] {
            var value = try object(job)
            var captured = try object(job.destination)
            captured["credentialID"] = capturedCredentialID.uuidString
            value["destination"] = captured
            return value
        }
        func state() throws -> Data {
            var value = metadata
            value["snapshot"] = ["destinations": [try destinationJSON()], "records": [try object(record)],
                                 "jobs": [try jobJSON()], "preferences": try object(preferences)]
            // Deliberately includes old fields the one-time reader must not
            // attempt to reuse for the new system-managed cloud mirror.
            value["serverChangeToken"] = Data([1, 2, 3]).base64EncodedString()
            value["cloudCredentialVersions"] = ["destination.\(destination.id.uuidString.lowercased())": currentCredentialID.uuidString]
            return try JSONSerialization.data(withJSONObject: value, options: [.sortedKeys])
        }
        private func object<T: Encodable>(_ value: T) throws -> [String: Any] {
            try #require(try JSONSerialization.jsonObject(with: JSONEncoder().encode(value)) as? [String: Any])
        }
    }

    private func directory() throws -> URL {
        let value = FileManager.default.temporaryDirectory.appendingPathComponent("UPicLegacyReader-\(UUID())")
        try FileManager.default.createDirectory(at: value, withIntermediateDirectories: true)
        return value
    }
    private func database<T>(_ file: URL, body: (OpaquePointer) throws -> T) throws -> T {
        var opened: OpaquePointer?
        let status = sqlite3_open_v2(file.path, &opened, SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE, nil)
        guard status == SQLITE_OK, let opened else {
            if let opened { sqlite3_close(opened) }
            throw LegacyLibraryReadError.database(status)
        }
        defer { sqlite3_close(opened) }
        return try body(opened)
    }
    private func execute(_ sql: String, in database: OpaquePointer) throws {
        let status = sqlite3_exec(database, sql, nil, nil, nil)
        guard status == SQLITE_OK else { throw LegacyLibraryReadError.database(status) }
    }
    private func insert(_ data: Data, sql: String, in database: OpaquePointer) throws {
        var query: OpaquePointer?
        guard sqlite3_prepare_v2(database, sql, -1, &query, nil) == SQLITE_OK, let query else {
            throw LegacyLibraryReadError.database(SQLITE_ERROR)
        }
        defer { sqlite3_finalize(query) }
        let bound = data.withUnsafeBytes {
            sqlite3_bind_blob64(query, 1, $0.baseAddress, UInt64($0.count), unsafeBitCast(-1, to: sqlite3_destructor_type.self))
        }
        guard bound == SQLITE_OK else { throw LegacyLibraryReadError.database(bound) }
        let status = sqlite3_step(query)
        guard status == SQLITE_DONE else { throw LegacyLibraryReadError.database(status) }
    }
    private func createState(_ data: Data, in database: OpaquePointer) throws {
        try execute("CREATE TABLE library_state (id INTEGER PRIMARY KEY, payload BLOB NOT NULL)", in: database)
        try insert(data, sql: "INSERT INTO library_state VALUES (1, ?)", in: database)
    }
    private func createRows(_ fixture: Fixture, in database: OpaquePointer) throws {
        try execute("PRAGMA user_version = 2", in: database)
        try execute("CREATE TABLE library_rows (kind INTEGER NOT NULL, key TEXT NOT NULL, payload BLOB, revision INTEGER NOT NULL, PRIMARY KEY(kind, key)) WITHOUT ROWID", in: database)
        func row(_ kind: Int, _ key: String, _ value: Any) throws {
            try insert(JSONSerialization.data(withJSONObject: value),
                       sql: "INSERT INTO library_rows VALUES (\(kind), '\(key)', ?, 1)", in: database)
        }
        try row(0, "", fixture.metadata)
        try row(1, fixture.destination.id.uuidString.lowercased(), fixture.destinationJSON())
        try row(2, fixture.record.id.uuidString.lowercased(), JSONSerialization.jsonObject(with: JSONEncoder().encode(fixture.record)))
        try row(3, fixture.job.id.uuidString.lowercased(), fixture.jobJSON())
        try row(4, "", JSONSerialization.jsonObject(with: JSONEncoder().encode(fixture.preferences)))
        try execute("INSERT INTO library_rows VALUES (1, '\(UUID().uuidString.lowercased())', NULL, 2)", in: database)
        try execute("INSERT INTO library_rows VALUES (5, 'preferences', x'FF', 2)", in: database)
    }
    private func verify(_ result: LegacyLibraryImport, fixture: Fixture) throws {
        #expect(result.accountID == fixture.accountID)
        #expect(result.localStorageID == fixture.localStorageID)
        var expectedDestination = fixture.destination
        expectedDestination.configuration.merge(try #require(fixture.credential(fixture.currentCredentialID))) { _, secret in secret }
        #expect(result.snapshot.destinations == [expectedDestination])
        #expect(result.snapshot.records == [fixture.record])
        #expect(result.snapshot.preferences == fixture.preferences)
        var expectedJob = fixture.job
        expectedJob.destination.configuration.merge(try #require(fixture.credential(fixture.capturedCredentialID))) { _, secret in secret }
        #expect(result.snapshot.jobs == [expectedJob])
        #expect(result.missingCredentialDestinationIDs.isEmpty)
        #expect(result.missingCurrentDestinationIDs.isEmpty)
        #expect(result.missingJobIDs.isEmpty)
    }

    @Test func nonexistentDatabaseDoesNotCreateFilesOrReadCredentials() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("UPicAbsentLegacy-\(UUID())")
        let result = try LegacyLibraryReader.read(directory: directory) { _ in
            Issue.record("An absent database must not read Keychain")
            return nil
        }
        #expect(result == nil)
        #expect(!FileManager.default.fileExists(atPath: directory.path))
    }

    @Test func schemaOnePreservesFieldsAndRestoresEachJobsOwnCredentialVersion() throws {
        let directory = try directory(); defer { try? FileManager.default.removeItem(at: directory) }
        let file = directory.appendingPathComponent("library.sqlite")
        let fixture = Fixture()
        try database(file) { try createState(fixture.state(), in: $0) }
        let before = try Data(contentsOf: file)
        try FileManager.default.setAttributes([.posixPermissions: 0o444], ofItemAtPath: file.path)
        let result = try #require(try LegacyLibraryReader.read(directory: directory, loadCredentials: fixture.credential))
        try verify(result, fixture: fixture)
        #expect(try Data(contentsOf: file) == before)
        #expect(try FileManager.default.contentsOfDirectory(atPath: directory.path) == ["library.sqlite"])
    }

    @Test func schemaTwoReadsExistingRowsWithoutUpgradingOrChangingTheSource() throws {
        let directory = try directory(); defer { try? FileManager.default.removeItem(at: directory) }
        let file = directory.appendingPathComponent("library.sqlite")
        let fixture = Fixture()
        try database(file) { try createRows(fixture, in: $0) }
        let before = try Data(contentsOf: file)
        try FileManager.default.setAttributes([.posixPermissions: 0o444], ofItemAtPath: file.path)
        try verify(#require(try LegacyLibraryReader.read(directory: directory, loadCredentials: fixture.credential)), fixture: fixture)
        #expect(try Data(contentsOf: file) == before)
        #expect(try FileManager.default.contentsOfDirectory(atPath: directory.path) == ["library.sqlite"])
    }

    @Test func committedWALRowsAreIncludedWithoutCheckpointingTheSource() throws {
        let directory = try directory(); defer { try? FileManager.default.removeItem(at: directory) }
        let file = directory.appendingPathComponent("library.sqlite")
        let wal = directory.appendingPathComponent("library.sqlite-wal")
        let fixture = Fixture()
        try database(file) { writer in
            try execute("PRAGMA journal_mode = WAL", in: writer)
            try execute("PRAGMA wal_autocheckpoint = 0", in: writer)
            try createRows(fixture, in: writer)
            let databaseBefore = try Data(contentsOf: file), walBefore = try Data(contentsOf: wal)
            try verify(#require(try LegacyLibraryReader.read(directory: directory, loadCredentials: fixture.credential)), fixture: fixture)
            #expect(try Data(contentsOf: file) == databaseBefore)
            #expect(try Data(contentsOf: wal) == walBefore)
        }
    }

    @Test func missingOrInaccessibleCredentialsAreExplicitAndNeverInvented() throws {
        let directory = try directory(); defer { try? FileManager.default.removeItem(at: directory) }
        let fixture = Fixture()
        try database(directory.appendingPathComponent("library.sqlite")) { try createState(fixture.state(), in: $0) }
        let result = try #require(try LegacyLibraryReader.read(directory: directory) { _ in nil })
        #expect(result.missingCredentialDestinationIDs == [fixture.destination.id])
        #expect(result.missingCurrentDestinationIDs == [fixture.destination.id])
        #expect(result.missingJobIDs == [fixture.job.id])
        #expect(result.snapshot.destinations.first?.configuration == fixture.destination.configuration)
        #expect(result.snapshot.jobs.first?.destination.configuration == fixture.job.destination.configuration)
        #expect(throws: CredentialError.self) {
            try LegacyLibraryReader.read(directory: directory) { _ in throw CredentialError.invalidData }
        }
    }

    @Test func missingOldJobCredentialsDoNotMarkTheCurrentDestinationIncomplete() throws {
        let directory = try directory(); defer { try? FileManager.default.removeItem(at: directory) }
        let fixture = Fixture()
        try database(directory.appendingPathComponent("library.sqlite")) { try createState(fixture.state(), in: $0) }
        let result = try #require(try LegacyLibraryReader.read(directory: directory) { id in
            id == fixture.currentCredentialID ? fixture.credential(id) : nil
        })
        #expect(result.missingCurrentDestinationIDs.isEmpty)
        #expect(result.missingJobIDs == [fixture.job.id])
        #expect(result.missingCredentialDestinationIDs == [fixture.destination.id])
        #expect(result.snapshot.destinations.first?.configuration["secretKey"] == "synthetic-current-secret")
        #expect(result.snapshot.jobs.first?.destination.configuration == fixture.job.destination.configuration)
    }

    @Test func missingCurrentCredentialsDoNotMarkAnOlderCompleteJobIncomplete() throws {
        let directory = try directory(); defer { try? FileManager.default.removeItem(at: directory) }
        let fixture = Fixture()
        try database(directory.appendingPathComponent("library.sqlite")) { try createRows(fixture, in: $0) }
        let result = try #require(try LegacyLibraryReader.read(directory: directory) { id in
            id == fixture.capturedCredentialID ? fixture.credential(id) : nil
        })
        #expect(result.missingCurrentDestinationIDs == [fixture.destination.id])
        #expect(result.missingJobIDs.isEmpty)
        #expect(result.missingCredentialDestinationIDs == [fixture.destination.id])
        #expect(result.snapshot.destinations.first?.configuration == fixture.destination.configuration)
        #expect(result.snapshot.jobs.first?.destination.configuration["secretKey"] == "synthetic-old-secret")
    }

    @Test func accountArchiveRequiresExplicitSelectionAndMatchingIdentity() throws {
        let directory = try directory(); defer { try? FileManager.default.removeItem(at: directory) }
        let fixture = Fixture()
        let archives = directory.appendingPathComponent("Accounts")
        try FileManager.default.createDirectory(at: archives, withIntermediateDirectories: true)
        let hash = SHA256.hash(data: Data(fixture.accountID.utf8)).map { String(format: "%02x", $0) }.joined()
        let file = archives.appendingPathComponent(hash + ".json")
        let bytes = try fixture.state()
        try bytes.write(to: file)
        #expect(try LegacyLibraryReader.read(directory: directory, loadCredentials: fixture.credential) == nil)
        let result = try #require(try LegacyLibraryReader.readAccountArchive(directory: directory, accountID: fixture.accountID,
                                                                       loadCredentials: fixture.credential))
        try verify(result, fixture: fixture)
        #expect(try Data(contentsOf: file) == bytes)
        #expect(try LegacyLibraryReader.readAccountArchive(directory: directory, accountID: "different-account",
                                                         loadCredentials: fixture.credential) == nil)
        var mismatched = try #require(try JSONSerialization.jsonObject(with: bytes) as? [String: Any])
        mismatched["accountID"] = "different-account"
        try JSONSerialization.data(withJSONObject: mismatched).write(to: file)
        #expect(throws: LegacyLibraryReadError.self) {
            try LegacyLibraryReader.readAccountArchive(directory: directory, accountID: fixture.accountID,
                                                       loadCredentials: fixture.credential)
        }
    }

    @Test func unsupportedAndMalformedSourcesFailWithoutMutatingThem() throws {
        let directory = try directory(); defer { try? FileManager.default.removeItem(at: directory) }
        let file = directory.appendingPathComponent("library.sqlite")
        try database(file) { try execute("PRAGMA user_version = 99", in: $0) }
        let before = try Data(contentsOf: file)
        #expect(throws: LegacyLibraryReadError.self) { try LegacyLibraryReader.read(directory: directory) { _ in nil } }
        #expect(try Data(contentsOf: file) == before)
        try database(file) {
            try execute("PRAGMA user_version = 1", in: $0)
            try createState(Data("invalid JSON".utf8), in: $0)
        }
        let malformed = try Data(contentsOf: file)
        #expect(throws: LegacyLibraryReadError.self) { try LegacyLibraryReader.read(directory: directory) { _ in nil } }
        #expect(try Data(contentsOf: file) == malformed)
    }
}
