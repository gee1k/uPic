import Foundation
import Testing
@testable import UPicData

struct MigrationTests {
    @Test func acceptsVerifiedHostShapesWithCompleteConfiguration() throws {
        let oldConfig = ["region": "us-east-1", "bucket": "photos", "accessKey": "fixture-access",
                         "secretKey": "fixture-secret", "domain": "https://images.example.com", "saveKeyPath": "old/path"]
        let encodedConfig = String(decoding: try JSONSerialization.data(withJSONObject: oldConfig), as: UTF8.self)
        let hosts: [[String: Any]] = [
            ["id": "123", "name": "Storage", "type": "s3", "data": encodedConfig],
            ["id": "456", "name": "Imgur", "type": "imgur", "data": ["clientId": "fixture-client"]],
            ["id": "789", "name": "Unsupported", "type": "smms", "data": ["token": "fixture-token"]]
        ]
        let data = try JSONSerialization.data(withJSONObject: hosts)
        let preview = try LegacyMigration.preview(json: data)
        #expect(preview.destinations.map(\.pluginID) == ["app.upic.s3", "app.upic.imgur"])
        #expect(preview.credentialCount == 2)
        let storage = try #require(preview.destinations.first)
        #expect(storage.configuration["secretKey"] == "fixture-secret")
        #expect(storage.configuration["accessKey"] == "fixture-access")
        #expect(storage.configuration["endpoint"] == nil)
        #expect(storage.configuration["publicBaseURL"] == "https://images.example.com")
        #expect(preview.warnings.count >= 3)
        #expect(try LegacyMigration.preview(json: data).destinations.map(\.id) == preview.destinations.map(\.id))
        #expect(!preview.warnings.joined().contains("fixture-"))
        #expect(!String(reflecting: preview).contains("fixture-"))
    }

    @Test func migratesHTTPPublicDomainsAndValidS3ACLWhileWarningOnUnknownACL() throws {
        let s3Config = ["region": "us-east-1", "bucket": "photos", "accessKey": "ak",
                        "secretKey": "sk", "domain": "http://img.example.com:8080", "acl": "public-read"]
        let badACLConfig = ["region": "us-east-1", "bucket": "photos", "accessKey": "ak2",
                            "secretKey": "sk2", "domain": "http://cdn.example.com", "acl": "custom-acl"]
        let hosts: [[String: Any]] = [
            ["id": "1", "name": "S3 HTTP", "type": "s3", "data": s3Config],
            ["id": "2", "name": "S3 Unknown ACL", "type": "s3", "data": badACLConfig]
        ]
        let preview = try LegacyMigration.preview(json: try JSONSerialization.data(withJSONObject: hosts))
        #expect(preview.destinations.count == 2)
        #expect(preview.destinations[0].configuration["publicBaseURL"] == "http://img.example.com:8080")
        #expect(preview.destinations[0].configuration["acl"] == "public-read")
        #expect(preview.destinations[1].configuration["publicBaseURL"] == "http://cdn.example.com")
        #expect(preview.destinations[1].configuration["acl"] == nil)
        #expect(preview.warnings.count == 3)
        #expect(!preview.warnings.contains { $0.contains("1") && $0.contains("ACL") })
        #expect(preview.warnings.contains { $0.contains("2") && $0.contains("ACL") })
    }

    @Test func doesNotGuessNumericDateEpochOrAcceptCredentialURLs() throws {
        let rows: [[String: Any]] = [
            ["url": "https://example.com/photo.jpg", "createdDate": 1_700_000_000],
            ["url": "https://user:password@example.com/photo.jpg", "createdDate": "2020-01-01T00:00:00Z"]
        ]
        let data = try JSONSerialization.data(withJSONObject: ["history": rows])
        #expect(try LegacyMigration.preview(json: data).records.isEmpty)
        let explicit = try LegacyMigration.preview(json: data, numericDateEpoch: .unix)
        #expect(explicit.records.count == 1)
        #expect(explicit.records.first?.createdAt.timeIntervalSince1970 == 1_700_000_000)
    }

    @Test func legacyGitHubAndRepeatImportRespectDefaultsAndTombstones() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("UPicMigrationTests-\(UUID())")
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = try LibraryStore(directory: directory)
        let generation = try await store.accountGeneration()
        let data = Data(#"""
        {"hosts":[{"id":"1","type":6,"data":{"owner":"user","repo":"pics","branch":"photos","token":"fixture","suffix":"?raw=1","domain":"https://cdn.example.com"}},
                  {"id":"2","type":"imgur","data":{"clientId":"id"}}],
         "history":[{"url":"https://cdn.example.com/a","createdDate":"2020-01-01T00:00:00Z"}]}
        """#.utf8)
        let preview = try LegacyMigration.preview(json: data)
        let first = try #require(preview.destinations.first)
        #expect(first.pluginID == "app.upic.github")
        #expect(first.configuration == ["owner": "user", "repo": "pics", "branch": "photos",
                                        "token": "fixture", "customBaseURL": "https://cdn.example.com"])
        #expect(first.urlSuffix == "?raw=1")
        #expect(preview.warnings.allSatisfy { !$0.contains("ACL") })
        _ = try await store.importLegacy(preview, expectedGeneration: generation)
        #expect(try await store.snapshot().preferences.defaultDestinationID == first.id)
        try await store.deleteDestination(id: first.id)
        #expect(try await store.snapshot().preferences.defaultDestinationID == preview.destinations.last?.id)
        try await store.deleteRecord(id: preview.records[0].id)
        let count = try await store.existingLegacyItemCount(in: preview, expectedGeneration: generation)
        let repeatImport = try await store.importLegacy(preview, expectedGeneration: generation)
        #expect(count == 3 && repeatImport.skippedExisting == count)
        #expect(try await store.snapshot().preferences.defaultDestinationID == preview.destinations.last?.id)
    }

    @Test func historyImportIsIdempotentAndRespectsAccountGeneration() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("UPicMigrationTests-\(UUID())")
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = try LibraryStore(directory: directory)
        let data = Data(#"{"history":[{"url":"https://example.com/photo.jpg","createdDate":"2020-01-01T00:00:00Z","size":42,"originalFilename":"my photo.jpg"}]}"#.utf8)
        let preview = try LegacyMigration.preview(json: data)
        let generation = try await store.accountGeneration()
        let first = try await store.importLegacy(preview, expectedGeneration: generation)
        let second = try await store.importLegacy(preview, expectedGeneration: generation)
        #expect(first.records == 1)
        #expect(second.records == 0 && second.skippedExisting == 1)
        let snapshot = try await store.snapshot()
        #expect(snapshot.records.first?.filename == "my photo.jpg")
        #expect(snapshot.records.first?.byteCount == 42)
        try await store.activateCloudAccount("a")
        await #expect(throws: LibraryError.self) {
            try await store.importLegacy(preview, expectedGeneration: generation)
        }
    }
}
