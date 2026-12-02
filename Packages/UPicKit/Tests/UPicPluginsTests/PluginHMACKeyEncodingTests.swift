import Foundation
import Testing
import UPicDomain
@testable import UPicPlugins

private struct HMACKeyEncodingFixture: Decodable, Sendable {
    struct Vector: Decodable, Sendable {
        let algorithm: String
        let key: String
        let message: String
        let hex: String
        let base64: String
    }
    let valid: [Vector]
    let invalid: [String]
    static func read() throws -> Self {
        var root = URL(fileURLWithPath: #filePath)
        for _ in 0..<5 { root.deleteLastPathComponent() }
        return try JSONDecoder().decode(Self.self,
            from: Data(contentsOf: root.appendingPathComponent("PluginSDK/tests/fixtures/hmac-key-encoding.json")))
    }
}

struct PluginHMACKeyEncodingTests {
    @Test func nativeHMACRejectsSignedNumbersAndMalformedHexInsteadOfUsingDifferentKeyBytes() throws {
        let fixture = try HMACKeyEncodingFixture.read()
        for algorithm in ["sha256", "sha1", "md5", "sha384", "sha512"] {
            for key in fixture.invalid {
                #expect(throws: PluginFailure.executionFailed) {
                    try PluginCrypto.evaluate(operation: 1, arguments: [algorithm, key, "message", "hex", "hex"])
                }
            }
        }
    }

    @Test func validEmptyZeroMixedCaseAndBinaryKeysRetainIndependentHMACVectors() throws {
        for vector in try HMACKeyEncodingFixture.read().valid {
            for encoding in ["hex", "base64"] {
                #expect(try PluginCrypto.evaluate(operation: 1,
                    arguments: [vector.algorithm, vector.key, vector.message, encoding, "hex"])
                    == (encoding == "hex" ? vector.hex : vector.base64))
            }
        }
    }

    @Test func installedPluginUsesTheSameStrictKeyDecodingWithoutLeakingRejectedInput() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("UPicHMACKeys-\(UUID())")
        defer { try? FileManager.default.removeItem(at: root) }
        let source = root.appendingPathComponent("source")
        try FileManager.default.createDirectory(at: source, withIntermediateDirectories: true)
        let manifest = PluginManifest(id: "test.hmac-keys", name: "Synthetic HMAC key fixture", sdkVersion: 2,
            allowedHosts: ["upload.example.invalid"], requiredCapabilities: ["crypto.sha384", "crypto.sha512"])
        try JSONEncoder().encode(manifest).write(to: source.appendingPathComponent("manifest.json"))
        try Data("""
        function prepareUpload(ctx) {
          let headers = {};
          try {
            headers.signature = uPic.crypto.hmac(ctx.config.algorithm, ctx.secrets.key, ctx.config.message, 'hex', 'hex');
          } catch (error) {
            headers.failure = String(error);
          }
          return {url:'https://upload.example.invalid/file',method:'PUT',body:{kind:'file'},idempotent:true,headers};
        }
        """.utf8).write(to: source.appendingPathComponent("plugin.js"))
        let catalog = try PluginCatalog(rootDirectory: root.appendingPathComponent("installed"))
        let plugin = try await catalog.install(from: source, trust: true)
        let runtime = QuickJSPluginRuntime(catalog: catalog)
        let file = UploadFileInfo(name: "file.bin", size: 0, mimeType: "application/octet-stream",
                                  sha256: String(repeating: "0", count: 64), md5: String(repeating: "0", count: 32))
        let fixture = try HMACKeyEncodingFixture.read()
        for vector in fixture.valid {
            let context = PluginContext(config: ["algorithm": vector.algorithm, "message": vector.message],
                                        secrets: ["key": vector.key], file: file, objectKey: "file.bin")
            let prepared = try await runtime.prepare(plugin: plugin, context: context)
            #expect(prepared.headers["signature"] == vector.hex)
            #expect(prepared.headers["failure"] == nil)
        }
        for key in fixture.invalid {
            let context = PluginContext(config: ["algorithm": "sha256", "message": "message"],
                                        secrets: ["key": key], file: file, objectKey: "file.bin")
            let prepared = try await runtime.prepare(plugin: plugin, context: context)
            #expect(prepared.headers["signature"] == nil)
            #expect(prepared.headers["failure"] == "TypeError: Unsupported crypto arguments")
        }
    }
}
