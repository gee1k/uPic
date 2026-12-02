import Foundation
import Testing
import UPicDomain
@testable import UPicPlugins

private struct RSAVector: Decodable {
    let name: String
    let bits: Int
    let pkcs1: String
    let pkcs8: String
    let publicKey: String
    let message: String
    let signatureHex: String
    let signatureBase64: String
}
private func rsaVectors() throws -> [RSAVector] {
    var project = URL(fileURLWithPath: #filePath)
    for _ in 0..<5 { project.deleteLastPathComponent() }
    return try JSONDecoder().decode([RSAVector].self,
        from: Data(contentsOf: project.appendingPathComponent("PluginSDK/tests/fixtures/rsa-vectors.json")))
}
private func rsa(_ object: [String: Any]) throws -> String {
    try PluginKeyMaterial.evaluate(operation: 5, options: JSONSerialization.data(withJSONObject: object))
}
private func testPEM(_ data: Data, label: String = "PRIVATE KEY") -> String {
    let encoded = Array(data.base64EncodedString())
    let lines = stride(from: 0, to: encoded.count, by: 64).map { String(encoded[$0..<min($0 + 64, encoded.count)]) }
    return (["-----BEGIN \(label)-----"] + lines + ["-----END \(label)-----"]).joined(separator: "\n")
}
private func testDER(_ pem: String) throws -> Data {
    try #require(Data(base64Encoded: pem.split(whereSeparator: \.isNewline).filter { !$0.hasPrefix("-----") }.joined()))
}
private func testTLV(_ tag: UInt8, _ value: Data) -> Data {
    let length: [UInt8] = value.count < 128 ? [UInt8(value.count)] :
        (value.count < 256 ? [0x81, UInt8(value.count)] : [0x82, UInt8(value.count >> 8), UInt8(value.count & 255)])
    return Data([tag] + length) + value
}

struct PluginRSASigningTests {
    @Test func nativeRSAAgreesWithOpenSSLForBothPEMFormatsAndKeySizeBoundaries() throws {
        for vector in try rsaVectors() where vector.bits >= 2048 {
            for pem in [vector.pkcs1, vector.pkcs8] {
                let parsed = try PluginRSASigning.parsePrivateKey(pem)
                #expect(parsed.bitCount == vector.bits)
                #expect(try rsa(["privateKeyPEM": pem, "message": vector.message]) == vector.signatureBase64)
                #expect(try rsa(["privateKeyPEM": pem, "message": vector.message, "encoding": "hex"]) == vector.signatureHex)
                let expected = try CryptoByteCodec.decode(vector.signatureHex, as: .hex, maximumBytes: 1024)
                #expect(try rsa(["privateKeyPEM": pem, "message": vector.message, "encoding": "base64url"]) == CryptoByteCodec.encode(expected, as: .base64url))
                let windows = " \t\n" + pem.replacingOccurrences(of: "\n", with: "\r\n") + "\r\n "
                #expect(try rsa(["privateKeyPEM": windows, "message": vector.message]) == vector.signatureBase64)
            }
        }
    }

    @Test func invalidPEMContainersDoNotSignOrExposeParserInputInErrors() throws {
        let vectors = try rsaVectors()
        let valid = try #require(vectors.first { $0.bits == 2048 })
        let weak = try #require(vectors.first { $0.bits == 1024 })
        for pem in [weak.pkcs1, weak.pkcs8, valid.publicKey, valid.pkcs8 + valid.pkcs8,
            "SECRET prefix\n" + valid.pkcs8, valid.pkcs8 + "SECRET suffix",
            valid.pkcs8.replacingOccurrences(of: "PRIVATE KEY", with: "ENCRYPTED PRIVATE KEY"),
            valid.pkcs1.replacingOccurrences(of: "RSA PRIVATE KEY", with: "EC PRIVATE KEY"),
            valid.pkcs8.replacingOccurrences(of: "\n", with: ""), "SECRET non-key", ""] {
            #expect(throws: PluginFailure.executionFailed) { try rsa(["privateKeyPEM": pem, "message": "test"]) }
        }
    }

    @Test func strictDERRejectsAlternateAlgorithmsVersionsTrailingBytesAndPublicOnlyData() throws {
        let vector = try #require(rsaVectors().first { $0.bits == 2048 })
        let original = try testDER(vector.pkcs8)
        let oid = Data([0x06, 0x09, 0x2a, 0x86, 0x48, 0x86, 0xf7, 0x0d, 0x01, 0x01, 0x01])
        let range = try #require(original.range(of: oid))
        var pss = original; pss[range.upperBound - 1] = 10
        var otherOID = original; otherOID[range.upperBound - 1] = 99
        var version = original
        let versionRange = try #require(version.range(of: Data([0x02, 0x01, 0x00])))
        version[versionRange.upperBound - 1] = 1
        for der in [original + Data([0]), original + original, pss, otherOID, version, Data(original.dropLast()), Data([0x30, 0x80, 0, 0])] {
            #expect(throws: PluginFailure.executionFailed) { try rsa(["privateKeyPEM": testPEM(der), "message": "test"]) }
        }
        let pkcs1 = try testDER(vector.pkcs1)
        var multiPrime = pkcs1
        let firstVersion = try #require(multiPrime.range(of: Data([0x02, 0x01, 0x00])))
        multiPrime[firstVersion.upperBound - 1] = 1
        #expect(throws: PluginFailure.executionFailed) { try rsa(["privateKeyPEM": testPEM(multiPrime, label: "RSA PRIVATE KEY"), "message": "test"]) }
        #expect(throws: PluginFailure.executionFailed) { try rsa(["privateKeyPEM": testPEM(testDER(vector.publicKey)), "message": "test"]) }
        #expect(throws: PluginFailure.executionFailed) { try rsa(["privateKeyPEM": testPEM(pkcs1 + Data([0]), label: "RSA PRIVATE KEY"), "message": "test"]) }
        let versionZero = Data([0x02, 0x01, 0x00])
        let algorithm = testTLV(0x30, oid + Data([0x05, 0x00]))
        let privateOctets = testTLV(0x04, pkcs1)
        for payload in [versionZero + testTLV(0x30, oid) + privateOctets,
            versionZero + testTLV(0x30, oid + Data([0x05, 0x01, 0x00])) + privateOctets,
            versionZero + algorithm + privateOctets + Data([0xa0, 0x00])] {
            #expect(throws: PluginFailure.executionFailed) { try rsa(["privateKeyPEM": testPEM(testTLV(0x30, payload)), "message": "test"]) }
        }
        // Structurally complete, positive odd 4097-bit modulus: reject before Security import.
        let oversizedModulus = testTLV(0x02, Data([1]) + Data(repeating: 0, count: 511) + Data([1]))
        let exponent = Data([0x02, 0x03, 0x01, 0x00, 0x01])
        let components = Data(Array(repeating: [UInt8(0x02), 0x01, 0x01], count: 6).flatMap { $0 })
        let oversized = testTLV(0x30, versionZero + oversizedModulus + exponent + components)
        #expect(throws: PluginFailure.executionFailed) { try rsa(["privateKeyPEM": testPEM(oversized, label: "RSA PRIVATE KEY"), "message": "test"]) }
    }

    @Test func RSARejectsUnknownOptionsAndBoundsBeforeNativeSigning() throws {
        let vector = try #require(rsaVectors().first { $0.bits == 2048 })
        let base: [String: Any] = ["privateKeyPEM": vector.pkcs8, "message": "test"]
        for patch: [String: Any] in [["privateKeyPEM": String(repeating: "a", count: 16385)],
            ["message": String(repeating: "a", count: 32769)], ["message": String(repeating: "😀", count: 8193)],
            ["message": 1], ["message": NSNull()], ["privateKeyPEM": NSNull()], ["encoding": "utf8"],
            ["encoding": NSNull()], ["algorithm": "rsa-pss"], ["password": "SECRET"]] {
            var options = base; options.merge(patch) { _, new in new }
            #expect(throws: PluginFailure.executionFailed) { try rsa(options) }
        }
        #expect(try Data(base64Encoded: rsa(["privateKeyPEM": vector.pkcs8, "message": ""]))?.count == 256)
        #expect(try Data(base64Encoded: rsa(["privateKeyPEM": vector.pkcs8, "message": String(repeating: "a", count: 32768)]))?.count == 256)
    }

    @Test func realQuickJSBridgeSignsAndCapabilityRejectsUnavailableAlgorithms() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("UPicRSA-\(UUID())")
        defer { try? FileManager.default.removeItem(at: root) }
        let source = root.appendingPathComponent("source")
        try FileManager.default.createDirectory(at: source, withIntermediateDirectories: true)
        var manifest = PluginManifest(id: "test.rsa", name: "Public key fixture", sdkVersion: 2,
            allowedHosts: ["upload.example.invalid"], requiredCapabilities: ["crypto.rsa.pkcs1v15.sha256"])
        try JSONEncoder().encode(manifest).write(to: source.appendingPathComponent("manifest.json"))
        try Data("""
        function prepareUpload(ctx) {
          return {url:'https://upload.example.invalid/object',method:'PUT',body:{kind:'file'},idempotent:true,
            headers:{signature:uPic.crypto.rsaSign({privateKeyPEM:ctx.secrets.key,message:ctx.config.message})}};
        }
        """.utf8).write(to: source.appendingPathComponent("plugin.js"))
        let catalog = try PluginCatalog(rootDirectory: root.appendingPathComponent("installed"))
        let package = try await catalog.install(from: source, trust: true)
        let runtime = QuickJSPluginRuntime(catalog: catalog)
        for vector in try rsaVectors() where vector.bits >= 2048 {
            let context = PluginContext(config: ["message": vector.message], secrets: ["key": vector.pkcs8],
                file: UploadFileInfo(name: "file", size: 0, mimeType: "application/octet-stream",
                    sha256: String(repeating: "0", count: 64), md5: String(repeating: "0", count: 32)), objectKey: "file")
            #expect(try await runtime.prepare(plugin: package, context: context).headers["signature"] == vector.signatureBase64)
        }
        #expect(throws: PluginFailure.unsupportedCapabilities(["crypto.rsa.pkcs1v15.sha256"])) {
            try PluginHostCompatibility.validate(manifest, availableCapabilities: ["crypto.sha256"])
        }
        manifest.version = "2.0.0"; manifest.requiredCapabilities = ["crypto.rsa.pss.sha256"]
        try JSONEncoder().encode(manifest).write(to: source.appendingPathComponent("manifest.json"))
        await #expect(throws: PluginFailure.unsupportedCapabilities(["crypto.rsa.pss.sha256"])) {
            try await catalog.install(from: source, trust: true)
        }
        #expect(try await catalog.package(id: manifest.id) == package)
    }
}
