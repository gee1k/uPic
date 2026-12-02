#if os(macOS)
import Foundation
import CryptoKit
import Testing
import UPicDomain
@testable import UPicPlugins

/// Exercise the actual authoring CLI output through the native ZIP decoder and
/// QuickJS runtime. All source/keys are repository-owned synthetic fixtures.
@Suite struct PluginAuthoringSmokeTests {
    @Test func passwordMetadataPackageDerivesThenAuthenticatesAndDecryptsInQuickJS() async throws {
        let fixture = try AuthoringFixture(source: "examples/password-metadata"); defer { fixture.clean() }
        let packaged = try fixture.package()
        #expect(packaged.status == 0, "\(packaged.output)")
        let catalog = try PluginCatalog(rootDirectory: fixture.root.appendingPathComponent("installed"))
        let plugin = try await catalog.install(from: fixture.archive("example.password-metadata"), trust: true)
        #expect(plugin.manifest.requiredCapabilities?.contains("crypto.pbkdf2.sha256") == true)
        let file = try #require(JSONSerialization.jsonObject(with: Data(contentsOf:
            fixture.sdk.appendingPathComponent("tests/fixtures/pbkdf2-vectors.json"))) as? [String: Any])
        let chain = try #require(file["chain"] as? [String: Any])
        let password = try #require(chain["password"] as? String)
        let salt = try #require(chain["saltHex"] as? String)
        let iterations = try #require(chain["iterations"] as? Int)
        let runtime = QuickJSPluginRuntime(catalog: catalog)
        var context = fixture.context(secrets: ["password": password])
        context.config["salt"] = salt; context.config["iterations"] = String(iterations)
        let prepared = try await runtime.prepare(plugin: plugin, context: context)
        #expect(prepared.headers["X-Example-MAC"] == chain["requestHMACBase64"] as? String)
        let preparedJSON = String(decoding: try JSONEncoder().encode(prepared), as: UTF8.self)
        for name in ["password", "keyHex", "requestKeyHex", "responseKeyHex"] {
            #expect(!preparedJSON.contains(try #require(chain[name] as? String)))
        }
        let box = try #require(chain["box"] as? [String: String])
        let response = PluginResponse(status: 201, body: String(decoding: try JSONSerialization.data(withJSONObject: box), as: UTF8.self))
        #expect(try await runtime.finish(plugin: plugin, context: context, prepared: prepared, response: response).url == chain["url"] as? String)
        context.secrets["password"] = password + "!"
        await #expect(throws: PluginFailure.executionFailed) {
            try await runtime.finish(plugin: plugin, context: context, prepared: prepared, response: response)
        }
    }

    @Test func p256ExamplePackagesAndUsesBothFormatsThroughTheRealBooleanBridge() async throws {
        let fixture = try AuthoringFixture(source: "examples/ecdsa-metadata"); defer { fixture.clean() }
        let packaged = try fixture.package()
        #expect(packaged.status == 0, "\(packaged.output)")
        let catalog = try PluginCatalog(rootDirectory: fixture.root.appendingPathComponent("installed"))
        let plugin = try await catalog.install(from: fixture.archive("example.ecdsa-metadata"), trust: true)
        #expect(plugin.manifest.requiredCapabilities == ["crypto.ecdsa.p256.sha256", "config.multiline"])
        let vectorFile = try #require(JSONSerialization.jsonObject(with: Data(contentsOf:
            fixture.sdk.appendingPathComponent("tests/fixtures/ecdsa-p256-vectors.json"))) as? [String: Any])
        let vectors = try #require(vectorFile["vectors"] as? [[String: String]])
        let vector = try #require(vectors.first { $0["name"] == "OpenSSL-Synthetic-Response" })
        let privateKey = try #require(vector["pkcs8"]), publicKey = try #require(vector["publicKey"])
        let runtime = QuickJSPluginRuntime(catalog: catalog)
        var context = fixture.context(secrets: ["privateKey": privateKey])
        context.config["responseKey"] = publicKey
        let prepared = try await runtime.prepare(plugin: plugin, context: context)
        let signature = try #require(prepared.headers["X-Example-Signature"])
        let options: [String: Any] = ["publicKeyPEM": publicKey, "message": context.objectKey,
            "signature": signature, "signatureFormat": "p1363", "encoding": "base64url"]
        #expect(try PluginKeyMaterial.evaluate(operation: 13, options: JSONSerialization.data(withJSONObject: options)) == "true")
        let responseDER = try CryptoByteCodec.decode(try #require(vector["derHex"]), as: .hex, maximumBytes: 72)
        let url = try #require(vector["message"])
        var body: [String: String] = ["url": url, "signature": responseDER.base64EncodedString()]
        let response = PluginResponse(status: 201, body: String(decoding: try JSONSerialization.data(withJSONObject: body), as: UTF8.self))
        #expect(try await runtime.finish(plugin: plugin, context: context, prepared: prepared, response: response).url == url)
        body["url"] = url + "?changed"
        let changed = PluginResponse(status: 201, body: String(decoding: try JSONSerialization.data(withJSONObject: body), as: UTF8.self))
        await #expect(throws: PluginFailure.executionFailed) {
            try await runtime.finish(plugin: plugin, context: context, prepared: prepared, response: changed)
        }
    }

    @Test func binaryMetadataExamplePackagesAndAuthenticatesNonUTF8BytesInQuickJS() async throws {
        let fixture = try AuthoringFixture(source: "examples/binary-metadata"); defer { fixture.clean() }
        let packaged = try fixture.package()
        #expect(packaged.status == 0, "\(packaged.output)")
        let catalog = try PluginCatalog(rootDirectory: fixture.root.appendingPathComponent("installed"))
        let plugin = try await catalog.install(from: fixture.archive("example.binary-metadata"), trust: true)
        #expect(plugin.manifest.requiredCapabilities == ["crypto.bytes", "crypto.aes.gcm"])
        let values = try #require(JSONSerialization.jsonObject(with: Data(contentsOf: fixture.sdk.appendingPathComponent("tests/fixtures/byte-auth-vectors.json"))) as? [String: Any])
        let chain = try #require(values["chain"] as? [String: String])
        let key = try #require(chain["key"]), macKey = try #require(chain["hmacKey"])
        let runtime = QuickJSPluginRuntime(catalog: catalog)
        let context = fixture.context(secrets: ["metadataKey": key, "macKey": macKey])
        let prepared = try await runtime.prepare(plugin: plugin, context: context)
        #expect(prepared.headers["X-Example-Metadata-MAC"] == chain["requestHMACBase64"])
        var response: [String: String] = ["encoding": "hex", "url": try #require(chain["aad"]),
            "nonce": try #require(chain["nonce"]), "ciphertext": try #require(chain["ciphertext"]), "tag": try #require(chain["tag"])]
        let body = String(decoding: try JSONSerialization.data(withJSONObject: response), as: UTF8.self)
        let result = try await runtime.finish(plugin: plugin, context: context, prepared: prepared, response: PluginResponse(status: 201, body: body))
        #expect(result.url == chain["aad"])
        #expect(result.remoteID == chain["digestHex"])
        response["url"] = "https://cdn.example.invalid/changed.png"
        let changed = PluginResponse(status: 201, body: String(decoding: try JSONSerialization.data(withJSONObject: response), as: UTF8.self))
        await #expect(throws: PluginFailure.executionFailed) {
            try await runtime.finish(plugin: plugin, context: context, prepared: prepared, response: changed)
        }
    }

    @Test func templatePackageRoundTripsOptionalManifestTypesAndRunsBothHooks() async throws {
        let fixture = try AuthoringFixture(source: "template"); defer { fixture.clean() }
        let manifestURL = fixture.source.appendingPathComponent("manifest.json")
        var object = try #require(JSONSerialization.jsonObject(with: Data(contentsOf: manifestURL)) as? [String: Any])
        var fields = try #require(object["fields"] as? [[String: Any]])
        fields.append(["id": "enabled", "label": "Enabled", "type": "toggle", "required": false, "defaultValue": true])
        object["fields"] = fields
        try JSONSerialization.data(withJSONObject: object).write(to: manifestURL)
        let rejected = try fixture.package()
        #expect(rejected.status != 0)
        #expect(rejected.output.contains("fields[2].defaultValue must be a string"))
        #expect(!FileManager.default.fileExists(atPath: fixture.archive("example.custom-upload").path))
        #expect(throws: (any Error).self) { try JSONDecoder().decode(PluginManifest.self, from: JSONSerialization.data(withJSONObject: object)) }

        fields[2]["defaultValue"] = "true"
        fields.append(["id": "mode", "label": "Mode", "type": "choice", "required": false,
            "options": [["value": "safe", "label": "Safe"]]])
        object["fields"] = fields
        try JSONSerialization.data(withJSONObject: object).write(to: manifestURL)
        let packaged = try fixture.package()
        #expect(packaged.status == 0, "\(packaged.output)")
        let catalog = try PluginCatalog(rootDirectory: fixture.root.appendingPathComponent("installed"))
        let plugin = try await catalog.install(from: fixture.archive("example.custom-upload"), trust: true)
        #expect(plugin.manifest.fields[2].defaultValue == "true")
        #expect(plugin.manifest.fields[3].options == [.init(value: "safe", label: "Safe")])
        let roundTrip = try JSONDecoder().decode(PluginManifest.self, from: JSONEncoder().encode(plugin.manifest))
        #expect(roundTrip == plugin.manifest)
        let runtime = QuickJSPluginRuntime(catalog: catalog)
        let context = fixture.context(secrets: ["token": "synthetic"])
        let prepared = try await runtime.prepare(plugin: plugin, context: context)
        #expect(prepared.headers["Authorization"] == "Bearer synthetic")
        let result = try await runtime.finish(plugin: plugin, context: context, prepared: prepared,
            response: PluginResponse(status: 201, body: "{\"url\":\"https://cdn.example.invalid/file.png\"}"))
        #expect(result.url == "https://cdn.example.invalid/file.png")
    }

    @Test func documentedMultilinePEMSampleRunsAsPackagedQuickJSAndMissingKeyFails() async throws {
        let fixture = try AuthoringFixture(source: "examples/rsa-metadata"); defer { fixture.clean() }
        let result = try fixture.package()
        #expect(result.status == 0, "\(result.output)")
        let catalog = try PluginCatalog(rootDirectory: fixture.root.appendingPathComponent("installed"))
        let plugin = try await catalog.install(from: fixture.archive("example.rsa-metadata", version: "0.2.0"), trust: true)
        #expect(plugin.manifest.fields.first(where: { $0.id == "privateKey" })?.multiline == true)
        #expect(plugin.manifest.requiredCapabilities?.contains("config.multiline") == true)
        let runtime = QuickJSPluginRuntime(catalog: catalog)
        let vectors = try JSONDecoder().decode([PublicRSAFixture].self,
            from: Data(contentsOf: fixture.sdk.appendingPathComponent("tests/fixtures/rsa-vectors.json")))
        let vector = try #require(vectors.first { $0.bits == 2048 })
        for pem in [vector.pkcs1, vector.pkcs8.replacingOccurrences(of: "\n", with: "\r\n")] {
            let context = fixture.context(secrets: ["privateKey": pem])
            let prepared = try await runtime.prepare(plugin: plugin, context: context)
            let signature = try #require(prepared.headers["X-Example-Signature"])
            #expect(Data(base64Encoded: signature)?.count == 256)
            let uploaded = try await runtime.finish(plugin: plugin, context: context, prepared: prepared,
                response: PluginResponse(status: 201, body: "{\"url\":\"https://cdn.example.invalid/file.png\"}"))
            #expect(uploaded.url == "https://cdn.example.invalid/file.png")
        }
        await #expect(throws: PluginFailure.executionFailed) {
            try await runtime.prepare(plugin: plugin, context: fixture.context(secrets: [:]))
        }
    }

    @Test func encryptedMetadataPackageAuthenticatesThenDecodesExactUTF8JSONInQuickJS() async throws {
        let fixture = try AuthoringFixture(source: "examples/aead-metadata"); defer { fixture.clean() }
        let packaged = try fixture.package()
        #expect(packaged.status == 0, "\(packaged.output)")
        let catalog = try PluginCatalog(rootDirectory: fixture.root.appendingPathComponent("installed"))
        let plugin = try await catalog.install(from: fixture.archive("example.aead-metadata"), trust: true)
        let runtime = QuickJSPluginRuntime(catalog: catalog)
        let key = SymmetricKey(data: Data(repeating: 0x11, count: 32))
        let context = fixture.context(secrets: ["metadataKey": String(repeating: "11", count: 32)])
        let prepared = try await runtime.prepare(plugin: plugin, context: context)
        let remoteID = "asset\u{0}照片😀"
        let metadata = try JSONSerialization.data(withJSONObject: ["url": "https://cdn.example.invalid/照片.png", "id": remoteID])
        func response(_ data: Data, corruptTag: Bool = false) throws -> PluginResponse {
            let sealed = try AES.GCM.seal(data, using: key)
            var tag = sealed.tag
            if corruptTag { tag[tag.startIndex] ^= 1 }
            let value: [String: String] = ["nonce": sealed.nonce.withUnsafeBytes { Data($0).base64EncodedString() },
                "ciphertext": sealed.ciphertext.base64EncodedString(), "tag": tag.base64EncodedString(), "encoding": "base64"]
            return PluginResponse(status: 201, body: String(decoding: try JSONSerialization.data(withJSONObject: value), as: UTF8.self))
        }
        let valid = try await runtime.finish(plugin: plugin, context: context, prepared: prepared, response: response(metadata))
        #expect(valid.url == "https://cdn.example.invalid/照片.png")
        #expect(valid.remoteID == remoteID)
        let unauthenticated = try response(metadata, corruptTag: true)
        await #expect(throws: PluginFailure.executionFailed) {
            try await runtime.finish(plugin: plugin, context: context, prepared: prepared, response: unauthenticated)
        }
        // Authentication can succeed for arbitrary bytes; strict text decoding
        // still rejects overlong, surrogate and truncated UTF-8. BOM is retained
        // and therefore rejected by JSON.parse instead of silently removed.
        let invalidByteSequences: [[UInt8]] = [[0xc0, 0xaf], [0xed, 0xa0, 0x80], [0xe2, 0x82], [0xef, 0xbb, 0xbf] + Array(metadata)]
        for bytes in invalidByteSequences {
            let invalid = try response(Data(bytes))
            await #expect(throws: PluginFailure.executionFailed) {
                try await runtime.finish(plugin: plugin, context: context, prepared: prepared, response: invalid)
            }
        }
    }

    @Test func developmentArchiveOverwriteDoesNotBypassNativeImmutableVersions() async throws {
        let fixture = try AuthoringFixture(source: "template"); defer { fixture.clean() }
        #expect(try fixture.package().status == 0)
        let catalog = try PluginCatalog(rootDirectory: fixture.root.appendingPathComponent("installed"))
        let original = try await catalog.install(from: fixture.archive("example.custom-upload"), trust: true)
        let originalBytes = try Data(contentsOf: original.directory.appendingPathComponent("plugin.js"))
        let source = fixture.source.appendingPathComponent("plugin.mjs")
        let changed = try String(contentsOf: source, encoding: .utf8).replacingOccurrences(of: "fileField: 'file'", with: "fileField: 'image'")
        try changed.write(to: source, atomically: true, encoding: .utf8)
        let rejected = try fixture.package()
        #expect(rejected.status != 0 && rejected.output.contains("bump manifest.version"))
        #expect(try fixture.package(overwrite: true).status == 0)
        await #expect(throws: PluginFailure.alreadyInstalled) {
            try await catalog.install(from: fixture.archive("example.custom-upload"), trust: true)
        }
        #expect(try Data(contentsOf: original.directory.appendingPathComponent("plugin.js")) == originalBytes)
        try await catalog.requireExecutionAuthorization(for: original)
    }
}

private struct PublicRSAFixture: Decodable { var bits: Int; var pkcs1: String; var pkcs8: String }
private struct AuthoringFixture {
    let root: URL
    let sdk: URL
    let source: URL
    init(source relativeSource: String) throws {
        var project = URL(fileURLWithPath: #filePath)
        for _ in 0..<5 { project.deleteLastPathComponent() }
        sdk = project.appendingPathComponent("PluginSDK")
        root = FileManager.default.temporaryDirectory.appendingPathComponent("upic-authoring-native-\(UUID())")
        source = root.appendingPathComponent("source")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        try FileManager.default.copyItem(at: sdk.appendingPathComponent(relativeSource), to: source)
    }
    func clean() { try? FileManager.default.removeItem(at: root) }
    func archive(_ id: String, version: String = "0.1.0") -> URL { root.appendingPathComponent("dist/\(id)-\(version).upicplugin") }
    func context(secrets: [String: String]) -> PluginContext {
        PluginContext(config: ["endpoint": "https://upload.example.invalid/file"], secrets: secrets,
            file: UploadFileInfo(name: "file.png", size: 0, mimeType: "image/png", sha256: String(repeating: "a", count: 64), md5: String(repeating: "b", count: 32)),
            objectKey: "images/示例.png")
    }
    func package(overwrite: Bool = false) throws -> (status: Int32, output: String) {
        let process = Process(), pipe = Pipe()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/env")
        process.arguments = ["node", sdk.appendingPathComponent("scripts/package.mjs").path,
            "--plugin", source.path, "--out", root.appendingPathComponent("dist").path]
        if overwrite { process.arguments?.append("--overwrite") }
        process.standardOutput = pipe; process.standardError = pipe
        try process.run()
        let output = pipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        return (process.terminationStatus, String(decoding: output, as: UTF8.self))
    }
}
#endif
