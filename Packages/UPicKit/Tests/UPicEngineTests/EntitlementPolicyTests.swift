import Foundation
import StoreKit
import Testing
import UPicData
import UPicLocalization
@testable import UPicEngine

@Test func onlyDirectPurchasesCanBridgeMissingTransactions() throws {
    let start = Date(timeIntervalSince1970: 1_790_000_000)
    let direct = try #require(EntitlementPolicy.directPurchase(ownership: .purchased, environment: .production, now: start))
    #expect(EntitlementPolicy.directPurchase(ownership: .familyShared, environment: .production, now: start) == nil)
    let old = SharedCommerceSnapshot(platform: .iOS, productID: "pro", trialProductID: "trial", isPro: true,
        trialStartedAt: nil, hasActiveTrialTransaction: false, latestSeen: start, verifiedAt: start)
    let existing = try JSONDecoder().decode(SharedCommerceSnapshot.self, from: JSONEncoder().encode(old))
    #expect(EntitlementPolicy.matchingPurchase(in: existing, environment: .production) == nil)
    let fresh = SharedCommerceSnapshot(platform: .iOS, productID: "pro", trialProductID: "trial", isPro: true,
        trialStartedAt: nil, hasActiveTrialTransaction: false, latestSeen: start, verifiedAt: start, directPurchase: direct)
    #expect(EntitlementPolicy.shouldPublishSharedSnapshot(candidate: fresh, previous: existing))
    #expect(EntitlementPolicy.shouldPublishSharedSnapshot(candidate: existing, previous: fresh))
    #expect(EntitlementPolicy.matchingPurchase(in: fresh, environment: .production) == direct)
    #expect(EntitlementPolicy.matchingPurchase(in: fresh, environment: .sandbox) == nil)
    #expect(EntitlementPolicy.matchingPurchase(in: fresh, environment: nil) == nil)
}

@Test func republicationAndClockChangesCannotRenewDirectPurchase() throws {
    let start = Date(timeIntervalSince1970: 1_790_000_000)
    let direct = try #require(EntitlementPolicy.directPurchase(ownership: .purchased, environment: .production, now: start))
    let end = start.addingTimeInterval(30 * 86_400)
    let lastSecond = end.addingTimeInterval(-1)
    func published(latestSeen: Date, activeTrial: Bool = false) -> SharedCommerceSnapshot {
        SharedCommerceSnapshot(platform: .iOS, productID: "pro", trialProductID: "trial", isPro: true,
            trialStartedAt: activeTrial ? lastSecond : nil, hasActiveTrialTransaction: activeTrial,
            latestSeen: latestSeen, verifiedAt: lastSecond, directPurchase: direct)
    }
    let snapshot = published(latestSeen: lastSecond)
    let matched = try #require(EntitlementPolicy.matchingPurchase(in: snapshot, environment: .production))
    #expect(matched.isFresh(at: lastSecond, latestSeen: snapshot.latestSeen))
    #expect(!matched.isFresh(at: end, latestSeen: snapshot.latestSeen))
    #expect(snapshot.canUpload(at: lastSecond))
    #expect(!snapshot.canUpload(at: end))
    #expect(!snapshot.canUpload(at: start.addingTimeInterval(-1)))
    #expect(!published(latestSeen: end).canUpload(at: lastSecond))
    let withTrial = published(latestSeen: lastSecond, activeTrial: true)
    #expect(!withTrial.hasPro(at: end))
    #expect(withTrial.canUpload(at: end))
    #expect(!withTrial.canUpload(at: lastSecond.addingTimeInterval(86_400)))
}

@Test func legacyMacOwnershipUsesMarketingVersionBeforeFreeTransition() {
    for version in ["1", "1.0", "1.0.0", "1.4.9", "1.5.0", "1.99.999"] {
        #expect(EntitlementPolicy.grantsLegacyMacPro(originalVersion: version, environment: .production))
    }
    for version in ["0.21.1", "2", "2.0", "2.0.0", "2.0.1", "3.0", "39", "100"] {
        #expect(!EntitlementPolicy.grantsLegacyMacPro(originalVersion: version, environment: .production))
    }
}

@Test func legacyMacOwnershipRejectsMalformedOriginalVersion() {
    for version in ["", " ", " 1.4.9", "1.4.9 ", "1..4", ".1", "1.", "1.2.3.4",
                    "1.0-beta", "+1.0", "-1.0", "１.０", "1.∞", "1.9999999999999999999999999999"] {
        #expect(!EntitlementPolicy.grantsLegacyMacPro(originalVersion: version, environment: .production))
    }
}

@Test func permanentProRequiresMatchingNonconsumableWithoutRevocationOrExpiry() {
    let pro = "com.svend.uPic.ios.pro" // Existing legacy iOS Pro product; no replacement ID.
    #expect(EntitlementPolicy.grantsPermanentPro(productID: pro, expectedProductID: pro,
        productType: .nonConsumable, revocationDate: nil, expirationDate: nil))
    #expect(!EntitlementPolicy.grantsPermanentPro(productID: "unrelated.donation", expectedProductID: pro,
        productType: .nonConsumable, revocationDate: nil, expirationDate: nil))
    #expect(!EntitlementPolicy.grantsPermanentPro(productID: pro, expectedProductID: pro,
        productType: .nonConsumable, revocationDate: .now, expirationDate: nil))
    #expect(!EntitlementPolicy.grantsPermanentPro(productID: pro, expectedProductID: pro,
        productType: .nonConsumable, revocationDate: nil, expirationDate: .distantFuture))
    for type in [Product.ProductType.consumable, .autoRenewable, .nonRenewable] {
        #expect(!EntitlementPolicy.grantsPermanentPro(productID: pro, expectedProductID: pro,
            productType: type, revocationDate: nil, expirationDate: nil))
    }
}

@Test func trialExpiresExactlyAfterSevenDaysAndRoundsRemainingDayUp() {
    let start = Date(timeIntervalSince1970: 1_700_000_000)
    let end = start.addingTimeInterval(7 * 86_400)
    #expect(EntitlementPolicy.remainingTrialDays(start: nil, now: start, latestSeen: start) == 0)
    #expect(EntitlementPolicy.remainingTrialDays(start: start, now: start, latestSeen: start) == 7)
    #expect(EntitlementPolicy.remainingTrialDays(start: start, now: end.addingTimeInterval(-1), latestSeen: start) == 1)
    #expect(EntitlementPolicy.remainingTrialDays(start: start, now: end, latestSeen: start) == 0)
    #expect(EntitlementPolicy.remainingTrialDays(start: start, now: end.addingTimeInterval(1), latestSeen: start) == 0)
}

@Test func trialUsesLastSeenTimeAndNeverCrashesOnInvalidOrHugeDates() {
    let start = Date(timeIntervalSince1970: 1_700_000_000)
    let lastSeen = start.addingTimeInterval(6 * 86_400)
    #expect(EntitlementPolicy.remainingTrialDays(start: start, now: start, latestSeen: lastSeen) == 1)
    #expect(EntitlementPolicy.remainingTrialDays(start: start, now: start.addingTimeInterval(-365 * 86_400), latestSeen: start) == 7)
    #expect(EntitlementPolicy.remainingTrialDays(start: .distantFuture, now: start, latestSeen: start) == 7)
    #expect(EntitlementPolicy.remainingTrialDays(start: Date(timeIntervalSince1970: .nan), now: start, latestSeen: start) == 0)
    #expect(EntitlementPolicy.remainingTrialDays(start: start, now: Date(timeIntervalSince1970: .infinity), latestSeen: start) == 0)
    #expect(EntitlementPolicy.remainingTrialDays(start: start, now: start, latestSeen: Date(timeIntervalSince1970: .nan)) == 0)
}

@Test func trialRequiresItsOwnNonconsumableAndValidOriginalAcquisitionDate() {
    let trial = "com.svend.uPic.ios.trial7"
    let date = Date(timeIntervalSince1970: 1_700_000_000)
    #expect(EntitlementPolicy.trialPurchaseDate(productID: trial, expectedProductID: trial,
        productType: .nonConsumable, originalPurchaseDate: date) == date)
    #expect(EntitlementPolicy.trialPurchaseDate(productID: "com.svend.uPic.ios.pro", expectedProductID: trial,
        productType: .nonConsumable, originalPurchaseDate: date) == nil)
    #expect(EntitlementPolicy.trialPurchaseDate(productID: trial, expectedProductID: trial,
        productType: .autoRenewable, originalPurchaseDate: date) == nil)
    #expect(EntitlementPolicy.trialPurchaseDate(productID: trial, expectedProductID: trial,
        productType: .nonConsumable, originalPurchaseDate: Date(timeIntervalSince1970: .nan)) == nil)
}

@Test func legacyMacOwnershipCannotBeGrantedBySandboxFixedVersion() {
    for environment in [AppStore.Environment.sandbox, .xcode, .init(rawValue: "Unknown")] {
        #expect(!EntitlementPolicy.grantsLegacyMacPro(originalVersion: "1.0", environment: environment))
    }
    #expect(EntitlementPolicy.grantsLegacyMacPro(originalVersion: "1.0", environment: .production))
}

@Test func sharedSnapshotPolicySkipsFreshIdenticalSnapshotsAndRepublishesOnChangesOrExpiry() {
    let base = Date(timeIntervalSince1970: 1_700_000_000)
    func makeSnapshot(isPro: Bool = true, trialStartedAt: Date? = nil,
                      hasActiveTrial: Bool = false, verifiedAt: Date, latestSeen: Date? = nil) -> SharedCommerceSnapshot {
        SharedCommerceSnapshot(
            platform: .macOS,
            productID: "com.svend.uPic.macos.pro",
            trialProductID: "com.svend.uPic.macos.trial7",
            isPro: isPro,
            trialStartedAt: trialStartedAt,
            hasActiveTrialTransaction: hasActiveTrial,
            latestSeen: latestSeen ?? verifiedAt,
            verifiedAt: verifiedAt
        )
    }

    let first = makeSnapshot(verifiedAt: base)
    #expect(EntitlementPolicy.shouldPublishSharedSnapshot(candidate: first, previous: nil))

    // Identical state within 1 hour skips redundant Keychain write.
    let sameSoon = makeSnapshot(verifiedAt: base.addingTimeInterval(59 * 60))
    #expect(!EntitlementPolicy.shouldPublishSharedSnapshot(candidate: sameSoon, previous: first))

    // At or past 1 hour threshold, republishes to keep extension snapshot fresh.
    let sameStale = makeSnapshot(verifiedAt: base.addingTimeInterval(60 * 60))
    #expect(EntitlementPolicy.shouldPublishSharedSnapshot(candidate: sameStale, previous: first))

    // Any entitlement state change (e.g. refund or trial start) publishes immediately.
    let revoked = makeSnapshot(isPro: false, verifiedAt: base.addingTimeInterval(5))
    #expect(EntitlementPolicy.shouldPublishSharedSnapshot(candidate: revoked, previous: first))

    let trialAdded = makeSnapshot(isPro: true, trialStartedAt: base, hasActiveTrial: true, verifiedAt: base.addingTimeInterval(5))
    #expect(EntitlementPolicy.shouldPublishSharedSnapshot(candidate: trialAdded, previous: first))

    // Clock rollback forces republish.
    let rollback = makeSnapshot(verifiedAt: base.addingTimeInterval(-10))
    #expect(EntitlementPolicy.shouldPublishSharedSnapshot(candidate: rollback, previous: first))
}

@Test @MainActor func entitlementsSkipsRedundantKeychainWritesAndDeduplicatesCooldownRefreshes() async {
    let vault = CredentialVault(synchronizable: false, service: "test.entitlements.\(UUID())")
    let productID = "com.svend.uPic.macos.pro"
    let trialID = "com.svend.uPic.macos.trial7"
    var stored: SharedCommerceSnapshot?
    var publishCount = 0
    var failNextPublish = false
    var scanCount = 0

    let entitlements = Entitlements(
        vault: vault,
        productID: productID,
        trialProductID: trialID,
        source: .appStore,
        publishSnapshot: { snapshot in
            if failNextPublish {
                failNextPublish = false
                throw SharedCommerceError.keychain(-25308)
            }
            publishCount += 1
            stored = snapshot
        },
        loadSnapshot: { _ in stored },
        scanOverride: {
            scanCount += 1
            return true
        }
    )

    let t0 = Date(timeIntervalSince1970: 1_700_000_000)
    // First publish writes to Keychain.
    entitlements.publishSharedSnapshot(now: t0)
    #expect(publishCount == 1)

    // Back-to-back identical publish within 1 hour skips Keychain write.
    entitlements.publishSharedSnapshot(now: t0.addingTimeInterval(15 * 60))
    #expect(publishCount == 1)

    // Cold-start instance reading an already-fresh identical snapshot skips write too.
    let secondInstance = Entitlements(
        vault: vault,
        productID: productID,
        trialProductID: trialID,
        source: .appStore,
        publishSnapshot: { snapshot in
            publishCount += 1
            stored = snapshot
        },
        loadSnapshot: { _ in stored },
        scanOverride: { true }
    )
    secondInstance.publishSharedSnapshot(now: t0.addingTimeInterval(20 * 60))
    #expect(publishCount == 1)

    // Failed publish does not suppress the subsequent retry.
    failNextPublish = true
    entitlements.publishSharedSnapshot(now: t0.addingTimeInterval(65 * 60))
    #expect(publishCount == 1)
    entitlements.publishSharedSnapshot(now: t0.addingTimeInterval(66 * 60))
    #expect(publishCount == 2)

    // Cooldown skips back-to-back non-forced StoreKit scans; forced refresh always scans.
    await entitlements.refreshIfNeeded(cooldown: 30)
    #expect(scanCount == 1)
    await entitlements.refreshIfNeeded(cooldown: 30)
    #expect(scanCount == 1)
    await entitlements.refresh()
    #expect(scanCount == 2)
    await entitlements.performRefresh(appTransaction: nil, force: false, cooldown: 30,
                                      now: ContinuousClock.now.advanced(by: .seconds(31)))
    #expect(scanCount == 3)
}

@Test @MainActor func entitlementMessageClearsOnDismissalAndVerifiedProUnlock() async {
    let vault = CredentialVault(synchronizable: false, service: "test.entitlements.\(UUID())")
    var verified: SharedCommerceSnapshot?
    let entitlements = Entitlements(
        vault: vault, productID: "test.pro", trialProductID: "test.trial", source: .sharedSnapshot,
        publishSnapshot: nil,
        loadSnapshot: { _ in
            guard let verified else { throw SharedCommerceError.keychain(-25308) }
            return verified
        },
        scanOverride: nil
    )
    await entitlements.refresh()
    #expect(entitlements.message != nil)
    entitlements.clearMessage()
    #expect(entitlements.message == nil)
    #expect(!entitlements.isPro)

    await entitlements.refresh()
    #expect(entitlements.message != nil)
    verified = SharedCommerceSnapshot(
        platform: .macOS, productID: "test.pro", trialProductID: "test.trial", isPro: true,
        trialStartedAt: nil, hasActiveTrialTransaction: false, latestSeen: .now, verifiedAt: .now
    )
    await entitlements.refresh()
    #expect(entitlements.isPro)
    #expect(entitlements.message == nil)
}

@Test @MainActor func shareAccessMessagesDistinguishPurchaseExpiryFromTrialAndFirstUse() async {
    let now = Date.now
    let expired = now.addingTimeInterval(-SharedCommerceSnapshot.permanentFreshness)
    let direct = SharedCommerceSnapshot.DirectPurchase(verifiedAt: expired, environment: AppStore.Environment.production.rawValue)
    let update = L10n.tr("请打开 uPic 更新购买状态，然后重新分享。")
    var snapshot: SharedCommerceSnapshot?
    var rejectedStale = false
    let reader = Entitlements(vault: CredentialVault(service: "test.share-messages"), productID: "p",
        trialProductID: "t", source: .sharedSnapshot, publishSnapshot: nil, loadSnapshot: { _ in
            if rejectedStale { throw SharedCommerceError.staleSnapshot }
            return snapshot
        }, scanOverride: nil)
    await reader.refresh()
    #expect(reader.shareAccessInstruction == L10n.tr("请先在 uPic 中开始免费体验或恢复购买，然后重新分享。"))
    rejectedStale = true
    await reader.refresh()
    #expect(!reader.canUpload)
    #expect(reader.message == update)
    rejectedStale = false
    snapshot = SharedCommerceSnapshot(platform: .iOS, productID: "p", trialProductID: "t", isPro: true,
        trialStartedAt: nil, hasActiveTrialTransaction: false, latestSeen: now, verifiedAt: expired)
    await reader.refresh()
    #expect(!reader.canUpload)
    #expect(reader.message == update)
    snapshot = SharedCommerceSnapshot(platform: .iOS, productID: "p", trialProductID: "t", isPro: true,
        trialStartedAt: nil, hasActiveTrialTransaction: false, latestSeen: now, verifiedAt: now, directPurchase: direct)
    await reader.refresh()
    #expect(!reader.isPro)
    #expect(!reader.canUpload)
    #expect(reader.shareAccessInstruction == update)
    #expect(reader.message == update)
    snapshot = SharedCommerceSnapshot(platform: .iOS, productID: "p", trialProductID: "t", isPro: false,
        trialStartedAt: expired, hasActiveTrialTransaction: true, latestSeen: now, verifiedAt: now)
    await reader.refresh()
    #expect(!reader.canUpload)
    #expect(reader.message == L10n.tr("免费体验已结束。请打开 uPic 购买 Pro 或恢复购买，然后重新分享。"))
    snapshot = SharedCommerceSnapshot(platform: .iOS, productID: "p", trialProductID: "t", isPro: false,
        trialStartedAt: now, hasActiveTrialTransaction: true, latestSeen: now, verifiedAt: now)
    await reader.refresh()
    #expect(reader.canUpload)
    #expect(reader.message == nil)
}
