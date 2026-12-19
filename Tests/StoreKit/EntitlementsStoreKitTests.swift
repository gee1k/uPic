import XCTest
import StoreKit
import StoreKitTest
import UPicData
@testable import UPicEngine

// StoreKitTest owns one process-wide environment. Run this target serially.
final class EntitlementsStoreKitTests: XCTestCase {
    private let productID = LocalStoreKitFixture.productID
    private let trialProductID = LocalStoreKitFixture.trialProductID
    private let fixtureName = "uPic Pro TEST FIXTURE"
    private let fixturePrice = Decimal(string: "0.01")!

    private func recordFixtureDiagnostics(_ message: String) {
        let attachment = XCTAttachment(string: message)
        attachment.name = "StoreKit fixture preflight"
        attachment.lifetime = .keepAlways
        add(attachment)
        // Only public product metadata and local test counts are included.
        // No accounts, receipts, transactions, or signing material are logged.
        print("[UPicStoreKitFixture] \(message)")
    }

    private func rejectFixture(_ message: String, code: Int) -> NSError {
        NSError(domain: "UPicStoreKitFixtureNotActive", code: code,
                userInfo: [NSLocalizedDescriptionKey: message])
    }

    private func validateFixtureProduct(_ product: Product, phase: String) throws {
        let metadata = "phase=\(phase), id=\(product.id), type=\(product.type), price=\(product.price), name=\(String(reflecting: product.displayName))"
        recordFixtureDiagnostics(metadata)
        var failed: [String] = []
        if product.id != productID { failed.append("product ID differs from the fixture") }
        if product.type != .nonConsumable { failed.append("product type is not non-consumable") }
        if product.price != fixturePrice { failed.append("price differs from fixture 0.01") }
        if product.displayName != fixtureName { failed.append("display name differs from fixture name") }
        guard failed.isEmpty else {
            throw rejectFixture(failed.joined(separator: "; ") + ". " + metadata, code: 2)
        }
    }

    @MainActor private func makeSession() async throws -> SKTestSession {
        let fixture = try await LocalStoreKitFixture()
        recordFixtureDiagnostics("Strict local preflight accepted both non-consumables; permanent price=0.01, trial price=0")
        // Registered first, therefore executed last. Every adapter observer
        // must be cancelled and drained before resetting the global test store.
        addTeardownBlock { @MainActor in fixture.reset() }
        return fixture.session
    }

    // macOS StoreKitTest can accept control-plane changes without notifying
    // the application. Flush the local test store, never the entitlement model.
    // The adapter still has to receive and process Transaction.updates itself.
    @MainActor private func publishFixtureChanges() async throws {
        #if os(macOS)
        try await AppStore.sync()
        #endif
    }

    @MainActor func testOnlyPreflightVerifiesLocalFixtureWithoutPurchasing() async throws {
        let session = try await makeSession()
        XCTAssertTrue(session.allTransactions().isEmpty)
    }

    @MainActor private func makeEntitlements(vault: CredentialVault? = nil,
                                            source: Entitlements.Source = .appStore) -> Entitlements {
        let vault = vault ?? CredentialVault(synchronizable: false,
            service: "com.svend.uPic.storekit-fixture.\(UUID().uuidString)")
        let entitlement = Entitlements(vault: vault, productID: productID, trialProductID: trialProductID, source: source)
        addTeardownBlock { @MainActor in await entitlement.stopObservingTransactions() }
        return entitlement
    }

    @MainActor private func sharedVault() throws -> CredentialVault {
        let accessGroup = try XCTUnwrap(Bundle.main.object(forInfoDictionaryKey: "UPicKeychainGroup") as? String)
        XCTAssertTrue(accessGroup.hasSuffix("com.svend.uPic.shared"))
        XCTAssertFalse(accessGroup.contains("$("), "The signed host must resolve its Keychain access group")
        let vault = CredentialVault(accessGroup: accessGroup, synchronizable: false,
            service: "com.svend.uPic.storekit-fixture.shared.\(UUID().uuidString)")
        #if os(macOS)
        let platform = SharedCommerceSnapshot.Platform.macOS
        #else
        let platform = SharedCommerceSnapshot.Platform.iOS
        #endif
        let store = SharedCommerceStore(vault: vault, platform: platform,
            productID: productID, trialProductID: trialProductID, role: .publisher)
        addTeardownBlock { try store.clear() }
        return vault
    }

    @MainActor func testShareReaderRequiresPublishedVerifiedTransactionAndCannotAcquireProducts() async throws {
        let session = try await makeSession()
        let vault = try sharedVault()
        let reader = makeEntitlements(vault: vault, source: .sharedSnapshot)
        await reader.refresh()
        await reader.startTrial(); await reader.loadProducts(); await reader.purchase(); await reader.restore()
        XCTAssertTrue(reader.isExtensionReader)
        XCTAssertFalse(reader.canUpload)
        XCTAssertTrue(reader.products.isEmpty)
        XCTAssertTrue(session.allTransactions().isEmpty, "An extension must not invoke an Apple purchase")

        let main = makeEntitlements(vault: vault)
        await main.startTrial()
        XCTAssertTrue(main.canUpload, main.message ?? "Verified main-app trial failed")
        await reader.refresh()
        XCTAssertTrue(reader.canUpload)
        XCTAssertFalse(reader.isPro)
        XCTAssertEqual(reader.trialStartedAt, main.trialStartedAt)
        XCTAssertEqual(reader.remainingDays, 7)
        await reader.startTrial(); await reader.purchase(); await reader.restore()
        XCTAssertEqual(session.allTransactions().count, 1, "Reader actions must never create another transaction")
        let trial = try XCTUnwrap(session.allTransactions().first)
        try session.refundTransaction(identifier: trial.identifier)
        try await publishFixtureChanges()
        let deadline = ContinuousClock.now.advanced(by: .seconds(10))
        var revoked = false
        while !revoked && ContinuousClock.now < deadline {
            if case .verified(let transaction) = await Transaction.latest(for: trialProductID) {
                revoked = transaction.revocationDate != nil
            }
            if !revoked { try await Task.sleep(for: .milliseconds(20)) }
        }
        XCTAssertTrue(revoked)
        await main.refresh()
        await reader.refresh()
        XCTAssertFalse(reader.canUpload, "A main-app revocation must replace the shared authorization")
        XCTAssertNotNil(reader.trialStartedAt, "A refund cannot make the reader advertise a new trial")
    }

    @MainActor func testShareReaderPreservesAnExpiredAppleTrialInsteadOfStartingAnother() async throws {
        let session = try await makeSession()
        _ = try await session.buyProduct(identifier: trialProductID,
            options: [.purchaseDate(Date.now.addingTimeInterval(-8 * 86_400))])
        try await waitForVerifiedOwnership(trialProductID)
        let vault = try sharedVault()
        let main = makeEntitlements(vault: vault)
        await main.refresh()
        let reader = makeEntitlements(vault: vault, source: .sharedSnapshot)
        await reader.refresh()
        XCTAssertEqual(reader.trialStartedAt, main.trialStartedAt)
        XCTAssertNotNil(reader.trialStartedAt)
        XCTAssertEqual(reader.remainingDays, 0)
        XCTAssertFalse(reader.canUpload)
        await reader.startTrial()
        XCTAssertFalse(reader.canUpload)
        XCTAssertEqual(session.allTransactions().count, 1)
    }

    @MainActor func testPermanentPurchaseUnlocksWithoutStartingTrial() async throws {
        _ = try await makeSession()
        let entitlements = makeEntitlements()
        await entitlements.refresh()
        XCTAssertFalse(entitlements.isPro)
        XCTAssertFalse(entitlements.canUpload)
        await entitlements.loadProducts()
        let product = try XCTUnwrap(entitlements.proProduct)
        XCTAssertEqual(product.id, productID)
        XCTAssertEqual(product.type, .nonConsumable)
        // Abort before purchase if StoreKitTest did not take over the host App.
        // SKTestSession can log setup failures without throwing from init.
        try validateFixtureProduct(product, phase: "Entitlements immediately before purchase")
        await entitlements.purchase()
        XCTAssertTrue(entitlements.isPro, entitlements.message ?? "Purchase did not unlock Pro")
        XCTAssertTrue(entitlements.canUpload)
        XCTAssertNil(entitlements.trialStartedAt)
        XCTAssertFalse(entitlements.busy)
        let verified = try await verifiedEntitlement()
        XCTAssertEqual(verified.environment, .xcode)
        XCTAssertNil(verified.expirationDate)
    }

    @MainActor func testRestoreLoadsExistingPermanentPurchaseIntoFreshEntitlements() async throws {
        let session = try await makeSession()
        let purchased = try await session.buyProduct(identifier: productID)
        XCTAssertEqual(purchased.environment, .xcode)
        let fresh = makeEntitlements()
        XCTAssertFalse(fresh.isPro)
        await fresh.restore()
        XCTAssertTrue(fresh.isPro, fresh.message ?? "Restore did not find the fixture purchase")
        XCTAssertTrue(fresh.canUpload)
        XCTAssertNil(fresh.trialStartedAt)
        XCTAssertFalse(fresh.busy)
        let restored = try await verifiedEntitlement()
        XCTAssertEqual(restored.originalID, purchased.originalID)
    }

    @MainActor func testMissingPurchaseAfterVerifiedProOnSameDevice() async throws {
        let session = try await makeSession()
        let vault = try sharedVault()
        _ = try await session.buyProduct(identifier: productID)
        try await publishFixtureChanges()
        try await waitForVerifiedOwnership(productID)
        let main = makeEntitlements(vault: vault)
        await main.refresh()
        XCTAssertTrue(main.isPro)
        let reader = makeEntitlements(vault: vault, source: .sharedSnapshot)
        await reader.refresh()
        XCTAssertTrue(reader.canUpload)
        await main.stopObservingTransactions()

        // Model an empty StoreKit history after switching Media & Purchases.
        // This removes only local test data and does not simulate a refund.
        session.clearTransactions()
        try await publishFixtureChanges()
        XCTAssertTrue(session.allTransactions().isEmpty)
        let fresh = makeEntitlements(vault: vault)
        await fresh.refresh()
        XCTAssertTrue(fresh.isPro, "A missing record should not immediately discard a verified purchase")
        let deadline = try XCTUnwrap(fresh.purchaseGraceEnd)
        await fresh.restore()
        XCTAssertNotNil(fresh.message, "Missing transactions must not be reported as a successful restore")
        XCTAssertEqual(fresh.purchaseGraceEnd, deadline)
        let reopened = makeEntitlements(vault: vault)
        await reopened.refresh()
        XCTAssertEqual(reopened.purchaseGraceEnd, deadline)
        await reader.refresh()
        XCTAssertTrue(reader.canUpload)
        let unrelated = makeEntitlements()
        await unrelated.refresh()
        XCTAssertFalse(unrelated.canUpload)

        _ = try await session.buyProduct(identifier: productID)
        await fresh.restore()
        XCTAssertTrue(fresh.isPro)
        XCTAssertNil(fresh.purchaseGraceEnd)
        XCTAssertNil(fresh.message)
    }

    @MainActor func testTemporaryAppTransactionFailurePreservesOriginalDeviceDeadline() async throws {
        let session = try await makeSession()
        let vault = try sharedVault()
        _ = try await session.buyProduct(identifier: productID)
        try await publishFixtureChanges()
        try await waitForVerifiedOwnership(productID)
        let owner = makeEntitlements(vault: vault)
        await owner.refresh()
        XCTAssertTrue(owner.isPro)
        await owner.stopObservingTransactions()
        session.clearTransactions()
        try await publishFixtureChanges()
        let first = makeEntitlements(vault: vault)
        await first.refresh()
        let deadline = try XCTUnwrap(first.purchaseGraceEnd)
        await first.stopObservingTransactions()

        let reader = makeEntitlements(vault: vault, source: .sharedSnapshot)
        var attempts = 0
        func openApp() -> Entitlements {
            let app = Entitlements(vault: vault, productID: productID, trialProductID: trialProductID,
                publishSnapshot: nil, loadSnapshot: nil, scanOverride: nil, appTransactionProvider: {
                    attempts += 1
                    if attempts <= 2 { throw URLError(.notConnectedToInternet) }
                    return try await AppTransaction.shared
                })
            addTeardownBlock { @MainActor in await app.stopObservingTransactions() }
            return app
        }
        let offline = openApp()
        await offline.refresh()
        XCTAssertFalse(offline.isPro)
        XCTAssertNotNil(offline.purchaseNotice)
        await reader.refresh()
        XCTAssertFalse(reader.canUpload)
        XCTAssertEqual(reader.message, "请打开 uPic 更新购买状态，然后重新分享。")
        await offline.stopObservingTransactions()

        let reopened = openApp()
        await reopened.refresh()
        XCTAssertFalse(reopened.canUpload)
        await reopened.refreshIfNeeded(cooldown: 3_600)
        XCTAssertEqual(attempts, 3, "A temporary error cannot suppress the next foreground check")
        XCTAssertEqual(reopened.purchaseGraceEnd, deadline)
        XCTAssertTrue(reopened.canUpload)
        XCTAssertNil(reopened.purchaseNotice)
        await reader.refresh()
        XCTAssertTrue(reader.canUpload)
        XCTAssertNil(reader.message)
    }

    @MainActor func testExpiredPurchaseUnderFreshSnapshotStaysExpiredAfterMainAppCheck() async throws {
        _ = try await makeSession()
        let vault = try sharedVault()
        #if os(macOS)
        let platform = SharedCommerceSnapshot.Platform.macOS
        #else
        let platform = SharedCommerceSnapshot.Platform.iOS
        #endif
        let store = SharedCommerceStore(vault: vault, platform: platform,
            productID: productID, trialProductID: trialProductID, role: .publisher)
        let now = Date.now
        let verified = now.addingTimeInterval(-SharedCommerceSnapshot.permanentFreshness)
        try store.publish(.init(platform: platform, productID: productID, trialProductID: trialProductID,
            isPro: true, trialStartedAt: nil, hasActiveTrialTransaction: false, latestSeen: now, verifiedAt: now,
            directPurchase: .init(verifiedAt: verified, environment: AppStore.Environment.xcode.rawValue)))
        let reader = makeEntitlements(vault: vault, source: .sharedSnapshot)
        for _ in 0..<2 {
            await reader.refresh()
            XCTAssertFalse(reader.canUpload)
            XCTAssertEqual(reader.message, "请打开 uPic 更新购买状态，然后重新分享。")
            let app = makeEntitlements(vault: vault)
            await app.refresh()
            XCTAssertFalse(app.isPro)
            XCTAssertNil(app.purchaseGraceEnd)
            XCTAssertEqual(app.purchaseNotice, "请在“媒体与购买项目”中登录购买 Pro 时使用的 Apple 账户，然后恢复购买。")
            XCTAssertEqual(try store.load()?.directPurchase?.verifiedAt, verified)
            await app.stopObservingTransactions()
        }
    }

    @MainActor func testRefundWhileClosedInvalidatesDeviceAndShareEvenAfterHistoryDisappears() async throws {
        let session = try await makeSession()
        let vault = try sharedVault()
        _ = try await session.buyProduct(identifier: productID)
        try await publishFixtureChanges()
        try await waitForVerifiedOwnership(productID)
        let main = makeEntitlements(vault: vault)
        await main.refresh()
        XCTAssertTrue(main.isPro)
        await main.stopObservingTransactions()
        let transaction = try XCTUnwrap(session.allTransactions().first { $0.productIdentifier == productID })
        try session.refundTransaction(identifier: transaction.identifier)
        try await AppStore.sync()
        let fresh = makeEntitlements(vault: vault)
        await fresh.refresh()
        XCTAssertFalse(fresh.canUpload)
        let reader = makeEntitlements(vault: vault, source: .sharedSnapshot)
        await reader.refresh()
        XCTAssertFalse(reader.canUpload)
        session.clearTransactions()
        try await publishFixtureChanges()
        await fresh.refresh()
        XCTAssertFalse(fresh.isPro)
    }

    @MainActor func testMissingTrialHasNoPurchaseGrace() async throws {
        let session = try await makeSession()
        let vault = try sharedVault()
        let main = makeEntitlements(vault: vault)
        await main.startTrial()
        XCTAssertTrue(main.canUpload)
        await main.stopObservingTransactions()
        session.clearTransactions()
        try await publishFixtureChanges()
        let fresh = makeEntitlements(vault: vault)
        await fresh.refresh()
        XCTAssertNil(fresh.purchaseGraceEnd)
        XCTAssertFalse(fresh.canUpload)
        let reader = makeEntitlements(vault: vault, source: .sharedSnapshot)
        await reader.refresh()
        XCTAssertFalse(reader.canUpload)
    }

    @MainActor func testRefundRevokesPurchaseAndRestoreDoesNotRegrantIt() async throws {
        let session = try await makeSession()
        let vault = try sharedVault()
        _ = try await session.buyProduct(identifier: productID)
        try await publishFixtureChanges()
        try await waitForVerifiedOwnership(productID)
        let entitlements = makeEntitlements(vault: vault)
        await entitlements.refresh()
        XCTAssertTrue(entitlements.isPro)
        let transaction = try XCTUnwrap(session.allTransactions().first { $0.productIdentifier == productID })
        try session.refundTransaction(identifier: transaction.identifier)
        try await publishFixtureChanges()
        // Observe the production Transaction.updates listener; do not refresh here.
        let clock = ContinuousClock()
        let deadline = clock.now.advanced(by: .seconds(10))
        while entitlements.isPro && clock.now < deadline { try await Task.sleep(for: .milliseconds(50)) }
        XCTAssertFalse(entitlements.isPro, "Refund was not reflected through Transaction.updates")
        XCTAssertFalse(entitlements.canUpload)
        let reader = makeEntitlements(vault: vault, source: .sharedSnapshot)
        await reader.refresh()
        XCTAssertFalse(reader.canUpload)
        let fresh = makeEntitlements(vault: vault)
        await fresh.restore()
        XCTAssertFalse(fresh.isPro)
        XCTAssertFalse(fresh.canUpload)
        XCTAssertEqual(fresh.message, "请在“媒体与购买项目”中登录购买 Pro 时使用的 Apple 账户，然后恢复购买。")
    }

    @MainActor func testFreeTrialRequiresAnAppleTransactionAndRestoresOriginalStart() async throws {
        let session = try await makeSession()
        let entitlement = makeEntitlements()
        await entitlement.refresh()
        XCTAssertFalse(entitlement.canUpload)
        XCTAssertNil(entitlement.trialStartedAt)
        await entitlement.loadProducts()
        XCTAssertEqual(entitlement.trialProduct?.price, 0)
        await entitlement.startTrial()
        XCTAssertFalse(entitlement.isPro)
        XCTAssertTrue(entitlement.canUpload, entitlement.message ?? "Trial not granted")
        XCTAssertEqual(entitlement.remainingDays, 7)
        let transaction = try await verifiedTrial()
        XCTAssertEqual(transaction.environment, .xcode)
        XCTAssertEqual(entitlement.trialStartedAt, transaction.originalPurchaseDate)
        let restored = makeEntitlements()
        await restored.restore()
        XCTAssertFalse(restored.isPro)
        XCTAssertTrue(restored.canUpload)
        XCTAssertEqual(restored.trialStartedAt, entitlement.trialStartedAt)
        XCTAssertNil(restored.message)
        await restored.startTrial()
        XCTAssertEqual(restored.trialStartedAt, entitlement.trialStartedAt)
        XCTAssertEqual(session.allTransactions().filter { $0.productIdentifier == trialProductID }.count, 1)
    }

    @MainActor func testExpiredTrialRestoresWithoutRestartAndCanUpgradeToPermanentPro() async throws {
        let session = try await makeSession()
        let start = Date.now.addingTimeInterval(-8 * 86_400)
        _ = try await session.buyProduct(identifier: trialProductID, options: [.purchaseDate(start)])
        let entitlement = makeEntitlements()
        await entitlement.refresh()
        XCTAssertNotNil(entitlement.trialStartedAt)
        XCTAssertFalse(entitlement.canUpload)
        XCTAssertEqual(entitlement.remainingDays, 0)
        let originalStart = entitlement.trialStartedAt
        await entitlement.startTrial()
        XCTAssertEqual(entitlement.trialStartedAt, originalStart)
        XCTAssertFalse(entitlement.canUpload)
        await entitlement.restore()
        XCTAssertEqual(entitlement.trialStartedAt, originalStart)
        XCTAssertFalse(entitlement.canUpload)
        XCTAssertEqual(entitlement.message, "体验已结束，恢复购买不会重新开始体验。")
        await entitlement.purchase()
        XCTAssertTrue(entitlement.isPro, entitlement.message ?? "Upgrade did not unlock Pro")
        XCTAssertTrue(entitlement.canUpload)
        XCTAssertEqual(entitlement.trialStartedAt, originalStart)
    }

    @MainActor func testRevokedTrialDisablesUploadAndCannotBeStartedAgain() async throws {
        let session = try await makeSession()
        _ = try await session.buyProduct(identifier: trialProductID)
        try await publishFixtureChanges()
        try await waitForVerifiedOwnership(trialProductID)
        let entitlement = makeEntitlements()
        await entitlement.refresh()
        XCTAssertTrue(entitlement.canUpload)
        let start = entitlement.trialStartedAt
        let transaction = try XCTUnwrap(session.allTransactions().first { $0.productIdentifier == trialProductID })
        try session.refundTransaction(identifier: transaction.identifier)
        try await publishFixtureChanges()
        let deadline = ContinuousClock.now.advanced(by: .seconds(10))
        while entitlement.canUpload && ContinuousClock.now < deadline { try await Task.sleep(for: .milliseconds(50)) }
        XCTAssertFalse(entitlement.canUpload, "Trial refund must propagate through Transaction.updates")
        await entitlement.startTrial()
        XCTAssertEqual(entitlement.trialStartedAt, start)
        XCTAssertFalse(entitlement.canUpload)
        let fresh = makeEntitlements()
        await fresh.restore()
        XCTAssertEqual(fresh.trialStartedAt, start)
        XCTAssertFalse(fresh.canUpload)
    }

    @MainActor func testPendingTrialGrantsNothingUntilAppleApproves() async throws {
        let session = try await makeSession()
        session.askToBuyEnabled = true
        let entitlement = makeEntitlements()
        await entitlement.refresh()
        await entitlement.startTrial()
        XCTAssertFalse(entitlement.canUpload)
        XCTAssertNil(entitlement.trialStartedAt)
        XCTAssertFalse(entitlement.busy)
        let transaction = try XCTUnwrap(session.allTransactions().first { $0.productIdentifier == trialProductID })
        try session.approveAskToBuyTransaction(identifier: transaction.identifier)
        try await publishFixtureChanges()
        let deadline = ContinuousClock.now.advanced(by: .seconds(10))
        while !entitlement.canUpload && ContinuousClock.now < deadline { try await Task.sleep(for: .milliseconds(50)) }
        XCTAssertTrue(entitlement.canUpload, "Approved transaction must update the trial through Transaction.updates")
        XCTAssertEqual(entitlement.remainingDays, 7)
        XCTAssertFalse(entitlement.isPro)
    }

    @MainActor func testStoppingOneObserverKeepsAnotherConnectedWithoutReplayingOwnership() async throws {
        let session = try await makeSession()
        session.askToBuyEnabled = true
        let stopped = makeEntitlements()
        let active = makeEntitlements()
        await stopped.refresh()
        await active.refresh()
        await stopped.stopObservingTransactions()

        await active.startTrial()
        XCTAssertFalse(active.canUpload)
        let pending = try XCTUnwrap(session.allTransactions().first { $0.productIdentifier == trialProductID })
        try session.approveAskToBuyTransaction(identifier: pending.identifier)
        try await publishFixtureChanges()
        let approvalDeadline = ContinuousClock.now.advanced(by: .seconds(10))
        while !active.canUpload && ContinuousClock.now < approvalDeadline {
            try await Task.sleep(for: .milliseconds(20))
        }
        XCTAssertTrue(active.canUpload, "Stopping another model must not disconnect the process observer")
        XCTAssertFalse(stopped.canUpload, "A stopped subscriber must not receive ownership events")

        let fresh = makeEntitlements()
        fresh.startObservingTransactions()
        XCTAssertFalse(fresh.canUpload, "The hub must not replay cached ownership into a new subscriber")
        await fresh.refresh()
        XCTAssertTrue(fresh.canUpload, "A new subscriber obtains current ownership from Apple's verified snapshot")

        try session.refundTransaction(identifier: pending.identifier)
        try await publishFixtureChanges()
        let refundDeadline = ContinuousClock.now.advanced(by: .seconds(10))
        while (active.canUpload || fresh.canUpload) && ContinuousClock.now < refundDeadline {
            try await Task.sleep(for: .milliseconds(20))
        }
        XCTAssertFalse(active.canUpload, "Revocation must reach the original active subscriber")
        XCTAssertFalse(fresh.canUpload, "Revocation must reach every active subscriber before completion")
        XCTAssertFalse(stopped.canUpload)
    }

    @MainActor func testCancelledTrialDoesNotGrantAccessAndCanBeRetried() async throws {
        let session = try await makeSession()
        try await session.setSimulatedError(.generic(.userCancelled), forAPI: .purchase)
        let entitlement = makeEntitlements()
        await entitlement.startTrial()
        XCTAssertFalse(entitlement.canUpload)
        XCTAssertNil(entitlement.trialStartedAt)
        XCTAssertFalse(entitlement.busy)
        try await session.setSimulatedError(nil, forAPI: .purchase)
        await entitlement.startTrial()
        XCTAssertTrue(entitlement.canUpload, entitlement.message ?? "Cancelled trial could not be retried")
    }

    @MainActor func testPermanentRefundRetainsAnIndependentActiveTrial() async throws {
        let session = try await makeSession()
        let entitlement = makeEntitlements()
        await entitlement.startTrial()
        let originalStart = try XCTUnwrap(entitlement.trialStartedAt)
        // StoreKitTest control calls can precede delivery to the app's update
        // channel. A pending Pro approval establishes observed listener
        // delivery before the immediate refund.
        // Direct Pro purchase is independently covered above.
        session.askToBuyEnabled = true
        await entitlement.purchase()
        XCTAssertFalse(entitlement.isPro)
        let pending = try XCTUnwrap(session.allTransactions().first { $0.productIdentifier == productID })
        try session.approveAskToBuyTransaction(identifier: pending.identifier)
        try await publishFixtureChanges()
        let approvalDeadline = ContinuousClock.now.advanced(by: .seconds(10))
        while !entitlement.isPro && ContinuousClock.now < approvalDeadline { try await Task.sleep(for: .milliseconds(20)) }
        XCTAssertTrue(entitlement.isPro)
        try await waitForVerifiedOwnership(productID)
        let permanent = try XCTUnwrap(session.allTransactions().first { $0.productIdentifier == productID })
        try session.refundTransaction(identifier: permanent.identifier)
        try await publishFixtureChanges()
        let storeDeadline = ContinuousClock.now.advanced(by: .seconds(10))
        var storeRevoked = false
        while !storeRevoked && ContinuousClock.now < storeDeadline {
            if case .verified(let latest) = await Transaction.latest(for: productID) {
                storeRevoked = latest.revocationDate != nil
            }
            if !storeRevoked { try await Task.sleep(for: .milliseconds(20)) }
        }
        XCTAssertTrue(storeRevoked, "Local store must publish the permanent refund")
        let deadline = ContinuousClock.now.advanced(by: .seconds(10))
        while entitlement.isPro && ContinuousClock.now < deadline { try await Task.sleep(for: .milliseconds(20)) }
        XCTAssertFalse(entitlement.isPro, "Refund must arrive through the already-observed Transaction.updates channel")
        XCTAssertTrue(entitlement.canUpload, "Refunding Pro must not revoke a separately valid trial")
        XCTAssertEqual(entitlement.trialStartedAt, originalStart)
        XCTAssertEqual(entitlement.remainingDays, 7)
    }

    @MainActor func testTrialRefundRetainsAnIndependentPermanentPurchase() async throws {
        let session = try await makeSession()
        let entitlement = makeEntitlements()
        await entitlement.startTrial()
        await entitlement.purchase()
        XCTAssertTrue(entitlement.isPro)
        try await waitForVerifiedOwnership(trialProductID)
        try await waitForVerifiedOwnership(productID)
        let trial = try XCTUnwrap(session.allTransactions().first { $0.productIdentifier == trialProductID })
        try session.refundTransaction(identifier: trial.identifier)
        try await publishFixtureChanges()
        let deadline = ContinuousClock.now.advanced(by: .seconds(10))
        while entitlement.remainingDays != 0 && ContinuousClock.now < deadline { try await Task.sleep(for: .milliseconds(20)) }
        XCTAssertEqual(entitlement.remainingDays, 0)
        XCTAssertNotNil(entitlement.trialStartedAt, "Revocation must not erase the original trial acquisition")
        XCTAssertTrue(entitlement.isPro)
        XCTAssertTrue(entitlement.canUpload, "Refunding a trial must not revoke a separately valid Pro purchase")
    }

    @MainActor func testConcurrentRefreshesReturnCommittedRefundState() async throws {
        let session = try await makeSession()
        _ = try await session.buyProduct(identifier: productID)
        try await publishFixtureChanges()
        try await waitForVerifiedOwnership(productID)
        let entitlement = makeEntitlements()
        await entitlement.refresh()
        XCTAssertTrue(entitlement.isPro)
        let transaction = try XCTUnwrap(session.allTransactions().first { $0.productIdentifier == productID })
        try session.refundTransaction(identifier: transaction.identifier)
        try await publishFixtureChanges()
        // StoreKitTest's control call returns before the receipt update reaches
        // StoreKit. Establish the verified revocation independently of the
        // adapter before testing concurrent adapter refresh calls.
        let deadline = ContinuousClock.now.advanced(by: .seconds(10))
        var revoked = false
        while !revoked && ContinuousClock.now < deadline {
            if case .verified(let latest) = await Transaction.latest(for: productID) {
                revoked = latest.revocationDate != nil
            }
            if !revoked { try await Task.sleep(for: .milliseconds(20)) }
        }
        XCTAssertTrue(revoked, "The local store must publish the refund before snapshot checks")
        let tasks = (0..<20).map { _ in
            Task { @MainActor [entitlement] in
                await entitlement.refresh()
                return entitlement.canUpload
            }
        }
        var access: [Bool] = []
        for task in tasks { access.append(await task.value) }
        XCTAssertEqual(access.count, 20)
        XCTAssertTrue(access.allSatisfy { !$0 }, "Every awaited refresh must commit the revoked state")
    }

    /// SKTestSession control calls can return before the app-facing receipt is
    /// published. Establish this independent StoreKit prerequisite before
    /// testing the adapter's initial snapshot or later refund listener.
    @MainActor private func waitForVerifiedOwnership(_ id: String) async throws {
        let deadline = ContinuousClock.now.advanced(by: .seconds(10))
        repeat {
            for await result in Transaction.currentEntitlements {
                if case .verified(let transaction) = result, transaction.productID == id,
                   transaction.environment == .xcode, transaction.revocationDate == nil {
                    return
                }
            }
            try await Task.sleep(for: .milliseconds(20))
        } while ContinuousClock.now < deadline
        throw rejectFixture("Local StoreKit did not publish the verified acquisition", code: 5)
    }

    @MainActor private func verifiedTrial() async throws -> Transaction {
        for await result in Transaction.currentEntitlements {
            if case .verified(let transaction) = result, transaction.productID == trialProductID { return transaction }
        }
        throw rejectFixture("No verified local trial transaction", code: 4)
    }

    @MainActor private func verifiedEntitlement() async throws -> Transaction {
        for await result in Transaction.currentEntitlements {
            if case .verified(let transaction) = result, transaction.productID == productID { return transaction }
        }
        XCTFail("No verified fixture transaction in StoreKit current entitlements")
        throw NSError(domain: "UPicStoreKitFixture", code: 1)
    }
}
