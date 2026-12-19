import Foundation
import Testing
import UPicDomain
@testable import UPicPlugins

private struct ByteAuthenticationFixtures: Decodable {
    struct Vector: Decodable {
        let name: String, algorithm: String, key: String, message: String, digestHex: String, hmacHex: String
    }
    struct Boundary: Decodable { let byteCount: Int, byte: UInt8, algorithm: String, digestHex: String, hmacHex: String }
    struct Chain: Decodable { let key: String, nonce: String, aad: String, ciphertext: String, tag: String, digestHex: String, hmacKey: String, hmacHex: String }
    let vectors: [Vector]
    let boundary: Boundary
    let chain: Chain
    static func read() throws -> Self {
        var root = URL(fileURLWithPath: #filePath)
        for _ in 0..<5 { root.deleteLastPathComponent() }
        return try JSONDecoder().decode(Self.self, from: Data(contentsOf: root.appendingPathComponent("PluginSDK/tests/fixtures/byte-auth-vectors.json")))
    }
}
private func byteInput(_ value: String, _ encoding: String = "hex") -> [String: String] { ["value": value, "encoding": encoding] }
private func byteAuthentication(_ operation: Int, _ options: [String: Any]) throws -> String {
    try PluginKeyMaterial.evaluate(operation: operation, options: JSONSerialization.data(withJSONObject: options))
}

struct PluginByteAuthenticationTests {
    @Test func exactBytesMatchIndependentDigestAndRFC4231HMACVectors() throws {
        let fixture = try ByteAuthenticationFixtures.read()
        #expect(fixture.vectors.count == 26)
        for vector in fixture.vectors {
            for encoding in [CryptoByteCodec.OutputEncoding.hex, .base64, .base64url] {
                let digest = try byteAuthentication(10, ["algorithm": vector.algorithm, "data": byteInput(vector.message), "encoding": encoding.rawValue])
                let hmac = try byteAuthentication(11, ["algorithm": vector.algorithm, "key": byteInput(vector.key),
                                                      "message": byteInput(vector.message), "encoding": encoding.rawValue])
                #expect(digest == CryptoByteCodec.encode(try CryptoByteCodec.decode(vector.digestHex, as: .hex, maximumBytes: 64), as: encoding))
                #expect(hmac == CryptoByteCodec.encode(try CryptoByteCodec.decode(vector.hmacHex, as: .hex, maximumBytes: 64), as: encoding))
            }
        }
        let rfc = try #require(fixture.vectors.first { $0.name == "rfc4231-case3" && $0.algorithm == "sha256" })
        #expect(rfc.hmacHex == "773ea91e36800e46854db8ebd09181a72959098b3ef8c122d9635514ced565fe")
    }

    @Test func encodingsDefaultsUnicodeNulAndExactSizeBoundaryRemainBytePreserving() throws {
        let fixture = try ByteAuthenticationFixtures.read()
        let vector = try #require(fixture.vectors.first { $0.name == "utf8-nul" && $0.algorithm == "sha256" })
        #expect(try byteAuthentication(10, ["algorithm": "sha256", "data": byteInput("照片\0😀", "utf8")]) == vector.digestHex)
        #expect(try byteAuthentication(11, ["algorithm": "sha256", "key": byteInput("key\0照片😀", "utf8"),
                                          "message": byteInput("照片\0😀", "utf8")]) == vector.hmacHex)
        let bytes = Data(repeating: fixture.boundary.byte, count: fixture.boundary.byteCount)
        for encoding in [CryptoByteCodec.OutputEncoding.hex, .base64, .base64url] {
            let input = byteInput(CryptoByteCodec.encode(bytes, as: encoding), encoding.rawValue)
            #expect(try byteAuthentication(10, ["algorithm": "sha256", "data": input]) == fixture.boundary.digestHex)
            #expect(try byteAuthentication(11, ["algorithm": "sha256", "key": input, "message": input]) == fixture.boundary.hmacHex)
        }
        let oversized = byteInput(Data(repeating: 255, count: 32769).base64EncodedString(), "base64")
        for (operation, options): (Int, [String: Any]) in [
            (10, ["algorithm": "sha256", "data": oversized]),
            (11, ["algorithm": "sha256", "key": oversized, "message": byteInput("")]),
            (11, ["algorithm": "sha256", "key": byteInput(""), "message": oversized])
        ] {
            #expect(throws: PluginFailure.resourceLimit) { try byteAuthentication(operation, options) }
        }
    }

    @Test func directNativeCallsRejectMalformedOptionsAndNoncanonicalBytes() throws {
        let invalidInputs: [Any] = [NSNull(), "text", ["value": "00"], ["encoding": "hex"],
            ["value": "00", "encoding": "hex", "extra": true], byteInput("+1"), byteInput("-0"), byteInput("0"),
            byteInput("ff "), byteInput("Zh==", "base64"), byteInput("Zg", "base64"), byteInput("Zg==\n", "base64"),
            byteInput("Zh", "base64url"), byteInput("/w==", "base64url"), byteInput("_w==", "base64"), byteInput("AA", "latin1")]
        for input in invalidInputs {
            #expect(throws: (any Error).self) { try byteAuthentication(10, ["algorithm": "sha256", "data": input]) }
            for field in ["key", "message"] {
                var options: [String: Any] = ["algorithm": "sha256", "key": byteInput(""), "message": byteInput("")]
                options[field] = input
                #expect(throws: (any Error).self) { try byteAuthentication(11, options) }
            }
        }
        for patch: [String: Any] in [["algorithm": "SHA-256"], ["algorithm": "sha224"], ["algorithm": NSNull()],
                                    ["encoding": "utf8"], ["encoding": NSNull()], ["inputEncoding": "hex"]] {
            var options: [String: Any] = ["algorithm": "sha256", "data": byteInput("")]
            options.merge(patch) { _, next in next }
            #expect(throws: (any Error).self) { try byteAuthentication(10, options) }
        }
    }

    @Test func installedQuickJSUsesAppendedOperationsAndDoesNotExposeRejectedSecrets() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("UPicByteAuthentication-\(UUID())")
        defer { try? FileManager.default.removeItem(at: root) }
        let source = root.appendingPathComponent("source")
        try FileManager.default.createDirectory(at: source, withIntermediateDirectories: true)
        var manifest = PluginManifest(id: "test.byte-authentication", name: "Synthetic byte fixture",
            allowedHosts: ["upload.example.invalid"], requiredCapabilities: ["crypto.bytes", "crypto.aes.gcm"])
        try JSONEncoder().encode(manifest).write(to: source.appendingPathComponent("manifest.json"))
        try Data("""
        function prepareUpload(ctx) {
          const c = uPic.crypto, bytes = value => ({value,encoding:'hex'});
          let headers = {};
          try {
            const message = ctx.config.box ? {value:c.aesGCMOpen(JSON.parse(ctx.config.box)),encoding:'base64'} : bytes(ctx.config.message);
            headers.digest = c.digestBytes({algorithm:ctx.config.algorithm,data:message});
            headers.hmac = c.hmacBytes({algorithm:ctx.config.algorithm,key:bytes(ctx.secrets.key),message});
            headers.legacy = c.digest('sha256','abc');
          } catch (error) { headers.failure = String(error); }
          return {url:'https://upload.example.invalid/file',method:'PUT',headers,body:{kind:'file'},idempotent:true};
        }
        """.utf8).write(to: source.appendingPathComponent("plugin.js"))
        let catalog = try PluginCatalog(rootDirectory: root.appendingPathComponent("installed"))
        let package = try await catalog.install(from: source, trust: true)
        let runtime = QuickJSPluginRuntime(catalog: catalog)
        let file = UploadFileInfo(name: "file", size: 0, mimeType: "application/octet-stream", sha256: String(repeating: "0", count: 64), md5: String(repeating: "0", count: 32))
        for vector in try ByteAuthenticationFixtures.read().vectors {
            let context = PluginContext(config: ["algorithm": vector.algorithm, "message": vector.message], secrets: ["key": vector.key], file: file, objectKey: "file")
            let prepared = try await runtime.prepare(plugin: package, context: context)
            #expect(prepared.headers["digest"] == vector.digestHex)
            #expect(prepared.headers["hmac"] == vector.hmacHex)
            #expect(prepared.headers["legacy"] == "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad")
        }
        let chain = try ByteAuthenticationFixtures.read().chain
        let box: [String: Any] = ["key": byteInput(chain.key), "aad": byteInput(chain.aad, "utf8"),
            "box": ["nonce": chain.nonce, "ciphertext": chain.ciphertext, "tag": chain.tag, "encoding": "hex"]]
        let chainContext = PluginContext(config: ["algorithm": "sha256", "box": String(decoding: try JSONSerialization.data(withJSONObject: box), as: UTF8.self)],
                                         secrets: ["key": chain.hmacKey], file: file, objectKey: "file")
        let authenticated = try await runtime.prepare(plugin: package, context: chainContext)
        #expect(authenticated.headers["digest"] == chain.digestHex)
        #expect(authenticated.headers["hmac"] == chain.hmacHex)
        let invalid = PluginContext(config: ["algorithm": "sha256", "message": "00"], secrets: ["key": "do-not-print-secret"], file: file, objectKey: "file")
        #expect(try await runtime.prepare(plugin: package, context: invalid).headers["failure"] == "TypeError: Unsupported crypto arguments")
        #expect(throws: PluginFailure.unsupportedCapabilities(["crypto.bytes"])) {
            try PluginHostCompatibility.validate(manifest, availableCapabilities: PluginHostCompatibility.supportedCapabilities.subtracting(["crypto.bytes"]))
        }
        manifest.minHostVersion = "999.0.0"
        #expect(throws: PluginFailure.requiresHostVersion("999.0.0")) { try PluginHostCompatibility.validate(manifest) }
        manifest.minHostVersion = nil
        manifest.requiredCapabilities = ["crypto.bytes.streaming"]
        try JSONEncoder().encode(manifest).write(to: source.appendingPathComponent("manifest.json"))
        await #expect(throws: PluginFailure.unsupportedCapabilities(["crypto.bytes.streaming"])) { try await catalog.install(from: source, trust: true) }
        #expect(try await catalog.package(id: manifest.id) == package)
    }
}
