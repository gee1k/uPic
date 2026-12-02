import CommonCrypto
import Foundation

/// Fixed PBKDF2-HMAC-SHA256 for bounded password-derived metadata keys. The
/// system implementation performs the iterations; no KDF is handwritten here.
enum PluginPBKDF2 {
    static let maximumIterations = 1_000_000
    static let maximumOutputBytes = 64
    static let maximumPRFRounds = 1_000_000
    struct Options: Decodable {
        let password: PluginKeyMaterial.Input
        let salt: PluginKeyMaterial.Input
        let iterations: Int
        var length: Int? = nil
        var encoding: CryptoByteCodec.OutputEncoding? = nil
    }

    /// Require explicit password/salt encodings and iteration count. Reject every
    /// malformed option before allocation/native work; never return parser input.
    static func evaluate(options data: Data) throws -> String {
        do {
            try PluginKeyMaterial.validateOptions(data, allowed: ["password", "salt", "iterations", "length", "encoding"],
                                                 inputs: ["password", "salt"])
            return try derive(JSONDecoder().decode(Options.self, from: data))
        } catch { throw PluginFailure.executionFailed }
    }

    /// The injected operation is internal test-only: it proves failures discard
    /// partial output and invalid inputs never enter an expensive native call.
    static func derive(_ options: Options,
        perform: (Data, Data, UInt32, UnsafeMutableRawBufferPointer) -> Int32 = commonCrypto) throws -> String {
        let count = options.length ?? 32
        guard (1...maximumIterations).contains(options.iterations),
              (1...maximumOutputBytes).contains(count),
              options.iterations * ((count + 31) / 32) <= maximumPRFRounds else { throw PluginFailure.executionFailed }
        let password = try CryptoByteCodec.decode(options.password.value, as: options.password.encoding,
                                                   maximumBytes: PluginKeyMaterial.maximumInputBytes)
        let salt = try CryptoByteCodec.decode(options.salt.value, as: options.salt.encoding,
                                               maximumBytes: PluginKeyMaterial.maximumInputBytes)
        var result = Data(count: count)
        let status = result.withUnsafeMutableBytes { perform(password, salt, UInt32(options.iterations), $0) }
        guard status == kCCSuccess else { throw PluginFailure.executionFailed }
        return CryptoByteCodec.encode(result, as: options.encoding ?? .hex)
    }

    /// CommonCrypto uses explicit lengths, preserving binary/NUL/empty inputs.
    /// A spare byte provides a nonnull pointer even when the password is empty;
    /// that byte is excluded from passwordLen and never affects the derived key.
    private static func commonCrypto(_ password: Data, _ salt: Data, _ iterations: UInt32,
                                     _ output: UnsafeMutableRawBufferPointer) -> Int32 {
        let passwordBytes = Array(password) + [0]
        return passwordBytes.withUnsafeBytes { passwordBuffer in
            salt.withUnsafeBytes { saltBuffer in
                CCKeyDerivationPBKDF(CCPBKDFAlgorithm(kCCPBKDF2),
                    passwordBuffer.baseAddress!.assumingMemoryBound(to: CChar.self), password.count,
                    saltBuffer.baseAddress?.assumingMemoryBound(to: UInt8.self), salt.count,
                    CCPseudoRandomAlgorithm(kCCPRFHmacAlgSHA256), iterations,
                    output.baseAddress!.assumingMemoryBound(to: UInt8.self), output.count)
            }
        }
    }
}
