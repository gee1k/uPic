import UPicLocalization
import Foundation
import UPicDomain

/// Compatibility metadata for implemented native additions. This is not an
/// authorization list: capabilities never grant network or file permissions.
public enum PluginHostCompatibility {
    /// Protocol 1 packages remain supported unchanged. Protocol 2 enforces
    /// requiredCapabilities while retaining protocol 1's synchronous hook ABI.
    public static let supportedProtocolVersions: Set<Int> = [1, 2]

    /// Implemented native features with their documented behavior and resource limits.
    /// Baseline protocol 1 primitives are implicit.
    public static let supportedCapabilities: Set<String> = [
        "crypto.sha384", "crypto.sha512", "crypto.randombytes", "crypto.hkdf.sha256", "crypto.rsa.pkcs1v15.sha256",
        "crypto.aes.gcm", "crypto.chacha20poly1305", "crypto.bytes", "config.multiline", "config.presets",
        "crypto.ecdsa.p256.sha256", "crypto.pbkdf2.sha256", "upload.naming", "metadata.localization",
        "object.delete", "upload.steps"
    ]

    static func validate(_ manifest: PluginManifest, availableCapabilities: Set<String> = supportedCapabilities) throws {
        guard supportedProtocolVersions.contains(manifest.sdkVersion) else {
            throw PluginFailure.unsupportedProtocol(manifest.sdkVersion)
        }
        let required = manifest.requiredCapabilities ?? []
        guard required.count <= 32, Set(required).count == required.count,
              required.allSatisfy({ $0.utf8.count <= 64 &&
                  $0.range(of: "^[a-z][a-z0-9]*(?:\\.[a-z][a-z0-9]*)+$", options: .regularExpression) != nil }) else {
            throw PluginFailure.invalidPackage(L10n.tr("插件能力声明无效"))
        }
        guard manifest.sdkVersion == 2 || required.isEmpty else {
            throw PluginFailure.invalidPackage(L10n.tr("当前插件格式不支持声明扩展能力"))
        }
        if manifest.effectiveFileSaveCapability != .serverAssigned {
            guard manifest.sdkVersion == 2, required.contains("upload.naming") else {
                throw PluginFailure.invalidPackage(L10n.tr("自定义文件保存需要声明 upload.naming 能力"))
            }
        }
        let missing = Set(required).subtracting(availableCapabilities).sorted()
        guard missing.isEmpty else { throw PluginFailure.unsupportedCapabilities(missing) }
    }
}
