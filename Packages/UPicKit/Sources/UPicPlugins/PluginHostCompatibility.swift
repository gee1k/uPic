import UPicLocalization
import Foundation
import UPicDomain

/// Compatibility metadata for implemented native additions. This is not an
/// authorization list: capabilities never grant network or file permissions.
public enum PluginHostCompatibility {
    /// Implemented native features with their documented behavior and resource limits.
    public static let supportedCapabilities: Set<String> = [
        "crypto.sha384", "crypto.sha512", "crypto.randombytes", "crypto.hkdf.sha256", "crypto.rsa.pkcs1v15.sha256",
        "crypto.aes.gcm", "crypto.chacha20poly1305", "crypto.bytes", "config.multiline", "config.presets",
        "crypto.ecdsa.p256.sha256", "crypto.pbkdf2.sha256", "upload.naming", "metadata.localization",
        "object.delete", "upload.steps"
    ]

    static let currentVersion: String? = {
        let bundle = Bundle.main
        if ["app", "appex"].contains(bundle.bundleURL.pathExtension.lowercased()) {
            return bundle.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String
        }
        #if DEBUG
        // Unhosted tests have no app Info.plist, and Xcode and SwiftPM use different working directories.
        guard ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] != nil ||
              CommandLine.arguments.contains(where: { $0.contains(".xctest") }) else { return nil }
        var root = URL(fileURLWithPath: #filePath)
        for _ in 0..<5 { root.deleteLastPathComponent() }
        for url in [root.appendingPathComponent("project.yml"), URL(fileURLWithPath: "../../project.yml")] {
            if let project = try? String(contentsOf: url, encoding: .utf8) {
                return marketingVersion(in: project)
            }
        }
        #endif
        return nil
    }()

    #if DEBUG
    static func marketingVersion(in project: String) -> String? {
        let key = "MARKETING_VERSION:"
        for line in project.split(whereSeparator: \.isNewline) {
            let setting = line.prefix { $0 != "#" }.trimmingCharacters(in: .whitespaces)
            guard setting.hasPrefix(key) else { continue }
            var value = setting.dropFirst(key.count).trimmingCharacters(in: .whitespaces)
            if let quote = value.first, quote == "'" || quote == "\"", value.last == quote {
                value = String(value.dropFirst().dropLast())
            }
            return (try? PluginVersion(value)) == nil ? nil : value
        }
        return nil
    }
    #endif

    static func supports(_ minimum: String?, on host: String? = currentVersion) throws -> Bool {
        guard let minimum else { return true }
        let required = try PluginVersion(minimum)
        guard let host, let version = try? PluginVersion(host) else { return false }
        return version >= required
    }

    static func require(_ minimum: String?) throws {
        if let minimum, try !supports(minimum) { throw PluginFailure.requiresHostVersion(minimum) }
    }

    static func validate(_ manifest: PluginManifest, availableCapabilities: Set<String> = supportedCapabilities) throws {
        let required = manifest.requiredCapabilities ?? []
        guard required.count <= 32, Set(required).count == required.count,
              required.allSatisfy({ $0.utf8.count <= 64 &&
                  $0.range(of: "^[a-z][a-z0-9]*(?:\\.[a-z][a-z0-9]*)+$", options: .regularExpression) != nil }) else {
            throw PluginFailure.invalidPackage(L10n.tr("插件能力声明无效"))
        }
        try require(manifest.minHostVersion)
        if manifest.effectiveFileSaveCapability != .serverAssigned {
            guard required.contains("upload.naming") else {
                throw PluginFailure.invalidPackage(L10n.tr("自定义文件保存需要声明 upload.naming 能力"))
            }
        }
        let missing = Set(required).subtracting(availableCapabilities).sorted()
        guard missing.isEmpty else { throw PluginFailure.unsupportedCapabilities(missing) }
    }
}
