import CryptoKit
import Foundation

/// Authenticated encryption for bounded in-memory metadata. Nonces, ciphertext
/// and tags have an explicit wire shape independent of CryptoKit's combined box.
enum PluginAEAD {
    static let maximumDataBytes = 32 * 1024
    enum Algorithm { case aesGCM, chachaPoly }
    struct Box: Codable, Equatable {
        let nonce: String
        let ciphertext: String
        let tag: String
        let encoding: CryptoByteCodec.OutputEncoding
    }
    struct SealOptions: Decodable {
        let key: PluginKeyMaterial.Input
        let plaintext: PluginKeyMaterial.Input
        var nonce: PluginKeyMaterial.Input? = nil
        var aad: PluginKeyMaterial.Input? = nil
        var encoding: CryptoByteCodec.OutputEncoding? = nil
    }
    struct OpenOptions: Decodable {
        let key: PluginKeyMaterial.Input
        let box: Box
        var aad: PluginKeyMaterial.Input? = nil
        var encoding: CryptoByteCodec.OutputEncoding? = nil
    }

    static func evaluate(operation: Int, options: Data) throws -> String {
        do {
            switch operation {
            case 6, 8:
                try PluginKeyMaterial.validateOptions(options, allowed: ["key", "plaintext", "nonce", "aad", "encoding"],
                    inputs: ["key", "plaintext", "nonce", "aad"])
                let value = try JSONDecoder().decode(SealOptions.self, from: options)
                let box = try seal(value, algorithm: operation == 6 ? .aesGCM : .chachaPoly)
                return String(decoding: try JSONEncoder().encode(box), as: UTF8.self)
            case 7, 9:
                try PluginKeyMaterial.validateOptions(options, allowed: ["key", "box", "aad", "encoding"], inputs: ["key", "aad"])
                guard let object = try JSONSerialization.jsonObject(with: options) as? [String: Any],
                      let box = object["box"] as? [String: Any],
                      Set(box.keys) == ["nonce", "ciphertext", "tag", "encoding"] else { throw PluginFailure.executionFailed }
                let value = try JSONDecoder().decode(OpenOptions.self, from: options)
                return try open(value, algorithm: operation == 7 ? .aesGCM : .chachaPoly)
            default: throw PluginFailure.executionFailed
            }
        } catch {
            // Authentication failures never expose partial plaintext or reveal
            // whether the key, tag, nonce, AAD or ciphertext was incorrect.
            throw PluginFailure.executionFailed
        }
    }

    /// Validate every input before generating a nonce or entering CryptoKit.
    /// Explicit nonces are for interoperable protocols; uniqueness per key is
    /// the caller's responsibility. The default uses the fallible OS entropy API.
    static func seal(_ options: SealOptions, algorithm: Algorithm,
                     makeNonce: () throws -> Data = { try PluginKeyMaterial.randomData(count: 12) }) throws -> Box {
        let key = try decodeKey(options.key, algorithm: algorithm)
        let plaintext = try decode(options.plaintext)
        let aad = try options.aad.map(decode) ?? Data()
        let providedNonce = try options.nonce.map { try CryptoByteCodec.decode($0.value, as: $0.encoding, maximumBytes: 12) }
        if let providedNonce, providedNonce.count != 12 { throw PluginFailure.executionFailed }
        let nonce = try providedNonce ?? makeNonce()
        guard nonce.count == 12 else { throw PluginFailure.executionFailed }
        let encoding = options.encoding ?? .base64
        let ciphertext: Data
        let tag: Data
        switch algorithm {
        case .aesGCM:
            let sealed = try AES.GCM.seal(plaintext, using: key, nonce: AES.GCM.Nonce(data: nonce), authenticating: aad)
            ciphertext = sealed.ciphertext; tag = sealed.tag
        case .chachaPoly:
            let sealed = try ChaChaPoly.seal(plaintext, using: key, nonce: ChaChaPoly.Nonce(data: nonce), authenticating: aad)
            ciphertext = sealed.ciphertext; tag = sealed.tag
        }
        return Box(nonce: CryptoByteCodec.encode(nonce, as: encoding), ciphertext: CryptoByteCodec.encode(ciphertext, as: encoding),
                   tag: CryptoByteCodec.encode(tag, as: encoding), encoding: encoding)
    }

    /// Return encoded bytes only after complete authentication. No lossy UTF-8
    /// conversion is performed, and truncated tags/nonstandard nonces are refused.
    static func open(_ options: OpenOptions, algorithm: Algorithm) throws -> String {
        let key = try decodeKey(options.key, algorithm: algorithm)
        let aad = try options.aad.map(decode) ?? Data()
        guard let encoding = CryptoByteCodec.InputEncoding(rawValue: options.box.encoding.rawValue) else { throw PluginFailure.executionFailed }
        let nonce = try CryptoByteCodec.decode(options.box.nonce, as: encoding, maximumBytes: 12)
        let tag = try CryptoByteCodec.decode(options.box.tag, as: encoding, maximumBytes: 16)
        let ciphertext = try CryptoByteCodec.decode(options.box.ciphertext, as: encoding, maximumBytes: maximumDataBytes)
        guard nonce.count == 12, tag.count == 16 else { throw PluginFailure.executionFailed }
        let plaintext: Data
        switch algorithm {
        case .aesGCM:
            let box = try AES.GCM.SealedBox(nonce: AES.GCM.Nonce(data: nonce), ciphertext: ciphertext, tag: tag)
            plaintext = try AES.GCM.open(box, using: key, authenticating: aad)
        case .chachaPoly:
            let box = try ChaChaPoly.SealedBox(nonce: ChaChaPoly.Nonce(data: nonce), ciphertext: ciphertext, tag: tag)
            plaintext = try ChaChaPoly.open(box, using: key, authenticating: aad)
        }
        return CryptoByteCodec.encode(plaintext, as: options.encoding ?? .base64)
    }

    private static func decodeKey(_ input: PluginKeyMaterial.Input, algorithm: Algorithm) throws -> SymmetricKey {
        let key = try CryptoByteCodec.decode(input.value, as: input.encoding, maximumBytes: 32)
        let sizes: Set<Int> = algorithm == .aesGCM ? [16, 24, 32] : [32]
        guard sizes.contains(key.count) else { throw PluginFailure.executionFailed }
        return SymmetricKey(data: key)
    }

    private static func decode(_ input: PluginKeyMaterial.Input) throws -> Data {
        try CryptoByteCodec.decode(input.value, as: input.encoding, maximumBytes: maximumDataBytes)
    }
}
