import UPicLocalization
import Foundation
import CryptoKit
import Testing
import UPicDomain
@testable import UPicPlugins

@Suite struct PluginMultilineTests {
    @Test func oldManifestDecodesWithoutMultilineAndExplicitFalseStaysCompatible() throws {
        let data = Data("""
        {"id":"test.legacy","name":"Legacy","version":"1.0.0","sdkVersion":1,"publisher":"Fixture","description":"","entry":"plugin.js","allowedHosts":[],"endpointFields":[],"fields":[{"id":"key","label":"Key","type":"secret","required":true}]}
        """.utf8)
        var manifest = try JSONDecoder().decode(PluginManifest.self, from: data)
        #expect(manifest.fields[0].multiline == nil)
        try PackageValidation.manifest(manifest)
        manifest.fields[0].multiline = false
        try PackageValidation.manifest(manifest)
        let decoded = try JSONDecoder().decode(PluginManifest.self, from: JSONEncoder().encode(manifest))
        #expect(decoded.fields[0].multiline == false)
        #expect(decoded.sdkVersion == 1 && decoded.requiredCapabilities == nil)
    }

    @Test func nativeDecoderAndValidatorMatchSharedAuthoringFixtures() throws {
        var project = URL(fileURLWithPath: #filePath)
        for _ in 0..<5 { project.deleteLastPathComponent() }
        let fixtures = try #require(JSONSerialization.jsonObject(with: Data(contentsOf: project.appendingPathComponent("PluginSDK/tests/fixtures/multiline-manifests.json"))) as? [[String: Any]])
        #expect(fixtures.count == 16)
        for fixture in fixtures {
            let name = try #require(fixture["name"] as? String)
            var field: [String: Any] = ["id": "payload", "label": "Payload", "type": try #require(fixture["type"] as? String), "required": false]
            if let multiline = fixture["multiline"] { field["multiline"] = multiline }
            var object: [String: Any] = ["id": "test.multiline", "name": "Fixture", "version": "1.0.0", "sdkVersion": try #require(fixture["sdkVersion"] as? Int),
                "publisher": "Fixture", "description": "", "entry": "plugin.js", "allowedHosts": [], "endpointFields": [], "fields": [field]]
            if let capabilities = fixture["requiredCapabilities"] { object["requiredCapabilities"] = capabilities }
            let data = try JSONSerialization.data(withJSONObject: object)
            if fixture["valid"] as? Bool == true {
                let decoded = try JSONDecoder().decode(PluginManifest.self, from: data)
                try PackageValidation.manifest(decoded)
                #expect(try JSONDecoder().decode(PluginManifest.self, from: JSONEncoder().encode(decoded)) == decoded, "\(name)")
            } else {
                #expect(throws: (any Error).self, "\(name)") {
                    try PackageValidation.manifest(JSONDecoder().decode(PluginManifest.self, from: data))
                }
            }
        }
    }

    @Test func olderHostRejectsMultilineAndFieldChangeRequiresUpgradeReview() throws {
        let old = PluginManifest(id: "test.multiline", name: "Fixture", fields: [PluginField(id: "key", label: "Key", type: .secret)])
        var current = old
        current.sdkVersion = 2; current.requiredCapabilities = ["config.multiline"]
        current.fields[0].multiline = true
        try PackageValidation.manifest(current)
        #expect(PluginCatalog.requiresUpgradeApproval(from: old, to: current))
        #expect(throws: PluginFailure.unsupportedCapabilities(["config.multiline"])) {
            try PluginHostCompatibility.validate(current,
                availableCapabilities: PluginHostCompatibility.supportedCapabilities.subtracting(["config.multiline"]))
        }
        var undeclared = current; undeclared.requiredCapabilities = nil
        #expect(throws: PluginFailure.invalidPackage(L10n.tr("多行字段需要插件协议 2 并声明 config.multiline 能力"))) {
            try PackageValidation.manifest(undeclared)
        }
        var sameProtocol = current; sameProtocol.fields[0].multiline = false
        #expect(PluginCatalog.requiresUpgradeApproval(from: sameProtocol, to: current))
    }

    @Test func installedMultilineRequiresTrustAndRechecksDeclarationBeforeCheckpointReplay() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("upic-multiline-\(UUID())")
        defer { try? FileManager.default.removeItem(at: root) }
        let source = root.appendingPathComponent("source")
        try FileManager.default.createDirectory(at: source, withIntermediateDirectories: true)
        var manifest = PluginManifest(id: "test.multiline", name: "Fixture", sdkVersion: 2,
            allowedHosts: ["upload.example.invalid"],
            fields: [PluginField(id: "note", label: "Note", multiline: true),
                     PluginField(id: "key", label: "Key", type: .secret, multiline: true)],
            requiredCapabilities: ["config.multiline"])
        try JSONEncoder().encode(manifest).write(to: source.appendingPathComponent("manifest.json"))
        try Data("""
        function prepareUpload(ctx) {
          return {url:'https://upload.example.invalid/file',method:'PUT',headers:{
            'x-note':uPic.crypto.digest('sha256',ctx.config.note),
            'x-key':uPic.crypto.digest('sha256',ctx.secrets.key)
          },body:{kind:'file'},idempotent:true};
        }
        """.utf8).write(to: source.appendingPathComponent("plugin.js"))
        let catalog = try PluginCatalog(rootDirectory: root.appendingPathComponent("installed"))
        let plugin = try await catalog.install(from: source)
        let runtime = QuickJSPluginRuntime(catalog: catalog)
        let text = "  note\nsecond\r\nlast  "
        let key = "  synthetic key\r\nline two\n"
        let context = PluginContext(config: ["note": text], secrets: ["key": key],
            file: UploadFileInfo(name: "a.png", size: 0, mimeType: "image/png", sha256: "hash", md5: "hash"), objectKey: "a.png")
        await #expect(throws: PluginFailure.untrusted) { try await runtime.prepare(plugin: plugin, context: context) }
        try await catalog.setTrusted(plugin, trusted: true)
        let prepared = try await runtime.prepare(plugin: plugin, context: context)
        #expect(prepared.headers["x-note"] == SHA256.hash(data: Data(text.utf8)).map { String(format: "%02x", $0) }.joined())
        #expect(prepared.headers["x-key"] == SHA256.hash(data: Data(key.utf8)).map { String(format: "%02x", $0) }.joined())
        manifest.requiredCapabilities = nil
        try JSONEncoder().encode(manifest).write(to: plugin.directory.appendingPathComponent("manifest.json"))
        let failure = PluginFailure.invalidPackage(L10n.tr("多行字段需要插件协议 2 并声明 config.multiline 能力"))
        await #expect(throws: failure) { try await catalog.requireExecutionAuthorization(for: plugin) }
        await #expect(throws: failure) { try await runtime.prepare(plugin: plugin, context: context) }
        #expect(try await catalog.inventory().issues.first?.reason == failure)
    }
}
