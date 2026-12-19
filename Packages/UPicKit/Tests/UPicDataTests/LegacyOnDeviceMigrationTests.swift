import CryptoKit
import Foundation
import SQLite3
import Testing
@testable import UPicData

struct LegacyOnDeviceMigrationTests {
    @Test func readsIOSWCDBWALDatabaseStrictlyReadOnlyAndImportsIdempotently() async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("UPicLegacyIOS-\(UUID())", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let dbURL = dir.appendingPathComponent("uPic.db")
        try createSQLiteDatabase(at: dbURL, walMode: true, statements: [
            """
            CREATE TABLE historyTable(
                identifier INTEGER PRIMARY KEY,
                url TEXT,
                thumbnailData BLOB,
                createdDate REAL,
                size INTEGER,
                pixelWidth INTEGER,
                pixelHeight INTEGER,
                originalFilename TEXT
            );
            """,
            "CREATE TABLE hostTable(id TEXT PRIMARY KEY, name TEXT, type TEXT, data TEXT);",
            "CREATE TABLE configTable(identifier TEXT PRIMARY KEY, defaultHost TEXT);",
            "CREATE TABLE hostColorTable(hostId TEXT PRIMARY KEY, color TEXT);",
            // Factory-default untouched SMMS stub should be ignored cleanly.
            #"INSERT INTO hostTable(id, name, type, data) VALUES ('1700000001', 'SMMS', 'smms', '{}');"#,
            #"INSERT INTO hostTable(id, name, type, data) VALUES ('1700000002', 'Legacy S3', 's3', '{"region":"us-east-2","bucket":"demo-bucket","accessKey":"fixture-s3-ak","secretKey":"fixture-s3-sk","domain":"https://cdn.example.com","customize":false}');"#,
            #"INSERT INTO hostTable(id, name, type, data) VALUES ('1700000003', 'Legacy OSS', 'aliyun_oss', '{"region":"oss-cn-hangzhou","bucket":"oss-bucket","accessKey":"fixture-oss-ak","secretKey":"fixture-oss-sk","domain":"https://oss.example.com"}');"#,
            #"INSERT INTO hostTable(id, name, type, data) VALUES ('1700000004', 'Legacy COS', 'tencent_cos', '{"region":"ap-guangzhou","bucket":"cos-bucket","secretId":"fixture-cos-id","secretKey":"fixture-cos-sk","domain":"https://cos.example.com"}');"#,
            #"INSERT INTO hostTable(id, name, type, data) VALUES ('1700000005', 'Legacy Qiniu', 'qiniu_kodo', '{"region":"z0","bucket":"qiniu-bucket","accessKey":"fixture-qn-ak","secretKey":"fixture-qn-sk","domain":"https://qn.example.com"}');"#,
            #"INSERT INTO hostTable(id, name, type, data) VALUES ('1700000006', 'Legacy Imgur', 'imgur', '{"clientId":"fixture-imgur-client"}');"#,
            #"INSERT INTO hostTable(id, name, type, data) VALUES ('1700000007', 'Legacy GitHub', 'github', '{"owner":"demo","repo":"images","token":"fixture-gh-token"}');"#,
            #"INSERT INTO configTable(identifier, defaultHost) VALUES ('config_identifier', '1700000002');"#,
            #"INSERT INTO historyTable(identifier, url, thumbnailData, createdDate, size, pixelWidth, pixelHeight, originalFilename) VALUES (1, 'https://cdn.example.com/uPic/sunset.png', X'89504E470D0A1A0A', 1735689600.0, 245760, 1920, 1080, 'sunset.png');"#,
            #"INSERT INTO historyTable(identifier, url, thumbnailData, createdDate, size, pixelWidth, pixelHeight, originalFilename) VALUES (2, 'https://oss.example.com/docs/spec.pdf', NULL, 1740787200.5, 512000, 0, 0, 'spec.pdf');"#
        ])

        let walURL = URL(fileURLWithPath: dbURL.path + "-wal")
        let dbHashBefore = try sha256(of: dbURL)
        let walHashBefore = FileManager.default.fileExists(atPath: walURL.path) ? try sha256(of: walURL) : nil

        let summary = try #require(LegacyOnDeviceMigration.detectIOSDatabase(at: dbURL))
        #expect(summary.importableDestinationCount == 6)
        #expect(summary.unsupportedHostCount == 0)
        #expect(summary.historyCount == 2)
        #expect(summary.hasImportableData)
        #expect(!String(reflecting: summary).contains("fixture-"))

        let preview = try LegacyOnDeviceMigration.previewIOSDatabase(at: dbURL)
        #expect(preview.destinations.map(\.pluginID) == [
            "app.upic.s3", "app.upic.oss", "app.upic.cos", "app.upic.qiniu", "app.upic.imgur", "app.upic.github"
        ])
        #expect(preview.credentialCount == 6)
        #expect(preview.destinations[0].configuration["bucket"] == "demo-bucket")
        #expect(preview.destinations[1].configuration["region"] == "cn-hangzhou")
        #expect(preview.destinations[2].configuration["region"] == "ap-guangzhou")
        #expect(preview.destinations[2].configuration["bucket"] == "cos-bucket")
        #expect(preview.destinations[3].configuration["region"] == "z0")
        #expect(preview.destinations[5].configuration["token"] == "fixture-gh-token")
        #expect(preview.records.count == 2)
        #expect(preview.records.first?.filename == "spec.pdf")
        #expect(preview.records.first?.createdAt.timeIntervalSince1970 == 1_740_787_200.5)
        #expect(preview.records.last?.filename == "sunset.png")
        #expect(preview.records.last?.byteCount == 245_760)
        #expect(!preview.warnings.joined().contains("fixture-"))
        #expect(!String(reflecting: preview).contains("fixture-"))

        // Read-only invariant: legacy database and WAL bytes must be completely untouched.
        #expect(try sha256(of: dbURL) == dbHashBefore)
        if let walHashBefore {
            #expect(try sha256(of: walURL) == walHashBefore)
        }

        // Cross-source determinism: equivalent JSON import produces identical stable UUIDs.
        let equivalentJSON = try JSONSerialization.data(withJSONObject: [
            "hosts": [
                ["id": "1700000002", "name": "Legacy S3", "type": "s3", "data": ["region": "us-east-2", "accessKey": "fixture-s3-ak", "secretKey": "fixture-s3-sk", "domain": "https://cdn.example.com"]]
            ],
            "history": [
                ["identifier": 1, "url": "https://cdn.example.com/uPic/sunset.png", "createdDate": 1_735_689_600.0, "size": 245_760, "originalFilename": "sunset.png"]
            ]
        ])
        let jsonPreview = try LegacyMigration.preview(json: equivalentJSON, numericDateEpoch: .unix)
        #expect(jsonPreview.destinations.first?.id == preview.destinations.first?.id)
        #expect(jsonPreview.records.first?.id == preview.records.last?.id)

        // Idempotent import into LibraryStore.
        let storeDir = dir.appendingPathComponent("store", isDirectory: true)
        let store = try LibraryStore(directory: storeDir)
        let generation = try await store.accountGeneration()
        let first = try await store.importLegacy(preview, expectedGeneration: generation)
        #expect(first.destinations == 6)
        #expect(first.records == 2)
        #expect(first.skippedExisting == 0)

        let second = try await store.importLegacy(preview, expectedGeneration: generation)
        #expect(second.destinations == 0)
        #expect(second.records == 0)
        #expect(second.skippedExisting == 8)
    }

    @Test func ignoresUntouchedFactoryDefaultSMMSOnlyDatabase() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("UPicLegacyEmpty-\(UUID())", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let dbURL = dir.appendingPathComponent("uPic.db")
        try createSQLiteDatabase(at: dbURL, walMode: false, statements: [
            "CREATE TABLE hostTable(id TEXT PRIMARY KEY, name TEXT, type TEXT, data TEXT);",
            "CREATE TABLE historyTable(identifier INTEGER PRIMARY KEY, url TEXT, createdDate REAL, size INTEGER, originalFilename TEXT);",
            #"INSERT INTO hostTable(id, name, type, data) VALUES ('1700000001', 'SMMS', 'smms', '{}');"#
        ])

        #expect(LegacyOnDeviceMigration.detectIOSDatabase(at: dbURL) == nil)
        #expect(throws: LegacyOnDeviceReadError.self) {
            _ = try LegacyOnDeviceMigration.previewIOSDatabase(at: dbURL)
        }
    }

    @Test func readsMacOSUserDefaultsHostsIncludingLegacyIntegerTypesAndHistoryDB() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("UPicLegacyMac-\(UUID())", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let historyDB = dir.appendingPathComponent("uPic.db")
        try createSQLiteDatabase(at: historyDB, walMode: true, statements: [
            """
            CREATE TABLE historyTable(
                identifier INTEGER PRIMARY KEY,
                url TEXT,
                previewWidth REAL,
                previewHeight REAL,
                thumbnailData BLOB,
                createdDate REAL,
                size INTEGER,
                host TEXT,
                isImage INTEGER
            );
            """,
            #"INSERT INTO historyTable(identifier, url, previewWidth, previewHeight, createdDate, size, host, isImage) VALUES (10, 'https://cdn.example.com/shots/mac.png', 200, 120, 1730000000.0, 98765, 'mac-s3-1', 1);"#
        ])

        let hostStrings: [String] = [
            // Factory-default empty SMMS should be ignored.
            #"{"id":"default-smms","name":"SMMS","type":"smms","data":"{\"token\":\"\"}"}"#,
            // Legacy integer HostType 9 == s3.
            #"{"id":"mac-s3-1","name":"Mac S3","type":9,"data":"{\"region\":\"auto\",\"bucket\":\"r2\",\"accessKey\":\"fixture-ak\",\"secretKey\":\"fixture-sk\",\"domain\":\"https://cdn.example.com\"}"}"#,
            // Legacy integer HostType 10 == imgur.
            #"{"id":"mac-imgur-2","name":"Mac Imgur","type":10,"data":"{\"clientId\":\"fixture-client\"}"}"#,
            // Configured SMMS with real token should be reported as unsupported.
            #"{"id":"mac-smms-3","name":"My SMMS","type":1,"data":"{\"token\":\"fixture-smms-token\"}"}"#
        ]

        let summary = try #require(LegacyOnDeviceMigration.detectMacOSLocal(hostItemStrings: hostStrings, historyDatabaseURL: historyDB))
        #expect(summary.importableDestinationCount == 2)
        #expect(summary.unsupportedHostCount == 1)
        #expect(summary.historyCount == 1)

        let preview = try LegacyOnDeviceMigration.previewMacOSLocal(hostItemStrings: hostStrings, historyDatabaseURL: historyDB)
        #expect(preview.destinations.map(\.pluginID) == ["app.upic.s3", "app.upic.imgur"])
        #expect(preview.records.count == 1)
        let record = try #require(preview.records.first)
        #expect(record.destinationID == preview.destinations.first?.id)
        #expect(record.destinationName == "Mac S3")
        #expect(record.filename == "mac.png")
        #expect(record.createdAt.timeIntervalSince1970 == 1_730_000_000.0)
        #expect(!String(reflecting: preview).contains("fixture-"))
    }

    @Test func handlesMissingCorruptAndOlderSchemaDatabasesGracefully() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("UPicLegacyEdge-\(UUID())", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        // Missing path & directory path.
        let missing = dir.appendingPathComponent("missing.db")
        #expect(LegacyOnDeviceMigration.detectIOSDatabase(at: missing) == nil)
        #expect(LegacyOnDeviceMigration.detectIOSDatabase(at: dir) == nil)
        #expect(throws: LegacyOnDeviceReadError.self) {
            _ = try LegacyOnDeviceMigration.previewIOSDatabase(at: missing)
        }

        // Corrupt database file.
        let corrupt = dir.appendingPathComponent("corrupt.db")
        try Data("not a sqlite file".utf8).write(to: corrupt)
        #expect(LegacyOnDeviceMigration.detectIOSDatabase(at: corrupt) == nil)
        #expect(throws: LegacyOnDeviceReadError.self) {
            _ = try LegacyOnDeviceMigration.previewIOSDatabase(at: corrupt)
        }

        // macOS hosts still recover cleanly with a warning when Caches history DB is corrupt.
        let macHost = [#"{"id":"h1","name":"Imgur","type":"imgur","data":"{\"clientId\":\"fixture-c\"}"}"#]
        let macSummary = try #require(LegacyOnDeviceMigration.detectMacOSLocal(hostItemStrings: macHost, historyDatabaseURL: corrupt))
        #expect(macSummary.importableDestinationCount == 1)
        #expect(macSummary.historyCount == 0)
        let macPreview = try LegacyOnDeviceMigration.previewMacOSLocal(hostItemStrings: macHost, historyDatabaseURL: corrupt)
        #expect(macPreview.destinations.count == 1)
        #expect(!macPreview.warnings.isEmpty)

        // Older historyTable schema lacking originalFilename and host columns.
        let minimal = dir.appendingPathComponent("minimal.db")
        try createSQLiteDatabase(at: minimal, walMode: false, statements: [
            "CREATE TABLE historyTable(identifier INTEGER PRIMARY KEY, url TEXT, createdDate TEXT, size INTEGER);",
            #"INSERT INTO historyTable(identifier, url, createdDate, size) VALUES (1, 'https://example.com/archive.zip', '2024-06-01T12:00:00Z', 1024);"#
        ])
        let minimalPreview = try LegacyOnDeviceMigration.previewIOSDatabase(at: minimal)
        #expect(minimalPreview.records.count == 1)
        #expect(minimalPreview.records.first?.filename == "archive.zip")
        #expect(minimalPreview.records.first?.byteCount == 1024)
    }

    @Test func measuresDiskFootprintAndSafelyRemovesOnlyLegacyFilesAndKeys() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("UPicLegacyCleanup-\(UUID())", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let dbURL = dir.appendingPathComponent("uPic.db")
        try createSQLiteDatabase(at: dbURL, walMode: true, statements: [
            "CREATE TABLE hostTable(id TEXT PRIMARY KEY, name TEXT, type TEXT, data TEXT);",
            #"INSERT INTO hostTable(id, name, type, data) VALUES ('1', 'Imgur', 'imgur', '{"clientId":"fixture-c"}');"#
        ])
        // Sibling unrelated file must NEVER be deleted.
        let siblingURL = dir.appendingPathComponent("user-keep.txt")
        try Data("keep".utf8).write(to: siblingURL)

        let summary = try #require(LegacyOnDeviceMigration.detectIOSDatabase(at: dbURL))
        #expect(summary.diskBytes > 0)

        let report = try LegacyOnDeviceMigration.removeIOSDatabase(at: dbURL)
        #expect(report.removedFileCount >= 1)
        #expect(report.reclaimedBytes == summary.diskBytes)
        #expect(!report.clearedUserDefaultsKeys)
        #expect(!FileManager.default.fileExists(atPath: dbURL.path))
        #expect(!FileManager.default.fileExists(atPath: dbURL.path + "-wal"))
        #expect(!FileManager.default.fileExists(atPath: dbURL.path + "-shm"))
        #expect(FileManager.default.fileExists(atPath: siblingURL.path))
        #expect(LegacyOnDeviceMigration.detectIOSDatabase(at: dbURL) == nil)

        // Repeated cleanup is cleanly idempotent.
        let second = try LegacyOnDeviceMigration.removeIOSDatabase(at: dbURL)
        #expect(second.removedFileCount == 0)
        #expect(second.reclaimedBytes == 0)

        // Refuses to remove non-uPic.db filenames or symlinks.
        let symlinkTarget = dir.appendingPathComponent("target.db")
        try Data("precious".utf8).write(to: symlinkTarget)
        let symlinkDB = dir.appendingPathComponent("uPic.db")
        try FileManager.default.createSymbolicLink(at: symlinkDB, withDestinationURL: symlinkTarget)
        let symlinkReport = try LegacyOnDeviceMigration.removeIOSDatabase(at: symlinkDB)
        #expect(symlinkReport.removedFileCount == 0)
        #expect(FileManager.default.fileExists(atPath: symlinkTarget.path))
        try? FileManager.default.removeItem(at: symlinkDB)

        // macOS cleanup removes history DB and only the two legacy host UserDefaults keys.
        let suiteName = "UPicLegacyCleanupSuite-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suiteName))
        defer { defaults.removePersistentDomain(forName: suiteName) }
        defaults.set([#"{"id":"1","name":"Imgur","type":"imgur","data":"{\"clientId\":\"fixture-c\"}"}"#], forKey: LegacyOnDeviceMigration.macOSHostItemsKey)
        defaults.set("1", forKey: LegacyOnDeviceMigration.macOSDefaultHostIDKey)
        defaults.set("keep-me", forKey: "unrelatedKey")

        let macDB = dir.appendingPathComponent("uPic.db")
        try createSQLiteDatabase(at: macDB, walMode: false, statements: [
            "CREATE TABLE historyTable(identifier INTEGER PRIMARY KEY, url TEXT, createdDate REAL, size INTEGER);",
            #"INSERT INTO historyTable(identifier, url, createdDate, size) VALUES (1, 'https://example.com/a.png', 1735689600.0, 123);"#
        ])
        let macReport = try LegacyOnDeviceMigration.removeMacOSLocal(historyDatabaseURL: macDB) {
            let hadItems = defaults.object(forKey: LegacyOnDeviceMigration.macOSHostItemsKey) != nil
            let hadDefault = defaults.object(forKey: LegacyOnDeviceMigration.macOSDefaultHostIDKey) != nil
            defaults.removeObject(forKey: LegacyOnDeviceMigration.macOSHostItemsKey)
            defaults.removeObject(forKey: LegacyOnDeviceMigration.macOSDefaultHostIDKey)
            return hadItems || hadDefault
        }
        #expect(macReport.removedFileCount == 1)
        #expect(macReport.reclaimedBytes > 0)
        #expect(macReport.clearedUserDefaultsKeys)
        #expect(defaults.object(forKey: LegacyOnDeviceMigration.macOSHostItemsKey) == nil)
        #expect(defaults.object(forKey: LegacyOnDeviceMigration.macOSDefaultHostIDKey) == nil)
        #expect(defaults.string(forKey: "unrelatedKey") == "keep-me")
    }

    // MARK: - Helpers

    private func createSQLiteDatabase(at url: URL, walMode: Bool, statements: [String]) throws {
        var connection: OpaquePointer?
        #expect(sqlite3_open_v2(url.path, &connection, SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE, nil) == SQLITE_OK)
        defer { sqlite3_close(connection) }
        if walMode {
            #expect(sqlite3_exec(connection, "PRAGMA journal_mode=WAL; PRAGMA wal_autocheckpoint=0;", nil, nil, nil) == SQLITE_OK)
        }
        for sql in statements {
            let status = sqlite3_exec(connection, sql, nil, nil, nil)
            #expect(status == SQLITE_OK)
        }
    }

    private func sha256(of url: URL) throws -> String {
        let data = try Data(contentsOf: url)
        return SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }
}
