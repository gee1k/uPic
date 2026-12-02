import Foundation
import CryptoKit
import Testing
import UPicDomain
@testable import UPicPlugins

@Suite struct PluginResultURLTests {
    @Test func nativeMatchesSharedAuthoringPortAndUTF8LengthVectors() throws {
        var root = URL(fileURLWithPath: #filePath)
        for _ in 0..<5 { root.deleteLastPathComponent() }
        let vectors = try JSONDecoder().decode([ResultURLVector].self, from:
            Data(contentsOf: root.appendingPathComponent("PluginSDK/tests/fixtures/result-urls.json")))
        #expect(vectors.count == 16)
        for vector in vectors {
            let value = vector.url ?? (vector.prefix ?? "") + String(repeating: vector.unit ?? "", count: vector.count ?? 0) + (vector.suffix ?? "")
            if vector.valid { try PluginNetworkPolicy.validateResultURL(value) }
            else { #expect(throws: PluginFailure.invalidRequest, "\(vector.name)") { try PluginNetworkPolicy.validateResultURL(value) } }
            if vector.name.contains("at 8192") { #expect(value.utf8.count == 8192) }
            if vector.name.contains("above 8192") { #expect(value.utf8.count > 8192) }
        }
    }

    @Test func signedUpdateAndManifestURLsMatchSharedPublishingVectors() throws {
        var root = URL(fileURLWithPath: #filePath)
        for _ in 0..<5 { root.deleteLastPathComponent() }
        let vectors = try JSONDecoder().decode([ResultURLVector].self, from:
            Data(contentsOf: root.appendingPathComponent("PluginSDK/tests/fixtures/update-urls.json")))
        #expect(vectors.count == 24)
        let key = Curve25519.Signing.PrivateKey()
        let source = PluginUpdateSource(pluginID: "test.signed", indexURL: "https://example.invalid/update.json",
            publicKeyBase64: key.publicKey.rawRepresentation.base64EncodedString())
        for vector in vectors {
            let value = vector.url ?? (vector.prefix ?? "") + String(repeating: vector.unit ?? "", count: vector.count ?? 0) + (vector.suffix ?? "")
            let manifest = PluginManifest(id: source.pluginID, name: "URL fixture", updateURL: value)
            let offer = PluginUpdateOffer(id: source.pluginID, version: "1.2.3", packageURL: value, sha256: String(repeating: "a", count: 64))
            let payload = try JSONEncoder().encode(offer)
            let envelope = try JSONEncoder().encode(SignedPluginUpdate(payload: payload, signature: key.signature(for: payload)))
            if vector.valid {
                _ = try PluginNetworkPolicy.securePackageURL(value)
                try PackageValidation.manifest(manifest)
                #expect(try PluginCatalog.verifySignedOffer(envelope, source: source).packageURL == value)
            } else {
                #expect(throws: PluginFailure.networkDenied, "\(vector.name)") { try PluginNetworkPolicy.securePackageURL(value) }
                #expect(throws: PluginFailure.networkDenied, "\(vector.name)") { try PackageValidation.manifest(manifest) }
                #expect(throws: PluginFailure.networkDenied, "\(vector.name)") { try PluginCatalog.verifySignedOffer(envelope, source: source) }
            }
        }
    }
}
private struct ResultURLVector: Decodable {
    var name: String; var url: String?; var prefix: String?; var unit: String?
    var count: Int?; var suffix: String?; var valid: Bool
}
