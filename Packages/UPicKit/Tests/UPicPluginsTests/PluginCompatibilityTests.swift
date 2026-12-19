import Foundation
import Testing
import UPicDomain
@testable import UPicPlugins

private let compatibilityScript = """
function prepareUpload(ctx) {
  return {url:'https://upload.example.invalid/file',method:'PUT',headers:{
    hash: uPic.crypto.digest('sha512', 'abc')
  },body:{kind:'file'},idempotent:true};
}
function finishUpload(ctx) { return {url:'https://cdn.example.invalid/file',remoteID:String(ctx.response.status)}; }
"""

private struct CompatibilityFixture {
    let root: URL
    let source: URL
    let catalog: PluginCatalog
    init() throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent("UPicCompatibility-\(UUID())")
        source = root.appendingPathComponent("source")
        try FileManager.default.createDirectory(at: source, withIntermediateDirectories: true)
        try Data(compatibilityScript.utf8).write(to: source.appendingPathComponent("plugin.js"))
        catalog = try PluginCatalog(rootDirectory: root.appendingPathComponent("installed"))
    }
    func write(_ manifest: PluginManifest) throws {
        try JSONEncoder().encode(manifest).write(to: source.appendingPathComponent("manifest.json"))
    }
    func clean() { try? FileManager.default.removeItem(at: root) }
    var context: PluginContext {
        PluginContext(config: [:], secrets: [:], file: UploadFileInfo(name: "file", size: 0,
            mimeType: "application/octet-stream", sha256: String(repeating: "0", count: 64), md5: String(repeating: "0", count: 32)), objectKey: "file")
    }
}

struct PluginCompatibilityTests {
    @Test func legacyAndCurrentManifestsUseTheSameHooks() async throws {
        let fixture = try CompatibilityFixture(); defer { fixture.clean() }
        var manifest = PluginManifest(id: "test.compatibility", name: "Fixture", allowedHosts: ["upload.example.invalid"])
        let bytes = try JSONEncoder().encode(manifest)
        var object = try #require(JSONSerialization.jsonObject(with: bytes) as? [String: Any])
        #expect(object["sdkVersion"] == nil)
        object["sdkVersion"] = 2
        let legacy = try JSONSerialization.data(withJSONObject: object)
        #expect(try JSONDecoder().decode(PluginManifest.self, from: legacy) == manifest)
        try legacy.write(to: fixture.source.appendingPathComponent("manifest.json"))
        try Data(compatibilityScript.replacingOccurrences(of: "'sha512'", with: "'sha256'").utf8)
            .write(to: fixture.source.appendingPathComponent("plugin.js"))
        let old = try await fixture.catalog.install(from: fixture.source, trust: true)
        manifest.version = "1.1.0"
        manifest.minHostVersion = "2.1.3"
        manifest.requiredCapabilities = ["crypto.sha512"]
        try fixture.write(manifest)
        try Data(compatibilityScript.utf8).write(to: fixture.source.appendingPathComponent("plugin.js"))
        let current = try await fixture.catalog.install(from: fixture.source)
        let runtime = QuickJSPluginRuntime(catalog: fixture.catalog)
        await #expect(throws: PluginFailure.untrusted) { try await runtime.prepare(plugin: current, context: fixture.context) }
        try await fixture.catalog.setTrusted(current, trusted: true)
        for plugin in [old, current] {
            let prepared = try await runtime.prepare(plugin: plugin, context: fixture.context)
            #expect(prepared.headers["hash"] == (plugin.manifest.version == old.manifest.version
                ? "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad"
                : "ddaf35a193617abacc417349ae20413112e6fa4e89a97ea20a9eeee64b55d39a2192992a274fc1a836ba3c23a3feebbd454d4423643ce80e2a9ac94fa54ca49f"))
            let result = try await runtime.finish(plugin: plugin, context: fixture.context, prepared: prepared,
                response: PluginResponse(status: 201, body: ""))
            #expect(result.remoteID == "201")
        }
    }

    @Test func requirementsRejectDuplicatesUnknownCapabilitiesAndExcessiveDeclarations() async throws {
        let fixture = try CompatibilityFixture(); defer { fixture.clean() }
        let original = PluginManifest(id: "test.compatibility", name: "Fixture")
        try fixture.write(original)
        let installed = try await fixture.catalog.install(from: fixture.source, trust: true)
        for requirements in [
            ["crypto.sha512", "crypto.sha512"], ["crypto.rsa"], ["Crypto.sha512"], ["crypto.sha512\n"],
            ["crypto." + String(repeating: "a", count: 60)], (0..<33).map { "crypto.test\($0)" }
        ] {
            var candidate = original; candidate.version = "2.0.0"
            candidate.requiredCapabilities = requirements
            try fixture.write(candidate)
            await #expect(throws: (any Error).self) { try await fixture.catalog.install(from: fixture.source, trust: true) }
            #expect(try await fixture.catalog.list() == [installed])
        }
        var compatible = original; compatible.requiredCapabilities = ["crypto.sha512"]
        try PackageValidation.manifest(compatible)
        #expect(!PluginCatalog.requiresUpgradeApproval(from: compatible, to: original))
        var missing = original; missing.requiredCapabilities = ["crypto.sha512", "crypto.sha384"]
        #expect(throws: PluginFailure.unsupportedCapabilities(["crypto.sha512"])) {
            try PluginHostCompatibility.validate(missing, availableCapabilities: ["crypto.sha384"])
        }
    }

    @Test func nativeDecoderRejectsNonStringCapabilityArrays() async throws {
        let fixture = try CompatibilityFixture(); defer { fixture.clean() }
        let original = PluginManifest(id: "test.types", name: "Fixture")
        var object = try #require(JSONSerialization.jsonObject(with: JSONEncoder().encode(original)) as? [String: Any])
        for invalid: Any in ["crypto.sha512", [42], [NSNull()]] {
            object["requiredCapabilities"] = invalid
            try JSONSerialization.data(withJSONObject: object).write(to: fixture.source.appendingPathComponent("manifest.json"))
            await #expect(throws: (any Error).self) { try await fixture.catalog.install(from: fixture.source) }
        }
        #expect(try await fixture.catalog.list().isEmpty)
    }

    @Test func executionAndCheckpointAuthorizationRecheckRequirementsFromInstalledBytes() async throws {
        let fixture = try CompatibilityFixture(); defer { fixture.clean() }
        var manifest = PluginManifest(id: "test.compatibility", name: "Fixture",
            allowedHosts: ["upload.example.invalid"], requiredCapabilities: ["crypto.sha512"])
        try fixture.write(manifest)
        let installed = try await fixture.catalog.install(from: fixture.source, trust: true)
        let runtime = QuickJSPluginRuntime(catalog: fixture.catalog)
        let prepared = try await runtime.prepare(plugin: installed, context: fixture.context)
        manifest.requiredCapabilities = ["crypto.future"]
        try JSONEncoder().encode(manifest).write(to: installed.directory.appendingPathComponent("manifest.json"))
        let failure = PluginFailure.unsupportedCapabilities(["crypto.future"])
        await #expect(throws: failure) { try await fixture.catalog.requireExecutionAuthorization(for: installed) }
        await #expect(throws: failure) { try await fixture.catalog.package(id: installed.manifest.id, version: installed.manifest.version) }
        await #expect(throws: failure) { try await runtime.prepare(plugin: installed, context: fixture.context) }
        await #expect(throws: failure) {
            try await runtime.finish(plugin: installed, context: fixture.context, prepared: prepared, response: PluginResponse(status: 200, body: ""))
        }
    }

    @Test func capabilityRequirementsDoNotGrantBundledTrustOrNetworkPermissions() async throws {
        let fixture = try CompatibilityFixture(); defer { fixture.clean() }
        let manifest = PluginManifest(id: "app.upic.s3", name: "Copied official identity",
            requiredCapabilities: ["crypto.sha512"])
        try fixture.write(manifest)
        let downloaded = try await fixture.catalog.install(from: fixture.source)
        #expect(!downloaded.isBundled)
        #expect(try await !fixture.catalog.isTrusted(downloaded))
        try await fixture.catalog.setTrusted(downloaded, trusted: true)
        await #expect(throws: PluginFailure.networkDenied) {
            try await QuickJSPluginRuntime(catalog: fixture.catalog).prepare(plugin: downloaded, context: fixture.context)
        }
        let bundled = try PluginCatalog(rootDirectory: fixture.root.appendingPathComponent("app-installed"), bundledDirectories: [fixture.source])
        let explicitBundle = try await bundled.package(id: manifest.id)
        #expect(explicitBundle.isBundled)
        #expect(try await bundled.isTrusted(explicitBundle))
    }

    @Test func addingCapabilitiesRequiresUpgradeReviewButOrderingOrRemovalDoesNot() {
        let previous = PluginManifest(id: "test.compatibility", name: "Fixture", requiredCapabilities: ["crypto.sha384"])
        var expanded = previous; expanded.requiredCapabilities = ["crypto.sha512", "crypto.sha384"]
        #expect(PluginCatalog.requiresUpgradeApproval(from: previous, to: expanded))
        var reordered = expanded; reordered.requiredCapabilities = ["crypto.sha384", "crypto.sha512"]
        #expect(!PluginCatalog.requiresUpgradeApproval(from: expanded, to: reordered))
        #expect(!PluginCatalog.requiresUpgradeApproval(from: expanded, to: previous))
    }
}

extension PluginCompatibilityTests {
    #if DEBUG
    @Test func testHostReadsQuotedAndCommentedProjectVersions() {
        for value in ["2.1.3", "'2.1.3'", "\"2.1.3\""] {
            let project = "settings:\n    MARKETING_VERSION: \(value)  # current app\n    CURRENT_PROJECT_VERSION: 143"
            #expect(PluginHostCompatibility.marketingVersion(in: project) == "2.1.3")
        }
        #expect(PluginHostCompatibility.marketingVersion(in: "# MARKETING_VERSION: 2.1.3") == nil)
        #expect(PluginHostCompatibility.marketingVersion(in: "MARKETING_VERSION: '2.1.3\"") == nil)
        #expect(PluginHostCompatibility.marketingVersion(in: "MARKETING_VERSION: 02.1.3") == nil)
    }
    #endif

    @Test func updateIndexRejectsEmptyReleasesAndIncompleteLegacyOffers() throws {
        let id = "test.minimum"
        let legacy = ["id": id, "version": "1.0.0", "packageURL": "https://example.com/old",
                      "sha256": String(repeating: "a", count: 64)]
        var release = legacy
        release["version"] = "1.0.1"
        release["minHostVersion"] = "2.1.3"
        func decode(_ root: [String: String], releases: [[String: String]]) throws -> PluginUpdateOffer? {
            var index: [String: Any] = root
            index["releases"] = releases
            let data = try JSONSerialization.data(withJSONObject: index)
            return try PluginCatalog.compatibleOffer(data, expectedPluginID: id, hostVersion: "2.1.3")
        }
        #expect(throws: PluginFailure.changedPackage) { try decode(legacy, releases: []) }
        for (key, value) in release {
            #expect(throws: PluginFailure.changedPackage) { try decode([key: value], releases: [release]) }
        }
        #expect(try decode(["futureKey": "ignored"], releases: [release])?.version == "1.0.1")
    }

    @Test func updateIndexSelectsHighestCompatibleVersionAndPreservesLegacyRoot() throws {
        let id = "test.minimum"
        func offer(_ version: String, _ minimum: String?) -> PluginUpdateOffer {
            PluginUpdateOffer(id: id, version: version, packageURL: "https://example.com/\(version)",
                              sha256: String(repeating: "a", count: 64), minHostVersion: minimum)
        }
        let old = offer("1.0.0", nil)
        let first = offer("1.0.2", "2.1.3")
        let next = offer("1.0.10", "2.10.0")
        let encoder = JSONEncoder()
        let restricted = try encoder.encode(["releases": [next, first]])
        var payload = try #require(JSONSerialization.jsonObject(with: restricted) as? [String: Any])
        payload.merge(try #require(JSONSerialization.jsonObject(with: encoder.encode(old)) as? [String: Any])) { _, rhs in rhs }
        let data = try JSONSerialization.data(withJSONObject: payload)
        #expect(try JSONDecoder().decode(PluginUpdateOffer.self, from: data) == old)
        #expect(try PluginCatalog.compatibleOffer(data, expectedPluginID: id, hostVersion: "2.1.2") == old)
        #expect(try PluginCatalog.compatibleOffer(data, expectedPluginID: id, hostVersion: "2.1.3") == first)
        #expect(try PluginCatalog.compatibleOffer(data, expectedPluginID: id, hostVersion: "2.9.9") == first)
        #expect(try PluginCatalog.compatibleOffer(data, expectedPluginID: id, hostVersion: "2.10.0") == next)
        #expect(try PluginCatalog.compatibleOffer(restricted, expectedPluginID: id, hostVersion: nil) == nil)
        #expect(try PluginCatalog.compatibleOffer(restricted, expectedPluginID: id, hostVersion: "2.1.2") == nil)
        #expect(throws: PluginFailure.self) {
            try PluginCatalog.compatibleOffer(encoder.encode(["releases": [first, first]]), expectedPluginID: id)
        }
        #expect(throws: PluginFailure.self) {
            try PluginCatalog.compatibleOffer(encoder.encode(["releases": [offer("1.0.1", "02.0.0")]]), expectedPluginID: id)
        }
        #expect(throws: PluginFailure.self) {
            try PluginCatalog.compatibleOffer(encoder.encode(first), expectedPluginID: id)
        }
        #expect(throws: PluginFailure.self) {
            try PluginCatalog.compatibleOffer(encoder.encode(["releases": [old]]), expectedPluginID: id)
        }
    }

    @Test func hostCheckProtectsLocalImportBundledAndVerifiedUpdates() async throws {
        let fixture = try CompatibilityFixture()
        defer { fixture.clean() }
        var plugin = PluginManifest(id: "test.minimum", name: "Minimum",
                                    minHostVersion: "999.0.0")
        try fixture.write(plugin)
        await #expect(throws: PluginFailure.requiresHostVersion("999.0.0")) {
            try await fixture.catalog.install(from: fixture.source, trust: true)
        }
        let bundled = try PluginCatalog(rootDirectory: fixture.root.appendingPathComponent("other"),
                                        bundledDirectories: [fixture.source])
        let inventory = try await bundled.inventory()
        #expect(inventory.packages.isEmpty && inventory.issues.count == 1)
        plugin.minHostVersion = nil
        try PackageValidation.manifest(plugin)
        plugin.minHostVersion = "02.1.3"
        #expect(throws: PluginFailure.self) { try PackageValidation.manifest(plugin) }
        plugin.minHostVersion = "2.1.3"
        try PluginHostCompatibility.validate(plugin, availableCapabilities: [])
        let archive = makeStoreZip([("manifest.json", try JSONEncoder().encode(plugin)),
                                    ("plugin.js", Data(compatibilityScript.utf8))])
        let source = PluginUpdateSource(pluginID: plugin.id, indexURL: "https://example.com/update.json")
        let offer = PluginUpdateOffer(id: plugin.id, version: plugin.version, packageURL: "https://example.com/test",
                                      sha256: PackageValidation.digest(archive))
        await #expect(throws: PluginFailure.changedPackage) {
            try await fixture.catalog.installVerifiedUpdate(offer: offer, packageArchive: archive, source: source)
        }
    }
}
