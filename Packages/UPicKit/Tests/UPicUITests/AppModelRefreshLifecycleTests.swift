import Foundation
import Observation
import Testing
import UPicData
import UPicDomain
@testable import UPicPlugins
@testable import UPicUI

@Suite("AppModel refresh stability and iOS background lifecycle")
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
            _ = model.destinations
            _ = model.jobs
            _ = model.snapshotGeneration
            _ = model.plugins
            _ = model.pendingPlugins
            _ = model.disabledPlugins
            _ = model.installedPluginVersions
            _ = model.untrustedPluginIDs
            _ = model.pluginIssues
            _ = model.syncPhase
            _ = model.syncMessage
            _ = model.lastExport
            _ = model.lastImport
        } onChange: {
            invalidated.mark()
        }

        // Calling refresh repeatedly when nothing changed must not invalidate
        // SwiftUI views (which previously caused live iOS context menus to flicker).
        await model.refresh()
        await model.refresh(includePlugins: false)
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
        let deadline = ContinuousClock.now.advanced(by: .seconds(3))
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
    }
}
