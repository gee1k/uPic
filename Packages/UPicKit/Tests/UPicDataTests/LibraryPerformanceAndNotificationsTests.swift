import CoreData
import Darwin
import Foundation
import SwiftData
import Testing
import UPicDomain
@testable import UPicData

@Suite(.serialized)
struct LibraryPerformanceAndNotificationsTests {
    private func directory() throws -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("UPicPerfDataTests-\(UUID())")
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    private func makeDestination(name: String = "Synthetic S3") -> Destination {
        Destination(
            name: name,
            pluginID: "app.upic.s3",
            configuration: ["endpoint": "https://storage.example.test", "bucket": "demo"]
        )
    }

    private func makeRecord(id: UUID = UUID(), thumbnailName: String? = nil) -> UploadRecord {
        UploadRecord(
            id: id,
            destinationID: UUID(),
            destinationName: "Synthetic S3",
            pluginID: "app.upic.s3",
            filename: "photo.jpg",
            mimeType: "image/jpeg",
            byteCount: 256,
            url: "https://cdn.example.test/photo.jpg",
            thumbnailName: thumbnailName
        )
    }

    private func makeJob(id: UUID = UUID(), destination: Destination, state: UploadState = .uploading,
                         progress: Double = 0, attemptID: UUID? = nil, position: Int = 0,
                         createdAt: Date = .now) -> UploadJob {
        UploadJob(
            id: id,
            position: position,
            destination: destination,
            pluginVersion: "1.0.0",
            filename: "photo.jpg",
            stagedFileName: "\(id.uuidString.lowercased()).input",
            objectKey: "2026/photo.jpg",
            state: state,
            progress: progress,
            createdAt: createdAt,
            attemptID: attemptID
        )
    }

    @Test func batchHistoryDeletionCommitsOnceAndPurgesOnlySelectedThumbnails() async throws {
        let dir = try directory(); defer { try? FileManager.default.removeItem(at: dir) }
        let store = try LibraryStore(directory: dir, allowsCloudSync: false)
        let generation = try await store.accountGeneration()
        let ids = [UUID(), UUID(), UUID()]
        var records: [UploadRecord] = []
        var paths: [URL] = []
        for id in ids {
            let name = try await store.writeThumbnail(Data([1, 2, 3]), for: id)
            paths.append(try store.thumbnailURL(named: name))
            let record = makeRecord(id: id, thumbnailName: name)
            records.append(record)
            try await store.saveRecord(record)
        }
        // A second device independently imported the first item.
        let duplicate = records[0]
        try store.nativePersistence.transaction { context, _ in
            let row = NativeRecord()
            row.id = duplicate.id
            row.value = try JSONEncoder().encode(duplicate)
            row.thumbnail = Data([4, 5, 6])
            context.insert(row)
        }
        let before = store.nativePersistence.transactionCount
        try await store.deleteRecords(ids: [ids[0], ids[1], UUID()], expectedGeneration: generation)
        #expect(store.nativePersistence.transactionCount == before + 1)
        #expect(paths.map { FileManager.default.fileExists(atPath: $0.path) } == [false, false, true])
        try store.nativePersistence.transaction { context, _ in
            let rows = try context.fetch(FetchDescriptor<NativeRecord>()).filter { $0.id != ids[2] }
            #expect(rows.count == 3)
            #expect(rows.allSatisfy { $0.deletedAt != nil && $0.thumbnailPurgedAt != nil && $0.thumbnail == nil })
        }
        try await store.saveRecord(duplicate)
        let reopened = try LibraryStore(directory: dir, allowsCloudSync: false)
        #expect(try await reopened.snapshot().records.map(\.id) == [ids[2]])
    }

    @Test func deletingLargeHistorySelectionKeepsOneAtomicCommit() async throws {
        let dir = try directory(); defer { try? FileManager.default.removeItem(at: dir) }
        let store = try LibraryStore(directory: dir, allowsCloudSync: false)
        let generation = try await store.accountGeneration()
        let ids = Set((0..<1_100).map { _ in UUID() })
        let retained = makeRecord()
        try store.nativePersistence.transaction { context, _ in
            for id in ids.union([retained.id]) {
                let row = NativeRecord()
                row.id = id
                row.value = try JSONEncoder().encode(makeRecord(id: id))
                context.insert(row)
            }
        }
        let before = store.nativePersistence.transactionCount
        try await store.deleteRecords(ids: ids, expectedGeneration: generation)
        #expect(store.nativePersistence.transactionCount == before + 1)
        #expect(try await store.snapshot().records.map(\.id) == [retained.id])
    }

    @Test func snapshotWithGenerationPerformsSingleTransactionAndRecoversPendingReceipts() async throws {
        let dir = try directory(); defer { try? FileManager.default.removeItem(at: dir) }
        let store = try LibraryStore(directory: dir)
        let dest = makeDestination()
        let rec = makeRecord()
        let job = makeJob(destination: dest, state: .queued)
        try await store.saveDestination(dest)
        try await store.saveRecord(rec)
        try await store.saveJob(job)
        try await store.savePreferences(.init(defaultDestinationID: dest.id, outputFormat: .markdown))

        let txBefore = store.nativePersistence.transactionCount
        let (generation, snapshot) = try await store.snapshotWithGeneration()
        let txAfter = store.nativePersistence.transactionCount

        #expect(txAfter - txBefore == 1, "snapshotWithGeneration must complete in a single persistence transaction")
        #expect(generation == (try await store.accountGeneration()))
        #expect(snapshot.destinations.map(\.id) == [dest.id])
        #expect(snapshot.records.map(\.id) == [rec.id])
        #expect(snapshot.jobs.map(\.id) == [job.id])
        #expect(snapshot.preferences.defaultDestinationID == dest.id)
        #expect(snapshot.preferences.outputFormat == .markdown)

        // Simulate an interrupted completion receipt and verify snapshotWithGeneration recovers it.
        let completedJob = makeJob(destination: dest, state: .succeeded, progress: 1)
        let receiptRecord = makeRecord(id: completedJob.id)
        try store.nativePersistence.transaction { context, _ in
            let row = NativeJob()
            row.id = completedJob.id
            row.value = try JSONEncoder().encode(completedJob)
            row.completionRecord = try JSONEncoder().encode(receiptRecord)
            context.insert(row)
        }

        let (genAfterRecovery, recovered) = try await store.snapshotWithGeneration()
        #expect(genAfterRecovery == generation)
        #expect(recovered.records.contains { $0.id == receiptRecord.id })

        // Subsequent snapshotWithGeneration is back to a single transaction once receipts are cleared.
        let txBeforeClean = store.nativePersistence.transactionCount
        _ = try await store.snapshotWithGeneration()
        #expect(store.nativePersistence.transactionCount - txBeforeClean == 1)
    }

    @Test func targetedQueriesAndSingleRowUpdateJobProgressWorkAccurately() async throws {
        let dir = try directory(); defer { try? FileManager.default.removeItem(at: dir) }
        let store = try LibraryStore(directory: dir)
        let activeDest = makeDestination(name: "Active")
        let deletedDest = makeDestination(name: "Deleted")
        try await store.saveDestination(activeDest)
        try await store.saveDestination(deletedDest)
        try await store.deleteDestination(id: deletedDest.id)

        let attemptA = UUID()
        let t0 = Date(timeIntervalSince1970: 1_700_000_000)
        let uploadingJob = makeJob(destination: activeDest, state: .uploading, progress: 0.1, attemptID: attemptA, position: 1, createdAt: t0)
        let earlyJob = makeJob(destination: activeDest, state: .succeeded, progress: 1.0, position: 0, createdAt: t0)
        try await store.saveJob(uploadingJob)
        try await store.saveJob(earlyJob)

        let generation = try await store.accountGeneration()

        // Targeted destination lookup returns active destination and hides deleted/missing ones.
        #expect(try await store.destination(id: activeDest.id, expectedGeneration: generation)?.name == "Active")
        #expect(try await store.destination(id: deletedDest.id, expectedGeneration: generation) == nil)
        #expect(try await store.destination(id: UUID(), expectedGeneration: generation) == nil)

        // Targeted jobs & job lookups preserve ordering and avoid decoding history records.
        let allJobs = try await store.jobs(expectedGeneration: generation)
        #expect(allJobs.map(\.id) == [earlyJob.id, uploadingJob.id])
        #expect(try await store.job(id: uploadingJob.id, expectedGeneration: generation)?.progress == 0.1)
        #expect(try await store.job(id: UUID(), expectedGeneration: generation) == nil)

        // Valid monotonic progress update modifies only the target row.
        try await store.updateJobProgress(id: uploadingJob.id, progress: 0.55, expectedGeneration: generation, expectedAttemptID: attemptA)
        #expect(try await store.job(id: uploadingJob.id, expectedGeneration: generation)?.progress == 0.55)
        #expect(try await store.job(id: earlyJob.id, expectedGeneration: generation)?.progress == 1.0)

        // Non-monotonic, equal, NaN, wrong-attempt, and terminal updates are ignored.
        try await store.updateJobProgress(id: uploadingJob.id, progress: 0.40, expectedGeneration: generation, expectedAttemptID: attemptA)
        try await store.updateJobProgress(id: uploadingJob.id, progress: 0.55, expectedGeneration: generation, expectedAttemptID: attemptA)
        try await store.updateJobProgress(id: uploadingJob.id, progress: .nan, expectedGeneration: generation, expectedAttemptID: attemptA)
        try await store.updateJobProgress(id: uploadingJob.id, progress: 0.90, expectedGeneration: generation, expectedAttemptID: UUID())
        try await store.updateJobProgress(id: earlyJob.id, progress: 0.50, expectedGeneration: generation, expectedAttemptID: earlyJob.executionAttemptID)
        #expect(try await store.job(id: uploadingJob.id, expectedGeneration: generation)?.progress == 0.55)
        #expect(try await store.job(id: earlyJob.id, expectedGeneration: generation)?.progress == 1.0)

        // Clamped upper bound works and wrong generation throws accountChanged.
        try await store.updateJobProgress(id: uploadingJob.id, progress: 1.5, expectedGeneration: generation, expectedAttemptID: attemptA)
        #expect(try await store.job(id: uploadingJob.id, expectedGeneration: generation)?.progress == 1.0)

        await #expect(throws: LibraryError.accountChanged) {
            try await store.updateJobProgress(id: uploadingJob.id, progress: 1.0, expectedGeneration: UUID(), expectedAttemptID: attemptA)
        }
    }

    @Test func thumbnailDiskCacheFastPathSkipsSwiftDataTransactionAndNeverRewritesExistingCache() async throws {
        let dir = try directory(); defer { try? FileManager.default.removeItem(at: dir) }
        let store = try LibraryStore(directory: dir)
        let id = UUID()
        let bytes = Data([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A])
        let name = try await store.writeThumbnail(bytes, for: id)
        let record = makeRecord(id: id, thumbnailName: name)
        try await store.saveRecord(record)
        let generation = try await store.accountGeneration()

        // cachedThumbnailURL resolves the valid on-disk file without hitting SwiftData.
        let txBeforeURL = store.nativePersistence.transactionCount
        let cachedURL = try #require(store.cachedThumbnailURL(for: record, expectedGeneration: generation))
        #expect(store.nativePersistence.transactionCount == txBeforeURL)
        #expect(cachedURL == (try store.thumbnailURL(named: name, expectedGeneration: generation)))
        #expect(store.cachedThumbnailURL(for: record, expectedGeneration: UUID()) == nil)

        // Record original inode and mtime to prove writeCache is NOT invoked on a cache hit.
        var beforeStat = stat()
        #expect(lstat(cachedURL.path, &beforeStat) == 0)
        let txBeforeData = store.nativePersistence.transactionCount

        let loaded = try await store.thumbnailData(for: record, expectedGeneration: generation)

        var afterStat = stat()
        #expect(lstat(cachedURL.path, &afterStat) == 0)
        #expect(loaded == bytes)
        #expect(store.nativePersistence.transactionCount == txBeforeData, "Cache hit must not open a SwiftData transaction")
        #expect(afterStat.st_ino == beforeStat.st_ino)
        #expect(afterStat.st_mtimespec.tv_sec == beforeStat.st_mtimespec.tv_sec)
        #expect(afterStat.st_mtimespec.tv_nsec == beforeStat.st_mtimespec.tv_nsec)

        // Empty file on disk is rejected by fast-path and recovers from SwiftData.
        try Data().write(to: cachedURL, options: .atomic)
        #expect(store.cachedThumbnailURL(for: record, expectedGeneration: generation) == nil)
        let txBeforeFallback = store.nativePersistence.transactionCount
        let recovered = try await store.thumbnailData(for: record, expectedGeneration: generation)
        #expect(recovered == bytes)
        #expect(store.nativePersistence.transactionCount == txBeforeFallback + 1)
        #expect(store.cachedThumbnailURL(for: record, expectedGeneration: generation) == cachedURL)
    }

    @Test func changeEventsFiresOnLocalCommitsAccountSwitchCloudKitRemoteChangeAndDarwinAndCleansUp() async throws {
        let dir = try directory(); defer { try? FileManager.default.removeItem(at: dir) }
        let center = NotificationCenter()
        let store = try LibraryStore(directory: dir, notificationCenter: center)

        let collector = EventCollector()
        let stream = await store.changeEvents()
        let consumer = Task {
            for await event in stream {
                collector.append(event)
            }
        }

        // Wait briefly so the stream task has started and subscribed.
        try await Task.sleep(for: .milliseconds(20))
        #expect(store.nativePersistence.activeChangeSubscriberCount >= 1)
        #expect(AppGroupNotifications.activeObserverCount(for: .libraryChanged) >= 1)
        #expect(AppGroupNotifications.activeObserverCount(for: .jobsChanged) >= 1)

        // 1. Local destination save emits .library.
        let dest = makeDestination()
        try await store.saveDestination(dest)
        #expect(await collector.waitFor(.library))

        // 2. Local job progress update emits .jobs.
        let attempt = UUID()
        let job = makeJob(destination: dest, state: .uploading, progress: 0.1, attemptID: attempt)
        try await store.saveJob(job)
        let generation = try await store.accountGeneration()
        collector.clear()
        try await store.updateJobProgress(id: job.id, progress: 0.6, expectedGeneration: generation, expectedAttemptID: attempt)
        #expect(await collector.waitFor(.jobs))

        // 3. Account switch emits .account.
        collector.clear()
        try await store.activateCloudAccount("synthetic-perf-account")
        #expect(await collector.waitFor(.account))

        // 4. CloudKit import completion emits both .syncStatus and .library.
        collector.clear()
        store.nativePersistence.recordCloudKitEvent(
            eventIdentifier: UUID(),
            type: .import,
            endDate: .now,
            succeeded: true
        )
        #expect(await collector.waitFor(.syncStatus))
        #expect(await collector.waitFor(.library))

        // 5. NSPersistentStoreRemoteChange for active Library.sqlite and Local.sqlite emits .library / .jobs.
        let storeURLs = try #require(store.nativePersistence.activeStoreURLs())
        collector.clear()
        center.post(name: .NSPersistentStoreRemoteChange, object: nil, userInfo: [NSPersistentStoreURLKey: storeURLs.library])
        #expect(await collector.waitFor(.library))
        collector.clear()
        center.post(name: .NSPersistentStoreRemoteChange, object: nil, userInfo: [NSPersistentStoreURLKey: storeURLs.local])
        #expect(await collector.waitFor(.jobs))

        // 6. Cross-process Darwin notifications wake changeEvents().
        collector.clear()
        AppGroupNotifications.post(.libraryChanged)
        #expect(await collector.waitFor(.library, timeout: .seconds(2)))
        collector.clear()
        AppGroupNotifications.post(.jobsChanged)
        #expect(await collector.waitFor(.jobs, timeout: .seconds(2)))

        // 7. Cancelling stream cleanly unregisters all observers.
        consumer.cancel()
        await consumer.value
        try await Task.sleep(for: .milliseconds(20))
        #expect(store.nativePersistence.activeChangeSubscriberCount == 0)
        #expect(AppGroupNotifications.activeObserverCount(for: .libraryChanged) == 0)
        #expect(AppGroupNotifications.activeObserverCount(for: .jobsChanged) == 0)
    }
}

private final class EventCollector: @unchecked Sendable {
    private let lock = NSLock()
    private var events: [LibraryChangeKind] = []

    func append(_ kind: LibraryChangeKind) {
        lock.withLock { events.append(kind) }
    }

    func clear() {
        lock.withLock { events.removeAll() }
    }

    func contains(_ kind: LibraryChangeKind) -> Bool {
        lock.withLock { events.contains(kind) }
    }

    func waitFor(_ kind: LibraryChangeKind, timeout: Duration = .seconds(1)) async -> Bool {
        let deadline = ContinuousClock.now.advanced(by: timeout)
        while ContinuousClock.now < deadline {
            if contains(kind) { return true }
            try? await Task.sleep(for: .milliseconds(10))
        }
        return contains(kind)
    }
}
