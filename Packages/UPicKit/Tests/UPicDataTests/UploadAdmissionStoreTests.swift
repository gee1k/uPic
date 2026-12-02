import Foundation
import Testing
import UPicData
import UPicDomain

struct UploadAdmissionStoreTests {
    @Test func destinationGuardValidatesEveryJobBeforeWritingAnyOfTheBatch() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("UPicAdmissionStoreTests-\(UUID())")
        defer { try? FileManager.default.removeItem(at: root) }
        let store = try LibraryStore(directory: root, allowsCloudSync: false)
        let generation = try await store.accountGeneration()
        let destination = try await store.saveDestination(Destination(name: "Target", pluginID: "test.admission"),
                                                          intent: .create, expectedGeneration: generation)
        let first = UploadJob(destination: destination, pluginVersion: "1.0.0", filename: "first.bin",
                              stagedFileName: "first.bin", objectKey: "first")
        var changed = destination; changed.revision = UUID()
        let second = UploadJob(destination: changed, pluginVersion: "1.0.0", filename: "second.bin",
                               stagedFileName: "second.bin", objectKey: "second")
        await #expect(throws: UPicError.self) {
            try await store.saveJobs([first, second], expectedGeneration: generation, requiringDestination: destination)
        }
        #expect(try await store.snapshot(expectedGeneration: generation).jobs.isEmpty)
        try await store.saveJobs([first], expectedGeneration: generation, requiringDestination: destination)
        #expect(try await store.snapshot(expectedGeneration: generation).jobs == [first])
    }
}
