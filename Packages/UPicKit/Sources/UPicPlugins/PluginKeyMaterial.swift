import CryptoKit
import Foundation
import Security

/// Bounded operations on in-memory metadata. No file bytes, persistent keys, or
/// provider protocols are available through this interface.
enum PluginKeyMaterial {
    static let maximumInputBytes = 32 * 1024
    static let maximumRandomBytes = 1024
    static let maximumDerivedBytes = 255 * 32

    struct Input: Decodable {
        let value: String
        let encoding: CryptoByteCodec.InputEncoding
    }
    struct RandomOptions: Decodable {
        var length: Int? = nil
        var encoding: CryptoByteCodec.OutputEncoding? = nil
    }
    struct HKDFOptions: Decodable {
        let inputKeyMaterial: Input
        var salt: Input? = nil
        var info: Input? = nil
        var length: Int? = nil
        var encoding: CryptoByteCodec.OutputEncoding? = nil
    }

    static func evaluate(operation: Int, options: Data) throws -> String {
        switch operation {
        case 3:
            try validateOptions(options, allowed: ["length", "encoding"])
            return try randomBytes(JSONDecoder().decode(RandomOptions.self, from: options))
        case 4:
            try validateOptions(options, allowed: ["inputKeyMaterial", "salt", "info", "length", "encoding"],
                                inputs: ["inputKeyMaterial", "salt", "info"])
            return try hkdfSHA256(JSONDecoder().decode(HKDFOptions.self, from: options))
        case 5: return try PluginRSASigning.evaluate(options: options)
        case 6...9: return try PluginAEAD.evaluate(operation: operation, options: options)
        case 10...11: return try PluginByteAuthentication.evaluate(operation: operation, options: options)
        case 12...13: return try PluginECDSA.evaluate(operation: operation, options: options)
        case 14: return try PluginPBKDF2.evaluate(options: options)
        default: throw PluginFailure.executionFailed
        }
    }

    /// Keep allocation and native-call work bounded before entering Security.
    /// A failed entropy source is an error; there is no deterministic fallback.
    static func randomBytes(_ options: RandomOptions,
                            fill: (UnsafeMutableRawBufferPointer) -> OSStatus = {
                                SecRandomCopyBytes(kSecRandomDefault, $0.count, $0.baseAddress!)
                            }) throws -> String {
        let bytes = try randomData(count: options.length ?? 16, fill: fill)
        return CryptoByteCodec.encode(bytes, as: options.encoding ?? .hex)
    }

    /// Shared fallible entropy source for random byte output and AEAD nonces.
    static func randomData(count: Int, fill: (UnsafeMutableRawBufferPointer) -> OSStatus = {
        SecRandomCopyBytes(kSecRandomDefault, $0.count, $0.baseAddress!)
    }) throws -> Data {
        guard (1...maximumRandomBytes).contains(count) else { throw PluginFailure.resourceLimit }
        var bytes = Data(count: count)
        guard bytes.withUnsafeMutableBytes(fill) == errSecSuccess else { throw PluginFailure.executionFailed }
        return bytes
    }

    /// RFC 5869 extract-and-expand, not password stretching. All validation and
    /// byte decoding precede CryptoKit, whose length preconditions must not trap.
    static func hkdfSHA256(_ options: HKDFOptions) throws -> String {
        let count = options.length ?? 32
        guard (1...maximumDerivedBytes).contains(count) else { throw PluginFailure.resourceLimit }
        let key = try decode(options.inputKeyMaterial)
        let salt = try options.salt.map(decode) ?? Data()
        let info = try options.info.map(decode) ?? Data()
        let derived = HKDF<SHA256>.deriveKey(inputKeyMaterial: SymmetricKey(data: key), salt: salt,
                                             info: info, outputByteCount: count)
        return derived.withUnsafeBytes { CryptoByteCodec.encode(Data($0), as: options.encoding ?? .hex) }
    }

    private static func decode(_ input: Input) throws -> Data {
        try CryptoByteCodec.decode(input.value, as: input.encoding, maximumBytes: maximumInputBytes)
    }

    /// Reject unknown/null options rather than silently changing the author's
    /// requested operation. JSON numbers must decode as actual bounded integers.
    static func validateOptions(_ data: Data, allowed: Set<String>, inputs: Set<String> = []) throws {
        guard data.count <= 256 * 1024,
              let object = try JSONSerialization.jsonObject(with: data) as? [String: Any],
              Set(object.keys).isSubset(of: allowed), !object.values.contains(where: { $0 is NSNull }) else {
            throw PluginFailure.executionFailed
        }
        for key in inputs where object[key] != nil {
            guard let input = object[key] as? [String: Any], Set(input.keys) == ["value", "encoding"] else {
                throw PluginFailure.executionFailed
            }
        }
    }
}

/// Canonical encoded bytes shared by new native primitives. Legacy positional
/// digest/HMAC parsing remains unchanged for installed protocol 1 packages.
enum CryptoByteCodec {
    enum InputEncoding: String, Decodable { case utf8, hex, base64, base64url }
    enum OutputEncoding: String, Codable { case hex, base64, base64url }

    static func decode(_ value: String, as encoding: InputEncoding, maximumBytes: Int) throws -> Data {
        guard (0...1024 * 1024).contains(maximumBytes),
              value.utf8.count <= max(maximumBytes * 2, ((maximumBytes + 2) / 3) * 4) else { throw PluginFailure.resourceLimit }
        let result: Data
        switch encoding {
        case .utf8: result = Data(value.utf8)
        case .hex:
            let input = Array(value.utf8)
            guard input.count.isMultiple(of: 2) else { throw PluginFailure.executionFailed }
            var data = Data(capacity: input.count / 2)
            for offset in stride(from: 0, to: input.count, by: 2) {
                guard let high = nibble(input[offset]), let low = nibble(input[offset + 1]) else { throw PluginFailure.executionFailed }
                data.append(high * 16 + low)
            }
            result = data
        case .base64, .base64url:
            let standard = value.replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/")
            let padded = encoding == .base64url ? standard + String(repeating: "=", count: (4 - standard.utf8.count % 4) % 4) : standard
            guard let data = Data(base64Encoded: padded) else { throw PluginFailure.executionFailed }
            let canonical = encode(data, as: encoding == .base64 ? .base64 : .base64url)
            let paddedCanonical = canonical + String(repeating: "=", count: (4 - canonical.utf8.count % 4) % 4)
            guard value == canonical || (encoding == .base64url && value == paddedCanonical) else { throw PluginFailure.executionFailed }
            result = data
        }
        guard result.count <= maximumBytes else { throw PluginFailure.resourceLimit }
        return result
    }

    static func encode(_ data: Data, as encoding: OutputEncoding) -> String {
        switch encoding {
        case .hex: return data.map { String(format: "%02x", $0) }.joined()
        case .base64: return data.base64EncodedString()
        case .base64url: return data.base64EncodedString().replacingOccurrences(of: "+", with: "-")
                .replacingOccurrences(of: "/", with: "_").replacingOccurrences(of: "=", with: "")
        }
    }

    private static func nibble(_ byte: UInt8) -> UInt8? {
        switch byte {
        case 48...57: byte - 48
        case 65...70: byte - 55
        case 97...102: byte - 87
        default: nil
        }
    }
}
