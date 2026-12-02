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
