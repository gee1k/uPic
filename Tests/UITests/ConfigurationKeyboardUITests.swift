#if os(iOS)
import UIKit
import XCTest

/// Actual software-keyboard actions in a UUID local library. All values are
/// inert fixtures; no target is saved and no trial, account or upload is used.
final class ConfigurationKeyboardUITests: XCTestCase {
    @MainActor func testSingleLineDoneDismissesKeyboardWithoutSavingOrChangingValues() {
        verifySingleLineDone()
    }

    @MainActor func testIPadLandscapeSingleLineDoneDismissesKeyboardWithoutSavingOrChangingValues() throws {
        guard UIDevice.current.userInterfaceIdiom == .pad else { throw XCTSkip("This case requires an iPad.") }
        let original = XCUIDevice.shared.orientation
        XCUIDevice.shared.orientation = .landscapeLeft
        defer { XCUIDevice.shared.orientation = original == .unknown ? .portrait : original }
        verifySingleLineDone(requiresLandscape: true)
    }

    @MainActor private func verifySingleLineDone(requiresLandscape: Bool = false) {
        let accountMonitor = observeAccountVerification()
        defer { removeUIInterruptionMonitor(accountMonitor) }
        let app = launchIsolatedApp()
        defer { app.terminate() }
        guard openR2Editor(in: app) else { return }
        if requiresLandscape {
            guard require(app.frame.width > app.frame.height, "The keyboard case must run in actual iPad landscape", in: app) else { return }
        }

        let inputs = [
            ("destination.name", "键盘完成测试"),
            ("destination.field.endpoint", "https://fixture.r2.cloudflarestorage.com"),
            ("destination.field.storageBucket", "keyboard-fixture"),
            ("destination.field.publicBaseURL", "https://images.example.invalid/base%252Ftenant")
        ]
        for (identifier, value) in inputs {
            let field = app.textFields[identifier]
            guard reveal(field, in: app) else { return }
            field.tap()
            guard require(app.keyboards.firstMatch.waitForExistence(timeout: 5),
                          "Typing must use the real software keyboard", in: app) else { return }
            field.typeText(value)
            guard require(field.value as? String == value, "The complete input must be present before Done", in: app),
                  pressKeyboardDone(in: app) else { return }
            XCTAssertEqual(field.value as? String, value, "Done must retain the field value exactly.")
            XCTAssertTrue(app.buttons["destination.cancel"].exists, "Done must not submit or dismiss the editor.")
            XCTAssertFalse(app.descendants(matching: .any).matching(NSPredicate(format: "identifier BEGINSWITH %@", "destination.validation.")).firstMatch.exists,
                           "Done must not trigger Save validation.")
            capture("keyboard-done-" + identifier, app)
        }

        // Moving between fields and dismissing each keyboard must retain all
        // prior entries, including the URL's literal percent-encoded bytes.
        for (identifier, value) in inputs.reversed() {
            let field = app.textFields[identifier]
            guard reveal(field, in: app) else { return }
            XCTAssertEqual(field.value as? String, value)
        }
        guard discardAndVerifyNoSavedTarget(in: app) else { return }
    }

    @MainActor func testSecureCredentialKeepsItsLocalDoneAndValue() {
        verifyCredentialDone()
    }

    @MainActor func testIPadLandscapeSecureCredentialKeepsItsLocalDoneAndValue() throws {
        guard UIDevice.current.userInterfaceIdiom == .pad else { throw XCTSkip("This case requires an iPad.") }
        let original = XCUIDevice.shared.orientation
        XCUIDevice.shared.orientation = .landscapeLeft
        defer { XCUIDevice.shared.orientation = original == .unknown ? .portrait : original }
        verifyCredentialDone(requiresLandscape: true)
    }

    @MainActor private func verifyCredentialDone(requiresLandscape: Bool = false) {
        let accountMonitor = observeAccountVerification()
        defer { removeUIInterruptionMonitor(accountMonitor) }
        let app = launchIsolatedApp()
        defer { app.terminate() }
        guard openR2Editor(in: app) else { return }
        if requiresLandscape {
            guard require(app.frame.width > app.frame.height, "The keyboard case must run in actual iPad landscape", in: app) else { return }
        }

        let field = app.secureTextFields["destination.field.secretKey"]
        guard reveal(field, in: app) else { return }
        field.tap()
        guard require(app.keyboards.firstMatch.waitForExistence(timeout: 5),
                      "The secure credential must open its native keyboard", in: app) else { return }
        field.typeText("synthetic-keyboard-secret")
        guard pressKeyboardDone(in: app) else { return }
        XCTAssertTrue(app.buttons["destination.cancel"].exists)

        let revealButton = app.buttons["destination.reveal.secretKey"]
        guard reveal(revealButton, in: app) else { return }
        revealButton.tap()
        let revealed = app.textFields["destination.field.secretKey"]
        guard require(revealed.waitForExistence(timeout: 5), "Revealing the fixture must keep the same editable field", in: app) else { return }
        XCTAssertEqual(revealed.value as? String, "synthetic-keyboard-secret",
                       "The credential's local Done action must retain its bound value.")
        XCTAssertFalse(app.keyboards.firstMatch.exists, "Revealing an unfocused credential must not reopen the keyboard.")
        capture("credential-local-done-retains-synthetic-value", app)
        guard discardAndVerifyNoSavedTarget(in: app) else { return }
    }

    @MainActor private func launchIsolatedApp() -> XCUIApplication {
        continueAfterFailure = true
        let app = XCUIApplication()
        app.launchEnvironment["UPIC_TEST_STORAGE_NAME"] = "uPic-Keyboard-UI-\(UUID().uuidString)"
        app.launchEnvironment.removeValue(forKey: "UPIC_TEST_DATA_DIR")
        app.launchArguments = ["-AppleLanguages", "(zh-Hans)", "-AppleLocale", "zh_CN"]
        app.launch()
        return app
    }

    @MainActor private func openR2Editor(in app: XCUIApplication) -> Bool {
        guard selectUploadTargets(in: app) else { return false }
        let add = app.buttons["destination.add"].firstMatch
        guard require(add.waitForExistence(timeout: 5) && waitForHittable(add), "The add action must be visible", in: app) else { return false }
        add.tap()
        let service = app.buttons["destination.service.r2"].firstMatch
        guard require(service.waitForExistence(timeout: 5) && waitForHittable(service), "The R2 service must be visible", in: app) else { return false }
        service.tap()
        return require(app.textFields["destination.name"].waitForExistence(timeout: 5), "The editor must open", in: app)
    }

    @MainActor private func pressKeyboardDone(in app: XCUIApplication) -> Bool {
        let keyboard = app.keyboards.firstMatch
        // The real secure ASCII keyboard exposes identifier "Done" with the
        // lowercase label "done"; SwiftUI's localized keyboard uses "完成".
        let done = keyboard.buttons.matching(NSPredicate(format: "identifier == %@ OR label == %@ OR label ==[c] %@", "Done", "完成", "done")).firstMatch
        guard require(done.waitForExistence(timeout: 5) && waitForHittable(done),
                      "The keyboard must offer an explicit Done action", in: app) else { return false }
        done.tap()
        return require(keyboard.waitForNonExistence(timeout: 5), "Done must dismiss the software keyboard", in: app)
    }

    @MainActor private func discardAndVerifyNoSavedTarget(in app: XCUIApplication) -> Bool {
        let cancel = app.buttons["destination.cancel"]
        guard require(cancel.exists && waitForHittable(cancel), "The unfinished editor must still have Cancel", in: app) else { return false }
        cancel.tap()
        let discard = app.alerts["放弃未保存的修改？"].buttons["destination.discardChanges"].firstMatch
        guard require(discard.waitForExistence(timeout: 5) && waitForHittable(discard),
                      "Done must leave the inputs as an unsaved draft", in: app) else { return false }
        discard.tap()
        guard require(app.buttons["destination.cancel"].waitForNonExistence(timeout: 5), "Discard must close the editor", in: app) else { return false }
        app.terminate()
        app.launch()
        guard selectUploadTargets(in: app) else { return false }
        return require(app.staticTexts["连接存储服务"].firstMatch.waitForExistence(timeout: 5),
                       "The library must remain empty after keyboard Done and discarded input", in: app)
    }

    @MainActor private func selectUploadTargets(in app: XCUIApplication) -> Bool {
        guard require(app.descendants(matching: .any)["upload.page"].firstMatch.waitForExistence(timeout: 20),
                      "The isolated app must finish opening", in: app) else { return false }
        // Trigger an interruption monitor through an inert heading interaction,
        // before waiting on navigation that a system alert may currently cover.
        let heading = app.staticTexts["连接存储服务"].firstMatch
        if heading.exists { heading.tap() }
        // iPad's adaptive top navigation exposes Buttons outside a TabBar.
        let tab = app.tabBars.buttons["上传目标"].firstMatch
        let target = tab.exists ? tab : app.buttons["上传目标"].firstMatch
        guard require(target.waitForExistence(timeout: 5) && waitForHittable(target),
                      "The upload-target navigation must be available", in: app) else { return false }
        target.tap()
        return true
    }

    @MainActor private func observeAccountVerification() -> NSObjectProtocol {
        addUIInterruptionMonitor(withDescription: "Defer simulator Apple Account verification") { interruption in
            let verification = interruption.descendants(matching: .any).matching(NSPredicate(
                format: "label CONTAINS %@ OR label CONTAINS[c] %@ OR label CONTAINS[c] %@",
                "账户验证", "Apple Account Verification", "Apple ID Verification"
            )).firstMatch
            let later = interruption.buttons.matching(NSPredicate(format: "label IN %@", ["以后", "Not Now"])).firstMatch
            guard verification.exists, later.exists, later.isHittable else { return false }
            later.tap()
            return true
        }
    }

    @MainActor private func reveal(_ element: XCUIElement, in app: XCUIApplication) -> Bool {
        let form = app.descendants(matching: .any)["destination.form"].firstMatch
        for _ in 0..<16 {
            var visible = (form.exists ? form.frame : app.frame).intersection(app.frame)
            let navigation = app.navigationBars["添加上传目标"].firstMatch
            if navigation.exists {
                let bottom = visible.maxY
                visible.origin.y = max(visible.minY, navigation.frame.maxY)
                visible.size.height = max(0, bottom - visible.minY)
            }
            let keyboard = app.keyboards.firstMatch
            if keyboard.exists && keyboard.frame.intersects(visible) {
                visible.size.height = max(0, keyboard.frame.minY - visible.minY)
            }
            visible = visible.insetBy(dx: 4, dy: 8)
            if element.exists, element.isHittable, !element.frame.isEmpty, visible.contains(element.frame) { return true }
            guard require(visible.height > 100, "The form needs a usable scroll viewport", in: app) else { return false }
            let needed: CGFloat
            if !element.exists || element.frame.isEmpty { needed = visible.height * 0.4 }
            else if element.frame.maxY > visible.maxY { needed = element.frame.maxY - visible.maxY + 16 }
            else { needed = element.frame.minY - visible.minY - 16 }
            let distance = min(max(abs(needed), 50), visible.height * 0.4)
            // Drag the form's outer gutter, not editable text. This also stays
            // within the centered iPad sheet instead of the dimmed background.
            let x = visible.minX + 6
            let y = needed > 0 ? visible.maxY - 20 : visible.minY + 20
            let origin = app.coordinate(withNormalizedOffset: .zero)
            let start = origin.withOffset(CGVector(dx: x - app.frame.minX, dy: y - app.frame.minY))
            let end = origin.withOffset(CGVector(dx: x - app.frame.minX, dy: y + (needed > 0 ? -distance : distance) - app.frame.minY))
            start.press(forDuration: 0.05, thenDragTo: end)
        }
        return require(false, "The complete field must be visible and unobscured before interacting: \(element.identifier)", in: app)
    }

    @MainActor private func require(_ condition: Bool, _ message: String, in app: XCUIApplication,
                                    file: StaticString = #filePath, line: UInt = #line) -> Bool {
        guard condition else { capture("configuration-keyboard-failure", app); XCTFail(message, file: file, line: line); return false }
        return true
    }

    @MainActor private func waitForHittable(_ element: XCUIElement) -> Bool {
        let ready = XCTNSPredicateExpectation(predicate: NSPredicate(format: "exists == true AND hittable == true"), object: element)
        return XCTWaiter.wait(for: [ready], timeout: 5) == .completed
    }

    @MainActor private func capture(_ name: String, _ app: XCUIApplication) {
        let image = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        image.name = name; image.lifetime = .keepAlways; add(image)
        let tree = XCTAttachment(string: app.debugDescription)
        tree.name = name + " AX"; tree.lifetime = .keepAlways; add(tree)
    }
}
#endif
