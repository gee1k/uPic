import Foundation
import Testing
import UniformTypeIdentifiers
import UPicDomain
import UPicEngine
import UPicPlugins
@testable import UPicUI

@Suite @MainActor struct PluginOrderingAndPackageFormatTests {
    @Test func updateNoticesReportPartialSuccessAndFailureTogether() throws {
        let success = try #require(PluginsView.UpdateNotice.batch(installed: 1, approval: 0, failed: 0))
        #expect(!success.warning)
        let partial = try #require(PluginsView.UpdateNotice.batch(installed: 1, approval: 2, failed: 3))
        #expect(partial.warning)
        #expect(partial.message.contains(success.message))
        #expect(partial.message.contains("2") && partial.message.contains("3"))
        #expect(PluginsView.UpdateNotice.batch(installed: 0, approval: 0, failed: 1)?.warning == true)
        #expect(PluginsView.UpdateNotice.batch(installed: 0, approval: 0, failed: 0) == nil)
    }

    @Test func canonicalOfficialOrderingAndThirdPartySorting() {
        let shuffledOfficial = PluginDisplayOrder.officialIDs.reversed().map { id in
            makePackage(id: id, name: "Official \(id)")
        }
        let communityZ = makePackage(id: "org.example.zebra", name: "Zebra Cloud")
        let communityA = makePackage(id: "org.example.alpha", name: "Alpha Host")
        let communityTieB = makePackage(id: "org.example.beta-b", name: "Same Name")
        let communityTieA = makePackage(id: "org.example.beta-a", name: "Same Name")
        let communityLocalized = makePackage(
            id: "org.example.localized",
            name: "Fallback ZZZ",
            localizedNames: ["en": "Beta Localized", "zh-Hans": "中文插件"]
        )

        let combined = [communityZ, communityTieB, communityLocalized] + shuffledOfficial + [communityTieA, communityA]
        let sortedEn = PluginDisplayOrder.sorted(combined, preferredLanguages: ["en"])

        #expect(sortedEn.map(\.manifest.id) == [
            "app.upic.s3",
            "app.upic.oss",
            "app.upic.cos",
            "app.upic.qiniu",
            "app.upic.github",
            "app.upic.imgur",
            "app.upic.lsky",
            "app.upic.see",
            "app.upic.webdav",
            "app.upic.custom-http",
            "org.example.alpha",
            "org.example.localized",
            "org.example.beta-a",
            "org.example.beta-b",
            "org.example.zebra",
        ])

        // Same-ID pending versions sort newest first.
        let v1 = makePackage(id: "org.example.ver", name: "Versioned", version: "1.2.0")
        let v10 = makePackage(id: "org.example.ver", name: "Versioned", version: "1.10.0")
        let v2 = makePackage(id: "org.example.ver", name: "Versioned", version: "1.3.0")
        #expect(PluginDisplayOrder.sorted([v1, v10, v2]).map(\.manifest.version) == ["1.10.0", "1.3.0", "1.2.0"])
    }

    @Test func appModelInventoryAndStorageServicesFollowCanonicalOrder() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("upic-plugin-order-\(UUID())")
        defer { try? FileManager.default.removeItem(at: root) }
        let model = try AppModel(directory: root.appendingPathComponent("library"), checkpoints: MemoryUploadCheckpointStore())

        func install(_ id: String, name: String, version: String = "1.0.0", trusted: Bool = true) async throws -> PluginPackage {
            let source = root.appendingPathComponent("src-\(id)-\(version)-\(UUID())")
            try FileManager.default.createDirectory(at: source, withIntermediateDirectories: true)
            try JSONEncoder().encode(PluginManifest(id: id, name: name, version: version))
                .write(to: source.appendingPathComponent("manifest.json"))
            try Data("function prepareUpload(ctx) { return {}; }".utf8)
                .write(to: source.appendingPathComponent("plugin.js"))
            return try await model.catalog.install(from: source, trust: trusted)
        }

        // Install official plugins out of order plus community plugins.
        for id in ["app.upic.webdav", "app.upic.cos", "app.upic.s3", "app.upic.custom-http", "app.upic.oss",
                   "app.upic.see", "app.upic.qiniu", "app.upic.lsky", "app.upic.imgur", "app.upic.github"] {
            _ = try await install(id, name: id)
        }
        _ = try await install("com.community.zeta", name: "Zeta")
        _ = try await install("com.community.acme", name: "Acme")

        // Pending (untrusted newer versions) installed out of order.
        _ = try await install("app.upic.webdav", name: "app.upic.webdav", version: "2.0.0", trusted: false)
        _ = try await install("app.upic.s3", name: "app.upic.s3", version: "2.0.0", trusted: false)
        _ = try await install("com.community.zeta", name: "Zeta", version: "2.0.0", trusted: false)

        await model.refresh()

        #expect(model.plugins.map(\.manifest.id) == [
            "app.upic.s3",
            "app.upic.oss",
            "app.upic.cos",
            "app.upic.qiniu",
            "app.upic.github",
            "app.upic.imgur",
            "app.upic.lsky",
            "app.upic.see",
            "app.upic.webdav",
            "app.upic.custom-http",
            "com.community.acme",
            "com.community.zeta",
        ])
        #expect(model.pendingPlugins.map(\.manifest.id) == [
            "app.upic.s3",
            "app.upic.webdav",
            "com.community.zeta",
        ])

        // Storage service picker matches canonical order even if input array is reversed.
        let services = StorageService.available(in: Array(model.plugins.reversed()))
        #expect(services.map(\.id) == [
            "r2", "amazon", "minio", "s3",
            "oss",
            "cos",
            "qiniu",
            "github",
            "imgur",
            "lsky",
            "see",
            "webdav",
            "custom-http",
            "com.community.acme",
            "com.community.zeta",
        ])

        // Disabled plugins also preserve canonical order.
        try await model.catalog.setEnabled(false, for: "app.upic.webdav")
        try await model.catalog.setEnabled(false, for: "app.upic.oss")
        try await model.catalog.setEnabled(false, for: "com.community.zeta")
        try await model.catalog.setEnabled(false, for: "com.community.acme")
        await model.refresh(includePlugins: true)

        #expect(model.disabledPlugins.map(\.manifest.id) == [
            "app.upic.oss",
            "app.upic.webdav",
            "com.community.acme",
            "com.community.zeta",
        ])
    }

    @Test func strictUpicPluginURLValidationAndUTType() throws {
        let pluginType = UTType.upicPlugin
        #expect(pluginType.preferredFilenameExtension?.lowercased() == "upicplugin")
        #expect(pluginType.conforms(to: .zip))

        // Valid HTTPS .upicplugin URLs.
        #expect(PluginPackageFormat.validatedRemotePackageURL("https://example.com/plugin.upicplugin")?.absoluteString == "https://example.com/plugin.upicplugin")
        #expect(PluginPackageFormat.validatedRemotePackageURL("  https://cdn.example.com/releases/MyPlugin.UPICPLUGIN?token=1  ") != nil)

        // Rejected URLs: .zip, missing extension, trailing slash, dotfile, http, credentials, fragment.
        for rejected in [
            "",
            "   ",
            "https://example.com/plugin.zip",
            "https://example.com/plugin.tar.gz",
            "https://example.com/plugin",
            "https://example.com/plugin.upicplugin/",
            "https://example.com/.upicplugin",
            "http://example.com/plugin.upicplugin",
            "file:///tmp/plugin.upicplugin",
            "https://user:pass@example.com/plugin.upicplugin",
            "https://example.com/plugin.upicplugin#fragment",
        ] {
            #expect(PluginPackageFormat.validatedRemotePackageURL(rejected) == nil, "Expected rejection for: \(rejected)")
        }

        // Also check PluginsView.packageURL delegates to the same strict validation.
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("upic-plugin-url-\(UUID())")
        defer { try? FileManager.default.removeItem(at: root) }
        let model = try AppModel(directory: root, checkpoints: MemoryUploadCheckpointStore())
        let view = PluginsView(model: model)
        #expect(view.packageURL("https://example.com/demo.upicplugin") != nil)
        #expect(view.packageURL("https://example.com/demo.zip") == nil)
        #expect(view.packageURL("https://example.com/demo") == nil)
    }

    @Test func openingUpicPluginFileRoutesToInstallerInsteadOfUpload() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("upic-plugin-open-\(UUID())")
        defer { try? FileManager.default.removeItem(at: root) }
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)

        let model = try AppModel(directory: root.appendingPathComponent("library"), checkpoints: MemoryUploadCheckpointStore())
        await model.refresh()

        let pluginFile = root.appendingPathComponent("sample.upicplugin")
        let uppercasePluginFile = root.appendingPathComponent("UPPER.UPICPLUGIN")
        let normalFile = root.appendingPathComponent("photo.png")
        try Data("zip".utf8).write(to: pluginFile)
        try Data("zip".utf8).write(to: uppercasePluginFile)
        try Data("png".utf8).write(to: normalFile)

        #expect(AppModel.isPluginPackageFileURL(pluginFile))
        #expect(AppModel.isPluginPackageFileURL(uppercasePluginFile))
        #expect(!AppModel.isPluginPackageFileURL(normalFile))
        #expect(!AppModel.isPluginPackageFileURL(root.appendingPathComponent("archive.zip")))
        #expect(!AppModel.isPluginPackageFileURL(URL(string: "https://example.com/sample.upicplugin")!))

        // Solo .upicplugin open succeeds without any configured upload destination
        // and never queues an upload or sets an upload error.
        let solo = model.requestExternalOpen([pluginFile])
        #expect(solo.pluginInstallRequests.count == 1)
        #expect(solo.pluginInstallRequests.first?.url == pluginFile)
        #expect(solo.uploadTask == nil)
        #expect(model.showPlugins == true)
        #expect(model.pendingExternalPluginInstall?.url == pluginFile)
        #expect(model.jobs.isEmpty)
        #expect(model.error == nil)

        // Consume first pending request with view registration gating.
        let viewID = UUID()
        model.registerPluginsView(viewID, isModalSheet: false)
        #if os(macOS)
        #expect(!model.canReceiveExternalPluginInstall(in: viewID, isModalSheet: false))
        model.isPluginsTabSelected = true
        #endif
        #expect(model.canReceiveExternalPluginInstall(in: viewID, isModalSheet: false))
        let consumed = model.consumeExternalPluginInstall(id: try #require(solo.pluginInstallRequests.first?.id))
        #expect(consumed?.url == pluginFile)
        #expect(model.pendingExternalPluginInstall == nil)
        model.unregisterPluginsView(viewID)
        model.showPlugins = false

        // Mixed batch with no destination: .UPICPLUGIN routes to plugin installer;
        // normal file goes through upload path (which reports missing destination).
        let mixed = model.requestExternalOpen([uppercasePluginFile, normalFile])
        #expect(mixed.pluginInstallRequests.map(\.url) == [uppercasePluginFile])
        #expect(model.showPlugins == true)
        #expect(model.pendingExternalPluginInstalls.map(\.url) == [uppercasePluginFile])
        #expect(mixed.uploadTask == nil)
        #expect(model.jobs.isEmpty)
        #expect(model.error != nil)

        // Mixed batch with a selected destination: normal file gets an upload task,
        // while .upicplugin is routed strictly to plugin install and never uploaded.
        _ = model.consumeExternalPluginInstall(id: try #require(mixed.pluginInstallRequests.first?.id))
        model.error = nil
        model.showPlugins = false
        let generation = try #require(model.snapshotGeneration)
        let savedDestination = try await model.store.saveDestination(
            Destination(name: "Test Target", pluginID: "test.unavailable.plugin"),
            intent: .create,
            expectedGeneration: generation
        )
        await model.refresh()
        model.selectedDestinationID = savedDestination.id

        let mixedWithTarget = model.requestExternalOpen([pluginFile, normalFile])
        #expect(mixedWithTarget.pluginInstallRequests.map(\.url) == [pluginFile])
        #expect(model.showPlugins == true)
        #expect(model.pendingExternalPluginInstalls.map(\.url) == [pluginFile])
        let uploadTask = try #require(mixedWithTarget.uploadTask)
        let enqueuedIDs = await uploadTask.value
        #expect(enqueuedIDs.isEmpty)
        #expect(model.jobs.isEmpty)
    }

    private func makePackage(
        id: String,
        name: String,
        version: String = "1.0.0",
        localizedNames: [String: String] = [:]
    ) -> PluginPackage {
        let localizations = localizedNames.isEmpty
            ? nil
            : Dictionary(uniqueKeysWithValues: localizedNames.keys.map { ($0, "locales/\($0).json") })
        let catalogs = Dictionary(uniqueKeysWithValues: localizedNames.map { ($0.key, ["plugin.name": $0.value]) })
        let manifest = PluginManifest(
            id: id,
            name: name,
            version: version,
            sdkVersion: localizedNames.isEmpty ? 1 : 2,
            requiredCapabilities: localizedNames.isEmpty ? nil : ["metadata.localization"],
            defaultLocale: localizedNames.isEmpty ? nil : "en",
            localizations: localizations
        )
        return PluginPackage(
            manifest: manifest,
            directory: URL(fileURLWithPath: "/unused/\(id)/\(version)"),
            localizationCatalogs: catalogs
        )
    }
}
