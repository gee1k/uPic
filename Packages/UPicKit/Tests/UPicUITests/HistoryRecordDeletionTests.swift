import Foundation
import Testing
import UPicData
import UPicDomain
import UPicEngine
@testable import UPicUI

@MainActor @Suite(.serialized)
struct HistoryRecordDeletionTests {
    @Test func confirmationDeletesOnlyTheCapturedRecordAndKeepsOtherHistoryAndTarget() async throws {
        let model = try makeModel()
        let generation = try await model.store.accountGeneration()
        let destination = try await model.store.saveDestination(Destination(name: "Synthetic history", pluginID: "test.history"),
            intent: .create, expectedGeneration: generation)
        let removed = try await save("remove.png", destination: destination, in: model, generation: generation)
        let retained = try await save("retain.png", destination: destination, in: model, generation: generation)
        await model.refresh()
        let intent = HistoryRecordDeletionIntent(record: removed, generation: generation)

        await model.deleteRecord(intent.id, expectedGeneration: intent.generation)

        let snapshot = try await model.store.snapshot(expectedGeneration: generation)
        #expect(snapshot.records == [retained])
        #expect(snapshot.destinations == [destination])
        #expect(model.records == [retained])
        #expect(model.error == nil)
    }

    @Test func cancellingConfirmationPreservesHistory() async throws {
        let model = try makeModel()
        let generation = try await model.store.accountGeneration()
        let destination = Destination(name: "Synthetic history", pluginID: "test.history")
        let record = try await save("cancel.png", destination: destination, in: model, generation: generation)
        var intent: HistoryRecordDeletionIntent? = HistoryRecordDeletionIntent(record: record, generation: generation)
        #expect(intent?.id == record.id)
        #expect(intent?.filename == record.filename)
        #expect(intent?.generation == generation)
        intent = nil // Native confirmation dismissal only clears the intent.
        await model.refresh()

        #expect(intent == nil)
        #expect(try await model.store.snapshot(expectedGeneration: generation).records == [record])
        #expect(model.error == nil)
    }

    @Test(arguments: [false, true])
    func delayedConfirmationCannotDeleteSameRecordIDInNewAccount(refreshUI: Bool) async throws {
        let model = try makeModel()
        try await model.store.activateCloudAccount("synthetic-history-account-A")
        let generationA = try await model.store.accountGeneration()
        let destination = Destination(name: "Synthetic history", pluginID: "test.history")
        let recordA = try await save("account-A.png", destination: destination, in: model, generation: generationA)
        await model.refresh()
        let intent = HistoryRecordDeletionIntent(record: recordA, generation: generationA)

        try await model.store.activateCloudAccount("synthetic-history-account-B")
        let generationB = try await model.store.accountGeneration()
        #expect(generationA != generationB)
        let recordB = try await save("account-B.png", id: recordA.id, destination: destination, in: model, generation: generationB)
        if refreshUI { await model.refresh() }
        #expect(model.snapshotGeneration == (refreshUI ? generationB : generationA))

        await model.deleteRecord(intent.id, expectedGeneration: intent.generation)

        #expect(try await model.store.snapshot(expectedGeneration: generationB).records == [recordB])
        #expect(model.error == LibraryError.accountChanged.localizedDescription)
        try await model.store.activateCloudAccount("synthetic-history-account-A")
        let restoredGeneration = try await model.store.accountGeneration()
        #expect(try await model.store.snapshot(expectedGeneration: restoredGeneration).records == [recordA])
    }

    @Test func localOnlyDeletionViaRemoteCapableOverloadPreservesGenerationSafety() async throws {
        let model = try makeModel()
        let generation = try await model.store.accountGeneration()
        let destination = try await model.store.saveDestination(Destination(name: "Synthetic", pluginID: "test.history"),
            intent: .create, expectedGeneration: generation)
        let record = try await save("local-only.png", destination: destination, in: model, generation: generation)
        await model.refresh()

        let intent = HistoryRecordDeletionIntent(record: record, generation: generation, supportsRemoteDelete: true)
        #expect(intent.supportsRemoteDelete)
        #expect(intent.record == record)
        await model.deleteRecord(intent.record, alsoDeleteRemote: false, expectedGeneration: intent.generation)
        #expect(model.records.isEmpty)
        #expect(model.error == nil)
    }

    private func makeModel() throws -> AppModel {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("UPicHistoryDeletionTests-\(UUID())", isDirectory: true)
        // Isolated metadata only; no monitoring, credentials, or real account.
        // Native containers can outlive the model, so let OS temp cleanup own
        // this fixture instead of unlinking an active SQLite store.
        return try AppModel(directory: directory, allowsCloudSync: false, checkpoints: MemoryUploadCheckpointStore())
    }

    private func save(_ filename: String, id: UUID = UUID(), destination: Destination,
                      in model: AppModel, generation: UUID) async throws -> UploadRecord {
        let record = UploadRecord(id: id, destinationID: destination.id, destinationName: destination.name,
            pluginID: destination.pluginID, filename: filename, mimeType: "image/png", byteCount: 12,
            url: "https://example.invalid/\(filename)")
        try await model.store.saveRecord(record, expectedGeneration: generation)
        let snapshot = try await model.store.snapshot(expectedGeneration: generation)
        return try #require(snapshot.records.first { $0.id == id })
    }
}
