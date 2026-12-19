import Foundation
import Testing
import UPicDomain
@testable import UPicPlugins

@Suite struct PluginCatalogIsolationTests {
    @Test func removalRejectsActiveJobsTrustedAndBundledPackagesAndPreservesDigest() async throws {
        let fixture = try IsolationFixture(); defer { fixture.clean() }
        let source = try fixture.source("test.declined")
        let catalog = fixture.catalog
        let plugin = try await catalog.install(from: source)
        let id = plugin.manifest.id
        let version = plugin.manifest.version
        let job = UploadJob(destination: Destination(name: "D", pluginID: id), pluginVersion: version,
                            filename: "a", stagedFileName: "a", objectKey: "a")
        await #expect(throws: PluginFailure.self) {
            try await catalog.removeUntrustedOrStaged(id: id, version: version, jobs: [job])
        }
        let other = try PluginCatalog(rootDirectory: fixture.installed)
        try await other.setTrusted(plugin, trusted: true)
        await #expect(throws: PluginFailure.self) {
            try await catalog.removeUntrustedOrStaged(id: id, version: version)
        }
        try await catalog.setTrusted(plugin, trusted: false)
        try await catalog.removeUntrustedOrStaged(id: id, version: version)
        #expect(try await other.overview().untrustedIDs.isEmpty)
        #expect(try await catalog.listInstalledVersions(for: id).isEmpty)
        #expect(!FileManager.default.fileExists(atPath: plugin.directory.path))
        let script = source.appendingPathComponent("plugin.js")
        let original = try Data(contentsOf: script)
        try (original + Data("// changed".utf8)).write(to: script)
        await #expect(throws: PluginFailure.alreadyInstalled) { try await other.install(from: source) }
        try original.write(to: script)
        let restored = try await catalog.install(from: source)
        #expect(try await !catalog.isTrusted(restored))
        let bundledCatalog = try PluginCatalog(rootDirectory: fixture.installed, bundledDirectories: [source])
        let bundled = try await bundledCatalog.package(id: id)
        try await bundledCatalog.setTrusted(bundled, trusted: false)
        await #expect(throws: PluginFailure.self) {
            try await catalog.removeUntrustedOrStaged(id: id, version: version)
        }
        #expect(try await bundledCatalog.package(id: id).isBundled)
    }

    @Test(arguments: ["manifest", "script", "digest", "directory", "capability", "host"])
    func damagedPackageDoesNotHideHealthyInventoryOrRelaxExecution(damage: String) async throws {
        let fixture = try IsolationFixture(); defer { fixture.clean() }
        let healthy = try await fixture.install("test.healthy")
        let broken = try await fixture.install("test.broken")
        switch damage {
        case "manifest": try Data("{".utf8).write(to: broken.directory.appendingPathComponent("manifest.json"))
        case "script": try FileManager.default.removeItem(at: broken.directory.appendingPathComponent("plugin.js"))
        case "digest": try Data("// modified".utf8).write(to: broken.directory.appendingPathComponent("plugin.js"))
        case "directory": try FileManager.default.removeItem(at: broken.directory)
        default:
            var future = broken.manifest
            future.minHostVersion = damage == "host" ? "999.0.0" : nil
            future.requiredCapabilities = damage == "capability" ? ["crypto.future"] : nil
            // A valid catalog produced by a future host, then opened by this host.
            try fixture.replaceInstalledManifest(future, package: broken)
        }
        let inventory = try await fixture.catalog.inventory()
        #expect(inventory.packages == [healthy])
        let issue = try #require(inventory.issues.first)
        #expect(inventory.issues.count == 1)
        #expect(issue.pluginID == broken.manifest.id && issue.version == "1.0.0")
        #expect(issue.origin == .installed)
        #expect(!issue.message.contains(fixture.root.path))
        if damage == "capability" { #expect(issue.reason == .unsupportedCapabilities(["crypto.future"])) }
        if damage == "host" { #expect(issue.reason == .requiresHostVersion("999.0.0")) }
        #expect(try await fixture.catalog.listInstalledVersions(for: healthy.manifest.id) == [healthy])
        #expect(try await fixture.catalog.listInstalledVersions(for: broken.manifest.id).isEmpty)
        #expect(try await fixture.catalog.package(id: healthy.manifest.id) == healthy)
        _ = try await QuickJSPluginRuntime(catalog: fixture.catalog).prepare(plugin: healthy, context: fixture.context)
        await #expect(throws: (any Error).self) { try await fixture.catalog.package(id: broken.manifest.id) }
        await #expect(throws: (any Error).self) { try await fixture.catalog.requireExecutionAuthorization(for: broken) }
        await #expect(throws: (any Error).self) {
            try await QuickJSPluginRuntime(catalog: fixture.catalog).prepare(plugin: broken, context: fixture.context)
        }
    }

    @Test func hostDowngradeKeepsUnpinnedLookupsAndExecutionOnTheSameTrustedRelease() async throws {
        let fixture = try IsolationFixture()
        defer { fixture.clean() }
        let id = "test.future"
        let old = try await fixture.install(id)
        let newer = try await fixture.install(id, version: "1.1.0")
        var future = newer.manifest
        future.minHostVersion = "999.0.0"
        try fixture.replaceInstalledManifest(future, package: newer)

        let catalog = try PluginCatalog(rootDirectory: fixture.installed)
        #expect(try await catalog.overview().current == [old])
        #expect(try await catalog.package(id: id) == old)
        #expect(try await catalog.authorizedPackage(id: id).package == old)
        await #expect(throws: PluginFailure.requiresHostVersion("999.0.0")) {
            try await catalog.authorizedPackage(id: id, version: newer.manifest.version)
        }
        try await catalog.setTrusted(old, trusted: false)
        await #expect(throws: PluginFailure.requiresHostVersion("999.0.0")) {
            try await catalog.authorizedPackage(id: id)
        }
    }

    @Test func bootstrapRestoresExactBundledBytesWithoutChangingTrustOrSources() async throws {
        let fixture = try IsolationFixture(); defer { fixture.clean() }
        let first = try fixture.source("test.first", hasUpdateSource: true)
        let second = try fixture.source("test.second")
        let initial = try PluginCatalog(rootDirectory: fixture.installed, bundledDirectories: [first, second])
        let broken = try await initial.package(id: "test.first")
        let healthy = try await initial.package(id: "test.second")
        let originalSource = try await initial.updateSource(for: "test.first")
        #expect(originalSource != nil)
        try Data("{".utf8).write(to: broken.directory.appendingPathComponent("manifest.json"))
        let originalState = try Data(contentsOf: fixture.stateURL)

        let restarted = try PluginCatalog(rootDirectory: fixture.installed, bundledDirectories: [first, second])

        #expect(try Data(contentsOf: fixture.stateURL) == originalState)
        #expect(try await restarted.updateSource(for: "test.first") == originalSource)
        #expect(try await restarted.list() == [broken, healthy])
        #expect(try await restarted.inventory().issues.isEmpty)
        #expect(try await restarted.isTrusted(healthy))
        try await restarted.requireExecutionAuthorization(for: broken)
    }

    @Test func unreadableBundledSourceDoesNotPreventHealthyFirstInstall() async throws {
        let fixture = try IsolationFixture(); defer { fixture.clean() }
        let damaged = try fixture.source("test.bad-source")
        try Data("{".utf8).write(to: damaged.appendingPathComponent("manifest.json"))
        let healthy = try fixture.source("test.good-source")
        let catalog = try PluginCatalog(rootDirectory: fixture.installed, bundledDirectories: [damaged, healthy])
        let inventory = try await catalog.inventory()
        #expect(inventory.packages.map(\.manifest.id) == ["test.good-source"])
        let issue = try #require(inventory.issues.first)
        #expect(issue.origin == .bundled)
        #expect(issue.pluginID == nil && issue.bundleName == damaged.lastPathComponent)
        #expect(try await catalog.isTrusted(inventory.packages[0]))
    }

    @Test(arguments: [false, true])
    func repairVersionDoesNotInheritUnverifiableUpdateSourceOrOverridePin(trustImmediately: Bool) async throws {
        let fixture = try IsolationFixture(); defer { fixture.clean() }
        let old = try await fixture.install("test.repair", hasUpdateSource: true)
        let source = try #require(await fixture.catalog.updateSource(for: old.manifest.id))
        try await fixture.catalog.setAutomaticUpdates(for: old.manifest.id, enabled: true)
        _ = try await fixture.catalog.setSelectedVersion(for: old.manifest.id, version: old.manifest.version)
        try Data("// changed".utf8).write(to: old.directory.appendingPathComponent("plugin.js"))
        let repairSource = try fixture.source("test.repair", version: "2.0.0", hasUpdateSource: true)
        let repair = try await fixture.catalog.install(from: repairSource, trust: trustImmediately)
        #expect(try await fixture.catalog.updateSource(for: old.manifest.id) == nil)
        #expect(try await !fixture.catalog.automaticUpdatesEnabled(for: old.manifest.id))
        if !trustImmediately { try await fixture.catalog.setTrusted(repair, trusted: true) }
        #expect(try await fixture.catalog.isTrusted(repair))
        #expect(try await fixture.catalog.updateSource(for: old.manifest.id) == nil)
        #expect(try await fixture.catalog.selectedVersion(for: old.manifest.id) == "1.0.0")
        await #expect(throws: PluginFailure.changedPackage) { try await fixture.catalog.package(id: old.manifest.id) }
        let reopened = try PluginCatalog(rootDirectory: fixture.installed)
        #expect(try await reopened.package(id: repair.manifest.id, version: "2.0.0") == repair)
        #expect(try await reopened.updateSource(for: repair.manifest.id) == nil)
        _ = try await reopened.setSelectedVersion(for: repair.manifest.id, version: "2.0.0")
        #expect(try await reopened.package(id: repair.manifest.id) == repair)
        try await reopened.trustUpdateSource(source)
        #expect(try await reopened.updateSource(for: repair.manifest.id) == source)
        #expect(try await !reopened.automaticUpdatesEnabled(for: repair.manifest.id))
    }

    @Test func hostDowngradeRetainsIncompatibleBytesAndRecoversAfterCompatibleHostReturns() async throws {
        let fixture = try IsolationFixture(); defer { fixture.clean() }
        let old = try await fixture.install("test.future")
        let compatibleBytes = try Data(contentsOf: old.directory.appendingPathComponent("manifest.json"))
        var future = old.manifest; future.minHostVersion = "999.0.0"
        try fixture.replaceInstalledManifest(future, package: old)
        let downgraded = try PluginCatalog(rootDirectory: fixture.installed)
        #expect(try await downgraded.list().isEmpty)
        #expect(try await downgraded.inventory().issues.first?.reason == .requiresHostVersion("999.0.0"))
        #expect(FileManager.default.fileExists(atPath: old.directory.appendingPathComponent("plugin.js").path))
        // Restore the original supported manifest/index as a host-upgrade fixture;
        // the catalog itself has not deleted, rewritten or revoked this package.
        try fixture.replaceInstalledManifest(try JSONDecoder().decode(PluginManifest.self, from: compatibleBytes), package: old)
        #expect(try await downgraded.list() == [old])
        #expect(try await downgraded.isTrusted(old))
    }

    @Test func invalidNewInstallLeavesHealthySelectionAndAuthorizationUntouched() async throws {
        let fixture = try IsolationFixture(); defer { fixture.clean() }
        let original = try await fixture.install("test.reject", hasUpdateSource: true)
        let source = try #require(await fixture.catalog.updateSource(for: original.manifest.id))
        let state = try Data(contentsOf: fixture.stateURL)
        let candidate = try fixture.source("test.reject", version: "2.0.0", hasUpdateSource: true)
        var manifest = original.manifest; manifest.version = "2.0.0"; manifest.requiredCapabilities = ["crypto.future"]
        try JSONEncoder().encode(manifest).write(to: candidate.appendingPathComponent("manifest.json"))
        await #expect(throws: PluginFailure.unsupportedCapabilities(["crypto.future"])) {
            try await fixture.catalog.install(from: candidate, trust: true)
        }
        #expect(try Data(contentsOf: fixture.stateURL) == state)
        #expect(try await fixture.catalog.package(id: original.manifest.id) == original)
        #expect(try await fixture.catalog.updateSource(for: original.manifest.id) == source)
        #expect(try await fixture.catalog.inventory().issues.isEmpty)
    }

    @Test func catalogCorruptionAndLockFailureRemainFatal() async throws {
        let fixture = try IsolationFixture(); defer { fixture.clean() }
        _ = try await fixture.install("test.valid")
        let original = try Data(contentsOf: fixture.stateURL)
        try Data("{".utf8).write(to: fixture.stateURL)
        #expect(throws: (any Error).self) { try PluginCatalog(rootDirectory: fixture.installed) }
        await #expect(throws: (any Error).self) { try await fixture.catalog.inventory() }
        #expect(try Data(contentsOf: fixture.stateURL) == Data("{".utf8))
        try original.write(to: fixture.stateURL)
        let lock = fixture.installed.appendingPathComponent("catalog.lock")
        try FileManager.default.removeItem(at: lock)
        try FileManager.default.createSymbolicLink(at: lock, withDestinationURL: fixture.stateURL)
        #expect(throws: (any Error).self) { try PluginCatalog(rootDirectory: fixture.installed) }
        #expect(try Data(contentsOf: fixture.stateURL) == original)
    }

    @Test func catalogIndexWriteFailureIsNotDowngradedToPackageDiagnostic() async throws {
        let fixture = try IsolationFixture(); defer { fixture.clean() }
        let source = try fixture.source("test.orphan")
        _ = try await fixture.catalog.install(from: source, trust: true)
        // Leave a complete immutable copy with no indexed row, simulating death
        // after copy but before index commit. Recovery now only needs an index write.
        try Data("{\"packages\":[],\"automaticUpdates\":{}}".utf8).write(to: fixture.stateURL)
        try FileManager.default.setAttributes([.posixPermissions: 0o500], ofItemAtPath: fixture.installed.path)
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: fixture.installed.path) }
        #expect(throws: (any Error).self) { try PluginCatalog(rootDirectory: fixture.installed, bundledDirectories: [source]) }
    }
}

private struct IsolationFixture {
    let root: URL
    let installed: URL
    let catalog: PluginCatalog
    var stateURL: URL { installed.appendingPathComponent("catalog.json") }
    let context = PluginContext(config: [:], secrets: [:], file: UploadFileInfo(name: "a.png", size: 1, mimeType: "image/png", sha256: "hash", md5: "hash"), objectKey: "a.png", now: .now)
    init() throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent("upic-catalog-isolation-\(UUID())")
        installed = root.appendingPathComponent("installed")
        catalog = try PluginCatalog(rootDirectory: installed)
    }
    func clean() { try? FileManager.default.removeItem(at: root) }
    func source(_ id: String, version: String = "1.0.0", hasUpdateSource: Bool = false) throws -> URL {
        let directory = root.appendingPathComponent("source-\(id)-\(version)")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let manifest = PluginManifest(id: id, name: id, version: version,
            updateURL: hasUpdateSource ? "https://updates.example.invalid/plugin.json" : nil,
            allowedHosts: ["upload.example.invalid"])
        try JSONEncoder().encode(manifest).write(to: directory.appendingPathComponent("manifest.json"))
        try Data("function prepareUpload(ctx) { return { method:'PUT',url:'https://upload.example.invalid/file',headers:{},body:{kind:'file'},idempotent:true}; }".utf8).write(to: directory.appendingPathComponent("plugin.js"))
        return directory
    }
    func install(_ id: String, version: String = "1.0.0", hasUpdateSource: Bool = false) async throws -> PluginPackage {
        try await catalog.install(from: source(id, version: version, hasUpdateSource: hasUpdateSource), trust: true)
    }
    func replaceInstalledManifest(_ manifest: PluginManifest, package: PluginPackage) throws {
        try JSONEncoder().encode(manifest).write(to: package.directory.appendingPathComponent("manifest.json"))
        var digestInput = Data()
        for name in ["manifest.json", "plugin.js"] {
            digestInput.append(contentsOf: name.utf8); digestInput.append(0)
            digestInput.append(contentsOf: PackageValidation.digest(try Data(contentsOf: package.directory.appendingPathComponent(name))).utf8)
            digestInput.append(0)
        }
        var object = try #require(JSONSerialization.jsonObject(with: Data(contentsOf: stateURL)) as? [String: Any])
        var packages = try #require(object["packages"] as? [[String: Any]])
        let index = try #require(packages.firstIndex { $0["id"] as? String == manifest.id && $0["version"] as? String == manifest.version })
        packages[index]["digest"] = PackageValidation.digest(digestInput)
        object["packages"] = packages
        try JSONSerialization.data(withJSONObject: object).write(to: stateURL)
    }
}
