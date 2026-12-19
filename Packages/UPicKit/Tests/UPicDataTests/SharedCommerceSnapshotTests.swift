import Foundation
import Security
import Testing
@testable import UPicData

struct SharedCommerceSnapshotTests {
    private let now = Date(timeIntervalSince1970: 1_790_000_000)
    private let productID = "test.upic.macos.pro"
    private let trialProductID = "test.upic.macos.trial7"

    private func snapshot(pro: Bool = false, start: Date? = nil, active: Bool = false,
                          verifiedAt: Date? = nil, latestSeen: Date? = nil,
                          platform: SharedCommerceSnapshot.Platform = .macOS) -> SharedCommerceSnapshot {
        SharedCommerceSnapshot(platform: platform, productID: productID, trialProductID: trialProductID,
            isPro: pro, trialStartedAt: start, hasActiveTrialTransaction: active,
            latestSeen: latestSeen ?? now, verifiedAt: verifiedAt ?? now)
    }
    private func store(platform: SharedCommerceSnapshot.Platform = .macOS,
                       role: SharedCommerceStore.Role = .reader) -> SharedCommerceStore {
        SharedCommerceStore(vault: CredentialVault(accessGroup: "test.upic.shared", synchronizable: true,
            service: "test.upic.credentials"), platform: platform,
            productID: productID, trialProductID: trialProductID, role: role)
    }
    private func validate(_ snapshot: SharedCommerceSnapshot, at date: Date? = nil) throws {
        try snapshot.validate(platform: .macOS, productID: productID, trialProductID: trialProductID, now: date ?? now)
    }

    @Test func sharedCommerceRoundTripRetainsOnlyEntitlementSummary() throws {
        let original = snapshot(start: now, active: true)
        let data = try JSONEncoder().encode(original)
        #expect(try store().decode(data, now: now) == original)
        #expect(original.remainingTrialDays(at: now) == 7)
        #expect(original.canUpload(at: now))
        let object = try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
        #expect(Set(object.keys) == Set(["schemaVersion", "platform", "productID", "trialProductID",
            "isPro", "trialStartedAt", "hasActiveTrialTransaction", "latestSeen", "verifiedAt"]))
    }

    @Test func sharedCommerceRejectsForeignPlatformProductsAndSchema() throws {
        let encoded = try JSONEncoder().encode(snapshot(pro: true))
        #expect(throws: SharedCommerceError.invalidSnapshot) { try store(platform: .iOS).decode(encoded, now: now) }
        let foreign = SharedCommerceStore(vault: CredentialVault(service: "test"), platform: .macOS,
            productID: "other.pro", trialProductID: trialProductID, role: .reader)
        #expect(throws: SharedCommerceError.invalidSnapshot) { try foreign.decode(encoded, now: now) }
        var payload = try #require(JSONSerialization.jsonObject(with: encoded) as? [String: Any])
        payload["schemaVersion"] = 2
        let futureSchema = try JSONSerialization.data(withJSONObject: payload)
        #expect(throws: SharedCommerceError.invalidSnapshot) { try store().decode(futureSchema, now: now) }
    }

    @Test func sharedCommerceTrialRequiresOriginalAcquisitionAndValidTime() {
        let malformed = [
            snapshot(active: true),
            snapshot(start: .distantPast, active: true),
            snapshot(start: now.addingTimeInterval(1), active: true),
            snapshot(pro: true, verifiedAt: now.addingTimeInterval(1)),
            snapshot(pro: true, latestSeen: now.addingTimeInterval(-1)),
            snapshot(pro: true, verifiedAt: Date(timeIntervalSince1970: .infinity)),
            snapshot(pro: true, latestSeen: Date(timeIntervalSince1970: .nan))
        ]
        for value in malformed {
            #expect(throws: SharedCommerceError.invalidSnapshot) { try validate(value) }
            #expect(!value.canUpload(at: now))
            #expect(value.remainingTrialDays(at: now) == 0)
        }
        #expect(throws: SharedCommerceError.invalidSnapshot) {
            try validate(snapshot(pro: true), at: Date(timeIntervalSince1970: .nan))
        }
    }

    @Test func sharedCommerceTrialHasStrictDailyFreshnessAndSevenDayExpiry() throws {
        let active = snapshot(start: now, active: true)
        try validate(active, at: now.addingTimeInterval(SharedCommerceSnapshot.trialFreshness - 1))
        #expect(throws: SharedCommerceError.staleSnapshot) {
            try validate(active, at: now.addingTimeInterval(SharedCommerceSnapshot.trialFreshness))
        }
        #expect(!active.canUpload(at: now.addingTimeInterval(SharedCommerceSnapshot.trialFreshness)))
        let originalStart = now.addingTimeInterval(-SharedCommerceSnapshot.trialDuration)
        let freshlyVerifiedExpired = snapshot(start: originalStart, active: true)
        try validate(freshlyVerifiedExpired)
        #expect(!freshlyVerifiedExpired.canUpload(at: now))
        #expect(freshlyVerifiedExpired.remainingTrialDays(at: now) == 0)
        let almostExpired = snapshot(start: originalStart.addingTimeInterval(1), active: true)
        #expect(almostExpired.remainingTrialDays(at: now) == 1)
        #expect(almostExpired.canUpload(at: now))
    }

    @Test func sharedCommercePermanentSnapshotHasThirtyDayBoundedOfflineUse() throws {
        let permanent = snapshot(pro: true)
        #expect(SharedCommerceSnapshot.permanentFreshness == 30 * 86_400)
        let lastAllowed = now.addingTimeInterval(SharedCommerceSnapshot.permanentFreshness - 1)
        try validate(permanent, at: lastAllowed)
        #expect(permanent.canUpload(at: lastAllowed))
        let expired = now.addingTimeInterval(SharedCommerceSnapshot.permanentFreshness)
        #expect(throws: SharedCommerceError.staleSnapshot) { try validate(permanent, at: expired) }
        #expect(!permanent.canUpload(at: expired))
        let data = try JSONEncoder().encode(permanent)
        #expect(throws: SharedCommerceError.staleSnapshot) { try store().decode(data, now: expired) }
        let forDisplay = try store().decode(data, now: expired, includingStale: true)
        #expect(forDisplay.isPro)
        #expect(!forDisplay.hasPro(at: expired))
        #expect(!forDisplay.canUpload(at: expired))
        #expect(throws: SharedCommerceError.invalidSnapshot) {
            try store(platform: .iOS).decode(data, now: expired, includingStale: true)
        }
    }

    @Test func sharedCommerceClockRollbackCannotExtendFreshnessOrRestartTrial() {
        let previouslyObserved = now.addingTimeInterval(2 * 86_400)
        let value = snapshot(start: now.addingTimeInterval(-86_400), active: true, latestSeen: previouslyObserved)
        #expect(throws: SharedCommerceError.staleSnapshot) { try validate(value) }
        #expect(!value.canUpload(at: now))
        let fresh = snapshot(start: now.addingTimeInterval(-6 * 86_400), active: true,
            latestSeen: now.addingTimeInterval(3_600))
        #expect(fresh.remainingTrialDays(at: now) == 1)
        #expect(fresh.remainingTrialDays(at: now.addingTimeInterval(-3_600)) == 0)
    }

    @Test func sharedCommerceIndependentTrialAndProRevocationsDoNotRevokeEachOther() throws {
        let start = now.addingTimeInterval(-2 * 86_400)
        let proRevoked = snapshot(start: start, active: true)
        try validate(proRevoked)
        #expect(!proRevoked.isPro)
        #expect(proRevoked.remainingTrialDays(at: now) == 5)
        #expect(proRevoked.canUpload(at: now))
        let trialRevoked = snapshot(pro: true, start: start)
        #expect(trialRevoked.remainingTrialDays(at: now) == 0)
        #expect(trialRevoked.canUpload(at: now))
        let bothRevoked = snapshot(start: start)
        #expect(!bothRevoked.canUpload(at: now))
        #expect(bothRevoked.trialStartedAt == start)
        // Retaining old negative state never grants access, even without TTL.
        try validate(bothRevoked, at: now.addingTimeInterval(100 * 86_400))
        #expect(!bothRevoked.canUpload(at: now.addingTimeInterval(100 * 86_400)))
    }

    @Test func sharedCommerceKeychainUsesLocalProtectedPlatformNamespace() {
        let query = store().baseQuery()
        #expect(query[kSecAttrService as String] as? String == "test.upic.credentials.commerce.v1")
        #expect(query[kSecAttrAccount as String] as? String == "commerce.macOS")
        #expect(store(platform: .iOS).baseQuery()[kSecAttrAccount as String] as? String == "commerce.iOS")
        #expect(query[kSecAttrAccessGroup as String] as? String == "test.upic.shared")
        #expect(query[kSecAttrSynchronizable as String] as? Bool == false)
        #expect(query[kSecValueData as String] == nil)
        #if os(macOS)
        #expect(query[kSecUseDataProtectionKeychain as String] as? Bool == true)
        #endif
    }

    @Test func sharedCommerceReaderCannotPublishOrClearWithoutTouchingKeychain() {
        #expect(throws: SharedCommerceError.readOnly) { try store().publish(snapshot(pro: true)) }
        #expect(throws: SharedCommerceError.readOnly) { try store().clear() }
    }

    @Test func sharedCommerceMalformedOrOversizedPayloadFailsClosed() throws {
        #expect(throws: SharedCommerceError.invalidSnapshot) { try store().decode(Data("not JSON".utf8), now: now) }
        #expect(throws: SharedCommerceError.invalidSnapshot) {
            try store().decode(Data(repeating: 32, count: SharedCommerceStore.maximumDataSize + 1), now: now)
        }
        let invalidScope = SharedCommerceSnapshot(platform: .macOS, productID: "", trialProductID: "",
            isPro: true, trialStartedAt: nil, hasActiveTrialTransaction: false, latestSeen: now, verifiedAt: now)
        #expect(throws: SharedCommerceError.invalidSnapshot) { try store().decode(JSONEncoder().encode(invalidScope), now: now) }
    }
}
