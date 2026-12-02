import XCTest

final class UPicUITests: XCTestCase {
    @MainActor func testR2ConnectionAndCredentialsSurviveNameEdit() throws {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchEnvironment["UPIC_TEST_STORAGE_NAME"] = "uPic-R2-UI-\(UUID().uuidString)"
        app.launch()
        XCTAssertTrue(app.descendants(matching: .any)["upload.page"].firstMatch.waitForExistence(timeout: 20))
        selectPage("上传目标", app)
        activate(app.buttons["添加上传目标"].firstMatch)
        let service = app.buttons["destination.service.r2"]
        XCTAssertTrue(service.waitForExistence(timeout: 5))
        screenshot("06-storage-services", app)
        activate(service)
        let name = app.textFields["destination.name"]
        XCTAssertTrue(name.waitForExistence(timeout: 5))
        replaceText(name, with: "R2 fixture")
        let endpoint = app.textFields["destination.field.endpoint"]
        let bucket = app.textFields["destination.field.storageBucket"]
        let publicURL = app.textFields["destination.field.publicBaseURL"]
        activate(endpoint); endpoint.typeText("https://fixture.r2.cloudflarestorage.com")
        activate(bucket); bucket.typeText("images")
        activate(publicURL); publicURL.typeText("https://images.example.com")
        // These are intentionally unusable credentials; no upload is requested.
        #if os(iOS)
        let accessKey = app.textFields["destination.field.accessKey"]
        #else
        let accessKey = app.secureTextFields["destination.field.accessKey"]
        #endif
        reveal(accessKey, in: app)
        activate(accessKey); accessKey.typeText("fixture-access")
        let secretKey = app.secureTextFields["destination.field.secretKey"]
        if !secretKey.exists { reveal(secretKey, in: app) }
        activate(secretKey); secretKey.typeText("fixture-secret")
        ensureTemporaryCredentialsExpanded(in: app)
        let sessionToken = app.secureTextFields["destination.field.sessionToken"]
        reveal(sessionToken, in: app); activate(sessionToken)
        sessionToken.typeText("fixture-session-token")
        // Enter all three consecutively before any reveal operation, so a
        // password-generation heuristic cannot be hidden by changing focus.
        assertCredential("sessionToken", equals: "fixture-session-token", in: app)
        // A third secret must not make AutoFill overwrite either existing field.
        assertCredential("accessKey", equals: "fixture-access", in: app, scrollingDown: false)
        assertCredential("secretKey", equals: "fixture-secret", in: app)
        screenshot("r2-credentials-before-save", app)
        activate(app.buttons["保存"].firstMatch)
        let saved = app.staticTexts["R2 fixture"].firstMatch
        XCTAssertTrue(saved.waitForExistence(timeout: 10)); activate(saved)
        XCTAssertTrue(name.waitForExistence(timeout: 5))
        XCTAssertEqual(endpoint.value as? String, "https://fixture.r2.cloudflarestorage.com")
        XCTAssertEqual(bucket.value as? String, "images")
        replaceText(name, with: "Renamed R2")
        activate(app.buttons["保存"].firstMatch)
        app.terminate(); app.launch()
        selectPage("上传目标", app)
        let renamed = app.staticTexts["Renamed R2"].firstMatch
        XCTAssertTrue(renamed.waitForExistence(timeout: 10)); activate(renamed)
        XCTAssertTrue(name.waitForExistence(timeout: 5))
        XCTAssertEqual(endpoint.value as? String, "https://fixture.r2.cloudflarestorage.com")
        XCTAssertEqual(bucket.value as? String, "images")
        XCTAssertEqual(publicURL.value as? String, "https://images.example.com")
        assertCredential("accessKey", equals: "fixture-access", in: app)
        assertCredential("secretKey", equals: "fixture-secret", in: app)
        ensureTemporaryCredentialsExpanded(in: app)
        assertCredential("sessionToken", equals: "fixture-session-token", in: app)
        screenshot("07-r2-after-name-edit", app)
    }

    @MainActor func testPluginDeactivationSurvivesRelaunchAndCanBeReenabled() throws {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchEnvironment["UPIC_TEST_STORAGE_NAME"] = "uPic-UI-\(UUID().uuidString)"
        app.launch()
        XCTAssertTrue(app.descendants(matching: .any)["upload.page"].firstMatch.waitForExistence(timeout: 20))
        selectPage("插件", app)
        let manage = app.descendants(matching: .any)["plugin.manage.app.upic.cos"].firstMatch
        XCTAssertTrue(manage.waitForExistence(timeout: 5)); activate(manage)
        #if os(macOS)
        activate(manage.descendants(matching: .menuItem)["停用插件"].firstMatch)
        #else
        activate(app.buttons["停用插件"].firstMatch)
        #endif
        #if os(macOS)
        // Native confirmations also expose a Touch Bar action with this title.
        activate(app.sheets.buttons["停用 腾讯云 COS"].firstMatch)
        #else
        activate(app.buttons["停用 腾讯云 COS"].firstMatch)
        #endif
        let enable = app.buttons["plugin.enable.app.upic.cos"]
        reveal(enable, in: app)
        app.terminate(); app.launch(); selectPage("插件", app)
        reveal(enable, in: app)
        activate(enable)
        reveal(manage, in: app, scrollingDown: false)
        XCTAssertFalse(enable.exists)
    }

    @MainActor func testDestinationAndCredentialSurviveRelaunch() throws {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchEnvironment["UPIC_TEST_STORAGE_NAME"] = "uPic-UI-\(UUID().uuidString)"
        app.launch()
        XCTAssertTrue(app.descendants(matching: .any)["upload.page"].firstMatch.waitForExistence(timeout: 20))
        selectPage("上传目标", app)
        activate(app.buttons["添加上传目标"].firstMatch)
        chooseCOS(app)
        let name = app.textFields["destination.name"]
        XCTAssertTrue(name.waitForExistence(timeout: 5))
        replaceText(name, with: "Saved COS target")
        // These are inert fixture values. This test never requests an upload.
        let endpoint = app.textFields["destination.field.endpoint"]
        activate(endpoint); endpoint.typeText("https://bucket.example.com")
        let publicURL = app.textFields["destination.field.publicBaseURL"]
        activate(publicURL); publicURL.typeText("https://images.example.com")
        #if os(iOS)
        let accessKey = app.textFields["destination.field.accessKey"]
        #else
        let accessKey = app.secureTextFields["destination.field.accessKey"]
        #endif
        if !accessKey.exists { reveal(accessKey, in: app) }
        activate(accessKey); accessKey.typeText("fixture-access")
        let secretKey = app.secureTextFields["destination.field.secretKey"]
        if !secretKey.exists { reveal(secretKey, in: app) }
        activate(secretKey); secretKey.typeText("fixture-secret")
        activate(app.buttons["保存"].firstMatch)
        XCTAssertTrue(app.staticTexts["Saved COS target"].waitForExistence(timeout: 10))
        app.terminate(); app.launch()
        selectPage("上传目标", app)
        let saved = app.staticTexts["Saved COS target"].firstMatch
        XCTAssertTrue(saved.waitForExistence(timeout: 10)); activate(saved)
        XCTAssertTrue(name.waitForExistence(timeout: 5))
        XCTAssertEqual(name.value as? String, "Saved COS target")
        XCTAssertEqual(app.textFields["destination.field.endpoint"].value as? String, "https://bucket.example.com")
        // All fields now belong to the same configuration. Existing secrets are
        // masked, directly editable, and survive independent edits to one field.
        assertCredential("accessKey", equals: "fixture-access", in: app)
        assertCredential("secretKey", equals: "fixture-secret", in: app)
        replaceText(app.secureTextFields["destination.field.secretKey"], with: "fixture-secret-updated")
        activate(app.buttons["保存"].firstMatch)
        XCTAssertTrue(saved.waitForExistence(timeout: 10))
        app.terminate(); app.launch(); selectPage("上传目标", app)
        XCTAssertTrue(saved.waitForExistence(timeout: 10)); activate(saved)
        XCTAssertTrue(name.waitForExistence(timeout: 5))
        assertCredential("accessKey", equals: "fixture-access", in: app)
        assertCredential("secretKey", equals: "fixture-secret-updated", in: app)
        screenshot("05-persisted-destination", app)
    }

    @MainActor func testDisabledPluginCanBeRestoredWithoutLosingDestinationDraft() {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchEnvironment["UPIC_TEST_STORAGE_NAME"] = "uPic-Recovery-UI-\(UUID().uuidString)"
        app.launch()
        defer { app.terminate() }
        XCTAssertTrue(app.descendants(matching: .any)["upload.page"].firstMatch.waitForExistence(timeout: 20))
        selectPage("上传目标", app)
        activate(app.buttons["添加上传目标"].firstMatch)
        chooseCOS(app)
        let name = app.textFields["destination.name"]
        XCTAssertTrue(name.waitForExistence(timeout: 5))
        replaceText(name, with: "Recovery COS")
        for (id, value) in [("endpoint", "https://bucket.example.com"), ("publicBaseURL", "https://images.example.com")] {
            let field = app.textFields["destination.field.\(id)"]
            reveal(field, in: app); activate(field); field.typeText(value)
        }
        #if os(iOS)
        let access = app.textFields["destination.field.accessKey"]
        #else
        let access = app.secureTextFields["destination.field.accessKey"]
        #endif
        reveal(access, in: app); activate(access); access.typeText("recovery-access")
        let secret = app.secureTextFields["destination.field.secretKey"]
        reveal(secret, in: app); activate(secret); secret.typeText("recovery-secret")
        activate(app.buttons["保存"].firstMatch)
        XCTAssertTrue(app.staticTexts["Recovery COS"].firstMatch.waitForExistence(timeout: 10))

        selectPage("插件", app)
        let manage = app.descendants(matching: .any)["plugin.manage.app.upic.cos"].firstMatch
        reveal(manage, in: app); activate(manage)
        #if os(macOS)
        activate(manage.descendants(matching: .menuItem)["停用插件"].firstMatch)
        #else
        activate(app.buttons["停用插件"].firstMatch)
        #endif
        #if os(macOS)
        // Native confirmations also expose a Touch Bar action with this title.
        activate(app.sheets.buttons["停用 腾讯云 COS"].firstMatch)
        #else
        activate(app.buttons["停用 腾讯云 COS"].firstMatch)
        #endif
        let enable = app.buttons["plugin.enable.app.upic.cos"]
        reveal(enable, in: app)

        selectPage("上传目标", app)
        activate(app.staticTexts["Recovery COS"].firstMatch)
        XCTAssertTrue(name.waitForExistence(timeout: 5))
        replaceText(name, with: "Preserved recovery draft")
        let restore = app.buttons["destination.managePlugins"]
        reveal(restore, in: app); activate(restore)
        reveal(enable, in: app); activate(enable)
        let done = app.buttons["destination.plugins.done"]
        XCTAssertTrue(done.waitForExistence(timeout: 5)); activate(done)
        reveal(name, in: app, scrollingDown: false)
        XCTAssertEqual(name.value as? String, "Preserved recovery draft")
        assertCredential("accessKey", equals: "recovery-access", in: app)
        assertCredential("secretKey", equals: "recovery-secret", in: app)
        activate(app.buttons["保存"].firstMatch)
        app.terminate(); app.launch(); selectPage("上传目标", app)
        let saved = app.staticTexts["Preserved recovery draft"].firstMatch
        XCTAssertTrue(saved.waitForExistence(timeout: 10)); activate(saved)
        XCTAssertEqual(name.value as? String, "Preserved recovery draft")
        assertCredential("accessKey", equals: "recovery-access", in: app)
        assertCredential("secretKey", equals: "recovery-secret", in: app)
        screenshot("plugin-recovery-preserved-draft", app)
    }

    @MainActor func testNativeNavigationPluginsAndDestinationForm() async throws {
        continueAfterFailure = false
        let storeKit = try await LocalStoreKitFixture(forUserInterfaceTesting: true)
        defer { storeKit.reset() }
        let app = XCUIApplication()
        defer { app.terminate() }
        app.launchEnvironment["UPIC_TEST_STORAGE_NAME"] = "uPic-UI-\(UUID().uuidString)"
        app.launchArguments = ["-AppleLanguages", "(zh-Hans)", "-AppleLocale", "zh_CN"]
        app.launch()
        XCTAssertTrue(app.descendants(matching: .any)["upload.page"].firstMatch.waitForExistence(timeout: 20))
        screenshot("01-upload", app)
        selectPage("上传目标", app)
        #if os(macOS)
        XCTAssertTrue(app.staticTexts["添加上传目标"].firstMatch.waitForExistence(timeout: 5))
        #else
        XCTAssertTrue(app.staticTexts["连接存储服务"].waitForExistence(timeout: 5))
        #endif
        activate(app.buttons["添加上传目标"].firstMatch)
        chooseCOS(app)
        let name = app.textFields["destination.name"]
        XCTAssertTrue(name.waitForExistence(timeout: 5))
        replaceText(name, with: "Test destination")
        screenshot("02-destination-form", app)
        activate(app.buttons["取消"].firstMatch)
        #if os(iOS)
        let discard = app.buttons["destination.discardChanges"].firstMatch
        XCTAssertTrue(discard.waitForExistence(timeout: 5))
        activate(discard)
        #endif
        selectPage("插件", app)
        reveal(app.buttons["plugin.details.app.upic.s3"], in: app)
        reveal(app.buttons["plugin.details.app.upic.see"], in: app)
        screenshot("03-plugins", app)
        selectPage("历史", app)
        XCTAssertTrue(app.staticTexts["还没有上传记录"].waitForExistence(timeout: 5))
        selectPage("设置", app)
        XCTAssertFalse(app.buttons["立即同步"].exists)
        #if os(macOS)
        activate(app.descendants(matching: .any).matching(NSPredicate(format: "label == %@", "同步")).firstMatch)
        #endif
        let syncStatus = app.descendants(matching: .any)["settings.syncStatus"].firstMatch
        reveal(syncStatus, in: app)
        let isolatedStatus = XCTNSPredicateExpectation(predicate: NSPredicate(
            format: "label CONTAINS %@ OR value CONTAINS %@", "仅保存在此设备", "仅保存在此设备"
        ), object: syncStatus)
        XCTAssertEqual(XCTWaiter.wait(for: [isolatedStatus], timeout: 5), .completed,
                       "The fixture must use its isolated local library.")
        #if os(macOS)
        activate(app.descendants(matching: .any).matching(NSPredicate(format: "label == %@", "通用")).firstMatch)
        #endif
        XCTAssertTrue(app.buttons["管理购买与体验"].waitForExistence(timeout: 5))
        activate(app.buttons["管理购买与体验"])
        let trial = app.buttons["pro.startTrial"]
        XCTAssertTrue(trial.waitForExistence(timeout: 5))
        XCTAssertEqual(trial.label, "开始 7 天免费体验")
        let availableTrial = XCTNSPredicateExpectation(
            predicate: NSPredicate(format: "enabled == true AND hittable == true"), object: trial)
        await fulfillment(of: [availableTrial], timeout: 20)
        let lifetimePrice = app.staticTexts["pro.permanentPriceNotice"]
        XCTAssertTrue(lifetimePrice.isHittable, "The real permanent price must be visible before confirming a trial.")
        XCTAssertLessThanOrEqual(lifetimePrice.frame.maxY, trial.frame.minY)
        try LocalStoreKitFixture.validateApplicationProducts(trial.value as? String)
        screenshot("04-trial", app)
        activate(trial)
        XCTAssertTrue(app.staticTexts.matching(NSPredicate(format: "label CONTAINS %@ OR value CONTAINS %@", "体验还剩 7 天", "体验还剩 7 天")).firstMatch.waitForExistence(timeout: 10))
        app.terminate(); app.launch()
        selectPage("设置", app)
        XCTAssertTrue(app.staticTexts.matching(NSPredicate(format: "label CONTAINS %@ OR value CONTAINS %@", "体验还剩 7 天", "体验还剩 7 天")).firstMatch.waitForExistence(timeout: 10))
        let manage = app.buttons["管理购买与体验"]
        reveal(manage, in: app)
        activate(manage)
        let status = app.descendants(matching: .any)["pro.status"].firstMatch
        let verifiedTrial = XCTNSPredicateExpectation(predicate: NSPredicate(format: "value == %@",
            LocalStoreKitFixture.trialProductID + "|xcode|NonConsumable|active"), object: status)
        await fulfillment(of: [verifiedTrial], timeout: 10)
        XCTAssertEqual(storeKit.session.allTransactions().filter { $0.productIdentifier == LocalStoreKitFixture.trialProductID }.count, 1)
        screenshot("05-trial-restored-verified-xcode", app)
        activate(app.buttons["pro.done"])
    }
    @MainActor private func ensureTemporaryCredentialsExpanded(in app: XCUIApplication,
                                                              file: StaticString = #filePath, line: UInt = #line) {
        let disclosure = app.buttons["destination.temporaryCredentials"].firstMatch
        reveal(disclosure, in: app, file: file, line: line)
        // The native Form may omit offscreen child fields from accessibility.
        // Read the disclosure control's own state, never child existence.
        let state = disclosure.value as? String
        XCTAssertTrue(state == "已展开" || state == "已折叠", "The disclosure must expose its actual expanded state.", file: file, line: line)
        if state == "已折叠" { activate(disclosure) }
        let expanded = XCTNSPredicateExpectation(predicate: NSPredicate(format: "value == %@", "已展开"), object: disclosure)
        XCTAssertEqual(XCTWaiter.wait(for: [expanded], timeout: 3), .completed, "Temporary credentials must stay expanded.", file: file, line: line)
        let masked = app.secureTextFields["destination.field.sessionToken"]
        let revealed = app.textFields["destination.field.sessionToken"]
        let field = revealed.exists ? revealed : masked
        reveal(field, in: app, file: file, line: line)
        XCTAssertTrue(field.exists && field.isHittable, "Temporary credentials must be expanded.", file: file, line: line)
    }
    @MainActor private func assertCredential(_ fieldID: String, equals fixture: String, in app: XCUIApplication, scrollingDown: Bool = true,
                                                file: StaticString = #filePath, line: UInt = #line) {
        let identifier = "destination.field.\(fieldID)"
        let masked = app.secureTextFields[identifier]
        #if os(iOS)
        if fieldID == "accessKey" {
            let visible = app.textFields[identifier]
            reveal(visible, in: app, scrollingDown: scrollingDown, file: file, line: line)
            XCTAssertEqual(visible.value as? String, fixture, file: file, line: line)
            return
        }
        #endif
        reveal(masked, in: app, scrollingDown: scrollingDown, file: file, line: line)
        XCTAssertNotEqual(masked.value as? String, fixture, "Saved secret must be masked", file: file, line: line)
        let toggle = app.buttons["destination.reveal.\(fieldID)"]
        activate(toggle)
        let visible = app.textFields[identifier]
        XCTAssertTrue(visible.waitForExistence(timeout: 3), file: file, line: line)
        XCTAssertEqual(visible.value as? String, fixture, file: file, line: line)
        // Revealing a focused secure field can change keyboard height and move
        // the row. Resolve a hittable eye button again before masking it.
        reveal(toggle, in: app, scrollingDown: scrollingDown, file: file, line: line)
        activate(toggle)
        XCTAssertTrue(masked.waitForExistence(timeout: 3), file: file, line: line)
    }
    @MainActor private func chooseCOS(_ app: XCUIApplication) {
        let service = app.buttons["destination.service.cos"]
        reveal(service, in: app)
        activate(service)
    }
    @MainActor private func replaceText(_ field: XCUIElement, with text: String) {
        activate(field)
        if let current = field.value as? String {
            field.typeText(String(repeating: XCUIKeyboardKey.delete.rawValue, count: current.count))
        }
        field.typeText(text)
    }
    @MainActor private func reveal(_ element: XCUIElement, in app: XCUIApplication, scrollingDown: Bool = true,
                                   file: StaticString = #filePath, line: UInt = #line) {
        for _ in 0..<8 {
            if element.exists && element.isHittable { return }
            #if os(macOS)
            app.scrollViews.firstMatch.scroll(byDeltaX: 0, deltaY: scrollingDown ? -400 : 400)
            #else
            // App-wide swipes can land on the software keyboard instead of the
            // form. Keep this gesture within the visible portion of its content.
            let collection = app.collectionViews.firstMatch
            let scroll = app.scrollViews.firstMatch
            let form = app.descendants(matching: .any)["destination.form"].firstMatch
            let frame = form.exists ? form.frame : collection.exists ? collection.frame : scroll.exists ? scroll.frame : app.frame
            let top = max(frame.minY + 24, app.frame.minY + 120)
            let keyboard = app.keyboards.firstMatch
            let bottom = min(frame.maxY - 24, keyboard.exists ? keyboard.frame.minY - 24 : app.frame.maxY - 100)
            let upper = top + (bottom - top) * 0.2
            let lower = top + (bottom - top) * 0.8
            let origin = app.coordinate(withNormalizedOffset: .zero)
            let from = origin.withOffset(CGVector(dx: frame.midX, dy: scrollingDown ? lower : upper))
            let to = origin.withOffset(CGVector(dx: frame.midX, dy: scrollingDown ? upper : lower))
            from.press(forDuration: 0.05, thenDragTo: to)
            #endif
        }
        screenshot("unreachable-element", app)
        let tree = XCTAttachment(string: app.debugDescription)
        tree.name = "unreachable-element-accessibility"; tree.lifetime = .keepAlways; add(tree)
        XCTAssertTrue(element.exists && element.isHittable, "Expected a visible element: \(element)", file: file, line: line)
    }
    @MainActor private func activate(_ element: XCUIElement) {
        #if os(macOS)
        element.click()
        #else
        element.tap()
        #endif
    }
    @MainActor private func selectPage(_ label: String, _ app: XCUIApplication) {
        #if os(macOS)
        let page = app.descendants(matching: .any).matching(NSPredicate(format: "label == %@", label)).firstMatch
        XCTAssertTrue(page.waitForExistence(timeout: 5))
        activate(page)
        #else
        if label == "插件" {
            let settings = app.tabBars.buttons["设置"]
            if settings.exists {
                tapTab(settings, in: app)
            }
            let back = app.navigationBars.buttons["设置"]
            if back.exists { activate(back) }
            let plugins = app.buttons["settings.plugins"].firstMatch
            reveal(plugins, in: app)
            activate(plugins)
            return
        }
        let tab = app.tabBars.buttons[label]
        if tab.exists {
            tapTab(tab, in: app)
        }
        else { activate(app.buttons[label].firstMatch) }
        if label == "设置" {
            let back = app.navigationBars.buttons["设置"]
            if back.exists { activate(back) }
        }
        #endif
    }
    #if os(iOS)
    @MainActor private func tapTab(_ tab: XCUIElement, in app: XCUIApplication) {
        let available = XCTNSPredicateExpectation(predicate: NSPredicate(format: "isHittable == true"), object: tab)
        guard XCTWaiter.wait(for: [available], timeout: 5) == .completed else {
            screenshot("navigation-blocked", app)
            let tree = XCTAttachment(string: app.debugDescription)
            tree.name = "Navigation blocked AX"; tree.lifetime = .keepAlways; add(tree)
            XCTFail("Navigation must be available after dismissing the editor.")
            return
        }
        tab.tap()
        let selected = XCTNSPredicateExpectation(predicate: NSPredicate(format: "isSelected == true"), object: tab)
        XCTAssertEqual(XCTWaiter.wait(for: [selected], timeout: 5), .completed)
    }
    #endif
    @MainActor private func screenshot(_ name: String, _ app: XCUIApplication) {
        #if os(macOS)
        let attachment = XCTAttachment(screenshot: app.windows.firstMatch.screenshot())
        #else
        let attachment = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        #endif
        attachment.name = name; attachment.lifetime = .keepAlways; add(attachment)
    }
}
