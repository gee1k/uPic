import Foundation
import StoreKit
import Testing
@testable import UPicEngine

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
