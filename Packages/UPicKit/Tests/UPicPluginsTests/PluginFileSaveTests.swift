import UPicLocalization
import Foundation
import Testing
import UPicDomain
@testable import UPicPlugins

@Suite struct PluginFileSaveTests {
    private var repository: URL {
        var url = URL(fileURLWithPath: #filePath)
        for _ in 0..<5 { url.deleteLastPathComponent() }
        return url
    }

    @Test func decoderAndValidatorAgreeWithAuthoringFixtures() throws {
        let fixtures = try #require(JSONSerialization.jsonObject(with: Data(contentsOf:
            repository.appendingPathComponent("PluginSDK/tests/fixtures/file-save-manifests.json"))) as? [[String: Any]])
        #expect(fixtures.count == 14)
        for fixture in fixtures {
            let name = try #require(fixture["name"] as? String)
            var object: [String: Any] = ["id": "test.naming", "name": "Fixture", "version": "1.0.0",
                "publisher": "Fixture", "description": "", "entry": "plugin.js", "allowedHosts": [], "endpointFields": [], "fields": []]
            for key in ["sdkVersion", "requiredCapabilities", "fileSaveCapability"] {
                if let value = fixture[key] { object[key] = value }
            }
            let data = try JSONSerialization.data(withJSONObject: object)
            if fixture["valid"] as? Bool == true {
                let value = try JSONDecoder().decode(PluginManifest.self, from: data)
                try PackageValidation.manifest(value)
                #expect(try JSONDecoder().decode(PluginManifest.self, from: JSONEncoder().encode(value)) == value, "\(name)")
                if fixture["fileSaveCapability"] == nil || fixture["fileSaveCapability"] is NSNull {
                    #expect(value.fileSaveCapability == nil)
                    #expect(value.effectiveFileSaveCapability == .serverAssigned)
                }
            } else {
                #expect(throws: (any Error).self, "\(name)") {
                    try PackageValidation.manifest(JSONDecoder().decode(PluginManifest.self, from: data))
                }
            }
        }
    }

    @Test func oldHostRejectsClientNamingAndChangedContractRequiresReview() throws {
        let old = PluginManifest(id: "test.naming", name: "Fixture")
        var service = old; service.fileSaveCapability = .serverAssigned
        #expect(!PluginCatalog.requiresUpgradeApproval(from: old, to: service))
        let filename = PluginManifest(id: "test.naming", name: "Fixture", sdkVersion: 2,
            requiredCapabilities: ["upload.naming"], fileSaveCapability: .filename)
        try PackageValidation.manifest(filename)
        #expect(PluginCatalog.requiresUpgradeApproval(from: old, to: filename))
        #expect(throws: PluginFailure.unsupportedCapabilities(["upload.naming"])) {
            try PluginHostCompatibility.validate(filename,
                availableCapabilities: PluginHostCompatibility.supportedCapabilities.subtracting(["upload.naming"]))
        }
        var objectKey = filename; objectKey.fileSaveCapability = .objectKey
        #expect(PluginCatalog.requiresUpgradeApproval(from: filename, to: objectKey))
        var invalid = objectKey; invalid.requiredCapabilities = nil
        #expect(throws: PluginFailure.invalidPackage(L10n.tr("自定义文件保存需要声明 upload.naming 能力"))) {
            try PackageValidation.manifest(invalid)
        }
    }

    @Test func installedNamingDeclarationIsRecheckedBeforeCheckpointExecution() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("upic-naming-authorization-\(UUID())")
        defer { try? FileManager.default.removeItem(at: root) }
        let source = root.appendingPathComponent("source")
        try FileManager.default.createDirectory(at: source, withIntermediateDirectories: true)
        var manifest = PluginManifest(id: "test.naming", name: "Fixture", sdkVersion: 2,
            allowedHosts: ["upload.example.invalid"], requiredCapabilities: ["upload.naming"], fileSaveCapability: .filename)
        try JSONEncoder().encode(manifest).write(to: source.appendingPathComponent("manifest.json"))
        try Data("""
        function prepareUpload(ctx) {
          return {url:'https://upload.example.invalid/file',method:'PUT',headers:{},body:{kind:'file'},idempotent:true};
        }
        """.utf8).write(to: source.appendingPathComponent("plugin.js"))
        let catalog = try PluginCatalog(rootDirectory: root.appendingPathComponent("installed"))
        let plugin = try await catalog.install(from: source)
        let runtime = QuickJSPluginRuntime(catalog: catalog)
        let context = PluginContext(config: [:], secrets: [:], file: UploadFileInfo(name: "renamed.png", size: 0,
            mimeType: "image/png", sha256: "hash", md5: "hash"), objectKey: "renamed.png")
        await #expect(throws: PluginFailure.untrusted) { try await runtime.prepare(plugin: plugin, context: context) }
        try await catalog.setTrusted(plugin, trusted: true)
        _ = try await runtime.prepare(plugin: plugin, context: context)
        manifest.requiredCapabilities = nil
        try JSONEncoder().encode(manifest).write(to: plugin.directory.appendingPathComponent("manifest.json"))
        let failure = PluginFailure.invalidPackage(L10n.tr("自定义文件保存需要声明 upload.naming 能力"))
        await #expect(throws: failure) { try await catalog.requireExecutionAuthorization(for: plugin) }
        await #expect(throws: failure) { try await runtime.prepare(plugin: plugin, context: context) }
    }

    @Test(arguments: ["s3", "oss", "cos", "qiniu"])
    func officialNamingUpgradePreservesSignedRawKeyAndEncodedWireRequest(name: String) async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("upic-naming-official-\(UUID())")
        defer { try? FileManager.default.removeItem(at: root) }
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let oldVersion = name == "s3" ? "0.1.6" : "0.1.5"
        let source = repository.appendingPathComponent("OfficialPlugins/\(name)")
        // Synthesize a pre-fileSaveCapability protocol-1 archive directly from tracked
        // official sources so this regression test does not rely on gitignored dist/.
        var legacyManifest = try JSONDecoder().decode(
            PluginManifest.self,
            from: Data(contentsOf: source.appendingPathComponent("manifest.json"))
        )
        legacyManifest.version = oldVersion
        legacyManifest.sdkVersion = 1
        legacyManifest.requiredCapabilities = nil
        legacyManifest.fileSaveCapability = nil
        legacyManifest.defaultLocale = nil
        legacyManifest.localizations = nil
        legacyManifest.updateURL = nil
        legacyManifest.presets = nil
        legacyManifest.endpointComposer = nil
        legacyManifest.fields = legacyManifest.fields.map { field in
            var copy = field
            if copy.type == .text { copy.options = nil }
            return copy
        }
        let scriptBytes = try Data(contentsOf: source.appendingPathComponent("plugin.js"))
        let originalArchive = makeStoreZip([
            ("manifest.json", try JSONEncoder().encode(legacyManifest)),
            ("plugin.js", scriptBytes),
        ])
        let archive = root.appendingPathComponent("app.upic.\(name)-\(oldVersion).upicplugin")
        try originalArchive.write(to: archive)
        let catalogRoot = root.appendingPathComponent("catalog")
        let before = try PluginCatalog(rootDirectory: catalogRoot)
        let pinned = try await before.install(from: archive, trust: true)
        let after = try PluginCatalog(rootDirectory: catalogRoot, bundledDirectories: [source])
        let current = try await after.package(id: pinned.manifest.id)
        #expect(current.manifest.fileSaveCapability == .objectKey)
        #expect(current.manifest.sdkVersion == 2)
        let capabilities = Set(current.manifest.requiredCapabilities ?? [])
        #expect(capabilities.isSuperset(of: ["upload.naming", "metadata.localization"]))
        #expect(pinned.manifest.effectiveFileSaveCapability == .serverAssigned)
        #expect(try Data(contentsOf: archive) == originalArchive)
        #expect(try await after.package(id: pinned.manifest.id, version: oldVersion) == pinned)
        let file = UploadFileInfo(name: "重命名 +%2F%5C%25?#.png", size: 3, mimeType: "image/png",
            sha256: "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad", md5: "900150983cd24fb0d6963f7d28e17f72")
        let key = "图片 文件/2026/10/03/重命名 +%2F%5C%25?#.png"
        let encodedKey = "%E5%9B%BE%E7%89%87%20%E6%96%87%E4%BB%B6/2026/10/03/%E9%87%8D%E5%91%BD%E5%90%8D%20%2B%252F%255C%2525%3F%23.png"
        let context = PluginContext(config: ["endpoint": "https://bucket.example.invalid", "publicBaseURL": "https://cdn.example.invalid/images",
            "region": "us-east-1", "bucket": "examplebucket"], secrets: ["accessKey": "synthetic-access", "secretKey": "synthetic-secret"],
            file: file, objectKey: key, now: Date(timeIntervalSince1970: 1_600_000_060))
        let runtime = QuickJSPluginRuntime(catalog: after)
        let oldRequest = try await runtime.prepare(plugin: pinned, context: context)
        let currentRequest = try await runtime.prepare(plugin: current, context: context)
        // Exact equality covers the signed headers/token, not only the public URL.
        #expect(oldRequest == currentRequest)
        if name == "qiniu" {
            #expect(currentRequest.body.fields?["key"] == key)
        } else {
            #expect(currentRequest.url == "https://bucket.example.invalid/\(encodedKey)")
        }
        #expect(currentRequest.resultURL == "https://cdn.example.invalid/images/\(encodedKey)")
        let body = name == "qiniu" ? String(decoding: try JSONSerialization.data(withJSONObject: ["key": key, "hash": "synthetic-etag"]), as: UTF8.self) : ""
        let result = try await runtime.finish(plugin: current, context: context, prepared: currentRequest,
            response: PluginResponse(status: 200, body: body))
        #expect(result.remoteID == key)
        #expect(result.url == currentRequest.resultURL)
    }
}
