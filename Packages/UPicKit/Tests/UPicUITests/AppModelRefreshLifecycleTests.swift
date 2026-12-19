import Foundation
import Observation
import Testing
import UPicData
import UPicDomain
@testable import UPicPlugins
@testable import UPicUI

@Suite("AppModel refresh stability and iOS background lifecycle", .serialized)
@MainActor
struct AppModelRefreshLifecycleTests {
    private func makeFixtureDirectory() throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("UPicRefreshLifecycle-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    private func writePlugin(at root: URL, id: String, version: String) throws -> URL {
        let dir = root.appendingPathComponent("\(id)-\(version)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let manifest = """
        {
          "id": "\(id)",
          "name": "\(id.uppercased())",
          "version": "\(version)",
          "sdkVersion": 1,
          "publisher": "uPic Test",
          "description": "Test plugin",
          "entry": "plugin.js",
          "allowedHosts": ["example.com"],
          "endpointFields": [],
          "fields": []
        }
        """
        try Data(manifest.utf8).write(to: dir.appendingPathComponent("manifest.json"))
        try Data("globalThis.uPicPlugin = { prepareUpload() { return { method: 'PUT', url: 'https://example.com/a', body: { kind: 'file' } }; }, parseResponse() { return { url: 'https://example.com/a' }; } };".utf8)
            .write(to: dir.appendingPathComponent("plugin.js"))
        return dir
    }

    @Test func unchangedRefreshTriggersZeroObservableInvalidations() async throws {
        let dir = try makeFixtureDirectory()
        defer { try? FileManager.default.removeItem(at: dir) }

        let model = try AppModel(directory: dir, allowsCloudSync: false, entitlementSource: .sharedSnapshot)
        await model.refresh()

        final class InvalidationFlag: @unchecked Sendable {
            private let lock = NSLock()
            private var value = false
            var triggered: Bool { lock.withLock { value } }
            func mark() { lock.withLock { value = true } }
        }
        let invalidated = InvalidationFlag()
        withObservationTracking {
            _ = model.snapshot
            _ = model.records
            _ = model.recordsRevision
            _ = model.destinations
            _ = model.jobs
            _ = model.uploadBatches
            _ = model.preferences
            _ = model.snapshotGeneration
            _ = model.plugins
            _ = model.pendingPlugins
            _ = model.disabledPlugins
            _ = model.installedPluginVersions
            _ = model.untrustedPluginIDs
            _ = model.pluginIssues
            _ = model.trustedVersionKeys
            _ = model.automaticUpdatesEnabledIDs
            _ = model.updateSources
            _ = model.syncPhase
            _ = model.syncMessage
            _ = model.lastExport
            _ = model.lastImport
        } onChange: {
            invalidated.mark()
        }

        // Calling refresh repeatedly when nothing changed must not invalidate
        // SwiftUI views (which previously caused live iOS context menus to flicker).
        await model.refresh(includePlugins: false)
        await model.refresh(includePlugins: true)
        #expect(!invalidated.triggered)

        // Real mutations MUST still invalidate observation cleanly.
        let generation = try #require(model.snapshotGeneration)
        let destination = Destination(name: "Demo", pluginID: "s3")
        try await model.store.saveDestination(destination, expectedGeneration: generation)
        await model.refresh()
        #expect(invalidated.triggered)
        #expect(model.destinations.count == 1)
    }

    @Test func backgroundTransitionPausesMonitoringAndDrainsCleanly() async throws {
        let dir = try makeFixtureDirectory()
        defer { try? FileManager.default.removeItem(at: dir) }

        let model = try AppModel(directory: dir, allowsCloudSync: false, entitlementSource: .sharedSnapshot)
        model.setForegroundActive(false)
        await model.start()

        // While backgrounded with no active uploads, monitorChanges stays parked
        // and does not acquire App Group locks for background polling.
        try await Task.sleep(for: .milliseconds(150))
        #expect(model.snapshotGeneration == nil)

        // Returning to foreground immediately wakes monitorChanges and refreshes.
        model.setForegroundActive(true)
        let deadline = ContinuousClock.now.advanced(by: .seconds(15))
        while model.snapshotGeneration == nil && ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(25))
        }
        #expect(model.snapshotGeneration != nil)

        // Pausing again and draining completes cleanly with no deadlock.
        model.setForegroundActive(false)
        await model.drainActiveRefresh()
        model.stopMonitoring()
    }

    @Test func pluginCatalogOverviewResolvesActiveDisabledPendingAndUntrustedUnderSingleLock() async throws {
        let dir = try makeFixtureDirectory()
        defer { try? FileManager.default.removeItem(at: dir) }

        let sources = dir.appendingPathComponent("Sources", isDirectory: true)
        let alpha1 = try writePlugin(at: sources, id: "alpha", version: "1.0.0")
        let alpha2 = try writePlugin(at: sources, id: "alpha", version: "1.1.0")
        let beta1 = try writePlugin(at: sources, id: "beta", version: "1.0.0")
        let gamma1 = try writePlugin(at: sources, id: "gamma", version: "1.0.0")

        let catalog = try PluginCatalog(rootDirectory: dir.appendingPathComponent("Catalog", isDirectory: true))
        let beforeStamp = await catalog.catalogFingerprint()
        _ = try await catalog.install(from: alpha1, trust: true)
        _ = try await catalog.install(from: alpha2, trust: false)
        _ = try await catalog.install(from: beta1, trust: true)
        try await catalog.setEnabled(false, for: "beta")
        _ = try await catalog.install(from: gamma1, trust: false)

        let afterStamp = await catalog.catalogFingerprint()
        #expect(afterStamp != beforeStamp)
        #expect(afterStamp.exists)

        let overview = try await catalog.overview()
        #expect(overview.current.map(\.manifest.id).sorted() == ["alpha", "gamma"])
        #expect(overview.current.first { $0.manifest.id == "alpha" }?.manifest.version == "1.0.0")
        #expect(overview.pending.map { "\($0.manifest.id)@\($0.manifest.version)" } == ["alpha@1.1.0"])
        #expect(overview.disabled.map(\.manifest.id) == ["beta"])
        #expect(overview.untrustedIDs == ["gamma"])
        #expect(overview.issues.isEmpty)
        #expect(overview.trustedVersionKeys == ["alpha@1.0.0", "beta@1.0.0"])
    }

    @Test func eventDrivenMonitoringRespondsImmediatelyToStoreAndCatalogMutations() async throws {
        let dir = try makeFixtureDirectory()
        defer { try? FileManager.default.removeItem(at: dir) }

        let model = try AppModel(directory: dir, allowsCloudSync: false, entitlementSource: .sharedSnapshot)
        model.monitorCoalesceDelay = .milliseconds(30)
        defer { model.stopMonitoring() }

        // Pre-preparing before start() (like ShareUploadView) skips duplicate prepareAutomaticSync().
        await model.prepareAutomaticSync()
        #expect(model.prepareAutomaticSyncExecutionCountForTesting == 1)
        #expect(model.snapshotGeneration != nil)
        #expect(model.hasLoadedPluginInventory)

        await model.start()
        try await Task.sleep(for: .milliseconds(80))
        #expect(model.prepareAutomaticSyncExecutionCountForTesting == 1)

        // Store mutation triggers an event-driven refresh promptly without touching PluginCatalog.
        let pluginRefreshesBeforeStoreMutation = model.pluginInventoryRefreshCountForTesting
        let generation = try #require(model.snapshotGeneration)
        let savedDest = Destination(name: "Event Target", pluginID: "s3")
        try await model.store.saveDestination(savedDest, expectedGeneration: generation)

        let storeDeadline = ContinuousClock.now.advanced(by: .seconds(10))
        while !model.destinations.contains(where: { $0.id == savedDest.id }) && ContinuousClock.now < storeDeadline {
            try await Task.sleep(for: .milliseconds(20))
        }
        #expect(model.destinations.contains(where: { $0.id == savedDest.id }))
        #expect(model.pluginInventoryRefreshCountForTesting == pluginRefreshesBeforeStoreMutation)

        // Catalog mutation triggers a plugin-only refresh promptly without a full DB snapshot.
        let sources = dir.appendingPathComponent("Sources", isDirectory: true)
        let pluginSource = try writePlugin(at: sources, id: "event.plugin", version: "1.0.0")
        _ = try await model.catalog.install(from: pluginSource, trust: true)

        let catalogDeadline = ContinuousClock.now.advanced(by: .seconds(10))
        while !model.trustedVersionKeys.contains("event.plugin@1.0.0") && ContinuousClock.now < catalogDeadline {
            try await Task.sleep(for: .milliseconds(20))
        }
        #expect(model.plugins.contains(where: { $0.manifest.id == "event.plugin" }))
        #expect(model.trustedVersionKeys.contains("event.plugin@1.0.0"))
    }

    @Test func idleMonitoringHasZeroPeriodicPollingAndTargetedEventDispatch() async throws {
        let dir = try makeFixtureDirectory()
        defer { try? FileManager.default.removeItem(at: dir) }

        var libraryContinuation: AsyncStream<LibraryChangeKind>.Continuation?
        var catalogContinuation: AsyncStream<Void>.Continuation?
        let libraryStream = AsyncStream<LibraryChangeKind> { libraryContinuation = $0 }
        let catalogStream = AsyncStream<Void> { catalogContinuation = $0 }

        let model = try AppModel(directory: dir, allowsCloudSync: false, entitlementSource: .sharedSnapshot)
        model.monitorCoalesceDelay = .milliseconds(40)
        model.monitorEventStreamsForTesting = { (libraryStream, catalogStream) }
        defer {
            libraryContinuation?.finish()
            catalogContinuation?.finish()
            model.stopMonitoring()
        }

        await model.prepareAutomaticSync()
        await model.start()
        try await Task.sleep(for: .milliseconds(100))

        let baselineRefresh = model.refreshCountForTesting
        let baselinePlugins = model.pluginInventoryRefreshCountForTesting
        let baselineSync = model.syncStatusRefreshCountForTesting
        #expect(model.prepareAutomaticSyncExecutionCountForTesting == 1)

        // Sitting completely idle for >1.25s must trigger ZERO periodic wakeups (no 1s/5s/30s timers).
        try await Task.sleep(for: .milliseconds(1250))
        #expect(model.refreshCountForTesting == baselineRefresh)
        #expect(model.pluginInventoryRefreshCountForTesting == baselinePlugins)
        #expect(model.syncStatusRefreshCountForTesting == baselineSync)

        // A `.syncStatus`-only event refreshes sync status without reading DB snapshot or PluginCatalog.
        libraryContinuation?.yield(.syncStatus)
        let syncDeadline = ContinuousClock.now.advanced(by: .seconds(5))
        while model.syncStatusRefreshCountForTesting == baselineSync && ContinuousClock.now < syncDeadline {
            try await Task.sleep(for: .milliseconds(15))
        }
        #expect(model.syncStatusRefreshCountForTesting == baselineSync + 1)
        #expect(model.refreshCountForTesting == baselineRefresh)
        #expect(model.pluginInventoryRefreshCountForTesting == baselinePlugins)

        // A rapid burst of `.library` events coalesces into ONE DB snapshot refresh with zero PluginCatalog reads.
        for _ in 0..<8 {
            libraryContinuation?.yield(.library)
        }
        let burstDeadline = ContinuousClock.now.advanced(by: .seconds(5))
        while model.refreshCountForTesting == baselineRefresh && ContinuousClock.now < burstDeadline {
            try await Task.sleep(for: .milliseconds(15))
        }
        try await Task.sleep(for: .milliseconds(100))
        #expect(model.refreshCountForTesting == baselineRefresh + 1)
        #expect(model.pluginInventoryRefreshCountForTesting == baselinePlugins)
    }

    @Test func granularObservableIsolationSeparatesJobsRecordsDestinationsAndPreferences() async throws {
        let dir = try makeFixtureDirectory()
        defer { try? FileManager.default.removeItem(at: dir) }

        let model = try AppModel(directory: dir, allowsCloudSync: false, entitlementSource: .sharedSnapshot)
        await model.refresh(includePlugins: true)
        let generation = try #require(model.snapshotGeneration)

        final class Flag: @unchecked Sendable {
            private let lock = NSLock()
            private var value = false
            var hit: Bool { lock.withLock { value } }
            func mark() { lock.withLock { value = true } }
        }

        func observeSlices() -> (jobs: Flag, records: Flag, destinations: Flag, preferences: Flag) {
            let jobs = Flag(), records = Flag(), destinations = Flag(), preferences = Flag()
            withObservationTracking {
                _ = model.jobs
                _ = model.uploadBatches
            } onChange: { jobs.mark() }
            withObservationTracking {
                _ = model.records
                _ = model.recordsRevision
            } onChange: { records.mark() }
            withObservationTracking {
                _ = model.destinations
            } onChange: { destinations.mark() }
            withObservationTracking {
                _ = model.preferences
            } onChange: { preferences.mark() }
            return (jobs, records, destinations, preferences)
        }

        // 1. Mutating jobs must ONLY invalidate jobs/uploadBatches observers.
        let target = Destination(name: "Bucket", pluginID: "s3")
        let s1 = observeSlices()
        let job = UploadJob(destination: target, pluginVersion: "1.0.0", filename: "a.png", stagedFileName: "a.png", objectKey: "a.png")
        try await model.store.saveJob(job, expectedGeneration: generation)
        await model.refresh()
        #expect(s1.jobs.hit)
        #expect(!s1.records.hit)
        #expect(!s1.destinations.hit)
        #expect(!s1.preferences.hit)
        #expect(model.uploadBatches.count == 1)

        // 2. Mutating records must ONLY invalidate records/recordsRevision observers.
        let revBefore = model.recordsRevision
        let s2 = observeSlices()
        let record = UploadRecord(destinationID: target.id, destinationName: target.name, pluginID: "s3",
                                  filename: "a.png", mimeType: "image/png", byteCount: 128,
                                  url: "https://cdn.example.invalid/a.png")
        try await model.store.saveRecord(record, expectedGeneration: generation)
        await model.refresh()
        #expect(!s2.jobs.hit)
        #expect(s2.records.hit)
        #expect(!s2.destinations.hit)
        #expect(!s2.preferences.hit)
        #expect(model.recordsRevision == revBefore + 1)

        // 3. Mutating preferences must ONLY invalidate preferences observers.
        let s3 = observeSlices()
        try await model.store.updatePreferences(changes: [.outputFormat(.markdown)], expectedGeneration: generation)
        await model.refresh()
        #expect(!s3.jobs.hit)
        #expect(!s3.records.hit)
        #expect(!s3.destinations.hit)
        #expect(s3.preferences.hit)
        #expect(model.preferences.outputFormat == .markdown)

        // 4. Mutating destinations must ONLY invalidate destinations observers.
        let s4 = observeSlices()
        try await model.store.saveDestination(target, expectedGeneration: generation)
        await model.refresh()
        #expect(!s4.jobs.hit)
        #expect(!s4.records.hit)
        #expect(s4.destinations.hit)
        #expect(!s4.preferences.hit)
    }

    @Test func existingRecordMatchesUploadJobRecordResolverPrecedenceInO1() async throws {
        let dir = try makeFixtureDirectory()
        defer { try? FileManager.default.removeItem(at: dir) }

        let model = try AppModel(directory: dir, allowsCloudSync: false, entitlementSource: .sharedSnapshot)
        await model.refresh()
        let generation = try #require(model.snapshotGeneration)

        let destA = Destination(name: "A", pluginID: "s3")
        let destB = Destination(name: "B", pluginID: "oss")
        let sharedURL = "https://cdn.example.invalid/shared.png"
        let fallbackURL = "https://cdn.example.invalid/fallback.png"

        let exactJobID = UUID()
        let recordExact = UploadRecord(
            id: exactJobID,
            destinationID: destB.id,
            destinationName: "B",
            pluginID: "oss",
            filename: "exact.png",
            mimeType: "image/png",
            byteCount: 10,
            url: "https://cdn.example.invalid/different.png",
            createdAt: Date(timeIntervalSince1970: 100),
            updatedAt: Date(timeIntervalSince1970: 100)
        )
        let recordSharedOther = UploadRecord(
            destinationID: destB.id,
            destinationName: "B",
            pluginID: "oss",
            filename: "other.png",
            mimeType: "image/png",
            byteCount: 20,
            url: sharedURL,
            createdAt: Date(timeIntervalSince1970: 300),
            updatedAt: Date(timeIntervalSince1970: 300)
        )
        let recordSharedSame = UploadRecord(
            destinationID: destA.id,
            destinationName: "A",
            pluginID: "s3",
            filename: "same.png",
            mimeType: "image/png",
            byteCount: 30,
            url: sharedURL,
            createdAt: Date(timeIntervalSince1970: 200),
            updatedAt: Date(timeIntervalSince1970: 200)
        )
        let recordFallback = UploadRecord(
            destinationID: destB.id,
            destinationName: "B",
            pluginID: "oss",
            filename: "fallback.png",
            mimeType: "image/png",
            byteCount: 40,
            url: fallbackURL,
            createdAt: Date(timeIntervalSince1970: 150),
            updatedAt: Date(timeIntervalSince1970: 150)
        )

        for record in [recordExact, recordSharedOther, recordSharedSame, recordFallback] {
            try await model.store.saveRecord(record, expectedGeneration: generation)
        }
        await model.refresh()

        let jobs: [UploadJob] = [
            // Exact ID match wins even when resultURL points to another record.
            UploadJob(id: exactJobID, destination: destA, pluginVersion: "1.0.0", filename: "exact.png",
                      stagedFileName: "exact.png", objectKey: "exact.png", state: .succeeded, resultURL: sharedURL),
            // Same URL + same destinationID wins over newer record with same URL + different destinationID.
            UploadJob(destination: destA, pluginVersion: "1.0.0", filename: "same.png",
                      stagedFileName: "same.png", objectKey: "same.png", state: .succeeded, resultURL: sharedURL),
            // Same URL fallback when no record shares destinationID.
            UploadJob(destination: destA, pluginVersion: "1.0.0", filename: "fallback.png",
                      stagedFileName: "fallback.png", objectKey: "fallback.png", state: .succeeded, resultURL: fallbackURL),
            // Nil resultURL with non-matching ID returns nil.
            UploadJob(destination: destA, pluginVersion: "1.0.0", filename: "queued.png",
                      stagedFileName: "queued.png", objectKey: "queued.png", state: .queued, resultURL: nil),
            // Unmatched URL returns nil.
            UploadJob(destination: destA, pluginVersion: "1.0.0", filename: "missing.png",
                      stagedFileName: "missing.png", objectKey: "missing.png", state: .succeeded, resultURL: "https://cdn.example.invalid/none.png")
        ]

        for job in jobs {
            let expected = UploadJobRecordResolver.existingRecord(for: job, in: model.records)
            let actual = model.existingRecord(for: job)
            #expect(actual == expected)
        }
        #expect(model.existingRecord(for: jobs[0])?.id == recordExact.id)
        #expect(model.existingRecord(for: jobs[1])?.id == recordSharedSame.id)
        #expect(model.existingRecord(for: jobs[2])?.id == recordFallback.id)
        #expect(model.existingRecord(for: jobs[3]) == nil)
        #expect(model.existingRecord(for: jobs[4]) == nil)
    }

    @Test func rapidForegroundBackgroundCancellationPreservesReplacementTokenAndDrainsSafely() async throws {
        let dir = try makeFixtureDirectory()
        defer { try? FileManager.default.removeItem(at: dir) }

        var libraryContinuation: AsyncStream<LibraryChangeKind>.Continuation?
        var catalogContinuation: AsyncStream<Void>.Continuation?
        let libraryStream = AsyncStream<LibraryChangeKind> { libraryContinuation = $0 }
        let catalogStream = AsyncStream<Void> { catalogContinuation = $0 }

        let model = try AppModel(directory: dir, allowsCloudSync: false, entitlementSource: .sharedSnapshot)
        model.monitorCoalesceDelay = .milliseconds(10)
        model.monitorEventStreamsForTesting = { (libraryStream, catalogStream) }

        var hookContinuations: [CheckedContinuation<Void, Never>] = []
        defer {
            while !hookContinuations.isEmpty {
                hookContinuations.removeFirst().resume()
            }
            libraryContinuation?.finish()
            catalogContinuation?.finish()
            model.stopMonitoring()
        }

        await model.prepareAutomaticSync()
        await model.start()
        try await Task.sleep(for: .milliseconds(50))

        model.shouldRefreshPluginsHookForTesting = {
            await withCheckedContinuation { continuation in
                hookContinuations.append(continuation)
            }
        }

        let baselineRefresh = model.refreshCountForTesting
        let baselinePlugins = model.pluginInventoryRefreshCountForTesting

        // Trigger flush task1 and wait until it suspends mid-flight before refresh().
        catalogContinuation?.yield(())
        let waitTask1 = ContinuousClock.now.advanced(by: .seconds(5))
        while hookContinuations.count < 1 && ContinuousClock.now < waitTask1 {
            try await Task.sleep(for: .milliseconds(10))
        }
        #expect(hookContinuations.count == 1)
        #expect(model.hasTrackedMonitorCoalesceTaskForTesting)
        #expect(model.activeMonitorFlushCountForTesting == 1)

        // Rapid .inactive -> .active cancels task1 and immediately installs replacement task2.
        model.setForegroundActive(false)
        model.setForegroundActive(true)
        let waitTask2 = ContinuousClock.now.advanced(by: .seconds(5))
        while hookContinuations.count < 2 && ContinuousClock.now < waitTask2 {
            try await Task.sleep(for: .milliseconds(10))
        }
        #expect(hookContinuations.count == 2)
        #expect(model.activeMonitorFlushCountForTesting == 2)
        #expect(model.hasTrackedMonitorCoalesceTaskForTesting)

        // Release task1 first so its defer unwinds while task2 is still running.
        // Token-guarded cleanup must NOT clobber task2's tracked reference, and
        // task1 must exit without touching store/catalog locks.
        hookContinuations.removeFirst().resume()
        let waitTask1Exit = ContinuousClock.now.advanced(by: .seconds(5))
        while model.activeMonitorFlushCountForTesting > 1 && ContinuousClock.now < waitTask1Exit {
            try await Task.sleep(for: .milliseconds(10))
        }
        #expect(model.activeMonitorFlushCountForTesting == 1)
        #expect(model.hasTrackedMonitorCoalesceTaskForTesting)
        #expect(model.refreshCountForTesting == baselineRefresh)
        #expect(model.pluginInventoryRefreshCountForTesting == baselinePlugins)

        // Transitioning to background cancels task2, and drainActiveRefresh() must wait
        // until task2 finishes unwinding (preventing any post-drain 0xdead10cc DB lock).
        model.setForegroundActive(false)
        var drainCompleted = false
        let drainTask = Task { @MainActor in
            await model.drainActiveRefresh()
            drainCompleted = true
        }
        try await Task.sleep(for: .milliseconds(60))
        #expect(!drainCompleted)

        // Release task2; drain finishes cleanly with zero post-cancellation DB/catalog locks.
        hookContinuations.removeFirst().resume()
        await drainTask.value
        #expect(drainCompleted)
        #expect(model.activeMonitorFlushCountForTesting == 0)
        #expect(!model.hasTrackedMonitorCoalesceTaskForTesting)
        #expect(model.refreshCountForTesting == baselineRefresh)
        #expect(model.pluginInventoryRefreshCountForTesting == baselinePlugins)
    }

    @Test func cancelledRefreshAndCancelActiveRefreshSkipStoreAndCatalogAccess() async throws {
        let dir = try makeFixtureDirectory()
        defer { try? FileManager.default.removeItem(at: dir) }

        var libraryContinuation: AsyncStream<LibraryChangeKind>.Continuation?
        var catalogContinuation: AsyncStream<Void>.Continuation?
        let libraryStream = AsyncStream<LibraryChangeKind> { libraryContinuation = $0 }
        let catalogStream = AsyncStream<Void> { catalogContinuation = $0 }

        let model = try AppModel(directory: dir, allowsCloudSync: false, entitlementSource: .sharedSnapshot)
        model.monitorCoalesceDelay = .milliseconds(10)
        model.monitorEventStreamsForTesting = { (libraryStream, catalogStream) }

        var hookContinuation: CheckedContinuation<Void, Never>?
        defer {
            hookContinuation?.resume()
            hookContinuation = nil
            libraryContinuation?.finish()
            catalogContinuation?.finish()
            model.stopMonitoring()
        }

        await model.prepareAutomaticSync()
        await model.start()
        try await Task.sleep(for: .milliseconds(50))

        let baselineRefresh = model.refreshCountForTesting
        let baselinePlugins = model.pluginInventoryRefreshCountForTesting

        // Calling refresh() from an already-cancelled task must exit before acquiring DB/catalog locks.
        let preCancelled = Task { @MainActor in
            withUnsafeCurrentTask { $0?.cancel() }
            await model.refresh(includePlugins: true)
        }
        await preCancelled.value
        #expect(model.refreshCountForTesting == baselineRefresh)
        #expect(model.pluginInventoryRefreshCountForTesting == baselinePlugins)

        // Expiration cancellation via cancelActiveRefresh() cancels an in-flight monitor flush
        // and drainActiveRefresh() waits until it exits with zero post-cancel refreshes.
        model.shouldRefreshPluginsHookForTesting = {
            await withCheckedContinuation { continuation in
                hookContinuation = continuation
            }
        }
        libraryContinuation?.yield(.library)
        catalogContinuation?.yield(())
        let waitHook = ContinuousClock.now.advanced(by: .seconds(5))
        while hookContinuation == nil && ContinuousClock.now < waitHook {
            try await Task.sleep(for: .milliseconds(10))
        }
        #expect(hookContinuation != nil)

        model.cancelActiveRefresh()
        var drainDone = false
        let drainTask = Task { @MainActor in
            await model.drainActiveRefresh()
            drainDone = true
        }
        try await Task.sleep(for: .milliseconds(60))
        #expect(!drainDone)

        hookContinuation?.resume()
        hookContinuation = nil
        await drainTask.value
        #expect(drainDone)
        #expect(model.activeMonitorFlushCountForTesting == 0)
        #expect(model.refreshCountForTesting == baselineRefresh)
        #expect(model.pluginInventoryRefreshCountForTesting == baselinePlugins)
    }

    #if os(macOS)
    @Test func retriesCopyOnlyNewSuccessfulAttemptsAndSuppressedResultsNeverCopy() async throws {
        let dir = try makeFixtureDirectory()
        defer { try? FileManager.default.removeItem(at: dir) }
        let model = try AppModel(directory: dir, allowsCloudSync: false, entitlementSource: .sharedSnapshot)
        var copies: [String] = []
        model.autoCopyHandlerForTesting = { copies.append($0); return true }
        let generation = try await model.store.accountGeneration()
        try await model.store.updatePreferences(changes: [.copyAfterUpload(true), .outputFormat(.url)], expectedGeneration: generation)
        await model.refresh()
        let first = UploadJob(destination: Destination(name: "Target", pluginID: "fixture"), pluginVersion: "1",
                              filename: "a", stagedFileName: "a", objectKey: "a", state: .succeeded,
                              resultURL: "https://example.invalid/a")
        var retry = UploadJob(batchID: first.batchID, position: 1, destination: first.destination, pluginVersion: "1",
                              filename: "b", stagedFileName: "b", objectKey: "b", state: .failed)
        try await model.store.saveJob(first, expectedGeneration: generation)
        try await model.store.saveJob(retry, expectedGeneration: generation)
        await model.refresh()
        #expect(copies == ["https://example.invalid/a"])
        #expect(model.autoCopiedBatchIDs == [first.batchID])
        for state in [UploadState.cancelled, .uncertain, .failed] {
            retry.attemptID = UUID()
            retry.state = state
            try await model.store.saveJob(retry, expectedGeneration: generation)
            await model.refresh()
            #expect(copies.count == 1)
            #expect(model.autoCopiedBatchIDs.isEmpty)
        }
        retry.attemptID = UUID()
        retry.state = .succeeded
        retry.resultURL = "https://example.invalid/b"
        try await model.store.saveJob(retry, expectedGeneration: generation)
        await model.refresh()
        #expect(copies == ["https://example.invalid/a", "https://example.invalid/b"])
        #expect(model.autoCopiedBatchIDs == [first.batchID])
        try await model.store.deleteJob(id: first.id, expectedGeneration: generation)
        var automation = first
        automation.batchID = UUID()
        automation.id = UUID()
        automation.suppressAutoCopy = true
        try await model.store.saveJob(automation, expectedGeneration: generation)
        await model.refresh()
        #expect(copies.count == 2)
        #expect(!model.autoCopiedBatchIDs.contains(automation.batchID))
    }

    @Test func copiedBatchesArePrunedWhenJobsAreRemoved() async throws {
        let dir = try makeFixtureDirectory()
        defer { try? FileManager.default.removeItem(at: dir) }

        let model = try AppModel(directory: dir, allowsCloudSync: false, entitlementSource: .sharedSnapshot)
        let target = Destination(name: "Mac Target", pluginID: "s3")
        let generation = try await model.store.accountGeneration()
        try await model.store.updatePreferences(changes: [.copyAfterUpload(false)], expectedGeneration: generation)

        let batchA = UUID()
        let jobA = UploadJob(batchID: batchA, destination: target, pluginVersion: "1.0.0", filename: "a.png",
                             stagedFileName: "a.png", objectKey: "a.png", state: .succeeded,
                             resultURL: "https://cdn.example.invalid/a.png")
        try await model.store.saveJob(jobA, expectedGeneration: generation)
        await model.refresh()
        #expect(model.copiedBatchIDsForTesting == [batchA])

        let batchB = UUID()
        var jobB = UploadJob(batchID: batchB, destination: target, pluginVersion: "1.0.0", filename: "b.png",
                             stagedFileName: "b.png", objectKey: "b.png", state: .uploading)
        try await model.store.saveJob(jobB, expectedGeneration: generation)
        await model.refresh()
        #expect(model.copiedBatchIDsForTesting == [batchA])

        jobB.state = .succeeded
        jobB.resultURL = "https://cdn.example.invalid/b.png"
        try await model.store.saveJob(jobB, expectedGeneration: generation)
        await model.refresh()
        #expect(model.copiedBatchIDsForTesting == [batchA, batchB])

        // Removing batch A from the store prunes its UUID from copiedBatches & autoCopiedBatchIDs.
        try await model.store.deleteJob(id: jobA.id, expectedGeneration: generation)
        await model.refresh()
        #expect(model.copiedBatchIDsForTesting == [batchB])
        #expect(!model.autoCopiedBatchIDs.contains(batchA))
    }
    #endif
}
