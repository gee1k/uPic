import Foundation
import SQLite3
import SwiftData
import Testing
import UPicDomain
@testable import UPicData

struct LibraryStoreTests: Sendable {
    private func directory() throws -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("UPicNativeStoreTests-\(UUID())")
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }
    private func destination() -> Destination {
        Destination(name: "Synthetic R2", pluginID: "app.upic.s3",
            configuration: ["endpoint": "https://storage.example.test", "bucket": "photos",
                            "accessKey": "synthetic-access", "secretKey": "synthetic-secret"],
            pluginSourceURL: "https://plugins.example.test/s3.zip", configuredPluginVersion: "1.2.3")
    }
    private func record(id: UUID = UUID(), createdAt: Date = .now, thumbnailName: String? = nil) -> UploadRecord {
        UploadRecord(id: id, destinationID: UUID(), destinationName: "Fixture", pluginID: "app.upic.s3",
            filename: "photo.jpg", mimeType: "image/jpeg", byteCount: 100,
            url: "https://images.example.test/photo.jpg", thumbnailName: thumbnailName, createdAt: createdAt)
    }
    private func job(id: UUID = UUID(), state: UploadState = .queued) -> UploadJob {
        UploadJob(id: id, destination: destination(), pluginVersion: "1.0.0", filename: "photo.jpg",
            stagedFileName: "\(id).input", objectKey: "object.jpg", state: state)
    }
    private func native(_ directory: URL) throws -> NativePersistence {
        try NativePersistence.open(directory: directory, cloudContainerIdentifier: nil, allowsCloudSync: true)
    }
    private func replacingState(_ job: UploadJob, with state: UploadState) -> UploadJob {
        var value = job; value.state = state; return value
    }

    @Test func completeConfigurationSurvivesReopeningAndRenaming() async throws {
        let directory = try directory(); defer { try? FileManager.default.removeItem(at: directory) }
        let store = try LibraryStore(directory: directory)
        let original = destination(), history = record(), pending = job()
        try await store.saveDestination(original); try await store.saveRecord(history); try await store.saveJob(pending)
        try await store.savePreferences(.init(defaultDestinationID: original.id, outputFormat: .markdown, copyAfterUpload: false))
        let reopened = try LibraryStore(directory: directory, allowsCloudSync: false)
        var renamed = try #require(try await reopened.snapshot().destinations.first)
        let previousRevision = renamed.revision
        renamed.name = "Renamed bucket"; try await reopened.saveDestination(renamed)
        let result = try await store.snapshot()
        #expect(result.destinations.first?.name == "Renamed bucket")
        #expect(result.destinations.first?.configuration == original.configuration)
        #expect(result.destinations.first?.pluginSourceURL == original.pluginSourceURL)
        #expect(result.destinations.first?.configuredPluginVersion == "1.2.3")
        #expect(result.destinations.first?.revision != previousRevision)
        #expect(result.records.map(\.id) == [history.id] && result.jobs == [pending])
        #expect(result.preferences.defaultDestinationID == original.id)
        #expect(result.preferences.outputFormat == .markdown && !result.preferences.copyAfterUpload)
    }

    @Test func independentAppAndExtensionContainersKeepConcurrentWrites() async throws {
        let directory = try directory(); defer { try? FileManager.default.removeItem(at: directory) }
        let app = try LibraryStore(directory: directory), share = try LibraryStore(directory: directory, allowsCloudSync: false)
        let values = (0..<20).map { Destination(name: "Destination \($0)", pluginID: "test", configuration: ["token": "synthetic-\($0)"]) }
        try await withThrowingTaskGroup(of: Void.self) { group in
            for (index, value) in values.enumerated() {
                let store = index.isMultiple(of: 2) ? app : share
                group.addTask { try await store.saveDestination(value) }
            }
            try await group.waitForAll()
        }
        let appResult = try await app.snapshot(), shareResult = try await share.snapshot()
        #expect(Set(appResult.destinations.map(\.id)) == Set(values.map(\.id)))
        #expect(Set(shareResult.destinations.map(\.id)) == Set(values.map(\.id)))
    }

    @Test func preferencePatchesMergeEditsFromIndependentStaleSnapshots() async throws {
        let directory = try directory(); defer { try? FileManager.default.removeItem(at: directory) }
        let app = try LibraryStore(directory: directory), share = try LibraryStore(directory: directory, allowsCloudSync: false)
        let target = destination(); try await app.saveDestination(target)
        let generation = try await app.accountGeneration()
        try await app.updatePreferences(changes: [.defaultDestinationID(target.id)], expectedGeneration: generation)
        let firstSnapshot = try await app.snapshot().preferences
        let secondSnapshot = try await share.snapshot().preferences
        var firstEdit = firstSnapshot; firstEdit.outputFormat = .custom; firstEdit.outputTemplate = "<{url}>"
        var secondEdit = secondSnapshot; secondEdit.copyAfterUpload = false; secondEdit.thumbnailBudgetBytes = 25
        let firstChanges = PreferenceChange.changes(from: firstSnapshot, to: firstEdit)
        let secondChanges = PreferenceChange.changes(from: secondSnapshot, to: secondEdit)
        async let firstWrite: Void = app.updatePreferences(changes: firstChanges, expectedGeneration: generation)
        async let secondWrite: Void = share.updatePreferences(changes: secondChanges, expectedGeneration: generation)
        _ = try await (firstWrite, secondWrite)
        let merged = try await app.snapshot().preferences
        #expect(merged.defaultDestinationID == target.id)
        #expect(merged.outputFormat == .custom && merged.outputTemplate == "<{url}>")
        #expect(!merged.copyAfterUpload && merged.thumbnailBudgetBytes == 25)
        #expect(merged.updatedAt > firstSnapshot.updatedAt)
        try await share.updatePreferences(changes: [.defaultDestinationID(nil)], expectedGeneration: generation)
        let cleared = try await app.snapshot().preferences
        #expect(cleared.defaultDestinationID == nil)
        #expect(cleared.outputFormat == merged.outputFormat && cleared.outputTemplate == merged.outputTemplate)
        #expect(cleared.copyAfterUpload == merged.copyAfterUpload && cleared.thumbnailBudgetBytes == merged.thumbnailBudgetBytes)
    }

    @Test func preferencePatchesRejectCallbacksFromAnEarlierAccountGeneration() async throws {
        let directory = try directory(); defer { try? FileManager.default.removeItem(at: directory) }
        let store = try LibraryStore(directory: directory)
        try await store.activateCloudAccount("account-a")
        let oldGeneration = try await store.accountGeneration()
        try await store.updatePreferences(changes: [.outputFormat(.markdown)], expectedGeneration: oldGeneration)
        try await store.activateCloudAccount("account-b")
        let accountB = try await store.snapshot().preferences
        await #expect(throws: LibraryError.accountChanged) {
            try await store.updatePreferences(changes: [.outputFormat(.html), .copyAfterUpload(false)], expectedGeneration: oldGeneration)
        }
        #expect(try await store.snapshot().preferences == accountB)
        try await store.activateCloudAccount("account-a")
        await #expect(throws: LibraryError.accountChanged) {
            try await store.updatePreferences(changes: [.outputFormat(.html)], expectedGeneration: oldGeneration)
        }
        #expect(try await store.snapshot().preferences.outputFormat == .markdown)
    }

    @Test func preferencePatchesPreserveAnExistingDefaultAndMaintainThumbnailBudget() async throws {
        let directory = try directory(); defer { try? FileManager.default.removeItem(at: directory) }
        let store = try LibraryStore(directory: directory)
        let first = destination(), second = destination()
        try await store.saveDestination(first); try await store.saveDestination(second)
        let generation = try await store.accountGeneration()
        try await store.updatePreferences(changes: [.defaultDestinationIfUnset(first.id)], expectedGeneration: generation)
        let before = try await store.snapshot().preferences
        try await store.updatePreferences(changes: [.defaultDestinationIfUnset(second.id)], expectedGeneration: generation)
        #expect(try await store.snapshot().preferences == before)
        let id = UUID(), bytes = Data([1, 2, 3, 4])
        let name = try await store.writeThumbnail(bytes, for: id)
        try await store.saveRecord(record(id: id, thumbnailName: name))
        let cache = try store.thumbnailURL(named: name)
        #expect(FileManager.default.fileExists(atPath: cache.path))
        try await store.updatePreferences(changes: [.thumbnailBudgetBytes(-1)], expectedGeneration: generation)
        let after = try await store.snapshot()
        #expect(after.preferences.thumbnailBudgetBytes == 0 && after.preferences.defaultDestinationID == first.id)
        #expect(after.records.first?.thumbnailName == nil && after.records.first?.thumbnailPurgedAt != nil)
        #expect(!FileManager.default.fileExists(atPath: cache.path))
    }

    @Test func destinationDeletionRejectsAStaleSaveAndClearsDefault() async throws {
        let directory = try directory(); defer { try? FileManager.default.removeItem(at: directory) }
        let store = try LibraryStore(directory: directory)
        var stale = destination()
        try await store.saveDestination(stale); try await store.savePreferences(.init(defaultDestinationID: stale.id))
        try await store.deleteDestination(id: stale.id)
        stale.name = "Stale offline edit"; stale.updatedAt = .now.addingTimeInterval(3600)
        await #expect(throws: LibraryError.destinationDeleted) {
            try await LibraryStore(directory: directory, allowsCloudSync: false).saveDestination(stale)
        }
        let result = try await store.snapshot()
        #expect(result.destinations.isEmpty && result.preferences.defaultDestinationID == nil)
    }

    @Test func historyDeletionRejectsStaleMetadataAndThumbnailRestoration() async throws {
        let directory = try directory(); defer { try? FileManager.default.removeItem(at: directory) }
        let store = try LibraryStore(directory: directory), id = UUID(), bytes = Data([1, 2, 3])
        let name = try await store.writeThumbnail(bytes, for: id)
        var stale = record(id: id, thumbnailName: name)
        try await store.saveRecord(stale)
        let file = try store.thumbnailURL(named: name)
        try await store.deleteRecord(id: id)
        stale.updatedAt = .now.addingTimeInterval(3600); try await store.saveRecord(stale)
        #expect(try await store.snapshot().records.isEmpty)
        #expect(!FileManager.default.fileExists(atPath: file.path))
        let generation = try await store.accountGeneration()
        #expect(try await store.thumbnailData(for: stale, expectedGeneration: generation) == nil)
        await #expect(throws: LibraryError.invalidThumbnail) { try await store.writeThumbnail(bytes, for: id) }
    }

    @Test func accountRoundTripRejectsCallbacksFromTheEarlierGeneration() async throws {
        let directory = try directory(); defer { try? FileManager.default.removeItem(at: directory) }
        let app = try LibraryStore(directory: directory), share = try LibraryStore(directory: directory, allowsCloudSync: false)
        try await app.activateCloudAccount("account-a")
        let original = destination(), pending = job(state: .finishing)
        try await app.saveDestination(original); try await app.saveJob(pending)
        let oldGeneration = try await app.accountGeneration()
        try await app.activateCloudAccount("account-b")
        #expect(try await share.snapshot().destinations.isEmpty)
        try await app.saveDestination(.init(name: "Account B", pluginID: "test"))
        try await app.activateCloudAccount("account-a")
        let generation = try await share.accountGeneration()
        #expect(generation != oldGeneration)
        #expect(try await share.snapshot().destinations.map(\.id) == [original.id])
        await #expect(throws: LibraryError.accountChanged) { try await share.snapshot(expectedGeneration: oldGeneration) }
        await #expect(throws: LibraryError.accountChanged) { try await share.saveDestination(original, expectedGeneration: oldGeneration) }
        await #expect(throws: LibraryError.accountChanged) { try await share.saveRecord(record(), expectedGeneration: oldGeneration) }
        await #expect(throws: LibraryError.accountChanged) { try await share.saveJobs([pending], expectedGeneration: oldGeneration) }
        await #expect(throws: LibraryError.accountChanged) { try await share.deleteJob(id: pending.id, expectedGeneration: oldGeneration) }
        await #expect(throws: LibraryError.accountChanged) {
            try await share.updateExistingJob(pending, expectedGeneration: oldGeneration, expectedStates: [.finishing])
        }
        let successful = replacingState(pending, with: .succeeded)
        await #expect(throws: LibraryError.accountChanged) {
            try await share.completeUpload(successful, record: record(id: pending.id), expectedGeneration: oldGeneration)
        }
        await #expect(throws: LibraryError.accountChanged) { try await share.clearLocalThumbnailCache(expectedGeneration: oldGeneration) }
        let result = try await app.snapshot(expectedGeneration: generation)
        #expect(result.jobs == [pending] && result.records.isEmpty)
    }

    @Test func firstAccountAdoptsAnonymousDataButInvalidatesItsCallbacks() async throws {
        let directory = try directory(); defer { try? FileManager.default.removeItem(at: directory) }
        let store = try LibraryStore(directory: directory), original = destination()
        try await store.saveDestination(original)
        let anonymous = try await store.accountGeneration()
        #expect(try await LibraryStore(directory: directory).accountGeneration() == anonymous)
        #expect(try await store.activateCloudAccount("account-a") == false)
        let signedIn = try await store.accountGeneration()
        #expect(signedIn != anonymous)
        try await store.activateCloudAccount("account-a")
        #expect(try await store.accountGeneration() == signedIn)
        #expect(try await store.snapshot().destinations.first?.configuration == original.configuration)
        await #expect(throws: LibraryError.accountChanged) { try await store.saveJob(job(), expectedGeneration: anonymous) }
    }

    @Test func thumbnailBudgetEvictsOldestAndStaleSavesCannotUndoThePurge() async throws {
        let directory = try directory(); defer { try? FileManager.default.removeItem(at: directory) }
        let store = try LibraryStore(directory: directory)
        try await store.savePreferences(.init(thumbnailBudgetBytes: 5))
        let firstID = UUID(), secondID = UUID()
        let firstName = try await store.writeThumbnail(Data([1, 2, 3, 4]), for: firstID)
        let first = record(id: firstID, createdAt: Date(timeIntervalSince1970: 1), thumbnailName: firstName)
        try await store.saveRecord(first)
        let secondName = try await store.writeThumbnail(Data([5, 6, 7, 8]), for: secondID)
        try await store.saveRecord(record(id: secondID, createdAt: Date(timeIntervalSince1970: 2), thumbnailName: secondName))
        try await store.saveRecord(first)
        let result = try await store.snapshot()
        #expect(result.records.count == 2)
        #expect(result.records.first { $0.id == firstID }?.thumbnailPurgedAt != nil)
        #expect(result.records.first { $0.id == firstID }?.thumbnailName == nil)
        #expect(result.records.first { $0.id == secondID }?.thumbnailName == secondName)
        #expect(try await store.localThumbnailCacheBytes() == 4)
        await #expect(throws: LibraryError.invalidThumbnail) { try await store.writeThumbnail(Data([1]), for: firstID) }
        // A system import can exceed the combined budget without any local save.
        // Reading that imported state must apply the same eviction policy.
        let imported = record(createdAt: Date(timeIntervalSince1970: 3), thumbnailName: "imported.thumbnail")
        try native(directory).transaction { context, _ in
            let row = NativeRecord(); row.id = imported.id; row.value = try JSONEncoder().encode(imported)
            row.thumbnail = Data([9, 10, 11, 12]); row.thumbnailByteCount = 4; context.insert(row)
        }
        let afterImport = try await store.snapshot()
        #expect(afterImport.records.count == 3)
        #expect(afterImport.records.first { $0.id == secondID }?.thumbnailPurgedAt != nil)
        #expect(afterImport.records.first { $0.id == imported.id }?.thumbnailName == imported.thumbnailName)
        #expect(!FileManager.default.fileExists(atPath: try store.thumbnailURL(named: secondName).path))
    }

    @Test func clearedCacheRecoversFromNativeBytesWithoutChangingHistory() async throws {
        let directory = try directory(); defer { try? FileManager.default.removeItem(at: directory) }
        let store = try LibraryStore(directory: directory), id = UUID(), bytes = Data([1, 2, 3, 4])
        let name = try await store.writeThumbnail(bytes, for: id)
        try await store.saveRecord(record(id: id, thumbnailName: name))
        let before = try await store.snapshot(), generation = try await store.accountGeneration()
        try await store.clearLocalThumbnailCache(expectedGeneration: generation)
        #expect(try await store.localThumbnailCacheBytes() == 0)
        let reopened = try LibraryStore(directory: directory, allowsCloudSync: false)
        let current = try #require(try await reopened.snapshot().records.first)
        #expect(try await reopened.thumbnailData(for: current, expectedGeneration: generation) == bytes)
        #expect(try await reopened.localThumbnailCacheBytes() == 4)
        #expect(try await reopened.snapshot().records == before.records)
        #expect(try await reopened.snapshot().preferences == before.preferences)
        try await reopened.clearLocalThumbnailCache(expectedGeneration: generation)
        var preferences = before.preferences; preferences.thumbnailBudgetBytes = 0
        try await reopened.savePreferences(preferences)
        #expect(try await reopened.snapshot().records.first?.thumbnailPurgedAt != nil)
        #expect(try await reopened.thumbnailData(for: current, expectedGeneration: generation) == nil)
    }

    @Test func accountsKeepSeparateThumbnailBytesEvenWhenRecordIDsMatch() async throws {
        let directory = try directory(); defer { try? FileManager.default.removeItem(at: directory) }
        let store = try LibraryStore(directory: directory), id = UUID()
        try await store.activateCloudAccount("a")
        let name = try await store.writeThumbnail(Data([1, 2, 3]), for: id)
        try await store.saveRecord(record(id: id, thumbnailName: name))
        let aURL = try store.thumbnailURL(named: name)
        try await store.activateCloudAccount("b")
        #expect(try store.thumbnailURL(named: name) != aURL)
        _ = try await store.writeThumbnail(Data([4, 5]), for: id)
        let bRecord = record(id: id, thumbnailName: name)
        try await store.saveRecord(bRecord)
        let bGeneration = try await store.accountGeneration()
        try await store.clearLocalThumbnailCache(expectedGeneration: bGeneration)
        #expect(try Data(contentsOf: aURL) == Data([1, 2, 3]))
        #expect(try await store.thumbnailData(for: bRecord, expectedGeneration: bGeneration) == Data([4, 5]))
        try await store.activateCloudAccount("a")
        let aRecord = try #require(try await store.snapshot().records.first), generation = try await store.accountGeneration()
        #expect(try await store.thumbnailData(for: aRecord, expectedGeneration: generation) == Data([1, 2, 3]))
    }

    @Test func invalidThumbnailNamesAndOversizeBytesDoNotCreateHistory() async throws {
        let directory = try directory(); defer { try? FileManager.default.removeItem(at: directory) }
        let store = try LibraryStore(directory: directory)
        for name in ["../escape", "folder/file", "folder\\file", "", ".", "..", "bad\0name"] {
            #expect(throws: LibraryError.invalidFileName) { try store.thumbnailURL(named: name) }
            await #expect(throws: LibraryError.invalidFileName) { try await store.saveRecord(record(thumbnailName: name)) }
        }
        await #expect(throws: LibraryError.invalidThumbnail) {
            try await store.writeThumbnail(Data(repeating: 0, count: LibraryStore.maximumThumbnailBytes + 1), for: UUID())
        }
        #expect(try await store.snapshot().records.isEmpty)
        #expect(try await store.localThumbnailCacheBytes() == 0)
    }

    @Test func invalidBatchDoesNotSaveItsEarlierValidJob() async throws {
        let directory = try directory(); defer { try? FileManager.default.removeItem(at: directory) }
        let store = try LibraryStore(directory: directory), existing = job()
        try await store.saveJob(existing)
        let valid = job()
        var invalid = job(); invalid.stagedFileName = "../outside"
        let generation = try await store.accountGeneration()
        await #expect(throws: LibraryError.invalidFileName) { try await store.saveJobs([valid, invalid], expectedGeneration: generation) }
        #expect(try await store.snapshot().jobs == [existing])
    }

    @Test func cancellationWinningCompletionLeavesNoHistoryOrThumbnail() async throws {
        let directory = try directory(); defer { try? FileManager.default.removeItem(at: directory) }
        let store = try LibraryStore(directory: directory), pending = job(state: .finishing)
        try await store.saveJob(pending)
        let generation = try await store.accountGeneration()
        #expect(try await store.updateExistingJob(replacingState(pending, with: .cancelled), expectedGeneration: generation, expectedStates: [.finishing]))
        #expect(try await !store.completeUpload(replacingState(pending, with: .succeeded), record: record(id: pending.id), thumbnailData: Data([1, 2]), expectedGeneration: generation))
        let result = try await store.snapshot()
        #expect(result.jobs.first?.state == .cancelled && result.records.isEmpty)
        #expect(try await store.localThumbnailCacheBytes() == 0)
    }

    @Test func completionWinningCancellationPublishesExactlyOneDurableResult() async throws {
        let directory = try directory(); defer { try? FileManager.default.removeItem(at: directory) }
        let store = try LibraryStore(directory: directory), pending = job(state: .finishing)
        try await store.saveJob(pending)
        let generation = try await store.accountGeneration(), bytes = Data([3, 4, 5])
        let successful = replacingState(pending, with: .succeeded), history = record(id: pending.id)
        #expect(try await store.completeUpload(successful, record: history, thumbnailData: bytes, expectedGeneration: generation))
        #expect(try await !store.updateExistingJob(replacingState(pending, with: .cancelled), expectedGeneration: generation, expectedStates: [.finishing]))
        #expect(try await !store.completeUpload(successful, record: history, thumbnailData: bytes, expectedGeneration: generation))
        let reopened = try LibraryStore(directory: directory, allowsCloudSync: false)
        let result = try await reopened.snapshot()
        #expect(result.jobs.first?.state == .succeeded && result.records.count == 1)
        let restored = try #require(result.records.first)
        #expect(try await reopened.thumbnailData(for: restored, expectedGeneration: generation) == bytes)
    }

    @Test func competingContainersResolveCancelAndCompleteWithOneWinner() async throws {
        let directory = try directory(); defer { try? FileManager.default.removeItem(at: directory) }
        let app = try LibraryStore(directory: directory), share = try LibraryStore(directory: directory, allowsCloudSync: false)
        let generation = try await app.accountGeneration()
        for _ in 0..<6 {
            let pending = job(state: .finishing)
            try await app.saveJob(pending)
            let cancelled = replacingState(pending, with: .cancelled), success = replacingState(pending, with: .succeeded), history = record(id: pending.id)
            async let cancellation = app.updateExistingJob(cancelled, expectedGeneration: generation, expectedStates: [.finishing])
            async let completion = share.completeUpload(success, record: history, thumbnailData: Data([1]), expectedGeneration: generation)
            let (didCancel, didComplete) = try await (cancellation, completion)
            #expect(didCancel != didComplete)
            let result = try await app.snapshot()
            #expect(result.jobs.first { $0.id == pending.id }?.state == (didComplete ? .succeeded : .cancelled))
            #expect(result.records.filter { $0.id == pending.id }.count == (didComplete ? 1 : 0))
        }
    }

    @Test func deletedJobsCannotBeRecreatedByProgressOrCompletionCallbacks() async throws {
        let directory = try directory(); defer { try? FileManager.default.removeItem(at: directory) }
        let store = try LibraryStore(directory: directory), pending = job(state: .finishing)
        try await store.saveJob(pending)
        let generation = try await store.accountGeneration()
        try await store.deleteJob(id: pending.id, expectedGeneration: generation)
        #expect(try await !store.updateExistingJob(pending, expectedGeneration: generation, expectedStates: [.finishing]))
        #expect(try await !store.completeUpload(replacingState(pending, with: .succeeded), record: record(id: pending.id), expectedGeneration: generation))
        let result = try await store.snapshot()
        #expect(result.jobs.isEmpty && result.records.isEmpty)
    }

    @Test func interruptedHistoryPublicationRecoversFromTheDurableLocalReceipt() async throws {
        let directory = try directory(); defer { try? FileManager.default.removeItem(at: directory) }
        let store = try LibraryStore(directory: directory), success = job(state: .succeeded)
        let bytes = Data([8, 9]), name = "\(success.id.uuidString.lowercased()).thumbnail"
        let history = record(id: success.id, thumbnailName: name)
        // A process exited after its local completion save, before history publication.
        try native(directory).transaction { context, _ in
            let row = NativeJob(); row.id = success.id; row.value = try JSONEncoder().encode(success)
            row.completionRecord = try JSONEncoder().encode(history); row.completionThumbnail = bytes; context.insert(row)
        }
        let recovered = try await store.snapshot(), generation = try await store.accountGeneration()
        #expect(recovered.jobs == [success] && recovered.records.map(\.id) == [success.id])
        #expect(try await store.thumbnailData(for: history, expectedGeneration: generation) == bytes)
        #expect(try await store.snapshot().records.count == 1)
        try await store.deleteRecord(id: history.id)
        #expect(try await store.snapshot().records.isEmpty)
    }

    @Test func duplicateBusinessIDsResolveLatestValuesAndIrreversibleTombstones() async throws {
        let directory = try directory(); defer { try? FileManager.default.removeItem(at: directory) }
        let store = try LibraryStore(directory: directory)
        var older = destination(); older.updatedAt = Date(timeIntervalSince1970: 100)
        var newer = older; newer.name = "New version"; newer.configuration["secretKey"] = "synthetic-rotated"; newer.updatedAt = Date(timeIntervalSince1970: 200)
        var oldRecord = record(thumbnailName: "old.thumbnail"); oldRecord.updatedAt = older.updatedAt
        var newRecord = oldRecord; newRecord.url = "https://images.example.test/new.jpg"; newRecord.thumbnailName = "new.thumbnail"; newRecord.updatedAt = newer.updatedAt
        try native(directory).transaction { context, _ in
            for value in [older, newer] { let row = NativeDestination(); row.id = value.id; row.value = try JSONEncoder().encode(value); context.insert(row) }
            for (value, bytes) in [(oldRecord, Data([1])), (newRecord, Data([2]))] {
                let row = NativeRecord(); row.id = value.id; row.value = try JSONEncoder().encode(value)
                row.thumbnail = bytes; row.thumbnailByteCount = Int64(bytes.count); context.insert(row)
            }
        }
        let result = try await store.snapshot(), generation = try await store.accountGeneration()
        #expect(result.destinations == [newer] && result.records == [newRecord])
        #expect(try await store.thumbnailData(for: newRecord, expectedGeneration: generation) == Data([2]))
        // Two devices may migrate identical metadata, while only one still has
        // thumbnail bytes. An equivalent empty row must not hide the available copy.
        try native(directory).transaction { context, _ in
            for row in try context.fetch(FetchDescriptor<NativeRecord>()) {
                let value = try JSONDecoder().decode(UploadRecord.self, from: #require(row.value))
                if value == newRecord { row.thumbnail = nil; row.thumbnailByteCount = 0 }
            }
            let copy = NativeRecord(); copy.id = newRecord.id; copy.value = try JSONEncoder().encode(newRecord)
            copy.thumbnail = Data([2]); copy.thumbnailByteCount = 1; context.insert(copy)
        }
        try await store.clearLocalThumbnailCache(expectedGeneration: generation)
        #expect(try await store.thumbnailData(for: newRecord, expectedGeneration: generation) == Data([2]))
        try native(directory).transaction { context, _ in
            let deleted = NativeDestination(); deleted.id = older.id; deleted.value = try JSONEncoder().encode(older); deleted.deletedAt = .now; context.insert(deleted)
            let purged = NativeRecord(); purged.id = oldRecord.id; purged.value = try JSONEncoder().encode(oldRecord); purged.thumbnailPurgedAt = .now; context.insert(purged)
        }
        #expect(try await store.snapshot().destinations.isEmpty)
        #expect(try await store.snapshot().records.first?.thumbnailName == nil)
        #expect(try await store.thumbnailData(for: newRecord, expectedGeneration: generation) == nil)
    }

    @Test func legacySQLiteImportIsIdempotentAndKeepsTheOriginalSource() async throws {
        let directory = try directory(); defer { try? FileManager.default.removeItem(at: directory) }
        let original = destination(), pending = job(), history = record(), storageID = UUID()
        let snapshot = LibrarySnapshot(destinations: [original], records: [history], jobs: [pending], preferences: .init(defaultDestinationID: original.id))
        struct Legacy: Encodable { let schemaVersion = 1; let localStorageID: UUID; let accountID: String; let snapshot: LibrarySnapshot }
        let payload = try JSONEncoder().encode(Legacy(localStorageID: storageID, accountID: "old-account", snapshot: snapshot))
        let file = directory.appendingPathComponent("library.sqlite")
        try writeLegacy(payload, to: file)
        let originalBytes = try Data(contentsOf: file)
        // This synthetic source has no credentialID, so migration never reads Keychain.
        let vault = CredentialVault(service: "UPicSyntheticMigration-\(UUID())")
        let store = try LibraryStore(directory: directory, legacyVault: vault)
        let result = try await store.snapshot()
        #expect(result.destinations == [original] && result.records == [history] && result.jobs == [pending])
        #expect(try await store.cloudAccountID() == "old-account")
        #expect(try store.thumbnailURL(named: "test.thumbnail").deletingLastPathComponent().lastPathComponent == storageID.uuidString)
        try await store.deleteDestination(id: original.id)
        let reopened = try LibraryStore(directory: directory, legacyVault: vault)
        let after = try await reopened.snapshot()
        #expect(after.destinations.isEmpty && after.records.count == 1 && after.jobs.count == 1)
        #expect(try Data(contentsOf: file) == originalBytes)
    }

    private func writeLegacy(_ data: Data, to file: URL) throws {
        var database: OpaquePointer?
        guard sqlite3_open(file.path, &database) == SQLITE_OK, let database else { throw LegacyLibraryReadError.database(SQLITE_ERROR) }
        defer { sqlite3_close(database) }
        guard sqlite3_exec(database, "CREATE TABLE library_state (id INTEGER PRIMARY KEY, payload BLOB NOT NULL)", nil, nil, nil) == SQLITE_OK else { throw LegacyLibraryReadError.database(SQLITE_ERROR) }
        var query: OpaquePointer?
        guard sqlite3_prepare_v2(database, "INSERT INTO library_state VALUES (1, ?)", -1, &query, nil) == SQLITE_OK, let query else { throw LegacyLibraryReadError.database(SQLITE_ERROR) }
        defer { sqlite3_finalize(query) }
        let bound = data.withUnsafeBytes { sqlite3_bind_blob64(query, 1, $0.baseAddress, UInt64($0.count), unsafeBitCast(-1, to: sqlite3_destructor_type.self)) }
        guard bound == SQLITE_OK, sqlite3_step(query) == SQLITE_DONE else { throw LegacyLibraryReadError.database(SQLITE_ERROR) }
    }
}
