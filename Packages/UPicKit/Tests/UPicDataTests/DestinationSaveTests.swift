import Foundation
import SwiftData
import Testing
import UPicDomain
@testable import UPicData

struct DestinationSaveTests: Sendable {
    private func directory() throws -> URL {
        let value = FileManager.default.temporaryDirectory.appendingPathComponent("UPicDestinationSaveTests-\(UUID())")
        try FileManager.default.createDirectory(at: value, withIntermediateDirectories: true)
        return value
    }
    private func destination() -> Destination {
        .init(name: "Synthetic target", pluginID: "test.plugin", configuration: ["token": "synthetic-original"])
    }
    private func attemptUpdate(_ value: Destination, in store: LibraryStore, revision: UUID, generation: UUID) async throws -> Destination? {
        do { return try await store.saveDestination(value, intent: .update(expectedRevision: revision), expectedGeneration: generation) }
        catch LibraryError.destinationConflict { return nil }
    }

    @Test func explicitSaveReturnsTheCommittedRevisionAndPreservesCreationMetadata() async throws {
        let directory = try directory(); defer { try? FileManager.default.removeItem(at: directory) }
        let store = try LibraryStore(directory: directory), input = destination()
        let generation = try await store.accountGeneration()
        let created = try await store.saveDestination(input, intent: .create, expectedGeneration: generation)
        #expect(created.revision != input.revision && created.configuration == input.configuration)
        #expect(try await store.snapshot().destinations == [created])
        var edit = created; edit.name = "Changed name"; edit.createdAt = .distantFuture
        let updated = try await store.saveDestination(edit, intent: .update(expectedRevision: created.revision), expectedGeneration: generation)
        #expect(updated.revision != created.revision && updated.updatedAt > created.updatedAt)
        #expect(updated.createdAt == created.createdAt && updated.configuration == created.configuration)
        #expect(try await store.snapshot().destinations == [updated])
    }

    @Test func deletionAfterOpeningAnEditorThrowsAndCannotChangeItsTombstoneOrDefault() async throws {
        let directory = try directory(); defer { try? FileManager.default.removeItem(at: directory) }
        let store = try LibraryStore(directory: directory)
        let generation = try await store.accountGeneration()
        let baseline = try await store.saveDestination(destination(), intent: .create, expectedGeneration: generation)
        try await store.updatePreferences(changes: [.defaultDestinationID(baseline.id)], expectedGeneration: generation)
        try await store.deleteDestination(id: baseline.id, expectedGeneration: generation)
        let before = try await store.snapshot()
        var stale = baseline; stale.name = "Stale draft"; stale.updatedAt = .distantFuture
        await #expect(throws: LibraryError.destinationDeleted) {
            try await store.saveDestination(stale, intent: .update(expectedRevision: baseline.revision), expectedGeneration: generation)
        }
        await #expect(throws: LibraryError.destinationDeleted) {
            try await store.saveDestination(stale, intent: .create, expectedGeneration: generation)
        }
        let after = try await store.snapshot()
        #expect(after.destinations == before.destinations && after.destinations.isEmpty)
        #expect(after.preferences == before.preferences && after.preferences.defaultDestinationID == nil)
        let persistence = try NativePersistence.open(directory: directory, cloudContainerIdentifier: nil, allowsCloudSync: true)
        let rows = try persistence.transaction { context, _ in
            try context.fetch(FetchDescriptor<NativeDestination>()).map { try JSONDecoder().decode(Destination.self, from: #require($0.value)) }
        }
        #expect(rows.count == 1 && rows.first?.deletedAt != nil)
        #expect(rows.first?.name == baseline.name && rows.first?.configuration == baseline.configuration)
    }

    @Test func twoLocalStoresEditingOneRevisionHaveExactlyOneWinnerAndOneConflict() async throws {
        let directory = try directory(); defer { try? FileManager.default.removeItem(at: directory) }
        let app = try LibraryStore(directory: directory)
        let extensionStore = try LibraryStore(directory: directory, allowsCloudSync: false)
        let generation = try await app.accountGeneration()
        let baseline = try await app.saveDestination(destination(), intent: .create, expectedGeneration: generation)
        var first = baseline; first.name = "First draft"; first.configuration["token"] = "synthetic-first"
        var second = baseline; second.name = "Second draft"; second.configuration["token"] = "synthetic-second"
        async let firstResult = attemptUpdate(first, in: app, revision: baseline.revision, generation: generation)
        async let secondResult = attemptUpdate(second, in: extensionStore, revision: baseline.revision, generation: generation)
        let results = try await [firstResult, secondResult].compactMap { $0 }
        #expect(results.count == 1)
        let winner = try #require(results.first)
        #expect(try await app.snapshot().destinations == [winner])
        #expect(try await extensionStore.snapshot().destinations == [winner])
        #expect(winner.revision != baseline.revision)
        #expect(winner.name == "First draft" ? winner.configuration["token"] == "synthetic-first" : winner.configuration["token"] == "synthetic-second")
        var laterStale = baseline; laterStale.name = "Retried stale draft"; laterStale.updatedAt = .distantFuture
        await #expect(throws: LibraryError.destinationConflict) {
            try await app.saveDestination(laterStale, intent: .update(expectedRevision: baseline.revision), expectedGeneration: generation)
        }
        #expect(try await app.snapshot().destinations == [winner])
    }

    @Test func createCannotReplaceAnExistingIDAndUpdateCannotCreateAMissingID() async throws {
        let directory = try directory(); defer { try? FileManager.default.removeItem(at: directory) }
        let store = try LibraryStore(directory: directory)
        let generation = try await store.accountGeneration()
        let saved = try await store.saveDestination(destination(), intent: .create, expectedGeneration: generation)
        var duplicate = saved; duplicate.name = "Duplicate"; duplicate.configuration["token"] = "synthetic-duplicate"
        await #expect(throws: LibraryError.destinationAlreadyExists) {
            try await store.saveDestination(duplicate, intent: .create, expectedGeneration: generation)
        }
        let missing = destination()
        await #expect(throws: LibraryError.destinationNotFound) {
            try await store.saveDestination(missing, intent: .update(expectedRevision: missing.revision), expectedGeneration: generation)
        }
        #expect(try await store.snapshot().destinations == [saved])
    }

    @Test func baselineIsComparedWithTheResolvedDuplicateWinnerAndAnyTombstonePreventsUpdate() async throws {
        let directory = try directory(); defer { try? FileManager.default.removeItem(at: directory) }
        let store = try LibraryStore(directory: directory)
        let generation = try await store.accountGeneration()
        let old = try await store.saveDestination(destination(), intent: .create, expectedGeneration: generation)
        var imported = old; imported.revision = UUID(); imported.updatedAt = old.updatedAt.addingTimeInterval(60)
        imported.configuration["token"] = "synthetic-imported"
        let persistence = try NativePersistence.open(directory: directory, cloudContainerIdentifier: nil, allowsCloudSync: true)
        try persistence.transaction { context, _ in
            let row = NativeDestination(); row.id = imported.id; row.value = try JSONEncoder().encode(imported); context.insert(row)
        }
        await #expect(throws: LibraryError.destinationConflict) {
            try await store.saveDestination(old, intent: .update(expectedRevision: old.revision), expectedGeneration: generation)
        }
        #expect(try await store.snapshot().destinations == [imported])
        try persistence.transaction { context, _ in
            let row = NativeDestination(); row.id = old.id; row.value = try JSONEncoder().encode(old)
            row.deletedAt = .now; context.insert(row)
        }
        await #expect(throws: LibraryError.destinationDeleted) {
            try await store.saveDestination(imported, intent: .update(expectedRevision: imported.revision), expectedGeneration: generation)
        }
        #expect(try await store.snapshot().destinations.isEmpty)
    }

    @Test func aPreviousAccountGenerationCannotCreateOrUpdateAfterReturningToTheAccount() async throws {
        let directory = try directory(); defer { try? FileManager.default.removeItem(at: directory) }
        let store = try LibraryStore(directory: directory)
        try await store.activateCloudAccount("synthetic-account-a")
        let generation = try await store.accountGeneration()
        let saved = try await store.saveDestination(destination(), intent: .create, expectedGeneration: generation)
        try await store.activateCloudAccount("synthetic-account-b")
        try await store.activateCloudAccount("synthetic-account-a")
        await #expect(throws: LibraryError.accountChanged) {
            try await store.saveDestination(saved, intent: .update(expectedRevision: saved.revision), expectedGeneration: generation)
        }
        let newValue = destination()
        await #expect(throws: LibraryError.accountChanged) {
            try await store.saveDestination(newValue, intent: .create, expectedGeneration: generation)
        }
        #expect(try await store.snapshot().destinations == [saved])
    }
}
