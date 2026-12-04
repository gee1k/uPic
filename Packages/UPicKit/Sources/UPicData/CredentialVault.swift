import UPicLocalization
import Foundation
import Security

public enum CredentialError: Error, LocalizedError, Sendable {
    case keychain(OSStatus)
    case immutableIdentifier
    case invalidData
    public var errorDescription: String? {
        switch self {
        case .keychain: L10n.tr("暂时无法访问钥匙串中的存储服务凭据。")
        case .immutableIdentifier: L10n.tr("无法更新访问凭据，请重新保存上传目标。")
        case .invalidData: L10n.tr("钥匙串中的凭据格式无效。")
        }
    }
}

/// A credential ID denotes immutable bytes. Rotation uses a new UUID, which the destination
/// revision references; asynchronous Keychain/CloudKit arrival can never pair new settings with old secrets.
public struct CredentialVault: Sendable {
    public let accessGroup: String?
    public let synchronizable: Bool
    public let service: String
    public init(accessGroup: String? = nil, synchronizable: Bool = true,
                service: String = "com.svend.uPic.Next.credentials") {
        self.accessGroup = accessGroup; self.synchronizable = synchronizable
        self.service = service
    }

    public func save(_ values: [String: String], id: UUID) throws {
        let encoder = JSONEncoder(); encoder.outputFormatting = [.sortedKeys]
        let data = try encoder.encode(values)
        var query = baseQuery(id: id)
        query[kSecValueData as String] = data
        query[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlock
        let status = SecItemAdd(query as CFDictionary, nil)
        if status == errSecDuplicateItem {
            guard try load(id: id) == values else { throw CredentialError.immutableIdentifier }
        } else if status != errSecSuccess { throw CredentialError.keychain(status) }
    }

    public func load(id: UUID) throws -> [String: String]? {
        var query = baseQuery(id: id)
        query[kSecReturnData as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        var result: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &result)
        if status == errSecItemNotFound { return nil }
        guard status == errSecSuccess else { throw CredentialError.keychain(status) }
        guard let data = result as? Data,
              let values = try? JSONDecoder().decode([String: String].self, from: data) else {
            throw CredentialError.invalidData
        }
        return values
    }

    public func delete(id: UUID) throws {
        let status = SecItemDelete(baseQuery(id: id) as CFDictionary)
        guard status == errSecSuccess || status == errSecItemNotFound else { throw CredentialError.keychain(status) }
    }

    private func baseQuery(id: UUID) -> [String: Any] {
        var query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: id.uuidString.lowercased(),
            kSecAttrSynchronizable as String: synchronizable
        ]
        #if os(macOS)
        query[kSecUseDataProtectionKeychain as String] = true
        #endif
        if let accessGroup { query[kSecAttrAccessGroup as String] = accessGroup }
        return query
    }
}
