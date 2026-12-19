import UPicLocalization
import Foundation
import Observation
import StoreKit
import OSLog
import UPicDomain
import UPicData

/// Pure decisions shared by the StoreKit adapter and deterministic boundary tests.
enum EntitlementPolicy {
    static let trialDuration: TimeInterval = 7 * 86_400

    static func grantsLegacyMacPro(originalVersion: String, environment: AppStore.Environment) -> Bool {
        // Sandbox always reports originalAppVersion 1.0, including new users.
        guard environment == .production else { return false }
        // macOS uses CFBundleShortVersionString, not CFBundleVersion. uPic 2.0.0
        // is the free + IAP transition; the existing paid 1.x app keeps Pro.
        // https://developer.apple.com/documentation/storekit/apptransaction/originalappversion
        let components = originalVersion.split(separator: ".", omittingEmptySubsequences: false)
        guard (1...3).contains(components.count), components.allSatisfy({ component in
            !component.isEmpty && component.utf8.allSatisfy { (48...57).contains($0) }
                && Int(component) != nil
        }), let major = components.first.flatMap({ Int($0) }) else { return false }
        return major == 1
    }

    static func grantsPermanentPro(productID: String, expectedProductID: String,
                                   productType: Product.ProductType, revocationDate: Date?,
                                   expirationDate: Date?) -> Bool {
        productID == expectedProductID && productType == .nonConsumable
            && revocationDate == nil && expirationDate == nil
    }

    static func directPurchase(ownership: Transaction.OwnershipType, environment: AppStore.Environment,
                               now: Date = .now) -> SharedCommerceSnapshot.DirectPurchase? {
        guard ownership == .purchased else { return nil }
        return .init(verifiedAt: now, environment: environment.rawValue)
    }

    /// Retain matched evidence even after expiry so a restart can still
    /// explain how to restore. Access always checks isFresh at the point of use.
    static func matchingPurchase(in snapshot: SharedCommerceSnapshot?,
                                 environment: AppStore.Environment?) -> SharedCommerceSnapshot.DirectPurchase? {
        guard let purchase = snapshot?.directPurchase, purchase.environment == environment?.rawValue else { return nil }
        return purchase
    }

    /// Only the configured, verified non-consumable can establish a trial.
    /// Its original acquisition time is preserved on restore and repurchase.
    static func trialPurchaseDate(productID: String, expectedProductID: String,
                                  productType: Product.ProductType, originalPurchaseDate: Date) -> Date? {
        guard productID == expectedProductID, productType == .nonConsumable,
              originalPurchaseDate.timeIntervalSince1970.isFinite else { return nil }
        return originalPurchaseDate
    }

    static func remainingTrialDays(start: Date?, now: Date, latestSeen: Date) -> Int {
        guard let start, start.timeIntervalSince1970.isFinite,
              now.timeIntervalSince1970.isFinite, latestSeen.timeIntervalSince1970.isFinite else { return 0 }
        let seconds = start.addingTimeInterval(trialDuration).timeIntervalSince(max(now, latestSeen))
        guard seconds.isFinite, seconds > 0 else { return 0 }
        // Bound the floating-point input before Int conversion, including a moved-back clock.
        return Int(ceil(min(trialDuration, seconds) / 86_400))
    }

    static let sharedSnapshotRepublishInterval: TimeInterval = 60 * 60

    /// Returns `false` when the candidate snapshot has identical authorization
    /// fields and the previously published `verifiedAt` is still fresh (within
    /// `minRepublishInterval`, well inside 24h trial / 30d permanent windows).
    static func shouldPublishSharedSnapshot(candidate: SharedCommerceSnapshot,
                                            previous: SharedCommerceSnapshot?,
                                            minRepublishInterval: TimeInterval = sharedSnapshotRepublishInterval) -> Bool {
        guard let previous else { return true }
        guard previous.platform == candidate.platform,
              previous.productID == candidate.productID,
              previous.trialProductID == candidate.trialProductID,
              previous.isPro == candidate.isPro,
              previous.directPurchase == candidate.directPurchase,
              previous.trialStartedAt == candidate.trialStartedAt,
              previous.hasActiveTrialTransaction == candidate.hasActiveTrialTransaction else {
            return true
        }
        let elapsedSinceVerified = candidate.verifiedAt.timeIntervalSince(previous.verifiedAt)
        guard elapsedSinceVerified.isFinite, elapsedSinceVerified >= 0,
              elapsedSinceVerified < minRepublishInterval else {
            return true
        }
        let latestAge = candidate.latestSeen.timeIntervalSince(previous.verifiedAt)
        guard latestAge.isFinite, latestAge >= 0, latestAge < minRepublishInterval else {
            return true
        }
        return false
    }
}

@MainActor @Observable public final class Entitlements {
    /// Ordinary extensions cannot use StoreKit. They read only state published
    /// by their containing application after Apple transaction verification.
    public enum Source: Sendable { case appStore, sharedSnapshot }
    public static let defaultRefreshCooldown: TimeInterval = 30
    private let source: Source
    private let sharedCommerceStore: SharedCommerceStore
    private let publishSnapshotHandler: (SharedCommerceSnapshot) throws -> Void
    private let loadSnapshotHandler: (Date) throws -> SharedCommerceSnapshot?
    private let appTransactionProvider: () async throws -> VerificationResult<AppTransaction>
    private let scanOverride: (() async -> Bool)?
    private var lastPublishedSnapshot: SharedCommerceSnapshot?
    private var lastCompletedScanAt: ContinuousClock.Instant?
    private var extensionSnapshot: SharedCommerceSnapshot?
    private var shareSnapshotIsStale = false
    public var isExtensionReader: Bool { source == .sharedSnapshot }
    private var directPurchase: SharedCommerceSnapshot.DirectPurchase?
    private var verificationPending = false
    public var isUsingPurchaseGrace: Bool {
        !isExtensionReader && !verificationPending && !hasPermanentTransaction && !hasLegacyMacPro
            && directPurchase?.isFresh(at: .now, latestSeen: latestSeen) == true
    }
    public var purchaseGraceEnd: Date? {
        guard isUsingPurchaseGrace else { return nil }
        return directPurchase?.verifiedAt.addingTimeInterval(SharedCommerceSnapshot.permanentFreshness)
    }
    public var purchaseNotice: String? {
        guard !isExtensionReader && !isPro else { return nil }
        if verificationPending { return L10n.tr("暂时无法验证购买，请稍后重新打开 uPic。") }
        if directPurchase != nil {
            return L10n.tr("请在“媒体与购买项目”中登录购买 Pro 时使用的 Apple 账户，然后恢复购买。")
        }
        return nil
    }
    public var shareAccessInstruction: String {
        if shareSnapshotIsStale || extensionSnapshot?.isPro == true || extensionSnapshot?.directPurchase != nil {
            return L10n.tr("请打开 uPic 更新购买状态，然后重新分享。")
        }
        if let snapshot = extensionSnapshot, let start = snapshot.trialStartedAt {
            if !snapshot.hasActiveTrialTransaction ||
                start.addingTimeInterval(SharedCommerceSnapshot.trialDuration) <= max(.now, snapshot.latestSeen) {
                return L10n.tr("免费体验已结束。请打开 uPic 购买 Pro 或恢复购买，然后重新分享。")
            }
            return L10n.tr("请打开 uPic 更新购买状态，然后重新分享。")
        }
        return L10n.tr("请先在 uPic 中开始免费体验或恢复购买，然后重新分享。")
    }
    public var isPro: Bool {
        if isExtensionReader { return extensionSnapshot?.hasPro() ?? false }
        return hasPermanentTransaction || hasLegacyMacPro || isUsingPurchaseGrace
    }
    public private(set) var trialStartedAt: Date?
    public private(set) var products: [Product] = []
    public private(set) var message: String?
    public private(set) var busy = false
    public private(set) var productsLoading = false
    private var productLoadingMessage: String?
    private var hasActiveTrialTransaction = false
    private var hasPermanentTransaction = false
    private var hasLegacyMacPro = false
    private var entitlementRevision: UInt64 = 0
    private let clockDefaultsKey: String
    private var latestSeen: Date = .distantPast
    private var refreshTask: Task<Void, Never>?
    private var refreshRequested = false
    public let productID: String
    public let trialProductID: String
    public var proProduct: Product? { products.first { $0.id == productID } }
    public var trialProduct: Product? { products.first { $0.id == trialProductID && $0.price == 0 } }
    public var remainingDays: Int {
        if isExtensionReader { return extensionSnapshot?.remainingTrialDays(at: .now) ?? 0 }
        guard hasActiveTrialTransaction else { return 0 }
        return EntitlementPolicy.remainingTrialDays(start: trialStartedAt, now: .now, latestSeen: latestSeen)
    }
    public var canUpload: Bool {
        if isExtensionReader { return extensionSnapshot?.canUpload(at: .now) ?? false }
        return isPro || remainingDays > 0
    }
    public var status: String {
        if isPro { return L10n.tr("uPic Pro · 永久使用") }
        if trialStartedAt == nil { return L10n.tr("尚未开始体验") }
        return remainingDays > 0 ? L10n.tr("体验还剩 \(remainingDays) 天") : L10n.tr("体验已结束")
    }
    public convenience init(vault: CredentialVault, productID: String, trialProductID: String, source: Source = .appStore) {
        self.init(vault: vault, productID: productID, trialProductID: trialProductID, source: source,
                  publishSnapshot: nil, loadSnapshot: nil, scanOverride: nil)
    }

    init(vault: CredentialVault, productID: String, trialProductID: String, source: Source = .appStore,
         publishSnapshot: ((SharedCommerceSnapshot) throws -> Void)?,
         loadSnapshot: ((Date) throws -> SharedCommerceSnapshot?)?,
         scanOverride: (() async -> Bool)?,
         appTransactionProvider: @escaping () async throws -> VerificationResult<AppTransaction> = { try await AppTransaction.shared }) {
        self.productID = productID; self.trialProductID = trialProductID
        self.source = source
        #if os(macOS)
        let platform = SharedCommerceSnapshot.Platform.macOS
        #else
        let platform = SharedCommerceSnapshot.Platform.iOS
        #endif
        let store = SharedCommerceStore(vault: vault, platform: platform,
            productID: productID, trialProductID: trialProductID,
            role: source == .appStore ? .publisher : .reader)
        sharedCommerceStore = store
        self.publishSnapshotHandler = publishSnapshot ?? { try store.publish($0) }
        self.loadSnapshotHandler = loadSnapshot ?? { try store.load(now: $0, includingStale: true) }
        self.appTransactionProvider = appTransactionProvider
        self.scanOverride = scanOverride
        // This is a local clock-rollback guard, never evidence of ownership.
        // The old development Keychain trial is deliberately not consulted.
        clockDefaultsKey = vault.service + "." + trialProductID + ".lastSeen"
    }
    isolated deinit {
        if !isExtensionReader { StoreKitTransactionHub.shared.unsubscribe(self) }
        refreshTask?.cancel()
    }
    /// Begin observing at application launch, before lengthy store preparation.
    /// The process-wide connection is reused; extensions read shared state only.
    public func startObservingTransactions() {
        guard !isExtensionReader, !Task.isCancelled else { return }
        StoreKitTransactionHub.shared.subscribe(self)
    }
    /// Stop receiving new transaction events when this model's owner closes.
    /// A later explicit refresh can start a new observation.
    public func cancelTransactionObservation() {
        refreshTask?.cancel()
        if !isExtensionReader { StoreKitTransactionHub.shared.unsubscribe(self) }
        lastCompletedScanAt = nil
        entitlementRevision &+= 1
    }
    /// Wait for an already-delivered event to finish before releasing its
    /// StoreKit environment. Cancellation alone does not drain `finish()`.
    public func stopObservingTransactions() async {
        let scan = refreshTask
        cancelTransactionObservation()
        scan?.cancel()
        await scan?.value
        if !isExtensionReader { await StoreKitTransactionHub.shared.drainFinishingTransactions() }
    }
    public func refresh() async {
        await performRefresh(appTransaction: nil, force: true, cooldown: 0)
    }

    public func refresh(force: Bool, cooldown: TimeInterval = Entitlements.defaultRefreshCooldown) async {
        await performRefresh(appTransaction: nil, force: force, cooldown: cooldown)
    }

    public func refreshIfNeeded(cooldown: TimeInterval = Entitlements.defaultRefreshCooldown) async {
        await performRefresh(appTransaction: nil, force: false, cooldown: cooldown)
    }

    func performRefresh(appTransaction: VerificationResult<AppTransaction>?,
                        force: Bool = true,
                        cooldown: TimeInterval = 0,
                        now: ContinuousClock.Instant = .now) async {
        guard !Task.isCancelled else { return }
        if isExtensionReader { refreshSharedSnapshot(); return }
        if !force, !verificationPending, appTransaction == nil, refreshTask == nil, cooldown > 0,
           let lastCompletedScanAt,
           lastCompletedScanAt.duration(to: now) < .seconds(cooldown) {
            return
        }
        // Every caller awaits a committed snapshot. A forced refresh requested during
        // a StoreKit scan schedules another scan before any waiter returns;
        // callers must not proceed with stale Pro after a concurrent refund.
        if let refreshTask {
            if force { refreshRequested = true }
            await refreshTask.value
            // A new caller must not inherit a previous owner's cancelled scan.
            if refreshTask.isCancelled, !Task.isCancelled {
                await performRefresh(appTransaction: appTransaction, force: force, cooldown: cooldown)
            }
            return
        }
        let task = Task { [weak self] in
            guard let self else { return }
            var oneShotAppTransaction = appTransaction
            repeat {
                refreshRequested = false
                // A verified event received during the scan is newer evidence.
                // Do not immediately rescan an older receipt over that event.
                let override = oneShotAppTransaction
                oneShotAppTransaction = nil
                let completed: Bool
                if let scanOverride {
                    completed = await scanOverride()
                } else {
                    completed = await scanEntitlements(appTransactionOverride: override)
                }
                guard completed else { break }
                lastCompletedScanAt = .now
            } while refreshRequested && !Task.isCancelled
            refreshTask = nil
        }
        refreshTask = task
        await task.value
    }
    private func scanEntitlements(appTransactionOverride: VerificationResult<AppTransaction>? = nil) async -> Bool {
        guard !Task.isCancelled else { return false }
        startObservingTransactions()
        let revision = entitlementRevision
        var currentPro: Transaction?
        var hasProRecord = false
        var legacyPro = false
        var currentTrialDate: Date?
        var firstTrialOriginalID: UInt64?
        var trialSignedDate = Date.distantPast
        for await result in Transaction.currentEntitlements {
            // An unverified or otherwise ineligible record can block fallback,
            // but must never grant or renew access.
            if result.unsafePayloadValue.productID == productID { hasProRecord = true }
            if case .verified(let transaction) = result,
               EntitlementPolicy.grantsPermanentPro(productID: transaction.productID, expectedProductID: productID,
                   productType: transaction.productType, revocationDate: transaction.revocationDate,
                   expirationDate: transaction.expirationDate) { currentPro = transaction }
            if case .verified(let transaction) = result,
               transaction.revocationDate == nil, transaction.expirationDate == nil,
               let date = trialDate(transaction) {
                if currentTrialDate == nil || date < currentTrialDate! {
                    firstTrialOriginalID = transaction.originalID
                    trialSignedDate = transaction.signedDate
                }
                currentTrialDate = min(currentTrialDate ?? date, date)
            }
        }
        // Include expired/revoked acquisitions so restoring or refunding a
        // trial cannot make the app advertise a brand-new seven-day period.
        var firstTrialDate = currentTrialDate
        for await result in Transaction.all {
            // Refunded transactions disappear from currentEntitlements. Also
            // check history when the app was closed during a revocation.
            if result.unsafePayloadValue.productID == productID { hasProRecord = true }
            if case .verified(let transaction) = result, let date = trialDate(transaction) {
                if firstTrialDate == nil || date < firstTrialDate! {
                    firstTrialOriginalID = transaction.originalID
                    trialSignedDate = transaction.signedDate
                } else if transaction.originalID == firstTrialOriginalID {
                    trialSignedDate = max(trialSignedDate, transaction.signedDate)
                }
                firstTrialDate = min(firstTrialDate ?? date, date)
            }
        }
        let previous = hasProRecord ? nil : try? loadSnapshotHandler(.now)
        #if os(macOS)
        // Only a verified app transaction can grant legacy ownership. Sandbox's
        // fixed original version (1.0) is not evidence of a real paid acquisition.
        let appResult: VerificationResult<AppTransaction>?
        if let appTransactionOverride {
            appResult = appTransactionOverride
        } else {
            appResult = try? await appTransactionProvider()
        }
        if case .verified(let app) = appResult,
           EntitlementPolicy.grantsLegacyMacPro(originalVersion: app.originalAppVersion, environment: app.environment) {
            legacyPro = true
        }
        #else
        // Read the signed app environment only for an existing cache entry.
        // In particular, a TestFlight purchase cannot unlock an App Store build.
        let appResult = previous?.directPurchase == nil ? nil : try? await appTransactionProvider()
        #endif
        guard !Task.isCancelled, entitlementRevision == revision else { return false }
        hasPermanentTransaction = currentPro != nil
        hasLegacyMacPro = legacyPro
        verificationPending = false
        if let currentPro {
            directPurchase = EntitlementPolicy.directPurchase(ownership: currentPro.ownershipType,
                                                              environment: currentPro.environment)
        } else if !legacyPro, appResult == nil, let purchase = previous?.directPurchase {
            // A missing app transaction is not a revocation. Persist the original
            // evidence without granting access until the environment is verified.
            directPurchase = purchase
            verificationPending = true
        } else if !legacyPro, case .verified(let app) = appResult {
            directPurchase = EntitlementPolicy.matchingPurchase(in: previous, environment: app.environment)
        } else {
            directPurchase = nil
        }
        trialStartedAt = firstTrialDate
        hasActiveTrialTransaction = currentTrialDate != nil
        if let firstTrialOriginalID {
            // Keep accounts/acquisitions separate. Apple-signed time provides
            // a floor; the local cache only guards observed clock rollback.
            recordTrialClock(originalID: firstTrialOriginalID, signedDate: trialSignedDate)
        } else { latestSeen = .distantPast }
        if directPurchase != nil, let previous { latestSeen = max(latestSeen, previous.latestSeen, .now) }
        if isPro { clearMessage() }
        publishSharedSnapshot()
        return true
    }
    private func trialDate(_ transaction: Transaction) -> Date? {
        EntitlementPolicy.trialPurchaseDate(productID: transaction.productID, expectedProductID: trialProductID,
            productType: transaction.productType, originalPurchaseDate: transaction.originalPurchaseDate)
    }
    /// A verified purchase result/update is ownership evidence in its own right.
    /// Commit it before finishing; StoreKit's query cache can lag the event.
    /// Revocation immediately replaces the saved purchase, including for Share.
    func acceptVerifiedTransaction(_ transaction: Transaction) -> Bool {
        guard !isExtensionReader else { return false }
        guard transaction.productType == .nonConsumable,
              transaction.productID == productID || transaction.productID == trialProductID else { return false }
        entitlementRevision &+= 1
        if transaction.productID == productID {
            verificationPending = false
            hasPermanentTransaction = EntitlementPolicy.grantsPermanentPro(
                productID: transaction.productID, expectedProductID: productID,
                productType: transaction.productType, revocationDate: transaction.revocationDate,
                expirationDate: transaction.expirationDate)
            directPurchase = hasPermanentTransaction ? EntitlementPolicy.directPurchase(
                ownership: transaction.ownershipType, environment: transaction.environment) : nil
            if hasPermanentTransaction { clearMessage() }
        } else if let date = trialDate(transaction) {
            trialStartedAt = min(trialStartedAt ?? date, date)
            hasActiveTrialTransaction = transaction.revocationDate == nil && transaction.expirationDate == nil
            recordTrialClock(originalID: transaction.originalID, signedDate: transaction.signedDate)
            if remainingDays > 0 { clearMessage() }
        }
        publishSharedSnapshot()
        return true
    }
    func publishSharedSnapshot(now: Date = .now) {
        guard !isExtensionReader else { return }
        let verifiedAt = now
        let snapshot = SharedCommerceSnapshot(platform: sharedCommerceStore.platform,
            productID: productID, trialProductID: trialProductID, isPro: isPro,
            trialStartedAt: trialStartedAt, hasActiveTrialTransaction: hasActiveTrialTransaction,
            latestSeen: max(latestSeen, verifiedAt), verifiedAt: verifiedAt,
            directPurchase: directPurchase)
        if lastPublishedSnapshot == nil {
            lastPublishedSnapshot = try? loadSnapshotHandler(verifiedAt)
        }
        guard EntitlementPolicy.shouldPublishSharedSnapshot(candidate: snapshot, previous: lastPublishedSnapshot) else {
            return
        }
        do {
            try publishSnapshotHandler(snapshot)
            lastPublishedSnapshot = snapshot
        } catch {
            if !isPro && directPurchase == nil {
                // If replacement fails, do not leave a refunded grant available
                // to a subsequent launch or the extension.
                try? sharedCommerceStore.clear()
                lastPublishedSnapshot = nil
            }
            Logger(subsystem: "com.svend.uPic", category: "Commerce")
                .error("Unable to publish verified purchase state to shared Keychain")
        }
    }
    private func refreshSharedSnapshot() {
        extensionSnapshot = nil
        shareSnapshotIsStale = false
        message = nil
        trialStartedAt = nil; hasActiveTrialTransaction = false
        do {
            guard let snapshot = try loadSnapshotHandler(.now) else { return }
            extensionSnapshot = snapshot
            trialStartedAt = snapshot.trialStartedAt
            hasActiveTrialTransaction = snapshot.hasActiveTrialTransaction
            latestSeen = max(snapshot.latestSeen, .now)
            if !canUpload { message = shareAccessInstruction }
        } catch SharedCommerceError.staleSnapshot {
            shareSnapshotIsStale = true
            message = shareAccessInstruction
        } catch {
            // Missing, stale, malformed, or inaccessible shared state must
            // never fall back to an extension-local trial or StoreKit query.
            message = shareAccessInstruction
        }
    }
    private func recordTrialClock(originalID: UInt64, signedDate: Date) {
        let key = clockDefaultsKey + "." + String(originalID)
        let saved = UserDefaults.standard.double(forKey: key)
        latestSeen = max(signedDate, Date(timeIntervalSince1970: saved.isFinite ? saved : 0), .now)
        UserDefaults.standard.set(latestSeen.timeIntervalSince1970, forKey: key)
    }
    public func clearMessage() {
        message = nil
        productLoadingMessage = nil
    }

    public func startTrial() async {
        guard !isExtensionReader else { refreshSharedSnapshot(); return }
        guard !busy, !productsLoading else { return }
        busy = true; message = nil; defer { busy = false }
        await refresh(force: true)
        guard !isPro, trialStartedAt == nil else { return }
        if trialProduct == nil || proProduct == nil { await loadProducts() }
        guard proProduct != nil else {
            message = L10n.tr("App Store 暂未提供购买项目，请稍后再试。")
            return
        }
        guard let product = trialProduct else {
            message = L10n.tr("App Store 暂未提供免费体验，请稍后重试。")
            return
        }
        await acquire(product)
    }
    public func loadProducts() async {
        guard !isExtensionReader else { return }
        guard !productsLoading else { return }
        productsLoading = true
        defer { productsLoading = false }
        do {
            let available = try await Product.products(for: [productID, trialProductID])
            guard !Task.isCancelled else { return }
            products = available.filter {
                $0.type == .nonConsumable && ($0.id == productID || ($0.id == trialProductID && $0.price == 0))
            }
            // Clear only this loader's previous error. A purchase or restore
            // running concurrently owns its own message and must retain it.
            if !busy, let productLoadingMessage, message == productLoadingMessage { message = nil }
            productLoadingMessage = nil
        }
        catch {
            guard !Task.isCancelled, !isPro else { return }
            products = []
            let failure = L10n.tr("暂时无法连接 App Store，请稍后重新载入购买项目。")
            productLoadingMessage = failure
            message = failure
        }
    }
    public func purchase() async {
        guard !isExtensionReader else { refreshSharedSnapshot(); return }
        guard !busy, !productsLoading else { return }
        busy = true; message = nil; defer { busy = false }
        await refresh(force: true)
        guard !isPro else { return }
        if proProduct == nil { await loadProducts() }
        guard let product = proProduct else {
            message = L10n.tr("App Store 暂未提供购买项目，请稍后再试。")
            return
        }
        await acquire(product)
    }
    private func acquire(_ product: Product) async {
        do {
            switch try await product.purchase() {
            case .success(.verified(let transaction)):
                guard transaction.productID == product.id, transaction.productType == .nonConsumable else {
                    throw UPicError.message(L10n.tr("无法验证购买，请尝试恢复购买。"))
                }
                guard await StoreKitTransactionHub.shared.receive(transaction) else {
                    throw UPicError.message(L10n.tr("无法验证购买，请尝试恢复购买。"))
                }
            case .success(.unverified): throw UPicError.message(L10n.tr("无法验证购买，请尝试恢复购买。"))
            case .pending: message = L10n.tr("购买正在等待批准。")
            case .userCancelled: break
            @unknown default: break
            }
        } catch StoreKitError.userCancelled {
            // Some StoreKit paths throw cancellation instead of returning
            // PurchaseResult.userCancelled. Neither is a purchase failure.
        } catch let error as SKError where error.code == .paymentCancelled {
        } catch { message = error.localizedDescription }
    }
    public func restore() async {
        guard !isExtensionReader else { refreshSharedSnapshot(); return }
        guard !busy else { return }
        busy = true; message = nil; defer { busy = false }
        do {
            try await AppStore.sync()
            await refresh(force: true)
            #if os(macOS)
            // On a freshly set up Mac, AppTransaction.shared may not yet hold a
            // current signed app receipt for legacy 1.x paid buyers. Request a
            // fresh app transaction only when sync + cached state did not unlock Pro.
            if !hasPermanentTransaction && !hasLegacyMacPro, let refreshed = try? await AppTransaction.refresh() {
                await performRefresh(appTransaction: refreshed, force: true)
            }
            #endif
            if let purchaseNotice {
                message = purchaseNotice
            } else if isUsingPurchaseGrace || (!canUpload && trialStartedAt == nil) {
                message = L10n.tr("请在“媒体与购买项目”中登录购买 Pro 时使用的 Apple 账户，然后恢复购买。")
            } else if !canUpload {
                message = L10n.tr("体验已结束，恢复购买不会重新开始体验。")
            }
        }
        catch { message = error.localizedDescription }
    }
}
