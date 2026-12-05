import Foundation
import Testing
import UPicDomain
import UPicPlugins
import UPicEngine
@testable import UPicUI

@Suite @MainActor struct PluginInventoryRefreshTests {
    @Test func refreshKeepsHealthyPluginsAndReportsBrokenPinnedVersionWithoutFallback() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("upic-plugin-inventory-ui-\(UUID())")
        defer { try? FileManager.default.removeItem(at: root) }
        let model = try AppModel(directory: root.appendingPathComponent("library"), checkpoints: MemoryUploadCheckpointStore())
        func install(_ id: String, _ version: String, trusted: Bool = true) async throws -> PluginPackage {
            let source = root.appendingPathComponent("source-\(id)-\(version)")
            try FileManager.default.createDirectory(at: source, withIntermediateDirectories: true)
            try JSONEncoder().encode(PluginManifest(id: id, name: id, version: version)).write(to: source.appendingPathComponent("manifest.json"))
            try Data("function prepareUpload(ctx) { return {}; }".utf8).write(to: source.appendingPathComponent("plugin.js"))
            return try await model.catalog.install(from: source, trust: trusted)
        }
        let healthy = try await install("test.healthy", "1.0.0")
        let old = try await install("test.selected", "1.0.0")
        let pinned = try await install("test.selected", "2.0.0")
        let pending = try await install("test.healthy", "2.0.0", trusted: false)
        _ = try await model.catalog.setSelectedVersion(for: pinned.manifest.id, version: pinned.manifest.version)
        await model.refresh()
        #expect(Set(model.plugins.map(\.manifest.id)) == Set([healthy.manifest.id, pinned.manifest.id]))

        try Data("{".utf8).write(to: pinned.directory.appendingPathComponent("manifest.json"))
        await model.refresh(includePlugins: true)

        #expect(model.error == nil)
        #expect(model.plugins == [healthy])
        #expect(model.pendingPlugins == [pending])
        #expect(model.installedPluginVersions[old.manifest.id] == [old])
        #expect(model.pluginIssues.contains { $0.pluginID == pinned.manifest.id && $0.version == pinned.manifest.version })
        #expect(try await model.catalog.selectedVersion(for: pinned.manifest.id) == pinned.manifest.version)
        await #expect(throws: (any Error).self) { try await model.catalog.package(id: pinned.manifest.id) }
        // Recovery is an explicit choice, not an inventory side effect.
        _ = try await model.catalog.setSelectedVersion(for: old.manifest.id, version: old.manifest.version)
        await model.refresh(includePlugins: true)
        #expect(model.plugins.contains(old))
        #expect(model.pluginIssues.contains { $0.pluginID == pinned.manifest.id && $0.version == pinned.manifest.version })
    }
}
