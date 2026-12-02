import Foundation
import Security
import Testing
import UPicDomain
@testable import UPicPlugins

private struct HKDFVector: Decodable {
    let name: String
    let ikm: String
    let salt: String
    let info: String
    let length: Int
    let okm: String
    var options: [String: Any] {
        ["inputKeyMaterial": ["value": ikm, "encoding": "hex"], "salt": ["value": salt, "encoding": "hex"],
         "info": ["value": info, "encoding": "hex"], "length": length]
    }
}
private func hkdfVectors() throws -> [HKDFVector] {
    var project = URL(fileURLWithPath: #filePath)
    for _ in 0..<5 { project.deleteLastPathComponent() }
    return try JSONDecoder().decode([HKDFVector].self,
        from: Data(contentsOf: project.appendingPathComponent("PluginSDK/tests/fixtures/hkdf-vectors.json")))
}
private func keyMaterial(_ operation: Int, _ object: [String: Any]) throws -> String {
    try PluginKeyMaterial.evaluate(operation: operation, options: JSONSerialization.data(withJSONObject: object))
}

struct PluginKeyMaterialTests {
    @Test func hkdfMatchesPublishedRFC5869VectorsAndEmptyDefaults() throws {
        for vector in try hkdfVectors() {
            #expect(try keyMaterial(4, vector.options) == vector.okm)
            for encoding in [CryptoByteCodec.OutputEncoding.base64, .base64url] {
                var options = vector.options; options["encoding"] = encoding.rawValue
                let expected = try CryptoByteCodec.decode(vector.okm, as: .hex, maximumBytes: 8160)
                #expect(try keyMaterial(4, options) == CryptoByteCodec.encode(expected, as: encoding))
            }
        }
        let vector = try #require(hkdfVectors().last)
        #expect(try keyMaterial(4, ["inputKeyMaterial": ["value": vector.ikm, "encoding": "hex"], "length": 42]) == vector.okm)
    }

    @Test func hkdfInputAndOutputBoundsAreCheckedBeforeCallingCryptoKit() throws {
        let input = ["value": "secret", "encoding": "utf8"]
        for length: Any in [0, -1, 8161, Int.max, 1.5, true, "32", NSNull()] {
            #expect(throws: (any Error).self) { try keyMaterial(4, ["inputKeyMaterial": input, "length": length]) }
        }
        #expect(try keyMaterial(4, ["inputKeyMaterial": input, "length": 8160]).count == 16320)
        for field in ["inputKeyMaterial", "salt", "info"] {
            var options: [String: Any] = ["inputKeyMaterial": input]
            options[field] = ["value": String(repeating: "a", count: 32769), "encoding": "utf8"]
            #expect(throws: (any Error).self) { try keyMaterial(4, options) }
            options[field] = ["value": String(repeating: "a", count: 32768), "encoding": "utf8"]
            #expect(try keyMaterial(4, options).count == 64)
        }
        for object: [String: Any] in [[:], ["inputKeyMaterial": input, "salt": NSNull()],
            ["inputKeyMaterial": input, "typo": 1], ["inputKeyMaterial": ["value": "secret", "encoding": "utf8", "typo": true]],
            ["inputKeyMaterial": input, "encoding": "utf8"]] {
            #expect(throws: (any Error).self) { try keyMaterial(4, object) }
        }
    }

    @Test func nativeByteCodecRejectsAmbiguousEncodingsAndPreservesBinaryUnicodeAndNul() throws {
        for value in ["Z", "Zg", "Zg=", "Zh==", "Zm9=", "Zg==\n", "_w==", " Zg==", "===="] {
            #expect(throws: (any Error).self) { try CryptoByteCodec.decode(value, as: .base64, maximumBytes: 32768) }
        }
        for value in ["Z", "Zg=", "Zh", "Zm9", "/w==", "+w==", "Zg==\n"] {
            #expect(throws: (any Error).self) { try CryptoByteCodec.decode(value, as: .base64url, maximumBytes: 32768) }
        }
        for value in ["f", "fg", "00 ", "-1", "0x00"] {
            #expect(throws: (any Error).self) { try CryptoByteCodec.decode(value, as: .hex, maximumBytes: 32768) }
        }
        #expect(try CryptoByteCodec.decode("_w==", as: .base64url, maximumBytes: 32768) == Data([255]))
        #expect(try CryptoByteCodec.decode("_w", as: .base64url, maximumBytes: 32768) == Data([255]))
        let text = "照片\0😀"
        #expect(try CryptoByteCodec.decode(text, as: .utf8, maximumBytes: 32768) == Data(text.utf8))
        for encoding in [CryptoByteCodec.OutputEncoding.hex, .base64, .base64url] {
            let bytes = Data(0...255)
            #expect(try CryptoByteCodec.decode(CryptoByteCodec.encode(bytes, as: encoding),
                as: #require(CryptoByteCodec.InputEncoding(rawValue: encoding.rawValue)), maximumBytes: 32768) == bytes)
        }
    }

    @Test func entropyFailureNeverReturnsPartiallyFilledBytesAndInvalidLengthsNeverCallTheSource() throws {
        for count in [0, -1, 1025, Int.max] {
            var called = false
            #expect(throws: PluginFailure.resourceLimit) {
                try PluginKeyMaterial.randomBytes(.init(length: count)) { _ in called = true; return errSecSuccess }
            }
            #expect(!called)
        }
        #expect(throws: PluginFailure.executionFailed) {
            try PluginKeyMaterial.randomBytes(.init()) { buffer in
                buffer[0] = 42
                return errSecNotAvailable
            }
        }
        let expected = Data((0..<1024).map { UInt8($0 % 256) })
        for encoding in [CryptoByteCodec.OutputEncoding.hex, .base64, .base64url] {
            let value = try PluginKeyMaterial.randomBytes(.init(length: 1024, encoding: encoding)) { buffer in
                buffer.copyBytes(from: expected)
                return errSecSuccess
            }
            #expect(value == CryptoByteCodec.encode(expected, as: encoding))
        }
        #expect(try keyMaterial(3, [:]).count == 32)
        for options: [String: Any] in [["length": true], ["length": 0.5], ["length": NSNull()], ["seed": 1], ["encoding": "utf8"]] {
            #expect(throws: (any Error).self) { try keyMaterial(3, options) }
        }
    }

    @Test func objectPrimitivesRunInQuickJSAndUnknownCapabilitiesFailBeforeExecution() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("UPicKeyMaterial-\(UUID())")
        defer { try? FileManager.default.removeItem(at: root) }
        let source = root.appendingPathComponent("source")
        try FileManager.default.createDirectory(at: source, withIntermediateDirectories: true)
        var manifest = PluginManifest(id: "test.key-material", name: "Fixture", sdkVersion: 2,
            allowedHosts: ["upload.example.invalid"], requiredCapabilities: ["crypto.randombytes", "crypto.hkdf.sha256"])
        try JSONEncoder().encode(manifest).write(to: source.appendingPathComponent("manifest.json"))
        try Data("""
        function prepareUpload(ctx) {
          return {url:'https://upload.example.invalid/object',method:'PUT',body:{kind:'file'},idempotent:true,headers:{
            derived:uPic.crypto.hkdfSHA256(JSON.parse(ctx.config.options)),
            nonce:uPic.crypto.randomBytes({length:32,encoding:'base64url'})
          }};
        }
        """.utf8).write(to: source.appendingPathComponent("plugin.js"))
        let catalog = try PluginCatalog(rootDirectory: root.appendingPathComponent("installed"))
        let package = try await catalog.install(from: source, trust: true)
        let runtime = QuickJSPluginRuntime(catalog: catalog)
        for vector in try hkdfVectors() {
            let options = try JSONSerialization.data(withJSONObject: vector.options)
            let context = PluginContext(config: ["options": String(decoding: options, as: UTF8.self)], secrets: [:],
                file: UploadFileInfo(name: "file", size: 0, mimeType: "application/octet-stream",
                    sha256: String(repeating: "0", count: 64), md5: String(repeating: "0", count: 32)), objectKey: "file")
            let prepared = try await runtime.prepare(plugin: package, context: context)
            #expect(prepared.headers["derived"] == vector.okm)
            #expect(try CryptoByteCodec.decode(#require(prepared.headers["nonce"]), as: .base64url, maximumBytes: 32768).count == 32)
        }
        #expect(throws: PluginFailure.unsupportedCapabilities(["crypto.hkdf.sha256", "crypto.randombytes"])) {
            try PluginHostCompatibility.validate(manifest, availableCapabilities: ["crypto.sha384", "crypto.sha512"])
        }
        manifest.version = "2.0.0"; manifest.requiredCapabilities = ["crypto.hkdf.sha512"]
        try JSONEncoder().encode(manifest).write(to: source.appendingPathComponent("manifest.json"))
        await #expect(throws: PluginFailure.unsupportedCapabilities(["crypto.hkdf.sha512"])) {
            try await catalog.install(from: source, trust: true)
        }
        #expect(try await catalog.package(id: manifest.id) == package)
    }
}
