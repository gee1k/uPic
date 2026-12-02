import XCTest
#if os(iOS)
import UIKit
import StoreKitTest
#endif

/// Produces review attachments from real navigation and a saved, inert R2 target.
/// Run serially: appearance and the macOS window frame are restored afterwards.
final class InterfaceReviewUITests: XCTestCase {
    private let fixtureName = "设计素材 · R2"
    #if os(iOS)
    private var reviewingLandscape = false
    #endif

    @MainActor func testPrivacyDataExplanationOpensScrollsAndCloses() {
        verifyPrivacyDataExplanation(largeText: false)
    }

    #if os(iOS)
    @MainActor func testPrivacyDataExplanationRemainsReadableAtAX5() {
        verifyPrivacyDataExplanation(largeText: true)
    }
    #endif

    @MainActor private func verifyPrivacyDataExplanation(largeText: Bool) {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchEnvironment["UPIC_TEST_STORAGE_NAME"] = "uPic-Privacy-Review-\(UUID().uuidString)"
        #if os(iOS)
        if largeText {
            app.launchArguments = ["-AppleLanguages", "(zh-Hans)", "-AppleLocale", "zh_CN",
                                   "-UIPreferredContentSizeCategoryName", UIContentSizeCategory.accessibilityExtraExtraExtraLarge.rawValue]
        }
        #endif
        app.launch()
        defer { app.terminate() }
        waitForUpload(app)
        selectPage("设置", app)
        #if os(macOS)
        let about = app.descendants(matching: .any).matching(NSPredicate(format: "label == %@", "关于")).firstMatch
        XCTAssertTrue(about.waitForExistence(timeout: 5))
        activate(about)
        #endif
        let entry = app.buttons["settings.privacy"].firstMatch
        reveal(entry, in: app)
        activate(entry)

        let content = app.descendants(matching: .any)["privacy.data.content"].firstMatch
        let done = app.buttons["privacy.data.done"].firstMatch
        let uploads = app.staticTexts["privacy.data.uploads"].firstMatch
        XCTAssertTrue(content.waitForExistence(timeout: 5))
        XCTAssertTrue(uploads.waitForExistence(timeout: 5))
        XCTAssertTrue(privacyExplanationIsVisible(uploads, content: content, app: app))
        XCTAssertTrue((uploads.label + (uploads.value as? String ?? "")).contains("直接上传"))
        XCTAssertTrue(done.isHittable, "The explanation must be dismissible before scrolling.")
        #if os(iOS)
        XCTAssertGreaterThanOrEqual(done.frame.height, 44)
        if largeText {
            XCTAssertGreaterThan(uploads.frame.height, 100, "The explanation must visibly adopt Dynamic Type.")
        }
        #endif
        let evidencePrefix = largeText ? "privacy-data-AX5" : "privacy-data"
        capture(evidencePrefix + "-top", app)

        // Scroll the actual sheet, not the Settings form underneath it. The
        // closing action remains outside this scrolling content on both OSes.
        let deletion = app.staticTexts["privacy.data.deletion"].firstMatch
        let retention = app.staticTexts["privacy.data.retention"].firstMatch
        for paragraph in [deletion, retention] {
            for attempt in 0..<12 {
                if attempt > 0 && privacyExplanationIsVisible(paragraph, content: content, app: app) { break }
                #if os(macOS)
                content.scroll(byDeltaX: 0, deltaY: -160)
                #else
                let frame = content.frame.intersection(app.frame).insetBy(dx: 16, dy: 30)
                let origin = app.coordinate(withNormalizedOffset: .zero)
                let from = origin.withOffset(CGVector(dx: frame.maxX - app.frame.minX,
                                                      dy: frame.midY + frame.height * 0.2 - app.frame.minY))
                let to = origin.withOffset(CGVector(dx: frame.maxX - app.frame.minX,
                                                    dy: frame.midY - frame.height * 0.2 - app.frame.minY))
                from.press(forDuration: 0.05, thenDragTo: to)
                #endif
            }
            XCTAssertTrue(privacyExplanationIsVisible(paragraph, content: content, app: app),
                          "Each complete deletion paragraph must be readable after scrolling.")
        }
        capture(evidencePrefix + "-bottom", app)
        let accessibility = XCTAttachment(string: app.debugDescription)
        accessibility.name = evidencePrefix + "-bottom-accessibility"
        accessibility.lifetime = .keepAlways
        add(accessibility)
        XCTAssertTrue((deletion.label + (deletion.value as? String ?? "")).contains("不会删除存储服务上的文件"))
        XCTAssertTrue((retention.label + (retention.value as? String ?? "")).contains("元数据和删除标记仍会保留"))
        XCTAssertTrue(done.isHittable, "The fixed closing action must remain available at the end.")
        activate(done)
        XCTAssertTrue(done.waitForNonExistence(timeout: 5))
        XCTAssertTrue(entry.exists && entry.isHittable, "Closing must return to the same Settings entry.")
    }

    @MainActor private func privacyExplanationIsVisible(_ element: XCUIElement, content: XCUIElement,
                                                        app: XCUIApplication) -> Bool {
        guard element.exists, content.exists, !element.frame.isEmpty else { return false }
        return content.frame.intersection(app.frame).contains(element.frame)
    }

    #if os(macOS)
    @MainActor func testScreenshotOffersTrialBeforeOpeningSystemPicker() {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchEnvironment["UPIC_TEST_STORAGE_NAME"] = "uPic-Screenshot-Preflight-\(UUID().uuidString)"
        app.launch()
        defer { app.terminate() }
        waitForUpload(app)
        createR2Target(app)

        // Fail closed before invoking Screenshot if this host has an existing
        // StoreKit entitlement. The isolated library also has its own trial vault.
        // This test never starts a trial, buys anything or interacts with a picker.
        selectPage("设置", app)
        let manage = app.buttons["管理购买与体验"]
        reveal(manage, in: app)
        activate(manage)
        let trial = app.buttons["pro.startTrial"]
        guard trial.waitForExistence(timeout: 10), trial.isHittable else {
            capture("screenshot-preflight-ineligible-fixture", app)
            XCTFail("Screenshot preflight requires a fixture with no purchase or active trial.")
            return
        }
        activate(app.buttons["pro.done"])
        let initialDismissal = XCTNSPredicateExpectation(predicate: NSPredicate(format: "exists == false"), object: trial)
        guard XCTWaiter.wait(for: [initialDismissal], timeout: 5) == .completed else {
            XCTFail("The setup offer must be dismissed before requesting a screenshot.")
            return
        }
        selectPage("上传", app)
        waitForConfiguredUpload(app)

        for attempt in 1...2 {
            // The status item has the same command title. Scope this query to
            // the open File menu so XCTest never invokes its hidden duplicate.
            let fileMenu = app.menuBars.menuBarItems.matching(
                NSPredicate(format: "title IN %@", ["文件", "File"])).firstMatch
            guard fileMenu.waitForExistence(timeout: 5) else {
                XCTFail("The app File menu must be available.")
                return
            }
            fileMenu.click()
            let screenshot = fileMenu.menuItems["截图并上传…"]
            let available = XCTNSPredicateExpectation(
                predicate: NSPredicate(format: "exists == true AND hittable == true AND enabled == true"),
                object: screenshot)
            guard XCTWaiter.wait(for: [available], timeout: 5) == .completed else {
                XCTFail("A saved, ready target must enable the app Screenshot command.")
                return
            }
            screenshot.click()

            guard trial.waitForExistence(timeout: 10), trial.isHittable else {
                capture("screenshot-preflight-missing-offer-\(attempt)", app)
                XCTFail("Screenshot request \(attempt) must offer access before showing the system picker.")
                return
            }
            let done = app.buttons["pro.done"]
            XCTAssertTrue(done.isHittable, "The offer must remain directly dismissible without granting screen access.")
            capture("screenshot-preflight-offer-\(attempt)", app)
            activate(done)
            let dismissed = XCTNSPredicateExpectation(
                predicate: NSPredicate(format: "exists == false"), object: trial)
            guard XCTWaiter.wait(for: [dismissed], timeout: 5) == .completed else {
                XCTFail("Dismissal must finish before the next request can prove a fresh offer.")
                return
            }
            waitForConfiguredUpload(app)
        }
    }
    #endif

    #if os(iOS)
    @MainActor func testFileSelectionOffersTrialBeforeOpeningExternalPicker() throws {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchEnvironment["UPIC_TEST_STORAGE_NAME"] = "uPic-File-Preflight-\(UUID().uuidString)"
        app.launch()
        defer { app.terminate() }
        waitForUpload(app)
        createR2Target(app)
        selectPage("上传", app)
        let files = app.buttons["选择文件"].firstMatch
        reveal(files, in: app)
        XCTAssertTrue(files.isEnabled)
        activate(files)
        XCTAssertTrue(app.buttons["pro.startTrial"].waitForExistence(timeout: 10),
                      "Offer access before showing Files or downloading an external original.")
        capture("file-preflight-offer", app)
        activate(app.buttons["pro.done"])
        XCTAssertTrue(files.waitForExistence(timeout: 5))
        XCTAssertTrue(files.isEnabled, "Dismissing the offer must release the pending file request.")
        XCTAssertFalse(app.descendants(matching: .any)["upload.fileAuthorization"].firstMatch.exists)
        activate(files)
        XCTAssertTrue(app.buttons["pro.startTrial"].waitForExistence(timeout: 10),
                      "A declined request must not block a later file selection.")
        activate(app.buttons["pro.done"])
    }

    @MainActor func testPhotoSelectionOffersTrialBeforePreparingOriginals() throws {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchEnvironment["UPIC_TEST_STORAGE_NAME"] = "uPic-Photo-Preflight-\(UUID().uuidString)"
        app.launch()
        defer { app.terminate() }
        waitForUpload(app)
        createR2Target(app)
        selectPage("上传", app)
        let photos = app.buttons["选择照片"].firstMatch
        reveal(photos, in: app)
        XCTAssertTrue(photos.isEnabled)
        activate(photos)
        let trial = app.buttons["pro.startTrial"]
        XCTAssertTrue(trial.waitForExistence(timeout: 10), "Offer access before requesting or preparing original photos.")
        capture("photo-preflight-offer", app)
        activate(app.buttons["pro.done"])
        XCTAssertTrue(photos.waitForExistence(timeout: 5))
        XCTAssertTrue(photos.isEnabled)
    }

    @MainActor func testIPadLandscapeInterfaceReview() throws {
        guard UIDevice.current.userInterfaceIdiom == .pad else { throw XCTSkip("This review requires an iPad.") }
        let original = XCUIDevice.shared.orientation
        XCUIDevice.shared.orientation = .landscapeLeft
        reviewingLandscape = true
        defer {
            reviewingLandscape = false
            XCUIDevice.shared.orientation = original == .unknown ? .portrait : original
        }
        try testInterfaceReviewScreenshots()
    }
    #endif

    /// The offer is reviewed without starting a trial or invoking a purchase.
    @MainActor func testProOfferAndDismissal() {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchEnvironment["UPIC_TEST_STORAGE_NAME"] = "uPic-Pro-Review-\(UUID().uuidString)"
        app.launchArguments = ["-AppleLanguages", "(zh-Hans)", "-AppleLocale", "zh_CN"]
        app.launch()
        defer { app.terminate() }
        waitForUpload(app)
        #if os(macOS)
        let window = app.windows.firstMatch
        let originalSize = window.frame.size
        resize(window, to: CGSize(width: 720, height: 520))
        defer { resize(window, to: originalSize) }
        #endif
        selectPage("设置", app)
        let manage = app.buttons["管理购买与体验"]
        reveal(manage, in: app)
        activate(manage)
        XCTAssertTrue(app.staticTexts["一次购买，永久使用"].waitForExistence(timeout: 5))
        #if os(macOS)
        let done = app.buttons["pro.done"]
        XCTAssertTrue(done.isHittable)
        XCTAssertTrue(window.frame.contains(done.frame), "The sticky dismissal must fit the minimum window.")
        let initialTrial = app.buttons["pro.startTrial"]
        XCTAssertTrue(initialTrial.isHittable, "The primary trial action must be visible before scrolling.")
        XCTAssertTrue(window.frame.contains(initialTrial.frame))
        XCTAssertTrue(app.buttons["pro.restore"].isHittable, "Purchase recovery must fit the initial offer.")
        #endif
        capture("pro-header", app)
        let trial = app.buttons["pro.startTrial"]
        reveal(trial, in: app)
        XCTAssertEqual(trial.label, "开始 7 天免费体验")
        // Product availability comes from StoreKit. An unavailable trial must
        // remain visible with a reload action, rather than granting local access.
        XCTAssertTrue(app.descendants(matching: .any)["pro.productsLoading"].firstMatch.waitForNonExistence(timeout: 30))
        if !trial.isEnabled {
            let reload = app.buttons["pro.reloadProducts"]
            XCTAssertTrue(reload.waitForExistence(timeout: 30), "An unavailable App Store product must offer a retry.")
            XCTAssertTrue(reload.isEnabled)
        } else {
            let lifetimePrice = app.staticTexts["pro.permanentPriceNotice"]
            XCTAssertTrue(lifetimePrice.isHittable, "The permanent unlock cost must be visible before starting the trial.")
            XCTAssertLessThanOrEqual(lifetimePrice.frame.maxY, trial.frame.minY)
        }
        let freeNotice = app.staticTexts["通过 App Store 确认后即可免费体验 7 天。没有订阅，到期不会自动收费。"]
        reveal(freeNotice, in: app)
        XCTAssertTrue(freeNotice.isHittable, "The free App Store confirmation and absence of automatic charges must be visible.")
        capture("pro-offer", app)
        let restore = app.buttons["pro.restore"]
        reveal(restore, in: app)
        XCTAssertTrue(restore.isHittable)
        let historyNotice = app.staticTexts["体验到期后将停止新上传，已有历史仍可查看、复制和导出。"]
        reveal(historyNotice, in: app)
        XCTAssertTrue(historyNotice.isHittable)
        capture("pro-restoration-and-history", app)
        activate(app.buttons["pro.done"])
        XCTAssertTrue(manage.waitForExistence(timeout: 5))
        XCTAssertFalse(app.buttons["pro.startTrial"].exists)
    }

    #if os(iOS)
    @MainActor func testTrialCancellationKeepsOfferAndAllowsRetry() async throws {
        continueAfterFailure = false
        let storeKit = try await LocalStoreKitFixture(forUserInterfaceTesting: true)
        defer { storeKit.reset() }
        let app = XCUIApplication()
        app.launchEnvironment["UPIC_TEST_STORAGE_NAME"] = "uPic-Trial-Cancel-\(UUID().uuidString)"
        app.launchArguments = ["-AppleLanguages", "(zh-Hans)", "-AppleLocale", "zh_CN"]
        app.launch()
        defer { app.terminate() }
        waitForUpload(app)
        selectPage("设置", app)
        let manage = app.buttons["管理购买与体验"]
        reveal(manage, in: app)
        activate(manage)
        let trial = app.buttons["pro.startTrial"]
        XCTAssertTrue(trial.waitForExistence(timeout: 10))
        let available = XCTNSPredicateExpectation(
            predicate: NSPredicate(format: "enabled == true AND hittable == true"), object: trial)
        await fulfillment(of: [available], timeout: 20)
        let price = app.staticTexts["pro.permanentPriceNotice"]
        XCTAssertTrue(price.isHittable)
        XCTAssertLessThanOrEqual(price.frame.maxY, trial.frame.minY)
        try LocalStoreKitFixture.validateApplicationProducts(trial.value as? String)
        try await storeKit.session.setSimulatedError(.generic(.userCancelled), forAPI: .purchase)
        capture("pro-trial-before-cancel", app)
        activate(trial)
        let canRetry = XCTNSPredicateExpectation(
            predicate: NSPredicate(format: "exists == true AND enabled == true AND hittable == true"), object: trial)
        await fulfillment(of: [canRetry], timeout: 10)
        XCTAssertTrue(app.buttons["pro.done"].isHittable, "Cancelling the App Store confirmation must leave the offer open.")
        XCTAssertTrue(app.staticTexts["尚未开始体验"].exists)
        XCTAssertTrue(storeKit.session.allTransactions().isEmpty, "Cancelling must not create a trial transaction.")
        // StoreKitTest can wrap this simulated cancellation in an unknown
        // StoreKit error instead of returning PurchaseResult.userCancelled.
        // Keep unknown errors visible; this fixture proves retry safety,
        // not the presentation of a real system confirmation's Cancel button.
        capture("pro-trial-after-cancel", app)
        try await storeKit.session.setSimulatedError(nil, forAPI: .purchase)
        activate(trial)
        XCTAssertTrue(app.buttons["pro.done"].waitForNonExistence(timeout: 10))
        let remaining = app.staticTexts.matching(NSPredicate(
            format: "label CONTAINS %@ OR value CONTAINS %@", "体验还剩 7 天", "体验还剩 7 天")).firstMatch
        XCTAssertTrue(remaining.waitForExistence(timeout: 10))
        XCTAssertEqual(storeKit.session.allTransactions().filter { $0.productIdentifier == LocalStoreKitFixture.trialProductID }.count, 1)
        capture("pro-trial-retry-granted", app)
        reveal(manage, in: app)
        activate(manage)
        let status = app.descendants(matching: .any)["pro.status"].firstMatch
        let verifiedTrial = XCTNSPredicateExpectation(predicate: NSPredicate(format: "value == %@",
            LocalStoreKitFixture.trialProductID + "|xcode|NonConsumable|active"), object: status)
        await fulfillment(of: [verifiedTrial], timeout: 10)
        capture("pro-trial-verified-xcode", app)
        activate(app.buttons["pro.done"])
    }

    @MainActor func testUnavailableTrialOffersReloadAndRecovers() async throws {
        continueAfterFailure = false
        let storeKit = try await LocalStoreKitFixture(forUserInterfaceTesting: true)
        defer { storeKit.reset() }
        let app = XCUIApplication()
        app.launchEnvironment["UPIC_TEST_STORAGE_NAME"] = "uPic-Trial-Unavailable-\(UUID().uuidString)"
        app.launchArguments = ["-AppleLanguages", "(zh-Hans)", "-AppleLocale", "zh_CN"]
        app.launch()
        defer { app.terminate() }
        waitForUpload(app)
        selectPage("设置", app)
        let manage = app.buttons["管理购买与体验"]
        reveal(manage, in: app)
        activate(manage)
        let trial = app.buttons["pro.startTrial"]
        XCTAssertTrue(trial.waitForExistence(timeout: 10))
        let initiallyAvailable = XCTNSPredicateExpectation(
            predicate: NSPredicate(format: "enabled == true AND hittable == true"), object: trial)
        await fulfillment(of: [initiallyAvailable], timeout: 20)
        try LocalStoreKitFixture.validateApplicationProducts(trial.value as? String)
        activate(app.buttons["pro.done"])
        XCTAssertTrue(app.buttons["pro.done"].waitForNonExistence(timeout: 5))
        // Inject the public StoreKit failure only after proving that the app,
        // rather than the runner, is using the intended local product data.
        try await storeKit.session.setSimulatedError(.generic(.networkError(URLError(.notConnectedToInternet))), forAPI: .loadProducts)
        activate(manage)
        let reload = app.buttons["pro.reloadProducts"]
        XCTAssertTrue(reload.waitForExistence(timeout: 20))
        XCTAssertTrue(reload.isEnabled)
        XCTAssertTrue(trial.exists && !trial.isEnabled)
        XCTAssertFalse(app.buttons["pro.purchase"].exists)
        XCTAssertFalse(app.staticTexts["pro.permanentPriceNotice"].exists, "Unavailable prices must not be invented or reused.")
        XCTAssertTrue(app.staticTexts["pro.message"].exists)
        XCTAssertTrue(app.buttons["pro.restore"].isHittable)
        capture("pro-products-unavailable", app)
        try await storeKit.session.setSimulatedError(nil, forAPI: .loadProducts)
        activate(reload)
        let recovered = XCTNSPredicateExpectation(
            predicate: NSPredicate(format: "enabled == true AND hittable == true"), object: trial)
        await fulfillment(of: [recovered], timeout: 20)
        try LocalStoreKitFixture.validateApplicationProducts(trial.value as? String)
        XCTAssertFalse(app.staticTexts["pro.message"].exists, "A successful reload must clear the stale connectivity error.")
        XCTAssertTrue(storeKit.session.allTransactions().isEmpty, "Reloading metadata must not purchase a trial.")
        capture("pro-products-reloaded", app)
        activate(app.buttons["pro.done"])
    }
    #endif

    #if os(macOS)
    @MainActor func testPluginPermissionsInMinimumWindow() {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchEnvironment["UPIC_TEST_STORAGE_NAME"] = "uPic-Permissions-Review-\(UUID().uuidString)"
        app.launch()
        defer { app.terminate() }
        waitForUpload(app)
        let window = app.windows.firstMatch
        let originalSize = window.frame.size
        resize(window, to: CGSize(width: 720, height: 520))
        defer { resize(window, to: originalSize) }
        openPlugins(app)
        let details = app.buttons["plugin.details.app.upic.s3"]
        reveal(details, in: app)
        activate(details)
        activate(app.buttons["查看权限…"].firstMatch)
        XCTAssertTrue(app.staticTexts["插件权限"].waitForExistence(timeout: 5))
        let done = app.buttons["plugin.permissions.done"]
        XCTAssertTrue(done.waitForExistence(timeout: 5))
        XCTAssertFalse(app.buttons["plugin.permissions.authorize"].exists)
        XCTAssertTrue(done.isHittable)
        XCTAssertTrue(window.frame.contains(done.frame))
        capture("14-permissions-minimum-window", app)
        let source = app.staticTexts["更新来源"].firstMatch
        reveal(source, in: app)
        capture("15-permissions-update-source", app)
        activate(done)
        XCTAssertTrue(app.buttons["完成"].firstMatch.waitForExistence(timeout: 5))
        activate(app.buttons["完成"].firstMatch)
    }
    #endif

    /// Explicitly select this method and opt in to a review of the existing library.
    /// It navigates and copies one existing link; it never opens credentials or uploads.
    @MainActor func testExistingLibraryReadOnlyScreenshots() throws {
        guard ProcessInfo.processInfo.environment["UPIC_INTERFACE_REVIEW_EXISTING"] == "1" else {
            throw XCTSkip("Set UPIC_INTERFACE_REVIEW_EXISTING=1 to review the existing library explicitly.")
        }
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launch()
        defer { app.terminate() }
        waitForUpload(app)
        #if os(iOS)
        if reviewingLandscape {
            XCTAssertGreaterThan(app.frame.width, app.frame.height, "Review the actual landscape layout.")
        }
        #endif
        #if os(macOS)
        let originalWindowSize = app.windows.firstMatch.frame.size
        resize(app.windows.firstMatch, to: CGSize(width: 760, height: 570))
        defer { resize(app.windows.firstMatch, to: originalWindowSize) }
        #endif
        XCTAssertTrue(app.descendants(matching: .any)["upload.destination"].firstMatch.waitForExistence(timeout: 20))
        capture("existing-01-upload", app)

        selectPage("历史", app)
        let firstRecord = app.descendants(matching: .any)
            .matching(NSPredicate(format: "identifier BEGINSWITH %@", "history.record.")).firstMatch
        XCTAssertTrue(firstRecord.waitForExistence(timeout: 20), "The existing-library review requires an uploaded record.")
        capture("existing-02-history", app)
        let copy = app.buttons["复制链接"].firstMatch
        XCTAssertTrue(copy.waitForExistence(timeout: 5))
        activate(copy)
        XCTAssertTrue(app.buttons["已复制"].firstMatch.waitForExistence(timeout: 2))
        // Activate the leading content, away from the trailing copy button.
        let rowContent = firstRecord.coordinate(withNormalizedOffset: CGVector(dx: 0.25, dy: 0.5))
        #if os(macOS)
        rowContent.doubleClick()
        #else
        rowContent.tap()
        #endif
        let done = app.buttons["完成"].firstMatch
        XCTAssertTrue(done.waitForExistence(timeout: 5))
        capture("existing-03-history-detail", app)
        activate(done)

        #if os(iOS)
        selectPage("上传目标", app)
        XCTAssertTrue(app.buttons["destination.add"].waitForExistence(timeout: 5))
        capture("existing-04-destinations", app)
        #endif
        // macOS automatically opens an inline editor on the targets page.
        // Review that layout with the isolated fixture, never the real configuration.
        selectPage("设置", app)
        captureSettings("existing-05-settings", app)
        openPlugins(app)
        reveal(app.buttons["plugin.details.app.upic.s3"], in: app)
        capture("existing-06-plugins", app)
    }

    @MainActor func testInterfaceReviewScreenshots() throws {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchEnvironment["UPIC_TEST_STORAGE_NAME"] = "uPic-Interface-Review-\(UUID().uuidString)"
        #if os(iOS)
        let originalAppearance = XCUIDevice.shared.appearance
        let preserveAppearance = ProcessInfo.processInfo.environment["UPIC_REVIEW_PRESERVE_APPEARANCE"] == "1"
        if !preserveAppearance { XCUIDevice.shared.appearance = .light }
        defer { if !preserveAppearance { XCUIDevice.shared.appearance = originalAppearance } }
        let passwordMonitor = addUIInterruptionMonitor(withDescription: "Decline saving inert fixture credentials") { interruption in
            // XCTest supplies the owning alert even when AuthenticationServices
            // presents it outside the app process. Do not guess a system bundle.
            let offer = interruption.descendants(matching: .any).matching(NSPredicate(
                format: "(label CONTAINS %@ AND (label CONTAINS %@ OR label CONTAINS %@)) OR (label CONTAINS[c] %@ AND label CONTAINS[c] %@)",
                "密码", "保存", "存储", "password", "save"
            )).firstMatch
            let later = interruption.buttons.matching(NSPredicate(format: "label IN %@", ["以后", "Not Now"])).firstMatch
            guard offer.exists, later.exists, later.isHittable else { return false }
            later.tap()
            return true
        }
        defer { removeUIInterruptionMonitor(passwordMonitor) }
        let accountMonitor = addUIInterruptionMonitor(withDescription: "Defer simulator Apple Account verification") { interruption in
            let verification = interruption.descendants(matching: .any).matching(NSPredicate(
                format: "label CONTAINS %@ OR label CONTAINS[c] %@ OR label CONTAINS[c] %@",
                "账户验证", "Apple Account Verification", "Apple ID Verification"
            )).firstMatch
            let later = interruption.buttons.matching(NSPredicate(format: "label IN %@", ["以后", "Not Now"])).firstMatch
            guard verification.exists, later.exists, later.isHittable else { return false }
            later.tap()
            return true
        }
        defer { removeUIInterruptionMonitor(accountMonitor) }
        #endif
        app.launch()
        defer { app.terminate() }
        waitForUpload(app)
        #if os(iOS)
        if reviewingLandscape {
            XCTAssertGreaterThan(app.frame.width, app.frame.height, "Review the actual landscape layout.")
        }
        #endif
        #if os(macOS)
        let originalWindowSize = app.windows.firstMatch.frame.size
        resize(app.windows.firstMatch, to: CGSize(width: 760, height: 570))
        defer { resize(app.windows.firstMatch, to: originalWindowSize) }
        #endif
        XCTAssertTrue(app.staticTexts["连接存储服务"].firstMatch.waitForExistence(timeout: 5))
        #if os(iOS)
        // Attempt an inert heading interaction so XCTest can dispatch a system
        // interruption monitor before navigation's hittability checks. Deferring
        // verification never enters credentials or changes the signed-in account.
        app.staticTexts["连接存储服务"].firstMatch.tap()
        #endif
        capture("01-upload-empty", app)

        createR2Target(app)
        #if os(iOS)
        // Interruption monitors run during an attempted UI interaction, not on
        // screenshots or existence checks. Re-select this page without mutating it.
        selectPage("上传目标", app)
        #endif
        let saved = app.staticTexts[fixtureName].firstMatch
        XCTAssertTrue(saved.waitForExistence(timeout: 10))
        capture("02-destinations-configured", app)

        activate(saved)
        let name = app.textFields["destination.name"]
        XCTAssertTrue(name.waitForExistence(timeout: 5))
        XCTAssertEqual(name.value as? String, fixtureName)
        XCTAssertEqual(app.textFields["destination.field.endpoint"].value as? String,
                       "https://fixture.r2.cloudflarestorage.com")
        XCTAssertEqual(app.textFields["destination.field.storageBucket"].value as? String, "design-assets")
        capture("03-r2-editor-connection", app)
        reveal(app.secureTextFields["destination.field.secretKey"], in: app)
        capture("04-r2-editor-credentials", app)
        #if os(macOS)
        let processing = app.buttons["图片处理"].firstMatch
        // AppKit can report a partially clipped SwiftUI button as hittable.
        // Bring the final section into the viewport before clicking its label.
        app.descendants(matching: .any)["destination.form"].firstMatch.scroll(byDeltaX: 0, deltaY: -350)
        reveal(processing, in: app)
        processing.coordinate(withNormalizedOffset: CGVector(dx: 0.08, dy: 0.5)).click()
        XCTAssertTrue(NSPredicate(format: "value == %@", "已展开").evaluate(with: processing))
        let location = app.checkBoxes["移除位置与描述信息"].firstMatch
        reveal(location, in: app)
        XCTAssertTrue(location.isHittable)
        capture("04b-r2-image-processing", app)
        #endif
        activate(app.buttons["取消"].firstMatch)
        XCTAssertTrue(saved.waitForExistence(timeout: 5))

        selectPage("上传", app)
        waitForConfiguredUpload(app)
        capture("05-upload-configured", app)
        selectPage("历史", app)
        XCTAssertTrue(app.staticTexts["还没有上传记录"].firstMatch.waitForExistence(timeout: 5))
        capture("06-history-empty", app)

        selectPage("设置", app)
        captureSettings("07-settings", app)
        openPlugins(app)
        let details = app.buttons["plugin.details.app.upic.s3"]
        reveal(details, in: app)
        capture("08-plugins", app)
        activate(details)
        // LabeledContent may expose its title and value as one accessibility
        // element; the identifier remains stable across the native platforms.
        let identifier = app.descendants(matching: .any)["plugin.identifier"].firstMatch
        XCTAssertTrue(identifier.waitForExistence(timeout: 5))
        XCTAssertTrue((identifier.label + (identifier.value as? String ?? "")).contains("app.upic.s3"))
        XCTAssertTrue(app.buttons["完成"].firstMatch.waitForExistence(timeout: 5))
        capture("09-s3-plugin-details", app)
        #if os(macOS)
        activate(app.buttons["查看权限…"].firstMatch)
        XCTAssertTrue(app.staticTexts["插件权限"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.buttons["plugin.permissions.done"].waitForExistence(timeout: 5))
        XCTAssertFalse(app.buttons["plugin.permissions.authorize"].exists)
        capture("09b-s3-plugin-permissions", app)
        activate(app.buttons["plugin.permissions.done"])
        #endif
        activate(app.buttons["完成"].firstMatch)

        #if os(macOS)
        captureMinimumWindow(app)
        captureStatusMenu(app)
        #endif
        // Appearance review runs the read-only screenshot method with the
        // simulator's actual appearance set by simctl. XCUIDevice.appearance
        // did not change rendered appearance on the tested iOS 27 runtime.
    }

    @MainActor private func createR2Target(_ app: XCUIApplication) {
        selectPage("上传目标", app)
        let add = app.buttons["destination.add"]
        XCTAssertTrue(add.waitForExistence(timeout: 5))
        activate(add)
        let r2 = app.buttons["destination.service.r2"]
        XCTAssertTrue(r2.waitForExistence(timeout: 10))
        reveal(r2, in: app)
        activate(r2)
        let name = app.textFields["destination.name"]
        XCTAssertTrue(name.waitForExistence(timeout: 5))
        replaceText(name, with: fixtureName)

        // These values are deliberately unusable; the test never invokes upload.
        enter("https://fixture.r2.cloudflarestorage.com", into: app.textFields["destination.field.endpoint"], in: app)
        enter("design-assets", into: app.textFields["destination.field.storageBucket"], in: app)
        enter("https://images.example.com", into: app.textFields["destination.field.publicBaseURL"], in: app)
        #if os(iOS)
        let accessKey = app.textFields["destination.field.accessKey"]
        #else
        let accessKey = app.secureTextFields["destination.field.accessKey"]
        #endif
        enter("fixture-access-key", into: accessKey, in: app)
        let secretKey = app.secureTextFields["destination.field.secretKey"]
        enter("fixture-secret-key", into: secretKey, in: app)
        // enter() presses the real keyboard Done action on iOS. Do not send a
        // second Return to a field whose native editor has already resigned.
        let save = app.buttons["保存"].firstMatch
        XCTAssertTrue(save.waitForExistence(timeout: 5))
        XCTAssertTrue(save.isEnabled)
        activate(save)
        #if os(iOS)
        let dismissed = XCTNSPredicateExpectation(predicate: NSPredicate(format: "exists == false"),
            object: app.descendants(matching: .any)["destination.form"].firstMatch)
        XCTAssertEqual(XCTWaiter.wait(for: [dismissed], timeout: 5), .completed,
            "Wait for the editor dismissal before tapping the underlying tab bar.")
        #endif
    }

    @MainActor private func waitForUpload(_ app: XCUIApplication) {
        XCTAssertTrue(app.descendants(matching: .any)["upload.page"].firstMatch.waitForExistence(timeout: 20))
    }

    @MainActor private func waitForConfiguredUpload(_ app: XCUIApplication) {
        waitForUpload(app)
        let target = app.descendants(matching: .any)["upload.destination"].firstMatch
        XCTAssertTrue(target.waitForExistence(timeout: 10))
        #if os(macOS)
        XCTAssertEqual(target.value as? String, fixtureName)
        #else
        XCTAssertEqual(target.label, "上传到：" + fixtureName)
        #endif
        XCTAssertFalse(app.buttons["补全连接信息"].exists)
    }

    @MainActor private func openPlugins(_ app: XCUIApplication) {
        #if os(macOS)
        selectPage("插件", app)
        #else
        // The four-tab iOS layout exposes plugins through Settings.
        let link = app.buttons["settings.plugins"]
        reveal(link, in: app, scrollingDown: false)
        activate(link)
        #endif
        XCTAssertTrue(app.descendants(matching: .any)["plugin.install"].firstMatch.waitForExistence(timeout: 5))
    }

    @MainActor private func selectPage(_ title: String, _ app: XCUIApplication) {
        #if os(macOS)
        // NSTabViewController can expose toolbar items as buttons or radio buttons.
        let item = app.toolbars.descendants(matching: .any)
            .matching(NSPredicate(format: "label == %@", title)).firstMatch
        #else
        let tab = app.tabBars.buttons[title]
        let item = tab.exists ? tab : app.buttons[title].firstMatch
        #endif
        XCTAssertTrue(item.waitForExistence(timeout: 5))
        #if os(iOS)
        let available = XCTNSPredicateExpectation(predicate: NSPredicate(format: "isHittable == true"), object: item)
        guard XCTWaiter.wait(for: [available], timeout: 5) == .completed else {
            capture("navigation-blocked", app)
            XCTFail("Navigation must be available after dismissing the editor.")
            return
        }
        activate(item)
        let selected = XCTNSPredicateExpectation(predicate: NSPredicate(format: "isSelected == true"), object: item)
        XCTAssertEqual(XCTWaiter.wait(for: [selected], timeout: 5), .completed)
        #else
        activate(item)
        #endif
    }

    @MainActor private func enter(_ text: String, into field: XCUIElement, in app: XCUIApplication) {
        reveal(field, in: app)
        activate(field)
        field.typeText(text)
        #if os(iOS)
        // Use the form's normal Done action between fields, preserving input
        // while making the next row reachable in a landscape sheet.
        let keyboard = app.keyboards.firstMatch
        let done = keyboard.buttons.matching(NSPredicate(format: "identifier == %@ OR label ==[c] %@ OR label == %@", "Done", "done", "完成")).firstMatch
        if done.exists && done.isHittable {
            done.tap()
            XCTAssertTrue(keyboard.waitForNonExistence(timeout: 5))
        }
        #endif
    }

    @MainActor private func replaceText(_ field: XCUIElement, with text: String) {
        activate(field)
        #if os(macOS)
        field.typeKey("a", modifierFlags: .command)
        #else
        if let current = field.value as? String {
            field.typeText(String(repeating: XCUIKeyboardKey.delete.rawValue, count: current.count))
        }
        #endif
        field.typeText(text)
    }

    @MainActor private func reveal(_ element: XCUIElement, in app: XCUIApplication, scrollingDown: Bool = true,
                                   file: StaticString = #filePath, line: UInt = #line) {
        for _ in 0..<8 {
            if element.exists && element.isHittable { return }
            #if os(macOS)
            // The embedded editor has its own scroll view beside the target list.
            let form = app.descendants(matching: .any)["destination.form"].firstMatch
            let scroll = form.exists ? form : app.scrollViews.firstMatch
            scroll.scroll(byDeltaX: 0, deltaY: scrollingDown ? -350 : 350)
            #else
            let form = app.descendants(matching: .any)["destination.form"].firstMatch
            let collection = app.collectionViews.firstMatch
            let scroll = app.scrollViews.firstMatch
            let frame = form.exists ? form.frame : collection.exists ? collection.frame : scroll.exists ? scroll.frame : app.frame
            let top = max(frame.minY + 24, app.frame.minY + 120)
            let keyboard = app.keyboards.firstMatch
            let bottom = min(frame.maxY - 24, keyboard.exists ? keyboard.frame.minY - 24 : app.frame.maxY - 100)
            let visibleHeight = max(1, bottom - top)
            let direction: Bool
            let distance: CGFloat
            if element.exists, !element.frame.isEmpty {
                let needed = element.frame.maxY > bottom
                    ? element.frame.maxY - bottom + 16
                    : element.frame.minY - top - 16
                direction = needed > 0
                distance = min(max(abs(needed), 50), visibleHeight * 0.4)
            } else {
                direction = scrollingDown
                distance = visibleHeight * 0.35
            }
            let origin = app.coordinate(withNormalizedOffset: .zero)
            let start = direction ? bottom - 20 : top + 20
            // Begin in the form gutter: dragging across a focused URL field
            // moves its insertion point instead of the underlying scroll view.
            let gestureX = min(frame.maxX - 12, app.frame.maxX - 16)
            let from = origin.withOffset(CGVector(dx: gestureX - app.frame.minX, dy: start - app.frame.minY))
            let to = origin.withOffset(CGVector(dx: gestureX - app.frame.minX,
                                               dy: start + (direction ? -distance : distance) - app.frame.minY))
            from.press(forDuration: 0.05, thenDragTo: to)
            #endif
        }
        capture("unreachable-review-element", app)
        XCTAssertTrue(element.exists && element.isHittable, "Expected a visible review element: \(element)", file: file, line: line)
    }

    @MainActor private func activate(_ element: XCUIElement) {
        #if os(macOS)
        element.click()
        #else
        element.tap()
        #endif
    }

    @MainActor private func capture(_ name: String, _ app: XCUIApplication) {
        #if os(macOS)
        let attachment = XCTAttachment(screenshot: app.windows.firstMatch.screenshot())
        attachment.name = "mac-\(name)"
        #else
        let attachment = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        attachment.name = "ios-\(name)"
        #endif
        attachment.lifetime = .keepAlways
        add(attachment)
    }

    @MainActor private func captureSettings(_ name: String, _ app: XCUIApplication) {
        #if os(macOS)
        let general = app.descendants(matching: .any).matching(NSPredicate(format: "label == %@", "通用")).firstMatch
        XCTAssertTrue(general.waitForExistence(timeout: 5))
        activate(general)
        XCTAssertTrue(app.buttons["管理购买与体验"].waitForExistence(timeout: 5))
        capture(name, app)
        let sync = app.descendants(matching: .any).matching(NSPredicate(format: "label == %@", "同步")).firstMatch
        activate(sync)
        reveal(app.descendants(matching: .any)["settings.syncStatus"].firstMatch, in: app)
        capture(name + "-sync", app)
        for title in ["数据", "关于"] {
            let pane = app.descendants(matching: .any).matching(NSPredicate(format: "label == %@", title)).firstMatch
            activate(pane)
            capture(name + (title == "数据" ? "-data" : "-about"), app)
        }
        #else
        reveal(app.descendants(matching: .any)["settings.syncStatus"].firstMatch, in: app)
        capture(name, app)
        #endif
    }

    #if os(macOS)
    @MainActor func testExplicitlyUnselectedTargetDisablesVisibleUploadEntrypoints() throws {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchEnvironment["UPIC_TEST_STORAGE_NAME"] = "uPic-Unselected-Review-\(UUID().uuidString)"
        app.launch()
        defer { app.terminate() }
        waitForUpload(app)
        createR2Target(app)
        selectPage("上传", app)
        // SwiftUI Menu exposes native AXMenuButton children, not AXButton.
        let target = app.descendants(matching: .any)["upload.destination"].firstMatch
        XCTAssertTrue(target.waitForExistence(timeout: 5))
        target.click()
        capture("unselected-target-picker-open", app)
        // The inline SwiftUI popup is visible in the screenshot but the macOS
        // UI-test bridge omits its entries from the application's AX subtree.
        // Exercise its actual keyboard navigation, then assert the real value.
        app.typeKey(.home, modifierFlags: [])
        app.typeKey(.return, modifierFlags: [])
        let unselected = NSPredicate(format: "value == %@", "未选择")
        expectation(for: unselected, evaluatedWith: target)
        waitForExpectations(timeout: 5)
        XCTAssertFalse(app.buttons["选择文件…"].firstMatch.isEnabled)
        XCTAssertFalse(app.buttons["粘贴"].firstMatch.isEnabled)
        let status = app.descendants(matching: .any)["upic.status"].firstMatch
        status.click()
        let displayed = try XCTUnwrap(app.menus.allElementsBoundByIndex.first { !$0.frame.isEmpty && $0.isHittable })
        for title in ["选择文件…", "粘贴并上传", "截图并上传…"] {
            let action = displayed.menuItems[title].firstMatch
            XCTAssertTrue(action.exists); XCTAssertFalse(action.isEnabled)
        }
        let screenshot = XCTAttachment(screenshot: displayed.screenshot())
        screenshot.name = "mac-unselected-target-menu"; screenshot.lifetime = .keepAlways; add(screenshot)
        app.typeKey(.escape, modifierFlags: [])
        // The periodic snapshot refresh must preserve explicit no-selection.
        let idle = expectation(description: "Two periodic refresh intervals")
        DispatchQueue.main.asyncAfter(deadline: .now() + 6) { idle.fulfill() }
        wait(for: [idle], timeout: 8)
        XCTAssertEqual(target.value as? String, "未选择")
        XCTAssertFalse(app.buttons["选择文件…"].firstMatch.isEnabled)
        target.click()
        app.typeKey(.home, modifierFlags: [])
        app.typeKey(.downArrow, modifierFlags: [])
        app.typeKey(.return, modifierFlags: [])
        let reselected = NSPredicate(format: "value == %@", fixtureName)
        expectation(for: reselected, evaluatedWith: target)
        waitForExpectations(timeout: 5)
        XCTAssertTrue(app.buttons["选择文件…"].firstMatch.isEnabled)
        XCTAssertTrue(app.buttons["粘贴"].firstMatch.isEnabled)
    }

    @MainActor private func captureStatusMenu(_ app: XCUIApplication) {
        let status = app.descendants(matching: .any)["upic.status"].firstMatch
        XCTAssertTrue(status.waitForExistence(timeout: 5))
        status.click()
        let settings = app.menuItems["设置…"].firstMatch
        XCTAssertTrue(settings.waitForExistence(timeout: 5))
        XCTAssertTrue(app.menuItems["选择文件…"].firstMatch.exists)
        // AppKit also exposes an offscreen application menu with a zero frame.
        // Select the displayed status menu, not the first menu in the AX tree.
        let menu = app.menus.allElementsBoundByIndex.first { !$0.frame.isEmpty && $0.isHittable }
        let attachment = XCTAttachment(screenshot: menu?.screenshot() ?? XCUIScreen.main.screenshot())
        attachment.name = "mac-13-status-menu"
        attachment.lifetime = .keepAlways
        add(attachment)
        let formats = app.menuItems["链接格式：URL"].firstMatch
        XCTAssertTrue(formats.exists)
        formats.hover()
        let markdown = app.menuItems["Markdown"].firstMatch
        XCTAssertTrue(markdown.waitForExistence(timeout: 5))
        markdown.click()
        status.click()
        XCTAssertTrue(app.menuItems["链接格式：Markdown"].firstMatch.waitForExistence(timeout: 5))
        settings.click()
        let general = app.descendants(matching: .any).matching(NSPredicate(format: "label == %@", "通用")).firstMatch
        XCTAssertTrue(general.waitForExistence(timeout: 5))
        general.click()
        XCTAssertTrue(app.buttons["管理购买与体验"].waitForExistence(timeout: 5))
        // A settings request must survive reconstruction of a closed window.
        selectPage("上传", app)
        app.typeKey("w", modifierFlags: .command)
        status.click()
        XCTAssertTrue(settings.waitForExistence(timeout: 5))
        settings.click()
        XCTAssertTrue(general.waitForExistence(timeout: 5))
        general.click()
        XCTAssertTrue(app.buttons["管理购买与体验"].waitForExistence(timeout: 5))
        // Closing a window must not remove the status item or its reopen action.
        app.typeKey("w", modifierFlags: .command)
        status.click()
        let open = app.menuItems["打开 uPic"].firstMatch
        XCTAssertTrue(open.waitForExistence(timeout: 5))
        open.click()
        XCTAssertTrue(app.windows.firstMatch.waitForExistence(timeout: 5))
        XCTAssertEqual(app.windows.count, 1)
    }

    @MainActor private func captureMinimumWindow(_ app: XCUIApplication) {
        selectPage("上传", app)
        waitForConfiguredUpload(app)
        let window = app.windows.firstMatch
        let originalSize = window.frame.size
        defer { resize(window, to: originalSize) }
        // Drag beyond the declared minimum so AppKit applies the real constraint.
        resize(window, to: CGSize(width: 360, height: 280))
        let minimumSize = window.frame.size
        resize(window, to: CGSize(width: 360, height: 280))
        capture("10-minimum-window-upload-\(Int(minimumSize.width))x\(Int(minimumSize.height))", app)
        XCTAssertEqual(window.frame.width, minimumSize.width, accuracy: 2)
        XCTAssertEqual(window.frame.height, minimumSize.height, accuracy: 2)
        XCTAssertGreaterThanOrEqual(minimumSize.width, 720)
        XCTAssertGreaterThanOrEqual(minimumSize.height, 520)
        if originalSize.width > 740 { XCTAssertLessThan(minimumSize.width, originalSize.width) }
        selectPage("上传目标", app)
        XCTAssertTrue(app.staticTexts[fixtureName].firstMatch.waitForExistence(timeout: 5))
        capture("11-minimum-window-destinations", app)
        selectPage("设置", app)
        captureSettings("12-minimum-window-settings", app)
    }

    @MainActor private func resize(_ window: XCUIElement, to size: CGSize) {
        let corner = window.coordinate(withNormalizedOffset: CGVector(dx: 1, dy: 1))
            .withOffset(CGVector(dx: -2, dy: -2))
        let destination = window.coordinate(withNormalizedOffset: .zero)
            .withOffset(CGVector(dx: size.width - 2, dy: size.height - 2))
        corner.click(forDuration: 0.1, thenDragTo: destination)
    }
    #endif
}
