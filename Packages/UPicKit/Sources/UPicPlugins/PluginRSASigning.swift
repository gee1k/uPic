import Foundation
import Security
import SwiftASN1

/// A narrow, bounded RSA signing primitive. PEM/DER handling is independent of
/// service headers, token claims and upload protocols. Keys are never persisted.
enum PluginRSASigning {
    static let maximumPEMBytes = 16 * 1024
    static let maximumMessageBytes = 32 * 1024
    struct Options: Decodable {
        let privateKeyPEM: String
        let message: String
        var encoding: CryptoByteCodec.OutputEncoding? = nil
    }

    static func evaluate(options data: Data) throws -> String {
        do {
            try PluginKeyMaterial.validateOptions(data, allowed: ["privateKeyPEM", "message", "encoding"])
            let options = try JSONDecoder().decode(Options.self, from: data)
            return try sign(options)
        } catch {
            // ASN.1/Security diagnostics may contain input fragments. Never send
            // these details or key material across the plugin error boundary.
            throw PluginFailure.executionFailed
        }
    }

    static func sign(_ options: Options) throws -> String {
        guard options.privateKeyPEM.utf8.count <= maximumPEMBytes,
              options.message.utf8.count <= maximumMessageBytes else { throw PluginFailure.resourceLimit }
        let parsed = try parsePrivateKey(options.privateKeyPEM)
        let attributes: [CFString: Any] = [kSecAttrKeyType: kSecAttrKeyTypeRSA,
                                         kSecAttrKeyClass: kSecAttrKeyClassPrivate]
        var importError: Unmanaged<CFError>?
        guard let key = SecKeyCreateWithData(parsed.der as CFData, attributes as CFDictionary, &importError) else {
            _ = importError?.takeRetainedValue()
            throw PluginFailure.executionFailed
        }
        guard let actual = SecKeyCopyAttributes(key) as? [CFString: Any],
              (actual[kSecAttrKeySizeInBits] as? NSNumber)?.intValue == parsed.bitCount,
              SecKeyIsAlgorithmSupported(key, .sign, .rsaSignatureMessagePKCS1v15SHA256) else {
            throw PluginFailure.executionFailed
        }
        var signError: Unmanaged<CFError>?
        guard let signature = SecKeyCreateSignature(key, .rsaSignatureMessagePKCS1v15SHA256,
            Data(options.message.utf8) as CFData, &signError) else {
            _ = signError?.takeRetainedValue()
            throw PluginFailure.executionFailed
        }
        return CryptoByteCodec.encode(signature as Data, as: options.encoding ?? .base64)
    }

    /// Accept exactly one canonical PEM document with optional surrounding ASCII
    /// whitespace. Encrypted keys, extra text/documents and alternate algorithms
    /// are rejected. SwiftASN1 enforces DER lengths, tags and integer minimality.
    static func parsePrivateKey(_ pem: String) throws -> (der: Data, bitCount: Int) {
        guard !pem.isEmpty, pem.utf8.count <= maximumPEMBytes else { throw PluginFailure.resourceLimit }
        let normalized = pem.trimmingCharacters(in: CharacterSet(charactersIn: " \t\r\n"))
            .replacingOccurrences(of: "\r\n", with: "\n")
        let document = try PEMDocument(pemString: normalized)
        guard normalized == document.pemString else { throw PluginFailure.executionFailed }
        let pkcs1: [UInt8]
        switch document.discriminator {
        case "RSA PRIVATE KEY": pkcs1 = document.derBytes
        case "PRIVATE KEY": pkcs1 = try unwrapPKCS8(document.derBytes)
        default: throw PluginFailure.executionFailed
        }
        let bitCount = try validatePKCS1(pkcs1)
        return (Data(pkcs1), bitCount)
    }

    /// PKCS#8 PrivateKeyInfo v0 with rsaEncryption + explicit NULL parameters.
    /// Attributes, OneAsymmetricKey v1, RSA-PSS restrictions and BER are outside
    /// this contract, rather than being silently reinterpreted as generic RSA.
    private static func unwrapPKCS8(_ bytes: [UInt8]) throws -> [UInt8] {
        try DER.sequence(DER.parse(bytes), identifier: .sequence) { fields in
            guard try Int(derEncoded: &fields) == 0, let algorithm = fields.next() else { throw PluginFailure.executionFailed }
            try DER.sequence(algorithm, identifier: .sequence) { algorithmFields in
                let identifier = try ASN1ObjectIdentifier(derEncoded: &algorithmFields)
                let rsaEncryption: ASN1ObjectIdentifier = [1, 2, 840, 113549, 1, 1, 1]
                guard identifier == rsaEncryption else { throw PluginFailure.executionFailed }
                _ = try ASN1Null(derEncoded: &algorithmFields)
            }
            return Array(try ASN1OctetString(derEncoded: &fields).bytes)
        }
    }

    /// Read the two-prime RSA shape and key-size bounds before invoking Security.
    /// Security remains responsible for importing and using the private key.
    private static func validatePKCS1(_ bytes: [UInt8]) throws -> Int {
        try DER.sequence(DER.parse(bytes), identifier: .sequence) { fields in
            guard try Int(derEncoded: &fields) == 0 else { throw PluginFailure.executionFailed }
            let modulus = try ArraySlice<UInt8>(derEncoded: &fields)
            guard let first = modulus.first, let last = modulus.last, first != 0, last & 1 == 1,
                  modulus.count <= 512 else { throw PluginFailure.executionFailed }
            let bitCount = modulus.count * 8 - first.leadingZeroBitCount
            guard (2048...4096).contains(bitCount) else { throw PluginFailure.executionFailed }
            let exponent = try UInt32(derEncoded: &fields)
            guard exponent >= 3, exponent & 1 == 1 else { throw PluginFailure.executionFailed }
            // d, p, q, dP, dQ and qInv, in the required PKCS#1 order.
            for _ in 0..<6 {
                let value = try ArraySlice<UInt8>(derEncoded: &fields)
                guard !value.isEmpty, value.count <= modulus.count else { throw PluginFailure.executionFailed }
            }
            return bitCount
        }
    }
}
