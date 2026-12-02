import CryptoKit
import Foundation
import SwiftASN1

/// Bounded P-256/SHA-256 metadata signatures. ASN.1 validates containers only;
/// CryptoKit performs key import, signing and verification, never service logic.
enum PluginECDSA {
    static let maximumPEMBytes = 16 * 1024
    static let maximumMessageBytes = 32 * 1024
    enum SignatureFormat: String, Decodable { case der, p1363 }
    struct SignOptions: Decodable {
        let privateKeyPEM: String
        let message: String
        let signatureFormat: SignatureFormat
        var encoding: CryptoByteCodec.OutputEncoding? = nil
    }
    struct VerifyOptions: Decodable {
        let publicKeyPEM: String
        let message: String
        let signature: String
        let signatureFormat: SignatureFormat
        let encoding: CryptoByteCodec.OutputEncoding
    }
    private static let ecPublicKey: ASN1ObjectIdentifier = [1, 2, 840, 10045, 2, 1]
    private static let prime256v1: ASN1ObjectIdentifier = [1, 2, 840, 10045, 3, 1, 7]
    // SEC 2 P-256 subgroup order; only used for scalar format/range validation.
    private static let order: [UInt8] = [
        0xff, 0xff, 0xff, 0xff, 0x00, 0x00, 0x00, 0x00,
        0xff, 0xff, 0xff, 0xff, 0xff, 0xff, 0xff, 0xff,
        0xbc, 0xe6, 0xfa, 0xad, 0xa7, 0x17, 0x9e, 0x84,
        0xf3, 0xb9, 0xca, 0xc2, 0xfc, 0x63, 0x25, 0x51
    ]

    /// Verification returns a serialized boolean for the C bridge's boolean-only
    /// branch. No ASN.1 or CryptoKit error descriptions cross the boundary.
    static func evaluate(operation: Int, options data: Data) throws -> String {
        do {
            switch operation {
            case 12:
                try PluginKeyMaterial.validateOptions(data, allowed: ["privateKeyPEM", "message", "signatureFormat", "encoding"])
                let options = try JSONDecoder().decode(SignOptions.self, from: data)
                guard options.message.utf8.count <= maximumMessageBytes else { throw PluginFailure.resourceLimit }
                let key = try privateKey(options.privateKeyPEM)
                let signature = try key.signature(for: Data(options.message.utf8))
                let bytes = options.signatureFormat == .der ? signature.derRepresentation : signature.rawRepresentation
                return CryptoByteCodec.encode(bytes, as: options.encoding ?? .base64)
            case 13:
                try PluginKeyMaterial.validateOptions(data, allowed: ["publicKeyPEM", "message", "signature", "signatureFormat", "encoding"])
                let options = try JSONDecoder().decode(VerifyOptions.self, from: data)
                guard options.message.utf8.count <= maximumMessageBytes else { throw PluginFailure.resourceLimit }
                guard let encoding = CryptoByteCodec.InputEncoding(rawValue: options.encoding.rawValue) else { throw PluginFailure.executionFailed }
                let bytes = try CryptoByteCodec.decode(options.signature, as: encoding,
                    maximumBytes: options.signatureFormat == .der ? 72 : 64)
                let signature = try signature(bytes, format: options.signatureFormat)
                let key = try publicKey(options.publicKeyPEM)
                return key.isValidSignature(signature, for: Data(options.message.utf8)) ? "true" : "false"
            default: throw PluginFailure.executionFailed
            }
        } catch { throw PluginFailure.executionFailed }
    }

    /// Exactly one canonical PEM, LF/CRLF and surrounding ASCII whitespace only.
    private static func document(_ pem: String) throws -> PEMDocument {
        guard !pem.isEmpty, pem.utf8.count <= maximumPEMBytes,
              pem.utf8.allSatisfy({ $0 == 9 || $0 == 10 || $0 == 13 || (32...126).contains($0) }) else {
            throw PluginFailure.executionFailed
        }
        let normalized = pem.trimmingCharacters(in: CharacterSet(charactersIn: " \t\r\n"))
            .replacingOccurrences(of: "\r\n", with: "\n")
        let result = try PEMDocument(pemString: normalized)
        guard normalized == result.pemString else { throw PluginFailure.executionFailed }
        return result
    }

    /// SEC1 v1 with named P-256, or PKCS#8 v0 with id-ecPublicKey + named P-256.
    /// An embedded public point, when present, must match the private scalar.
    private static func privateKey(_ pem: String) throws -> P256.Signing.PrivateKey {
        let doc = try document(pem)
        switch doc.discriminator {
        case "EC PRIVATE KEY": return try sec1(doc.derBytes, inheritedCurve: false)
        case "PRIVATE KEY":
            return try DER.sequence(DER.parse(doc.derBytes), identifier: .sequence) { fields in
                guard try Int(derEncoded: &fields) == 0, let algorithm = fields.next() else { throw PluginFailure.executionFailed }
                try validateAlgorithm(algorithm)
                return try sec1(Array(ASN1OctetString(derEncoded: &fields).bytes), inheritedCurve: true)
            }
        default: throw PluginFailure.executionFailed
        }
    }

    private static func sec1(_ der: [UInt8], inheritedCurve: Bool) throws -> P256.Signing.PrivateKey {
        try DER.sequence(DER.parse(der), identifier: .sequence) { fields in
            guard try Int(derEncoded: &fields) == 1 else { throw PluginFailure.executionFailed }
            let scalar = try ASN1OctetString(derEncoded: &fields).bytes
            guard scalar.count == 32 else { throw PluginFailure.executionFailed }
            try validateScalar(Array(scalar))
            let curve = try DER.optionalExplicitlyTagged(&fields, tagNumber: 0, tagClass: .contextSpecific) {
                try ASN1ObjectIdentifier(derEncoded: $0)
            }
            guard curve == prime256v1 || (curve == nil && inheritedCurve) else { throw PluginFailure.executionFailed }
            let point = try DER.optionalExplicitlyTagged(&fields, tagNumber: 1, tagClass: .contextSpecific) {
                try pointBytes(ASN1BitString(derEncoded: $0))
            }
            let key = try P256.Signing.PrivateKey(rawRepresentation: scalar)
            if let point, point != key.publicKey.x963Representation { throw PluginFailure.executionFailed }
            return key
        }
    }

    /// SPKI public keys only, with an uncompressed SEC1 point and no unused bits.
    private static func publicKey(_ pem: String) throws -> P256.Signing.PublicKey {
        let doc = try document(pem)
        guard doc.discriminator == "PUBLIC KEY" else { throw PluginFailure.executionFailed }
        return try DER.sequence(DER.parse(doc.derBytes), identifier: .sequence) { fields in
            guard let algorithm = fields.next() else { throw PluginFailure.executionFailed }
            try validateAlgorithm(algorithm)
            return try P256.Signing.PublicKey(x963Representation: pointBytes(ASN1BitString(derEncoded: &fields)))
        }
    }

    private static func validateAlgorithm(_ node: ASN1Node) throws {
        try DER.sequence(node, identifier: .sequence) { fields in
            guard try ASN1ObjectIdentifier(derEncoded: &fields) == ecPublicKey,
                  try ASN1ObjectIdentifier(derEncoded: &fields) == prime256v1 else { throw PluginFailure.executionFailed }
        }
    }

    private static func pointBytes(_ value: ASN1BitString) throws -> Data {
        guard value.paddingBits == 0, value.bytes.count == 65, value.bytes.first == 4 else { throw PluginFailure.executionFailed }
        return Data(value.bytes)
    }

    /// Reject noncanonical DER independently of CryptoKit. Both representations
    /// require r and s in 1..<n; authentication failures after parsing return false.
    private static func signature(_ bytes: Data, format: SignatureFormat) throws -> P256.Signing.ECDSASignature {
        let raw: Data
        switch format {
        case .p1363:
            guard bytes.count == 64 else { throw PluginFailure.executionFailed }
            raw = bytes
        case .der:
            raw = try DER.sequence(DER.parse(Array(bytes)), identifier: .sequence) { fields in
                var result = Data()
                for _ in 0..<2 {
                    let integer = try ArraySlice<UInt8>(derEncoded: &fields)
                    guard !integer.isEmpty, integer.count <= 32 else { throw PluginFailure.executionFailed }
                    result.append(Data(repeating: 0, count: 32 - integer.count)); result.append(contentsOf: integer)
                }
                return result
            }
        }
        try validateScalar(Array(raw.prefix(32)))
        try validateScalar(Array(raw.suffix(32)))
        return try P256.Signing.ECDSASignature(rawRepresentation: raw)
    }

    private static func validateScalar(_ bytes: [UInt8]) throws {
        guard bytes.count == 32, bytes.contains(where: { $0 != 0 }), bytes.lexicographicallyPrecedes(order) else {
            throw PluginFailure.executionFailed
        }
    }
}
