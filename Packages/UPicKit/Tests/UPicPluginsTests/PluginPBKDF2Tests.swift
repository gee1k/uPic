import Foundation
import Testing
import UPicDomain
@testable import UPicPlugins

private struct PBKDF2Fixtures: Decodable {
    struct Vector: Decodable {
        let name: String; let passwordHex: String; let saltHex: String
        let iterations: Int; let length: Int; let derivedHex: String
        var passwordRepeat: Int?; var saltRepeat: Int?
        var options: [String: Any] {
            ["password": ["value": String(repeating: passwordHex, count: passwordRepeat ?? 1), "encoding": "hex"],
             "salt": ["value": String(repeating: saltHex, count: saltRepeat ?? 1), "encoding": "hex"],
             "iterations": iterations, "length": length]
        }
    }
    let vectors: [Vector]
}
private func pbkdf2Vectors() throws -> [PBKDF2Fixtures.Vector] {
    var project = URL(fileURLWithPath: #filePath)
    for _ in 0..<5 { project.deleteLastPathComponent() }
    return try JSONDecoder().decode(PBKDF2Fixtures.self, from: Data(contentsOf:
        project.appendingPathComponent("PluginSDK/tests/fixtures/pbkdf2-vectors.json"))).vectors
}
private func pbkdf2(_ options: [String: Any]) throws -> String {
    try PluginKeyMaterial.evaluate(operation: 14, options: JSONSerialization.data(withJSONObject: options))
}

struct PluginPBKDF2Tests {
    @Test func CommonCryptoMatchesRFC7914AndIndependentNodeOpenSSLAnswers() throws {
        for vector in try pbkdf2Vectors() {
            #expect(try pbkdf2(vector.options) == vector.derivedHex, "\(vector.name)")
            // Low-cost fixtures cover all outer encodings; maximum-cost cases need one derivation.
            if vector.iterations < 100_000 {
                let expected = try CryptoByteCodec.decode(vector.derivedHex, as: .hex, maximumBytes: 64)
                for encoding in [CryptoByteCodec.OutputEncoding.base64, .base64url] {
                    var options = vector.options; options["encoding"] = encoding.rawValue
                    #expect(try pbkdf2(options) == CryptoByteCodec.encode(expected, as: encoding))
                }
            }
        }
        let vector = try #require(pbkdf2Vectors().first { $0.name == "empty-password-and-salt" })
        var defaults = vector.options; defaults.removeValue(forKey: "length")
        #expect(try pbkdf2(defaults) == vector.derivedHex)
    }

    @Test func decodedInputBytesArePreservedAcrossEncodingsWithoutUnicodeNormalization() throws {
        let vectors = try pbkdf2Vectors()
        for vector in vectors where ["unicode-nul", "binary-all-octets"].contains(vector.name) {
            let password = try CryptoByteCodec.decode(vector.passwordHex, as: .hex, maximumBytes: 32768)
            let salt = try CryptoByteCodec.decode(vector.saltHex, as: .hex, maximumBytes: 32768)
            for encoding in [CryptoByteCodec.OutputEncoding.hex, .base64, .base64url] {
                var options = vector.options
                options["password"] = ["value": CryptoByteCodec.encode(password, as: encoding), "encoding": encoding.rawValue]
                options["salt"] = ["value": CryptoByteCodec.encode(salt, as: encoding), "encoding": encoding.rawValue]
                #expect(try pbkdf2(options) == vector.derivedHex)
            }
            if vector.name == "unicode-nul" {
                var options = vector.options
                options["password"] = ["value": String(decoding: password, as: UTF8.self), "encoding": "utf8"]
                options["salt"] = ["value": String(decoding: salt, as: UTF8.self), "encoding": "utf8"]
                #expect(try pbkdf2(options) == vector.derivedHex)
            }
        }
        let nfc = try #require(vectors.first { $0.name == "nfc-not-normalized" })
        let nfd = try #require(vectors.first { $0.name == "nfd-not-normalized" })
        #expect(try pbkdf2(nfc.options) != pbkdf2(nfd.options))
    }

    @Test func costAndSizeRejectionsHappenBeforeTheExpensiveCallAndFailureDiscardsOutput() throws {
        let empty = PluginKeyMaterial.Input(value: "", encoding: .hex)
        for (iterations, length) in [(0, 32), (-1, 32), (1_000_001, 1), (Int.max, 32),
                                    (1, 0), (1, 65), (1, Int.max), (500_001, 33), (600_000, 64)] {
            var called = false
            #expect(throws: PluginFailure.executionFailed) {
                try PluginPBKDF2.derive(.init(password: empty, salt: empty, iterations: iterations, length: length)) { _, _, _, _ in
                    called = true; return 0
                }
            }
            #expect(!called)
        }
        let over = PluginKeyMaterial.Input(value: String(repeating: "a", count: 32769), encoding: .utf8)
        for (password, salt) in [(over, empty), (empty, over)] {
            var called = false
            #expect(throws: (any Error).self) {
                try PluginPBKDF2.derive(.init(password: password, salt: salt, iterations: 1)) { _, _, _, _ in
                    called = true; return 0
                }
            }
            #expect(!called)
        }
        #expect(throws: PluginFailure.executionFailed) {
            try PluginPBKDF2.derive(.init(password: empty, salt: empty, iterations: 1)) { _, _, _, output in
                output[0] = 0x42; return -4300
            }
        }
        // Verify the exact inclusive work boundary without doing redundant million-round calls.
        var observed: [Int] = []
        _ = try PluginPBKDF2.derive(.init(password: empty, salt: empty, iterations: 500_000, length: 64)) { _, _, iterations, output in
            observed = [Int(iterations), output.count]; return 0
        }
        #expect(observed == [500_000, 64])
    }

    @Test func malformedOptionsAndEncodedPasswordsAreRejectedWithFixedErrors() throws {
        let input = ["value": "PUBLIC-TEST-PASSWORD", "encoding": "utf8"]
        let base: [String: Any] = ["password": input, "salt": input, "iterations": 1]
        var patches: [[String: Any]] = [
            ["iterations": true], ["iterations": 1.5], ["iterations": "600000"], ["iterations": NSNull()],
            ["length": true], ["length": 32.5], ["length": NSNull()], ["encoding": "utf8"], ["encoding": NSNull()],
            ["password": NSNull()], ["salt": NSNull()], ["algorithm": "sha1"], ["calibrate": true],
            ["password": ["value": "SECRET-marker", "encoding": "utf8", "typo": true]]]
        for (encoding, value) in [("hex", "+1"), ("hex", "-0"), ("hex", "0"), ("base64", "Zh=="),
                                  ("base64", "Zg"), ("base64", "Zg==\n"), ("base64url", "/w=="), ("unknown", "SECRET-marker")] {
            for key in ["password", "salt"] { patches.append([key: ["value": value, "encoding": encoding]]) }
        }
        for patch in patches {
            var options = base; options.merge(patch) { _, new in new }
            do { _ = try pbkdf2(options); Issue.record("Expected fixed error") }
            catch {
                #expect(error as? PluginFailure == .executionFailed)
                #expect(!String(describing: error).contains("SECRET-marker"))
            }
        }
        for required in ["password", "salt", "iterations"] {
            var options = base; options.removeValue(forKey: required)
            #expect(throws: PluginFailure.executionFailed) { try pbkdf2(options) }
        }
    }

    @Test func realQuickJSBridgeAndExactCapabilityGatePreserveTheExistingContract() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("upic-pbkdf2-\(UUID())")
        defer { try? FileManager.default.removeItem(at: root) }
        let source = root.appendingPathComponent("source")
        try FileManager.default.createDirectory(at: source, withIntermediateDirectories: true)
        var manifest = PluginManifest(id: "test.pbkdf2", name: "Password fixture",
            allowedHosts: ["upload.example.invalid"], requiredCapabilities: ["crypto.pbkdf2.sha256"])
        try JSONEncoder().encode(manifest).write(to: source.appendingPathComponent("manifest.json"))
        try Data("""
        function prepareUpload(ctx) {
          var key=uPic.crypto.pbkdf2SHA256(JSON.parse(ctx.secrets.options));
          if(typeof key!=='string') throw Error('Expected encoded string');
          return {url:'https://upload.example.invalid/file',method:'PUT',headers:{derived:key},body:{kind:'file'},idempotent:false};
        }
        """.utf8).write(to: source.appendingPathComponent("plugin.js"))
        let catalog = try PluginCatalog(rootDirectory: root.appendingPathComponent("installed"))
        let package = try await catalog.install(from: source, trust: true)
        let runtime = QuickJSPluginRuntime(catalog: catalog)
        let vectors = try pbkdf2Vectors()
        for vector in vectors where ["RFC7914-11-c80000", "binary-all-octets", "maximum-single-block-work", "maximum-inputs-and-work"].contains(vector.name) {
            let options = String(decoding: try JSONSerialization.data(withJSONObject: vector.options), as: UTF8.self)
            let context = PluginContext(config: [:], secrets: ["options": options],
                file: UploadFileInfo(name: "file", size: 0, mimeType: "application/octet-stream", sha256: String(repeating: "0", count: 64), md5: String(repeating: "0", count: 32)), objectKey: "file")
            #expect(try await runtime.prepare(plugin: package, context: context).headers["derived"] == vector.derivedHex)
        }
        #expect(throws: PluginFailure.unsupportedCapabilities(["crypto.pbkdf2.sha256"])) {
            try PluginHostCompatibility.validate(manifest, availableCapabilities: ["crypto.hkdf.sha256"])
        }
        manifest.minHostVersion = "999.0.0"
        #expect(throws: PluginFailure.requiresHostVersion("999.0.0")) { try PluginHostCompatibility.validate(manifest) }
        manifest.minHostVersion = nil
        manifest.version = "2.0.0"; manifest.requiredCapabilities = ["crypto.pbkdf2.sha1"]
        try JSONEncoder().encode(manifest).write(to: source.appendingPathComponent("manifest.json"))
        await #expect(throws: PluginFailure.unsupportedCapabilities(["crypto.pbkdf2.sha1"])) {
            try await catalog.install(from: source, trust: true)
        }
        #expect(try await catalog.package(id: package.manifest.id) == package)
    }
}
