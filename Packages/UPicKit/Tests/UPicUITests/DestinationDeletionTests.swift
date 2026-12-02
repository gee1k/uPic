import Foundation
import Testing
import UPicData
import UPicDomain
import UPicEngine
@testable import UPicUI

@MainActor @Suite(.serialized)
struct DestinationDeletionTests {
    @Test func confirmationDeletesOnlyItsTargetInTheCapturedAccount() async throws {
        let model = try makeModel()
        let generation = try await model.store.accountGeneration()
        let target = try await save("Delete this target", in: model, generation: generation)
        let retained = try await save("Keep this target", in: model, generation: generation)
        await model.refresh()
        let intent = DestinationDeletionIntent(destination: target, generation: generation)

        await model.deleteDestination(intent.id, expectedGeneration: intent.generation)

        let snapshot = try await model.store.snapshot(expectedGeneration: generation)
        #expect(snapshot.destinations == [retained])
        #expect(model.destinations == [retained])
        #expect(model.error == nil)
    }

    @Test func cancellingConfirmationKeepsPersistedTargetAndDoesNotSelectAnotherAccount() async throws {
        let model = try makeModel()
        let generation = try await model.store.accountGeneration()
        let target = try await save("Cancel deletion", in: model, generation: generation)
        await model.refresh()
        var intent: DestinationDeletionIntent? = DestinationDeletionIntent(destination: target, generation: generation)
        #expect(intent?.id == target.id)
        #expect(intent?.generation == generation)
        intent = nil // The confirmation binding's cancellation path.
        await model.refresh()

        #expect(intent == nil)
        #expect(try await model.store.accountGeneration() == generation)
        #expect(try await model.store.snapshot(expectedGeneration: generation).destinations == [target])
        #expect(model.error == nil)
    }

    @Test(arguments: [false, true])
    func staleConfirmationCannotDeleteSameIDInAnotherAccountEvenBeforeUIRefresh(refreshUI: Bool) async throws {
        let model = try makeModel()
        try await model.store.activateCloudAccount("synthetic-deletion-account-A")
        let generationA = try await model.store.accountGeneration()
        let targetA = try await save("Account A target", in: model, generation: generationA)
        await model.refresh()
        let intent = DestinationDeletionIntent(destination: targetA, generation: generationA)

        try await model.store.activateCloudAccount("synthetic-deletion-account-B")
        let generationB = try await model.store.accountGeneration()
        #expect(generationA != generationB)
        var targetB = Destination(name: "Account B same UUID", pluginID: "test.deletion")
        targetB.id = targetA.id
        targetB = try await model.store.saveDestination(targetB, intent: .create, expectedGeneration: generationB)
        if refreshUI { await model.refresh() }
        #expect(model.snapshotGeneration == (refreshUI ? generationB : generationA))

        await model.deleteDestination(intent.id, expectedGeneration: intent.generation)

        #expect(try await model.store.snapshot(expectedGeneration: generationB).destinations == [targetB])
        #expect(model.error == LibraryError.accountChanged.localizedDescription)
        try await model.store.activateCloudAccount("synthetic-deletion-account-A")
        let restoredGeneration = try await model.store.accountGeneration()
        #expect(try await model.store.snapshot(expectedGeneration: restoredGeneration).destinations == [targetA])
    }

    private func makeModel() throws -> AppModel {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("UPicDestinationDeletionTests-\(UUID())", isDirectory: true)
        // No monitoring, trial, credentials, or remote account is opened. Keep
        // this tiny fixture until OS temp cleanup: SwiftData may retain its
        // native container after the last AppModel reference is released.
        return try AppModel(directory: directory, allowsCloudSync: false, checkpoints: MemoryUploadCheckpointStore())
    }

    private func save(_ name: String, in model: AppModel, generation: UUID) async throws -> Destination {
        try await model.store.saveDestination(Destination(name: name, pluginID: "test.deletion"),
                                              intent: .create, expectedGeneration: generation)
    }
}
