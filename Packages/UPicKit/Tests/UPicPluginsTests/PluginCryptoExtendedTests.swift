import Foundation
import Testing
import UPicDomain
@testable import UPicPlugins

private struct ExtendedCryptoVector: Decodable {
    let name: String
    let algorithm: String
    let key: String
    let keyEncoding: String
    let message: String
    let digestHex: String
    let digestBase64: String
    let hmacHex: String
    let hmacBase64: String
}

private func extendedCryptoVectors() throws -> [ExtendedCryptoVector] {
    var project = URL(fileURLWithPath: #filePath)
    for _ in 0..<5 { project.deleteLastPathComponent() }
    let file = project.appendingPathComponent("PluginSDK/tests/fixtures/crypto-vectors.json")
    return try JSONDecoder().decode([ExtendedCryptoVector].self, from: Data(contentsOf: file))
}

struct PluginCryptoExtendedTests {
    @Test func sha384And512MatchIndependentVectorsAcrossEncodingsAndBlockBoundaries() throws {
        let vectors = try extendedCryptoVectors()
        #expect(vectors.count == 14)
        for vector in vectors {
            #expect(try PluginCrypto.evaluate(operation: 0, arguments: [vector.algorithm, vector.message]) == vector.digestHex)
            #expect(try PluginCrypto.evaluate(operation: 0, arguments: [vector.algorithm, vector.message, "base64"]) == vector.digestBase64)
            #expect(try PluginCrypto.evaluate(operation: 1, arguments: [vector.algorithm, vector.key, vector.message, "hex", vector.keyEncoding]) == vector.hmacHex)
            #expect(try PluginCrypto.evaluate(operation: 1, arguments: [vector.algorithm, vector.key, vector.message, "base64", vector.keyEncoding]) == vector.hmacBase64)
        }
    }

    @Test func newAlgorithmsRetainStrictInputArityAndEncodingRejection() throws {
        for algorithm in ["sha384", "sha512"] {
            for arguments in [[algorithm], [algorithm, "text", "utf8"], [algorithm, "text", "hex", "extra"]] {
                #expect(throws: PluginFailure.executionFailed) { try PluginCrypto.evaluate(operation: 0, arguments: arguments) }
            }
            for arguments in [
                [algorithm, "key"], [algorithm, "key", "message", "base64url"],
                [algorithm, "abc", "message", "hex", "hex"],
                [algorithm, "zz", "message", "hex", "hex"],
                [algorithm, "!!!!", "message", "hex", "base64"],
                [algorithm, "key", "message", "hex", "unknown"],
                [algorithm, "key", "message", "hex", "utf8", "extra"]
            ] {
                #expect(throws: PluginFailure.executionFailed) { try PluginCrypto.evaluate(operation: 1, arguments: arguments) }
            }
        }
        #expect(throws: PluginFailure.executionFailed) { try PluginCrypto.evaluate(operation: 0, arguments: ["sha3-512", "text"]) }
        #expect(throws: PluginFailure.executionFailed) { try PluginCrypto.evaluate(operation: 1, arguments: ["rsa-sha256", "key", "message"]) }
    }

    @Test func sha384And512CrossTheRealQuickJSBridgeWithUnicodeAndNulIntact() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("UPicExtendedCrypto-\(UUID())")
        defer { try? FileManager.default.removeItem(at: root) }
        let source = root.appendingPathComponent("source")
        try FileManager.default.createDirectory(at: source, withIntermediateDirectories: true)
        let manifest = PluginManifest(id: "test.extended-crypto", name: "Synthetic crypto fixture",
                                      allowedHosts: ["uploads.example.invalid"])
        try JSONEncoder().encode(manifest).write(to: source.appendingPathComponent("manifest.json"))
        let script = """
        function prepareUpload(ctx) {
          const c = uPic.crypto;
          return {url:'https://uploads.example.invalid/object',method:'PUT',body:{kind:'file'},idempotent:true,headers:{
            digest:c.digest(ctx.config.algorithm,ctx.config.message),
            digestBase64:c.digest(ctx.config.algorithm,ctx.config.message,'base64'),
            hmac:c.hmac(ctx.config.algorithm,ctx.secrets.key,ctx.config.message,'hex',ctx.config.keyEncoding),
            hmacBase64:c.hmac(ctx.config.algorithm,ctx.secrets.key,ctx.config.message,'base64',ctx.config.keyEncoding)
          }};
        }
        """
        try Data(script.utf8).write(to: source.appendingPathComponent("plugin.js"))
        let catalog = try PluginCatalog(rootDirectory: root.appendingPathComponent("installed"))
        let plugin = try await catalog.install(from: source, trust: true)
        let runtime = QuickJSPluginRuntime(catalog: catalog)
        for vector in try extendedCryptoVectors() where vector.name == "unicode-nul-binary-key" || vector.name == "rfc4231-case6" {
            let context = PluginContext(config: ["algorithm": vector.algorithm, "message": vector.message, "keyEncoding": vector.keyEncoding],
                secrets: ["key": vector.key], file: UploadFileInfo(name: "file.bin", size: 0, mimeType: "application/octet-stream",
                sha256: String(repeating: "0", count: 64), md5: String(repeating: "0", count: 32)), objectKey: "file.bin")
            let prepared = try await runtime.prepare(plugin: plugin, context: context)
            #expect(prepared.headers["digest"] == vector.digestHex)
            #expect(prepared.headers["digestBase64"] == vector.digestBase64)
            #expect(prepared.headers["hmac"] == vector.hmacHex)
            #expect(prepared.headers["hmacBase64"] == vector.hmacBase64)
        }
    }
}
