import UPicLocalization
import Foundation
import Security
import UPicData
import UPicDomain

/// The exact request and clock values that produced a transfer. This contains
/// authorization headers and possibly short-lived form tokens: persist only in
/// the device-local Keychain, never alongside ordinary upload-job metadata.
public struct UploadCheckpoint: Codable, Equatable, Sendable {
    public var prepared: PreparedUpload
    public var file: UploadFileInfo
    public var timestamp: String
    public var nowSeconds: Int64

    public init(prepared: PreparedUpload, file: UploadFileInfo, timestamp: String, nowSeconds: Int64) {
        self.prepared = prepared; self.file = file
        self.timestamp = timestamp; self.nowSeconds = nowSeconds
    }
    public init(prepared: PreparedUpload, context: PluginContext) {
        self.init(prepared: prepared, file: context.file, timestamp: context.timestamp, nowSeconds: context.nowSeconds)
    }
}

public enum UploadCheckpointError: LocalizedError, Equatable, Sendable {
    case keychain(OSStatus), invalidData, immutableIdentifier, resourceLimit

    public var errorDescription: String? {
        switch self {
        case .keychain: L10n.tr("暂时无法访问钥匙串中的上传恢复信息。")
        case .invalidData: L10n.tr("上传恢复信息已损坏，无法确认原始上传请求。")
        case .immutableIdentifier: L10n.tr("此上传任务已有不同的恢复信息，请先明确重试。")
        case .resourceLimit: L10n.tr("插件生成的上传恢复信息过大。")
        }
    }
}

public protocol UploadCheckpointing: Sendable {
    func save(_ checkpoint: UploadCheckpoint, id: UUID) throws
    func load(id: UUID) throws -> UploadCheckpoint?
    func remove(id: UUID) throws
}

/// Checkpoints have their own Keychain namespace, are never synchronizable, and
/// cannot migrate to another device through a backup. There is no disk fallback.
/// Reusing a job ID requires explicit removal before saving a different request.
public struct UploadCheckpointStore: UploadCheckpointing {
    private let accessGroup: String?
    private let service: String
    private static let maximumBytes = 2 * 1024 * 1024

    public init(privateVault: CredentialVault) {
        accessGroup = privateVault.accessGroup
        service = privateVault.service + ".upload-checkpoints"
    }

    public func save(_ checkpoint: UploadCheckpoint, id: UUID) throws {
        let encoder = JSONEncoder(); encoder.outputFormatting = [.sortedKeys]
        let data = try encoder.encode(checkpoint)
        guard data.count <= Self.maximumBytes else { throw UploadCheckpointError.resourceLimit }
        var query = baseQuery(id: id)
        query[kSecValueData as String] = data
        query[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        let status = SecItemAdd(query as CFDictionary, nil)
        if status == errSecDuplicateItem {
            guard try load(id: id) == checkpoint else { throw UploadCheckpointError.immutableIdentifier }
        } else if status != errSecSuccess { throw UploadCheckpointError.keychain(status) }
    }

    public func load(id: UUID) throws -> UploadCheckpoint? {
        var query = baseQuery(id: id)
        query[kSecReturnData as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        var result: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &result)
        if status == errSecItemNotFound { return nil }
        guard status == errSecSuccess else { throw UploadCheckpointError.keychain(status) }
        guard let data = result as? Data, data.count <= Self.maximumBytes,
              let checkpoint = try? JSONDecoder().decode(UploadCheckpoint.self, from: data) else {
            throw UploadCheckpointError.invalidData
        }
        return checkpoint
    }

    public func remove(id: UUID) throws {
        let status = SecItemDelete(baseQuery(id: id) as CFDictionary)
        guard status == errSecSuccess || status == errSecItemNotFound else { throw UploadCheckpointError.keychain(status) }
    }

    /// Internal so namespace and non-synchronization can be tested without
    /// accessing the developer's Keychain or requiring signing entitlements.
    func baseQuery(id: UUID) -> [String: Any] {
        var query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: id.uuidString.lowercased(),
            kSecAttrSynchronizable as String: false
        ]
        #if os(macOS)
        query[kSecUseDataProtectionKeychain as String] = true
        #endif
        if let accessGroup { query[kSecAttrAccessGroup as String] = accessGroup }
        return query
    }
}

/// Explicitly ephemeral implementation for tests and non-persistent callers.
/// Production callers inject UploadCheckpointStore; failed Keychain operations
/// must never silently fall back to this store or to ordinary files.
public final class MemoryUploadCheckpointStore: UploadCheckpointing, @unchecked Sendable {
    private let lock = NSLock()
    private var checkpoints: [UUID: UploadCheckpoint] = [:]
    public init() {}

    public func save(_ checkpoint: UploadCheckpoint, id: UUID) throws {
        try lock.withLock {
            if let previous = checkpoints[id], previous != checkpoint { throw UploadCheckpointError.immutableIdentifier }
            checkpoints[id] = checkpoint
        }
    }
    public func load(id: UUID) throws -> UploadCheckpoint? { lock.withLock { checkpoints[id] } }
    public func remove(id: UUID) throws { lock.withLock { checkpoints[id] = nil } }
}
