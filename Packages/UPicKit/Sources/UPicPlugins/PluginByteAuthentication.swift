import CryptoKit
import Foundation

/// Bounded hashes and message authentication for explicitly encoded metadata.
/// These additions never reinterpret binary bytes as text or read upload files.
enum PluginByteAuthentication {
    enum Algorithm: String, Decodable { case sha512, sha384, sha256, sha1, md5 }
    struct DigestOptions: Decodable {
        let algorithm: Algorithm
        let data: PluginKeyMaterial.Input
        var encoding: CryptoByteCodec.OutputEncoding? = nil
    }
    struct HMACOptions: Decodable {
        let algorithm: Algorithm
        let key: PluginKeyMaterial.Input
        let message: PluginKeyMaterial.Input
        var encoding: CryptoByteCodec.OutputEncoding? = nil
    }

    /// Validate every option and decoded size before entering CryptoKit.
    static func evaluate(operation: Int, options: Data) throws -> String {
        switch operation {
        case 10:
            try PluginKeyMaterial.validateOptions(options, allowed: ["algorithm", "data", "encoding"], inputs: ["data"])
            let value = try JSONDecoder().decode(DigestOptions.self, from: options)
            let data = try decode(value.data)
            let digest: Data
            switch value.algorithm {
            case .sha512: digest = Data(SHA512.hash(data: data))
            case .sha384: digest = Data(SHA384.hash(data: data))
            case .sha256: digest = Data(SHA256.hash(data: data))
            case .sha1: digest = Data(Insecure.SHA1.hash(data: data))
            case .md5: digest = Data(Insecure.MD5.hash(data: data))
            }
            return CryptoByteCodec.encode(digest, as: value.encoding ?? .hex)
        case 11:
            try PluginKeyMaterial.validateOptions(options, allowed: ["algorithm", "key", "message", "encoding"], inputs: ["key", "message"])
            let value = try JSONDecoder().decode(HMACOptions.self, from: options)
            let keyData = try decode(value.key)
            let message = try decode(value.message)
            let key = SymmetricKey(data: keyData)
            let code: Data
            switch value.algorithm {
            case .sha512: code = Data(HMAC<SHA512>.authenticationCode(for: message, using: key))
            case .sha384: code = Data(HMAC<SHA384>.authenticationCode(for: message, using: key))
            case .sha256: code = Data(HMAC<SHA256>.authenticationCode(for: message, using: key))
            case .sha1: code = Data(HMAC<Insecure.SHA1>.authenticationCode(for: message, using: key))
            case .md5: code = Data(HMAC<Insecure.MD5>.authenticationCode(for: message, using: key))
            }
            return CryptoByteCodec.encode(code, as: value.encoding ?? .hex)
        default: throw PluginFailure.executionFailed
        }
    }

    private static func decode(_ input: PluginKeyMaterial.Input) throws -> Data {
        try CryptoByteCodec.decode(input.value, as: input.encoding, maximumBytes: PluginKeyMaterial.maximumInputBytes)
    }
}
