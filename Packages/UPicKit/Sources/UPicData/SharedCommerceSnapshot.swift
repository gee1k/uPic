import Foundation
import Security

/// A device-local result of the containing application's verified StoreKit
/// scan or transaction event. Share extensions consume this state rather than
/// calling StoreKit. Only a previously verified direct purchase can bridge
/// a missing transaction on this device.
public struct SharedCommerceSnapshot: Codable, Equatable, Sendable {
    public enum Platform: String, Codable, Sendable { case macOS, iOS }

    public static let currentSchemaVersion = 1
    public static let trialDuration: TimeInterval = 7 * 86_400
    /// An extension must ask the containing app to refresh a trial after a day.
    public static let trialFreshness: TimeInterval = 86_400
    /// Permanent ownership permits offline extension use for up to thirty days;
    /// it must not survive refunds indefinitely without a containing-app check.
    public static let permanentFreshness: TimeInterval = 30 * 86_400

    /// Independent of publication time. A trial event, a cold start, or an
    /// empty refresh must never renew this timestamp.
    public struct DirectPurchase: Codable, Equatable, Sendable {
        public let verifiedAt: Date
        public let environment: String

        public init(verifiedAt: Date, environment: String) {
            self.verifiedAt = verifiedAt
            self.environment = environment
        }

        public func isFresh(at now: Date, latestSeen: Date) -> Bool {
            verifiedAt.timeIntervalSince1970 > 0 && verifiedAt <= now
                && max(now, latestSeen).timeIntervalSince(verifiedAt) < SharedCommerceSnapshot.permanentFreshness
        }
    }

    public let schemaVersion: Int
    public let platform: Platform
    public let productID: String
    public let trialProductID: String
    public let isPro: Bool
    /// Evidence is independent of access. When isPro is false it may be
    /// awaiting application verification or be past its original deadline.
    /// Older snapshots do not distinguish direct purchases from other grants.
    public let directPurchase: DirectPurchase?
    public let trialStartedAt: Date?
    public let hasActiveTrialTransaction: Bool
    public let latestSeen: Date
    public let verifiedAt: Date

    /// `verifiedAt` is the containing app's publication time. `latestSeen` must
    /// include that time and the previously observed clock floor. Neither time
    /// is a receipt: only verified main-app StoreKit results may be published.
    public init(platform: Platform, productID: String, trialProductID: String,
                isPro: Bool, trialStartedAt: Date?, hasActiveTrialTransaction: Bool,
                latestSeen: Date, verifiedAt: Date, directPurchase: DirectPurchase? = nil) {
        schemaVersion = Self.currentSchemaVersion
        self.platform = platform; self.productID = productID; self.trialProductID = trialProductID
        self.isPro = isPro; self.trialStartedAt = trialStartedAt
        self.hasActiveTrialTransaction = hasActiveTrialTransaction
        self.latestSeen = latestSeen; self.verifiedAt = verifiedAt
        self.directPurchase = directPurchase
    }

    /// Validate before consuming a decoded snapshot. Platform and product IDs
    /// come from the signed application's configuration, not cached payloads.
    public func validate(platform: Platform, productID: String, trialProductID: String,
                         now: Date = .now) throws {
        guard schemaVersion == Self.currentSchemaVersion, self.platform == platform,
              self.productID == productID, self.trialProductID == trialProductID,
              !productID.isEmpty, !trialProductID.isEmpty, productID != trialProductID,
              now.timeIntervalSince1970.isFinite, verifiedAt.timeIntervalSince1970.isFinite,
              latestSeen.timeIntervalSince1970.isFinite, verifiedAt.timeIntervalSince1970 > 0,
              latestSeen >= verifiedAt, verifiedAt <= now else { throw SharedCommerceError.invalidSnapshot }
        if let directPurchase {
            guard !directPurchase.environment.isEmpty,
                  directPurchase.verifiedAt.timeIntervalSince1970 > 0,
                  directPurchase.verifiedAt <= verifiedAt else { throw SharedCommerceError.invalidSnapshot }
        }
        if let trialStartedAt {
            guard trialStartedAt.timeIntervalSince1970.isFinite, trialStartedAt.timeIntervalSince1970 > 0,
                  trialStartedAt <= latestSeen else { throw SharedCommerceError.invalidSnapshot }
        } else if hasActiveTrialTransaction { throw SharedCommerceError.invalidSnapshot }
        // An observed clock rollback cannot extend either freshness or trial.
        let age = max(now, latestSeen).timeIntervalSince(verifiedAt)
        let maximumAge = isPro ? Self.permanentFreshness : Self.trialFreshness
        if (isPro || hasActiveTrialTransaction), age >= maximumAge { throw SharedCommerceError.staleSnapshot }
    }

    /// Seven-day expiry is enforced by the extension as well as the main app.
    /// Invalid or stale values fail closed even if called without store loading.
    public func remainingTrialDays(at now: Date = .now) -> Int {
        guard (try? validate(platform: platform, productID: productID, trialProductID: trialProductID, now: now)) != nil,
              max(now, latestSeen).timeIntervalSince(verifiedAt) < Self.trialFreshness,
              hasActiveTrialTransaction, let trialStartedAt else { return 0 }
        let seconds = trialStartedAt.addingTimeInterval(Self.trialDuration).timeIntervalSince(max(now, latestSeen))
        guard seconds.isFinite, seconds > 0 else { return 0 }
        return Int(ceil(min(Self.trialDuration, seconds) / 86_400))
    }

    public func hasPro(at now: Date = .now) -> Bool {
        guard (try? validate(platform: platform, productID: productID, trialProductID: trialProductID, now: now)) != nil else { return false }
        return isPro && (directPurchase?.isFresh(at: now, latestSeen: latestSeen) ?? true)
    }

    public func canUpload(at now: Date = .now) -> Bool {
        hasPro(at: now) || remainingTrialDays(at: now) > 0
    }
}

public enum SharedCommerceError: Error, Equatable, Sendable {
    case readOnly
    case invalidSnapshot
    case staleSnapshot
    case keychain(OSStatus)
}

/// Keeps main-app-published commerce state separate from synchronized provider
/// secrets. The shared access group is enforced by the Data Protection Keychain;
/// the reader role also prevents accidental extension mutation through this API.
/// App Store accounts are independent of the library's iCloud account, so the
/// namespace is device/platform/product based, never a CloudKit generation.
public struct SharedCommerceStore: Sendable {
    public enum Role: Sendable { case publisher, reader }
    public let role: Role
    public let platform: SharedCommerceSnapshot.Platform
    public let productID: String
    public let trialProductID: String
    private let accessGroup: String?
    private let service: String
    static let maximumDataSize = 4_096

    public init(vault: CredentialVault, platform: SharedCommerceSnapshot.Platform,
                productID: String, trialProductID: String, role: Role) {
        accessGroup = vault.accessGroup
        service = vault.service + ".commerce.v1"
        self.platform = platform; self.productID = productID; self.trialProductID = trialProductID
        self.role = role
    }

    /// Missing state returns nil. Malformed, foreign, or stale state throws so
    /// the extension can request a main-app refresh without granting access.
    public func load(now: Date = .now, includingStale: Bool = false) throws -> SharedCommerceSnapshot? {
        var query = baseQuery()
        query[kSecReturnData as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        var result: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &result)
        if status == errSecItemNotFound { return nil }
        guard status == errSecSuccess else { throw SharedCommerceError.keychain(status) }
        guard let data = result as? Data else { throw SharedCommerceError.invalidSnapshot }
        return try decode(data, now: now, includingStale: includingStale)
    }

    /// Only the containing app publishes after verified StoreKit evidence.
    /// Updating one Keychain value atomically replaces the previous account's
    /// full state; callers must serialize publication with their StoreKit model.
    public func publish(_ snapshot: SharedCommerceSnapshot) throws {
        guard role == .publisher else { throw SharedCommerceError.readOnly }
        try snapshot.validate(platform: platform, productID: productID, trialProductID: trialProductID)
        let data = try JSONEncoder().encode(snapshot)
        guard data.count <= Self.maximumDataSize else { throw SharedCommerceError.invalidSnapshot }
        let values: [String: Any] = [kSecValueData as String: data,
            kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly]
        var status = SecItemUpdate(baseQuery() as CFDictionary, values as CFDictionary)
        if status == errSecItemNotFound {
            var item = baseQuery(); item.merge(values) { _, new in new }
            status = SecItemAdd(item as CFDictionary, nil)
            if status == errSecDuplicateItem { status = SecItemUpdate(baseQuery() as CFDictionary, values as CFDictionary) }
        }
        guard status == errSecSuccess else { throw SharedCommerceError.keychain(status) }
    }

    /// Remove shared authorization when the main-app owner invalidates it.
    public func clear() throws {
        guard role == .publisher else { throw SharedCommerceError.readOnly }
        let status = SecItemDelete(baseQuery() as CFDictionary)
        guard status == errSecSuccess || status == errSecItemNotFound else { throw SharedCommerceError.keychain(status) }
    }

    func decode(_ data: Data, now: Date, includingStale: Bool = false) throws -> SharedCommerceSnapshot {
        guard data.count <= Self.maximumDataSize,
              let snapshot = try? JSONDecoder().decode(SharedCommerceSnapshot.self, from: data) else {
            throw SharedCommerceError.invalidSnapshot
        }
        do {
            try snapshot.validate(platform: platform, productID: productID, trialProductID: trialProductID, now: now)
        } catch SharedCommerceError.staleSnapshot where includingStale {
            // Preserve the reason for denial. hasPro and canUpload still
            // validate access, including when the reader stays open.
        }
        return snapshot
    }

    func baseQuery() -> [String: Any] {
        var query: [String: Any] = [kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: "commerce." + platform.rawValue,
            kSecAttrSynchronizable as String: false]
        #if os(macOS)
        query[kSecUseDataProtectionKeychain as String] = true
        #endif
        if let accessGroup { query[kSecAttrAccessGroup as String] = accessGroup }
        return query
    }
}
