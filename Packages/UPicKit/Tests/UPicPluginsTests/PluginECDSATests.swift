import Foundation
import Testing
import UPicDomain
@testable import UPicPlugins

private struct ECDSAFixtures: Decodable {
    struct Vector: Decodable {
        let name: String; let sec1: String; let pkcs8: String; let publicKey: String
        let message: String; let p1363Hex: String; let derHex: String
    }
    let vectors: [Vector]
    let otherPublicKey: String
    let p384PrivateKey: String; let p384PublicKey: String
    let secp256k1PrivateKey: String; let secp256k1PublicKey: String
}
private func ecdsaSDK() -> URL {
    var root = URL(fileURLWithPath: #filePath)
    for _ in 0..<5 { root.deleteLastPathComponent() }
    return root.appendingPathComponent("PluginSDK")
}
private func ecdsaFixtures() throws -> ECDSAFixtures {
    try JSONDecoder().decode(ECDSAFixtures.self, from: Data(contentsOf: ecdsaSDK().appendingPathComponent("tests/fixtures/ecdsa-p256-vectors.json")))
}
private func ecdsa(_ operation: Int, _ options: [String: Any]) throws -> String {
    try PluginKeyMaterial.evaluate(operation: operation, options: JSONSerialization.data(withJSONObject: options))
}
private func ecdsaPEM(_ bytes: Data, label: String) -> String {
    let chars = Array(bytes.base64EncodedString())
    let lines = stride(from: 0, to: chars.count, by: 64).map { String(chars[$0..<min($0 + 64, chars.count)]) }
    return (["-----BEGIN \(label)-----"] + lines + ["-----END \(label)-----"]).joined(separator: "\n")
}
private func ecdsaDER(_ pem: String) throws -> Data {
    try #require(Data(base64Encoded: pem.split(whereSeparator: \.isNewline).filter { !$0.hasPrefix("-----") }.joined()))
}
private func ecdsaHex(_ value: String) throws -> Data { try CryptoByteCodec.decode(value, as: .hex, maximumBytes: 16384) }
private func ecdsaTLV(_ tag: UInt8, _ content: Data) -> Data {
    // This fixture builder only makes short values, independently of SwiftASN1.
    precondition(content.count < 128)
    return Data([tag, UInt8(content.count)]) + content
}

struct PluginECDSATests {
    @Test func RFC6979AndOpenSSLAnswersVerifyAcrossBothSignatureFormatsAndOuterEncodings() throws {
        let fixtures = try ecdsaFixtures()
        for vector in fixtures.vectors {
            for (format, hex) in [("der", vector.derHex), ("p1363", vector.p1363Hex)] {
                for encoding in [CryptoByteCodec.OutputEncoding.hex, .base64, .base64url] {
                    let signature = CryptoByteCodec.encode(try ecdsaHex(hex), as: encoding)
                    var options: [String: Any] = ["publicKeyPEM": vector.publicKey, "message": vector.message,
                        "signature": signature, "signatureFormat": format, "encoding": encoding.rawValue]
                    #expect(try ecdsa(13, options) == "true")
                    options["message"] = vector.message + "!"
                    #expect(try ecdsa(13, options) == "false")
                    options["message"] = vector.message; options["publicKeyPEM"] = fixtures.otherPublicKey
                    #expect(try ecdsa(13, options) == "false")
                }
            }
        }
        let vector = fixtures.vectors[0]
        #expect(try ecdsa(13, ["publicKeyPEM": vector.publicKey, "message": vector.message,
            "signature": "3006020101020101", "signatureFormat": "der", "encoding": "hex"]) == "false")
    }

    #if os(macOS)
    @Test func nativeSignaturesCrossVerifyInNodeAndOpenSSLWithBothPrivateKeyContainers() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("upic-p256-oracle-\(UUID())")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        var results: [[String: String]] = []
        for vector in try ecdsaFixtures().vectors {
            for pem in [vector.sec1, vector.pkcs8] {
                for format in ["der", "p1363"] {
                    for encoding in ["hex", "base64", "base64url"] {
                        let signature = try ecdsa(12, ["privateKeyPEM": pem, "message": vector.message,
                            "signatureFormat": format, "encoding": encoding])
                        #expect(try ecdsa(13, ["publicKeyPEM": vector.publicKey, "message": vector.message,
                            "signature": signature, "signatureFormat": format, "encoding": encoding]) == "true")
                        results.append(["publicKey": vector.publicKey, "message": vector.message,
                            "signature": signature, "signatureFormat": format, "encoding": encoding])
                    }
                }
            }
        }
        let input = root.appendingPathComponent("public-results.json")
        try JSONSerialization.data(withJSONObject: results).write(to: input)
        let task = Process(), pipe = Pipe()
        task.executableURL = URL(fileURLWithPath: "/usr/bin/env")
        task.arguments = ["node", ecdsaSDK().appendingPathComponent("tests/oracles/verify-p256.mjs").path, input.path]
        task.standardOutput = pipe; task.standardError = pipe
        try task.run(); let output = pipe.fileHandleForReading.readDataToEndOfFile(); task.waitUntilExit()
        #expect(task.terminationStatus == 0, "\(String(decoding: output, as: UTF8.self))")
    }
    #endif

    @Test func malformedSignatureStructuresAndFormatConfusionAreRejectedWithoutInputDisclosure() throws {
        let vector = try ecdsaFixtures().vectors[0]
        var options: [String: Any] = ["publicKeyPEM": vector.publicKey, "message": vector.message,
            "signatureFormat": "der", "encoding": "hex"]
        for hex in ["", "3006020180020101", "300702020001020101", "30800201010201010000",
                    "3006020100020101", "300602010102010100", "3009020101020101020101",
                    "300602010102010", vector.derHex + "00", vector.p1363Hex,
                    "3026022100ffffffff00000000ffffffffffffffffbce6faada7179e84f3b9cac2fc632551020101"] {
            options["signature"] = hex
            #expect(throws: PluginFailure.executionFailed) { try ecdsa(13, options) }
        }
        options["signatureFormat"] = "p1363"
        for hex in [vector.derHex, String(repeating: "00", count: 64), String(repeating: "ff", count: 64),
                    String(vector.p1363Hex.dropLast(2)), vector.p1363Hex + "00", "+1" + String(vector.p1363Hex.dropFirst(2))] {
            options["signature"] = hex
            #expect(throws: PluginFailure.executionFailed) { try ecdsa(13, options) }
        }
        options["signature"] = vector.p1363Hex; options["encoding"] = "base64"
        #expect(throws: PluginFailure.executionFailed) { try ecdsa(13, options) }
        options["encoding"] = "hex"; options["signatureFormat"] = "SECRET-format-marker"
        do { _ = try ecdsa(13, options); Issue.record("Expected a redacted error") }
        catch { #expect(!String(describing: error).contains("SECRET-format-marker")) }
    }

    @Test func keysRequireSingleCanonicalP256ContainerAndMatchingEmbeddedPublicPoint() throws {
        let fixtures = try ecdsaFixtures(), vector = fixtures.vectors[0]
        let rsaObject = try #require(JSONSerialization.jsonObject(with: Data(contentsOf:
            ecdsaSDK().appendingPathComponent("tests/fixtures/rsa-vectors.json"))) as? [[String: Any]])
        let rsaKey = try #require(rsaObject.first?["pkcs8"] as? String)
        for pem in [fixtures.p384PrivateKey, fixtures.secp256k1PrivateKey, rsaKey, vector.publicKey,
                    vector.pkcs8 + vector.pkcs8, "SECRET prefix\n" + vector.sec1, vector.sec1 + "SECRET suffix",
                    vector.pkcs8.replacingOccurrences(of: "PRIVATE KEY", with: "ENCRYPTED PRIVATE KEY"), ""] {
            #expect(throws: PluginFailure.executionFailed) { try ecdsa(12, ["privateKeyPEM": pem, "message": "test", "signatureFormat": "der"]) }
        }
        for (pem, label) in [(vector.sec1, "EC PRIVATE KEY"), (vector.pkcs8, "PRIVATE KEY")] {
            let bytes = try ecdsaDER(pem)
            var alteredPoint = bytes; alteredPoint[alteredPoint.count - 1] ^= 1
            let curve = Data([0x06, 0x08, 0x2a, 0x86, 0x48, 0xce, 0x3d, 0x03, 0x01, 0x07])
            if let range = bytes.range(of: curve) {
                var wrongCurve = bytes; wrongCurve[range.upperBound - 1] = 8
                #expect(throws: PluginFailure.executionFailed) { try ecdsa(12, ["privateKeyPEM": ecdsaPEM(wrongCurve, label: label), "message": "test", "signatureFormat": "der"]) }
            }
            for invalid in [bytes + Data([0]), bytes + bytes, Data(bytes.dropLast()), alteredPoint] {
                #expect(throws: PluginFailure.executionFailed) { try ecdsa(12, ["privateKeyPEM": ecdsaPEM(invalid, label: label), "message": "test", "signatureFormat": "der"]) }
            }
            let windows = " \t\r\n" + pem.replacingOccurrences(of: "\n", with: "\r\n") + "\r\n "
            #expect(try Data(base64Encoded: ecdsa(12, ["privateKeyPEM": windows, "message": "", "signatureFormat": "p1363"]))?.count == 64)
        }
        for pem in [fixtures.p384PublicKey, fixtures.secp256k1PublicKey, vector.pkcs8, vector.publicKey + "SECRET",
                    ecdsaPEM(try ecdsaDER(vector.publicKey) + Data([0]), label: "PUBLIC KEY")] {
            #expect(throws: PluginFailure.executionFailed) { try ecdsa(13, ["publicKeyPEM": pem, "message": vector.message,
                "signature": vector.derHex, "signatureFormat": "der", "encoding": "hex"]) }
        }
    }

    @Test func optionsAndUTF8BoundsAreEnforcedBeforeCurveOperations() throws {
        let vector = try ecdsaFixtures().vectors[0]
        let base: [String: Any] = ["privateKeyPEM": vector.pkcs8, "message": "test", "signatureFormat": "der"]
        for patch: [String: Any] in [["message": String(repeating: "a", count: 32769)],
            ["message": String(repeating: "😀", count: 8193)], ["privateKeyPEM": String(repeating: "a", count: 16385)],
            ["privateKeyPEM": NSNull()], ["message": 4], ["signatureFormat": NSNull()], ["signatureFormat": "raw"],
            ["encoding": "utf8"], ["encoding": NSNull()], ["algorithm": "sha384"], ["password": "SECRET-password-marker"]] {
            var options = base; options.merge(patch) { _, new in new }
            #expect(throws: PluginFailure.executionFailed) { try ecdsa(12, options) }
        }
        var absent = base; absent.removeValue(forKey: "signatureFormat")
        #expect(throws: PluginFailure.executionFailed) { try ecdsa(12, absent) }
        for message in ["", String(repeating: "a", count: 32768), String(repeating: "😀", count: 8192)] {
            let signature = try ecdsa(12, ["privateKeyPEM": vector.pkcs8, "message": message, "signatureFormat": "p1363"])
            #expect(Data(base64Encoded: signature)?.count == 64)
            #expect(try ecdsa(13, ["publicKeyPEM": vector.publicKey, "message": message, "signature": signature,
                "signatureFormat": "p1363", "encoding": "base64"]) == "true")
        }
        #expect(throws: PluginFailure.executionFailed) { try ecdsa(13, ["publicKeyPEM": vector.publicKey,
            "message": vector.message, "signature": vector.derHex, "signatureFormat": "der"]) }
    }

    @Test func privateKeyAndSPKIDerHaveExplicitCurveScalarVersionAndBitStringBoundaries() throws {
        let vector = try ecdsaFixtures().vectors[0]
        let scalar = try ecdsaHex("c9afa9d845ba75166b5c215767b1d6934e50c3db36e89b127b8a622b120f6721")
        let curveOID = try ecdsaHex("06082a8648ce3d030107")
        let algorithm = ecdsaTLV(0x30, try ecdsaHex("06072a8648ce3d0201") + curveOID)
        let version = Data([2, 1, 1]), zero = Data([2, 1, 0])
        let curve = ecdsaTLV(0xa0, curveOID)
        let content = version + ecdsaTLV(4, scalar)
        // SEC1 can omit its public point. PKCS8 can supply the curve externally.
        let standalone = ecdsaPEM(ecdsaTLV(0x30, content + curve), label: "EC PRIVATE KEY")
        let wrapped = ecdsaPEM(ecdsaTLV(0x30, zero + algorithm + ecdsaTLV(4, ecdsaTLV(0x30, content))), label: "PRIVATE KEY")
        for key in [standalone, wrapped] {
            let signature = try ecdsa(12, ["privateKeyPEM": key, "message": vector.message, "signatureFormat": "der"])
            #expect(try ecdsa(13, ["publicKeyPEM": vector.publicKey, "message": vector.message, "signature": signature,
                "signatureFormat": "der", "encoding": "base64"]) == "true")
        }
        let order = try ecdsaHex("ffffffff00000000ffffffffffffffffbce6faada7179e84f3b9cac2fc632551")
        var badContents: [Data] = [content]
        badContents.append(zero + ecdsaTLV(4, scalar) + curve)
        badContents.append(version + ecdsaTLV(4, Data(scalar.dropFirst())) + curve)
        badContents.append(version + ecdsaTLV(4, Data([0]) + scalar) + curve)
        badContents.append(version + ecdsaTLV(4, Data(repeating: 0, count: 32)) + curve)
        badContents.append(version + ecdsaTLV(4, order) + curve)
        badContents.append(content + ecdsaTLV(0xa0, Data([5, 0])))
        badContents.append(content + curve + curve)
        for invalid in badContents {
            #expect(throws: PluginFailure.executionFailed) { try ecdsa(12, ["privateKeyPEM": ecdsaPEM(ecdsaTLV(0x30, invalid), label: "EC PRIVATE KEY"), "message": "test", "signatureFormat": "der"]) }
        }
        let inner = ecdsaTLV(4, ecdsaTLV(0x30, content))
        for invalid in [version + algorithm + inner, zero + algorithm + inner + Data([0xa0, 0]),
            zero + ecdsaTLV(0x30, try ecdsaHex("06072a8648ce3d0201") + Data([5, 0])) + inner] {
            #expect(throws: PluginFailure.executionFailed) { try ecdsa(12, ["privateKeyPEM": ecdsaPEM(ecdsaTLV(0x30, invalid), label: "PRIVATE KEY"), "message": "test", "signatureFormat": "der"]) }
        }
        let publicDER = try ecdsaDER(vector.publicKey)
        let bitString = try #require(publicDER.range(of: Data([3, 66, 0, 4])))
        var unusedBits = publicDER; unusedBits[bitString.lowerBound + 2] = 1
        var compressed = publicDER; compressed[bitString.lowerBound + 3] = 2
        var offCurve = publicDER; offCurve[offCurve.count - 1] ^= 1
        for invalid in [unusedBits, compressed, offCurve] {
            #expect(throws: PluginFailure.executionFailed) { try ecdsa(13, ["publicKeyPEM": ecdsaPEM(invalid, label: "PUBLIC KEY"),
                "message": vector.message, "signature": vector.derHex, "signatureFormat": "der", "encoding": "hex"]) }
        }
    }

    @Test func realQuickJSUsesBooleanVerificationAndCapabilityInstallationGate() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("upic-p256-quickjs-\(UUID())")
        defer { try? FileManager.default.removeItem(at: root) }
        let source = root.appendingPathComponent("source")
        try FileManager.default.createDirectory(at: source, withIntermediateDirectories: true)
        var manifest = PluginManifest(id: "test.ecdsa", name: "P256 public fixture",
            allowedHosts: ["upload.example.invalid"], requiredCapabilities: ["crypto.ecdsa.p256.sha256"])
        try JSONEncoder().encode(manifest).write(to: source.appendingPathComponent("manifest.json"))
        try Data("""
        function prepareUpload(ctx) {
          var signature=uPic.crypto.ecdsaP256Sign({privateKeyPEM:ctx.secrets.key,message:ctx.config.message,signatureFormat:'p1363',encoding:'base64url'});
          var options={publicKeyPEM:ctx.config.publicKey,message:ctx.config.message,signature:signature,signatureFormat:'p1363',encoding:'base64url'};
          if(uPic.crypto.ecdsaP256Verify(options)!==true) throw Error('Expected boolean true');
          options.message+='!';
          if(uPic.crypto.ecdsaP256Verify(options)!==false) throw Error('Expected boolean false');
          return {url:'https://upload.example.invalid/file',method:'PUT',headers:{signature:signature},body:{kind:'file'},idempotent:false};
        }
        """.utf8).write(to: source.appendingPathComponent("plugin.js"))
        let catalog = try PluginCatalog(rootDirectory: root.appendingPathComponent("installed"))
        let plugin = try await catalog.install(from: source, trust: true)
        let runtime = QuickJSPluginRuntime(catalog: catalog)
        let vector = try ecdsaFixtures().vectors[0]
        let context = PluginContext(config: ["message": vector.message, "publicKey": vector.publicKey], secrets: ["key": vector.sec1],
            file: UploadFileInfo(name: "file", size: 0, mimeType: "application/octet-stream", sha256: String(repeating: "0", count: 64), md5: String(repeating: "0", count: 32)), objectKey: "file")
        let signature = try #require(await runtime.prepare(plugin: plugin, context: context).headers["signature"])
        #expect(try ecdsa(13, ["publicKeyPEM": vector.publicKey, "message": vector.message, "signature": signature,
            "signatureFormat": "p1363", "encoding": "base64url"]) == "true")
        var invalidContext = context; invalidContext.secrets["key"] = "SECRET-DO-NOT-RETURN-KEY"
        do {
            _ = try await runtime.prepare(plugin: plugin, context: invalidContext)
            Issue.record("Expected redacted native error")
        } catch {
            #expect(error as? PluginFailure == .executionFailed)
            #expect(!String(describing: error).contains("SECRET-DO-NOT-RETURN-KEY"))
        }
        #expect(throws: PluginFailure.unsupportedCapabilities(["crypto.ecdsa.p256.sha256"])) {
            try PluginHostCompatibility.validate(manifest, availableCapabilities: ["crypto.bytes"])
        }
        manifest.minHostVersion = "999.0.0"
        #expect(throws: PluginFailure.requiresHostVersion("999.0.0")) { try PluginHostCompatibility.validate(manifest) }
        manifest.minHostVersion = nil
        manifest.version = "2.0.0"; manifest.requiredCapabilities = ["crypto.ecdsa.p384.sha384"]
        try JSONEncoder().encode(manifest).write(to: source.appendingPathComponent("manifest.json"))
        await #expect(throws: PluginFailure.unsupportedCapabilities(["crypto.ecdsa.p384.sha384"])) {
            try await catalog.install(from: source, trust: true)
        }
        #expect(try await catalog.package(id: plugin.manifest.id) == plugin)
    }
}
