import Foundation
import Testing
import UPicData
import UPicDomain
import UPicEngine
import UPicLocalization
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

    @Test func batchConfirmationFreezesVisibleLegacyRecordsAndLeavesNewUploadsAlone() async throws {
        let model = try makeModel()
        let generation = try await model.store.accountGeneration()
        let legacy = Destination(name: "旧版历史", pluginID: "legacy.unknown")
        let other = Destination(name: "Other", pluginID: "app.upic.s3")
        let a = try await save("a.png", destination: legacy, in: model, generation: generation)
        let b = try await save("b.png", destination: legacy, in: model, generation: generation)
        let hidden = try await save("hidden.png", destination: other, in: model, generation: generation)
        let unselected = try await save("keep.png", destination: legacy, in: model, generation: generation)
        await model.refresh()
        let visible = HistoryQuery(destinationID: legacy.id).apply(to: model.records)
        #expect(HistoryBatchDeletionIntent(selectedIDs: [hidden.id], visibleRecords: visible, generation: generation) == nil)
        let intent = try #require(HistoryBatchDeletionIntent(selectedIDs: [a.id, b.id, hidden.id],
                                                             visibleRecords: visible, generation: generation))
        #expect(intent.ids == [a.id, b.id])
        #expect(intent.alertTitle == L10n.tr("删除所选的 \(2) 条历史记录？"))
        #expect(intent.confirmButtonTitle == L10n.tr("删除 \(2) 条记录"))
        #expect(intent.alertMessage == L10n.tr("所选记录将从同步的历史中移除。远端文件不受影响。"))
        let singleIntent = try #require(HistoryBatchDeletionIntent(selectedIDs: [a.id],
                                                                   visibleRecords: visible, generation: generation))
        #expect(singleIntent.alertTitle == L10n.tr("删除所选的 1 条历史记录？"))
        #expect(singleIntent.confirmButtonTitle == L10n.tr("删除记录"))
        #expect(singleIntent.alertMessage == L10n.tr("这条记录将从同步的历史中移除。远端文件不受影响。"))
        let later = try await save("later.png", destination: legacy, in: model, generation: generation)
        #expect(await model.deleteRecords(intent.ids, expectedGeneration: intent.generation))
        #expect(Set(model.records.map(\.id)) == [hidden.id, unselected.id, later.id])
        #expect(model.error == nil)
    }

    @Test func batchConfirmationCannotCrossAccounts() async throws {
        let model = try makeModel()
        try await model.store.activateCloudAccount("synthetic-batch-account-A")
        let generation = try await model.store.accountGeneration()
        let destination = Destination(name: "Synthetic", pluginID: "test.history")
        let a = try await save("a.png", destination: destination, in: model, generation: generation)
        let b = try await save("b.png", destination: destination, in: model, generation: generation)
        let intent = try #require(HistoryBatchDeletionIntent(selectedIDs: [a.id, b.id], visibleRecords: [a, b],
                                                             generation: generation))
        try await model.store.activateCloudAccount("synthetic-batch-account-B")
        let newGeneration = try await model.store.accountGeneration()
        let retained = try await save("other.png", id: a.id, destination: destination, in: model, generation: newGeneration)
        #expect(try await model.store.snapshot(expectedGeneration: newGeneration).records == [retained])
        #expect(await !model.deleteRecords(intent.ids, expectedGeneration: intent.generation))
        #expect(model.error == LibraryError.accountChanged.localizedDescription)
        #expect(try await model.store.snapshot(expectedGeneration: newGeneration).records == [retained])
    }

    @Test func detailDeletionRejectsStaleRecordsAndUnadvertisedRemoteActions() async throws {
        let model = try makeModel()
        let generation = try await model.store.accountGeneration()
        let destination = Destination(name: "Synthetic", pluginID: "test.history")
        let record = try await save("test.png", destination: destination, in: model, generation: generation)
        await model.refresh()
        var stale = record
        stale.remoteKey = "different.png"
        #expect(await HistoryRecordDeletionIntent.prepare(record: stale, generation: generation, model: model) == nil)
        #expect(await HistoryRecordDeletionIntent.prepare(record: record, generation: UUID(), model: model) == nil)
        let intent = try #require(await HistoryRecordDeletionIntent.prepare(record: record, generation: generation, model: model))
        #expect(!intent.supportsRemoteDelete)
        #expect(intent.alertMessage == L10n.tr("会从同步的历史中移除“\(record.filename)”。存储服务中的文件不受影响。"))
        let remote = HistoryRecordDeletionIntent(record: record, generation: generation, supportsRemoteDelete: true)
        #expect(remote.alertMessage == L10n.tr("会从同步的历史中移除“\(record.filename)”。你也可以同时从存储服务中删除远端文件，此操作不可撤销。"))
        await intent.confirm(in: model, alsoDeleteRemote: true)
        #expect(model.records == [record])
        #expect(model.error == nil)
        await intent.confirm(in: model, alsoDeleteRemote: false)
        #expect(model.records.isEmpty)
        #expect(await HistoryRecordDeletionIntent.prepare(record: record, generation: generation, model: model) == nil)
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
