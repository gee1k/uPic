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
    @Test func oldManifestsDecodeWithoutRequirementsAndBothProtocolsRetainTheHookContract() async throws {
        let fixture = try CompatibilityFixture(); defer { fixture.clean() }
        var manifest = PluginManifest(id: "test.compatibility", name: "Fixture", allowedHosts: ["upload.example.invalid"])
        let bytes = try JSONEncoder().encode(manifest)
        let object = try #require(JSONSerialization.jsonObject(with: bytes) as? [String: Any])
        #expect(object["requiredCapabilities"] == nil)
        #expect(try JSONDecoder().decode(PluginManifest.self, from: bytes).requiredCapabilities == nil)
        try fixture.write(manifest)
        try Data(compatibilityScript.replacingOccurrences(of: "'sha512'", with: "'sha256'").utf8)
            .write(to: fixture.source.appendingPathComponent("plugin.js"))
        let old = try await fixture.catalog.install(from: fixture.source, trust: true)
        manifest.version = "1.1.0"; manifest.sdkVersion = 2
        manifest.requiredCapabilities = ["crypto.sha512"]
        try fixture.write(manifest)
        try Data(compatibilityScript.utf8).write(to: fixture.source.appendingPathComponent("plugin.js"))
        let current = try await fixture.catalog.install(from: fixture.source)
        let runtime = QuickJSPluginRuntime(catalog: fixture.catalog)
        await #expect(throws: PluginFailure.untrusted) { try await runtime.prepare(plugin: current, context: fixture.context) }
        try await fixture.catalog.setTrusted(current, trusted: true)
        for plugin in [old, current] {
            let prepared = try await runtime.prepare(plugin: plugin, context: fixture.context)
            #expect(prepared.headers["hash"] == (plugin.manifest.sdkVersion == 1
                ? "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad"
                : "ddaf35a193617abacc417349ae20413112e6fa4e89a97ea20a9eeee64b55d39a2192992a274fc1a836ba3c23a3feebbd454d4423643ce80e2a9ac94fa54ca49f"))
            let result = try await runtime.finish(plugin: plugin, context: fixture.context, prepared: prepared,
                response: PluginResponse(status: 201, body: ""))
            #expect(result.remoteID == "201")
        }
    }

    @Test func requirementsRejectDuplicatesUnknownCapabilitiesBoundsAndProtocolOneDeclarations() async throws {
        let fixture = try CompatibilityFixture(); defer { fixture.clean() }
        let original = PluginManifest(id: "test.compatibility", name: "Fixture")
        try fixture.write(original)
        let installed = try await fixture.catalog.install(from: fixture.source, trust: true)
        for requirements in [
            ["crypto.sha512", "crypto.sha512"], ["crypto.rsa"], ["Crypto.sha512"], ["crypto.sha512\n"],
            ["crypto." + String(repeating: "a", count: 60)], (0..<33).map { "crypto.test\($0)" }
        ] {
            var candidate = original; candidate.sdkVersion = 2; candidate.version = "2.0.0"
            candidate.requiredCapabilities = requirements
            try fixture.write(candidate)
            await #expect(throws: (any Error).self) { try await fixture.catalog.install(from: fixture.source, trust: true) }
            #expect(try await fixture.catalog.list() == [installed])
        }
        var legacy = original; legacy.requiredCapabilities = ["crypto.sha512"]
        #expect(throws: (any Error).self) { try PackageValidation.manifest(legacy) }
        var future = original; future.sdkVersion = 3
        #expect(throws: PluginFailure.unsupportedProtocol(3)) { try PackageValidation.manifest(future) }
        var missing = original; missing.sdkVersion = 2; missing.requiredCapabilities = ["crypto.sha512", "crypto.sha384"]
        #expect(throws: PluginFailure.unsupportedCapabilities(["crypto.sha512"])) {
            try PluginHostCompatibility.validate(missing, availableCapabilities: ["crypto.sha384"])
        }
    }

    @Test func nativeDecoderRejectsNonStringCapabilityArrays() async throws {
        let fixture = try CompatibilityFixture(); defer { fixture.clean() }
        let original = PluginManifest(id: "test.types", name: "Fixture", sdkVersion: 2)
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
        var manifest = PluginManifest(id: "test.compatibility", name: "Fixture", sdkVersion: 2,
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
        let manifest = PluginManifest(id: "app.upic.s3", name: "Copied official identity", sdkVersion: 2,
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
        let previous = PluginManifest(id: "test.compatibility", name: "Fixture", sdkVersion: 2, requiredCapabilities: ["crypto.sha384"])
        var expanded = previous; expanded.requiredCapabilities = ["crypto.sha512", "crypto.sha384"]
        #expect(PluginCatalog.requiresUpgradeApproval(from: previous, to: expanded))
        var reordered = expanded; reordered.requiredCapabilities = ["crypto.sha384", "crypto.sha512"]
        #expect(!PluginCatalog.requiresUpgradeApproval(from: expanded, to: reordered))
        #expect(!PluginCatalog.requiresUpgradeApproval(from: expanded, to: previous))
    }
}
