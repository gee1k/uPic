import Foundation
import Testing
import UPicData
import UPicDomain

struct UploadAttemptStoreTests {
    @Test func staleAttemptCancellationCannotReplaceAnActiveRetryEvenWithTheSameStateAndGeneration() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("UPicAttemptCAS-\(UUID())")
        defer { try? FileManager.default.removeItem(at: root) }
        let store = try LibraryStore(directory: root, allowsCloudSync: false)
        let writer = try LibraryStore(directory: root, allowsCloudSync: false)
        let generation = try await store.accountGeneration()
        let original = UploadJob(destination: Destination(name: "Fixture", pluginID: "test.attempt"),
            pluginVersion: "1.0.0", filename: "file.bin", stagedFileName: "file.bin", objectKey: "file", state: .uploading)
        try await store.saveJob(original, expectedGeneration: generation)
        var retry = original; retry.attemptID = UUID(); retry.progress = 0.4
        try await writer.saveJob(retry, expectedGeneration: generation)
        var lateCancellation = original; lateCancellation.state = .cancelled

        #expect(try await !store.updateExistingJob(lateCancellation, expectedGeneration: generation,
            expectedStates: [.uploading], expectedAttemptID: original.executionAttemptID))
        #expect(try await store.snapshot(expectedGeneration: generation).jobs == [retry])

        var currentCancellation = retry; currentCancellation.state = .cancelled
        #expect(try await store.updateExistingJob(currentCancellation, expectedGeneration: generation,
            expectedStates: [.uploading], expectedAttemptID: retry.executionAttemptID))
        #expect(try await writer.snapshot(expectedGeneration: generation).jobs == [currentCancellation])
    }
}
