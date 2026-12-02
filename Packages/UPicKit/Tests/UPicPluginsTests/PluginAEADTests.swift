import Foundation
import Testing
import UPicDomain
@testable import UPicPlugins

private struct AEADVector: Decodable {
    let name: String
    let algorithm: String
    let key: String
    let nonce: String
    let plaintext: String
    let aad: String
    let ciphertext: String
    let tag: String
    let valid: Bool
    var sealOperation: Int { algorithm == "aesGCM" ? 6 : 8 }
    var openOperation: Int { sealOperation + 1 }
    var sealOptions: [String: Any] {
        ["key": encoded(key), "plaintext": encoded(plaintext), "nonce": encoded(nonce), "aad": encoded(aad), "encoding": "hex"]
    }
    var box: [String: Any] { ["nonce": nonce, "ciphertext": ciphertext, "tag": tag, "encoding": "hex"] }
    var openOptions: [String: Any] { ["key": encoded(key), "aad": encoded(aad), "box": box, "encoding": "hex"] }
}
private func encoded(_ value: String, _ encoding: String = "hex") -> [String: String] { ["value": value, "encoding": encoding] }
private func aeadVectors() throws -> [AEADVector] {
    var project = URL(fileURLWithPath: #filePath)
    for _ in 0..<5 { project.deleteLastPathComponent() }
    return try JSONDecoder().decode([AEADVector].self,
        from: Data(contentsOf: project.appendingPathComponent("PluginSDK/tests/fixtures/aead-vectors.json")))
}
private func aead(_ operation: Int, _ options: [String: Any]) throws -> String {
    try PluginKeyMaterial.evaluate(operation: operation, options: JSONSerialization.data(withJSONObject: options))
}
private func flipAEAD(_ hex: String) throws -> String {
    var data = try CryptoByteCodec.decode(hex, as: .hex, maximumBytes: 32768)
    if data.isEmpty { data.append(1) } else { data[0] ^= 1 }
    return CryptoByteCodec.encode(data, as: .hex)
}

struct PluginAEADTests {
    @Test func matchesNISTGCMAndRFC8439VectorsWithIndependentEncodedFields() throws {
        let vectors = try aeadVectors()
        #expect(vectors.count == 20)
        for vector in vectors where vector.valid {
            for encoding in [CryptoByteCodec.OutputEncoding.hex, .base64, .base64url] {
                var options = vector.sealOptions; options["encoding"] = encoding.rawValue
                let result = try aead(vector.sealOperation, options)
                let box = try JSONDecoder().decode(PluginAEAD.Box.self, from: Data(result.utf8))
                for (expected, actual) in [(vector.nonce, box.nonce), (vector.ciphertext, box.ciphertext), (vector.tag, box.tag)] {
                    #expect(actual == CryptoByteCodec.encode(try CryptoByteCodec.decode(expected, as: .hex, maximumBytes: 32768), as: encoding))
                }
                #expect(box.encoding == encoding)
                var open = vector.openOptions
                open["box"] = try JSONSerialization.jsonObject(with: Data(result.utf8))
                open["encoding"] = encoding.rawValue
                #expect(try aead(vector.openOperation, open) == CryptoByteCodec.encode(
                    CryptoByteCodec.decode(vector.plaintext, as: .hex, maximumBytes: 32768), as: encoding))
            }
        }
    }

    @Test func officialRejectionsAndTamperedAuthenticationInputsNeverReturnPlaintext() throws {
        for vector in try aeadVectors() {
            if !vector.valid {
                #expect(throws: PluginFailure.executionFailed) { try aead(vector.openOperation, vector.openOptions) }
                continue
            }
            for field in ["key", "nonce", "aad", "ciphertext", "tag"] {
                var options = vector.openOptions
                if field == "key" { options[field] = encoded(try flipAEAD(vector.key)) }
                else if field == "aad" { options[field] = encoded(try flipAEAD(vector.aad)) }
                else {
                    var box = vector.box
                    box[field] = try flipAEAD(try #require(box[field] as? String))
                    options["box"] = box
                }
                #expect(throws: PluginFailure.executionFailed) { try aead(vector.openOperation, options) }
            }
        }
    }

    @Test func invalidInputsAreRejectedBeforeNonceGenerationOrCryptoKit() throws {
        for algorithm in [PluginAEAD.Algorithm.aesGCM, .chachaPoly] {
            for length in [0, 1, 15, 17, 23, 25, 31, 33] {
                let options = PluginAEAD.SealOptions(key: .init(value: String(repeating: "00", count: length), encoding: .hex),
                    plaintext: .init(value: "", encoding: .hex))
                var generated = false
                #expect(throws: (any Error).self) {
                    try PluginAEAD.seal(options, algorithm: algorithm) { generated = true; return Data(repeating: 0, count: 12) }
                }
                #expect(!generated)
            }
            let invalid = PluginAEAD.SealOptions(key: .init(value: String(repeating: "00", count: 32), encoding: .hex),
                plaintext: .init(value: String(repeating: "a", count: 32769), encoding: .utf8))
            var generated = false
            #expect(throws: (any Error).self) {
                try PluginAEAD.seal(invalid, algorithm: algorithm) { generated = true; return Data(repeating: 0, count: 12) }
            }
            #expect(!generated)
        }
        let vector = try #require(aeadVectors().first { $0.algorithm == "chachaPoly" })
        for patch: [String: Any] in [["nonce": encoded("")], ["nonce": encoded(String(repeating: "00", count: 13))],
            ["aad": encoded(String(repeating: "a", count: 32769), "utf8")], ["plaintext": encoded("Zh==", "base64")],
            ["plaintext": encoded("Zh", "base64url")], ["aad": NSNull()], ["encoding": "utf8"], ["encoding": NSNull()],
            ["tagLength": 12], ["key": ["value": vector.key, "encoding": "hex", "guess": true]]] {
            var options = vector.sealOptions; options.merge(patch) { _, new in new }
            #expect(throws: PluginFailure.executionFailed) { try aead(8, options) }
        }
        for length in [16, 24] {
            var options = vector.sealOptions; options["key"] = encoded(String(repeating: "00", count: length))
            #expect(throws: PluginFailure.executionFailed) { try aead(8, options) }
        }
        for patch: [String: Any] in [["tag": ""], ["tag": String(repeating: "00", count: 15)],
            ["tag": String(repeating: "00", count: 17)], ["nonce": String(repeating: "00", count: 11)],
            ["ciphertext": String(repeating: "00", count: 32769)], ["ciphertext": "ff "], ["encoding": NSNull()],
            ["encoding": "utf8"], ["combined": "not a box field"]] {
            var box = vector.box; box.merge(patch) { _, new in new }
            var options = vector.openOptions; options["box"] = box
            #expect(throws: PluginFailure.executionFailed) { try aead(9, options) }
        }
        var box = vector.box; box.removeValue(forKey: "encoding")
        var options = vector.openOptions; options["box"] = box
        #expect(throws: PluginFailure.executionFailed) { try aead(9, options) }
    }

    @Test func defaultNoncesUseFallibleEntropyAndExplicitNoncesDoNotGenerateAnother() throws {
        for algorithm in [PluginAEAD.Algorithm.aesGCM, .chachaPoly] {
            var options = PluginAEAD.SealOptions(key: .init(value: String(repeating: "00", count: 32), encoding: .hex),
                plaintext: .init(value: "", encoding: .utf8))
            #expect(throws: PluginFailure.executionFailed) {
                try PluginAEAD.seal(options, algorithm: algorithm) { throw PluginFailure.executionFailed }
            }
            let box = try PluginAEAD.seal(options, algorithm: algorithm) { Data(repeating: 0xab, count: 12) }
            #expect(box.encoding == .base64)
            #expect(box.nonce == Data(repeating: 0xab, count: 12).base64EncodedString())
            #expect(box.ciphertext == "")
            #expect(Data(base64Encoded: box.tag)?.count == 16)
            #expect(try PluginAEAD.open(.init(key: options.key, box: box), algorithm: algorithm) == "")
            #expect(throws: (any Error).self) { try PluginAEAD.seal(options, algorithm: algorithm) { Data(count: 11) } }
            options.nonce = .init(value: String(repeating: "ab", count: 12), encoding: .hex)
            #expect(try PluginAEAD.seal(options, algorithm: algorithm) { throw PluginFailure.executionFailed } == box)
        }
    }

    @Test func metadataByteBoundariesAndUnicodeNulRoundTripWithoutLossyDecoding() throws {
        for algorithm in [PluginAEAD.Algorithm.aesGCM, .chachaPoly] {
            let key = PluginKeyMaterial.Input(value: String(repeating: "00", count: 32), encoding: .hex)
            for length in [0, 1, 15, 16, 17, 63, 64, 65, 32768] {
                let bytes = Data((0..<length).map { UInt8($0 % 256) })
                let input = PluginKeyMaterial.Input(value: bytes.base64EncodedString(), encoding: .base64)
                let sealed = try PluginAEAD.seal(.init(key: key, plaintext: input, aad: input, encoding: .base64url), algorithm: algorithm)
                #expect(try CryptoByteCodec.decode(sealed.nonce, as: .base64url, maximumBytes: 12).count == 12)
                let opened = try PluginAEAD.open(.init(key: key, box: sealed, aad: input, encoding: .hex), algorithm: algorithm)
                #expect(opened == CryptoByteCodec.encode(bytes, as: .hex))
            }
            let message = "照片\0😀"
            let sealed = try PluginAEAD.seal(.init(key: key, plaintext: .init(value: message, encoding: .utf8)), algorithm: algorithm)
            #expect(try PluginAEAD.open(.init(key: key, box: sealed), algorithm: algorithm) == Data(message.utf8).base64EncodedString())
        }
    }

    @Test func quickJSReturnsStructuredBoxesPreservesOldStringABIAndChecksCapabilities() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("UPicAEAD-\(UUID())")
        defer { try? FileManager.default.removeItem(at: root) }
        let source = root.appendingPathComponent("source")
        try FileManager.default.createDirectory(at: source, withIntermediateDirectories: true)
        var manifest = PluginManifest(id: "test.aead", name: "Synthetic AEAD fixture", sdkVersion: 2,
            allowedHosts: ["upload.example.invalid"], requiredCapabilities: ["crypto.aes.gcm", "crypto.chacha20poly1305"])
        try JSONEncoder().encode(manifest).write(to: source.appendingPathComponent("manifest.json"))
        try Data("""
        function prepareUpload(ctx) {
          const options=JSON.parse(ctx.config.options), c=uPic.crypto, family=ctx.config.algorithm;
          let headers;
          if (ctx.config.reject==='yes') {
            headers={plaintext:c[family+'Open'](options)};
          } else {
            const box=c[family+'Seal'](options);
            if(typeof box!=='object'||Object.keys(box).sort().join(',')!=='ciphertext,encoding,nonce,tag') throw Error('Invalid box');
            headers={nonce:box.nonce,ciphertext:box.ciphertext,tag:box.tag,
              plaintext:c[family+'Open']({key:options.key,box,aad:options.aad,encoding:'hex'}),
              legacyType:typeof c.digest('sha256','abc'),randomType:typeof c.randomBytes({})};
          }
          return {url:'https://upload.example.invalid/object',method:'PUT',body:{kind:'file'},idempotent:true,headers};
        }
        """.utf8).write(to: source.appendingPathComponent("plugin.js"))
        let catalog = try PluginCatalog(rootDirectory: root.appendingPathComponent("installed"))
        let package = try await catalog.install(from: source, trust: true)
        let runtime = QuickJSPluginRuntime(catalog: catalog)
        for vector in try aeadVectors() {
            let options = try JSONSerialization.data(withJSONObject: vector.valid ? vector.sealOptions : vector.openOptions)
            let context = PluginContext(config: ["options": String(decoding: options, as: UTF8.self), "algorithm": vector.algorithm,
                "reject": vector.valid ? "no" : "yes"], secrets: [:], file: UploadFileInfo(name: "file", size: 0,
                    mimeType: "application/octet-stream", sha256: String(repeating: "0", count: 64), md5: String(repeating: "0", count: 32)), objectKey: "file")
            if !vector.valid {
                await #expect(throws: PluginFailure.executionFailed) { try await runtime.prepare(plugin: package, context: context) }
            } else {
                let result = try await runtime.prepare(plugin: package, context: context)
                #expect(result.headers["nonce"] == vector.nonce)
                #expect(result.headers["ciphertext"] == vector.ciphertext)
                #expect(result.headers["tag"] == vector.tag)
                #expect(result.headers["plaintext"] == vector.plaintext)
                #expect(result.headers["legacyType"] == "string")
                #expect(result.headers["randomType"] == "string")
            }
        }
        #expect(throws: PluginFailure.unsupportedCapabilities(["crypto.aes.gcm", "crypto.chacha20poly1305"])) {
            try PluginHostCompatibility.validate(manifest, availableCapabilities: ["crypto.randombytes"])
        }
        manifest.version = "2.0.0"; manifest.requiredCapabilities = ["crypto.aes.cbc"]
        try JSONEncoder().encode(manifest).write(to: source.appendingPathComponent("manifest.json"))
        await #expect(throws: PluginFailure.unsupportedCapabilities(["crypto.aes.cbc"])) { try await catalog.install(from: source, trust: true) }
        #expect(try await catalog.package(id: manifest.id) == package)
    }
}
