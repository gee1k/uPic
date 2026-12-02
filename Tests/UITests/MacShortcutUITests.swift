#if os(macOS)
import XCTest

/// Uses an isolated library and shortcut preference suite. Global listeners are
/// disabled by the app in this environment; menu equivalents remain testable.
final class MacShortcutUITests: XCTestCase {
    private let customKey = "k"
    private let customModifiers: XCUIElement.KeyModifierFlags = [.control, .command]
    private let customDisplay = "⌃⌘K"
    private let defaultPaste = "⇧⌘U"
    private let defaultScreenshot = "⇧⌘S"
    private let noUploadMessage = "剪贴板中没有可上传的文件或图片。"

    @MainActor func testRecordingCancelClearRelaunchAndRestoreDefaults() {
        let app = fixtureApplication()
        defer { app.terminate() }
        launchSettings(app)
        let paste = recorder("paste", in: app)
        let screenshot = recorder("screenshot", in: app)
        expectValue(paste, defaultPaste)
        expectValue(screenshot, defaultScreenshot)

        recordCustomShortcut(in: paste, app: app)
        captureWindow("mac-shortcut-recorded", app)
        paste.click()
        expect(paste, matching: NSPredicate(format: "placeholderValue == %@", "按下快捷键"))
        app.typeKey(.escape, modifierFlags: [])
        expect(paste, matching: NSPredicate(format: "placeholderValue == %@", "设置快捷键"))
        expectValue(paste, customDisplay)

        clear("paste", in: app)
        clear("screenshot", in: app)
        captureWindow("mac-shortcuts-cleared", app)
        // Reuse the same launch environment, hence the exact same isolated suite.
        app.terminate()
        launchSettings(app)
        expectValue(recorder("paste", in: app), "")
        expectValue(recorder("screenshot", in: app), "")
        expect(recorder("paste", in: app), matching: NSPredicate(format: "placeholderValue == %@", "设置快捷键"))
        expect(recorder("screenshot", in: app), matching: NSPredicate(format: "placeholderValue == %@", "设置快捷键"))
        restoreDefaults(in: app)
        expectValue(recorder("paste", in: app), defaultPaste)
        expectValue(recorder("screenshot", in: app), defaultScreenshot)
        XCTAssertFalse(app.buttons["shortcut.restoreDefaults"].isEnabled)
        captureWindow("mac-shortcuts-restored", app)
    }

    @MainActor func testDuplicateAndStandardPasteAssignmentsAreRejected() {
        let app = fixtureApplication()
        defer { app.terminate() }
        launchSettings(app)
        let paste = recorder("paste", in: app)
        let screenshot = recorder("screenshot", in: app)
        recordCustomShortcut(in: paste, app: app)

        screenshot.click()
        app.typeKey(customKey, modifierFlags: customModifiers)
        let duplicateMessage = app.staticTexts.matching(NSPredicate(
            format: "value CONTAINS %@ AND value CONTAINS %@", "快捷键", "粘贴并上传"
        )).firstMatch
        XCTAssertTrue(duplicateMessage.waitForExistence(timeout: 5))
        captureWindow("mac-shortcut-duplicate-rejected", app)
        dismissValidationAlert(in: app)
        expectValue(screenshot, defaultScreenshot)
        expectValue(paste, customDisplay)

        paste.click()
        app.typeKey("v", modifierFlags: .command)
        let protectedMessage = app.staticTexts.matching(NSPredicate(
            format: "value CONTAINS %@ OR (value CONTAINS %@ AND value CONTAINS %@)",
            "此快捷键用于文本编辑", "当前快捷键无法使用", "粘贴"
        )).firstMatch
        XCTAssertTrue(protectedMessage.waitForExistence(timeout: 5))
        captureWindow("mac-shortcut-edit-command-rejected", app)
        dismissValidationAlert(in: app)
        expectValue(paste, customDisplay)
        expectValue(screenshot, defaultScreenshot)
    }

    @MainActor func testTextPasteAndBothMenusFollowRecordedShortcut() {
        let app = fixtureApplication()
        defer { app.terminate() }
        launchSettings(app)
        recordCustomShortcut(in: recorder("paste", in: app), app: app)
        createReadyTarget(in: app)
        seedPlainTextClipboardAndCheckEditing(in: app)

        // The fixture disables global listeners, so this necessarily exercises
        // the main menu's updated SwiftUI keyboard equivalent.
        app.typeKey(customKey, modifierFlags: customModifiers)
        expectHarmlessPasteResult(in: app)
        openStatusMenu(in: app)
        captureMenu("mac-shortcut-status-recorded", app)
        app.typeKey(customKey, modifierFlags: customModifiers)
        expectHarmlessPasteResult(in: app)

        openGeneralSettings(in: app)
        clear("paste", in: app)
        // Native Recorder has blurred after cancelling its cleared recording.
        // Use the normal history search responder while checking old equivalents.
        focusHistorySearch(in: app)
        app.typeKey(customKey, modifierFlags: customModifiers)
        XCTAssertFalse(app.staticTexts[noUploadMessage].waitForExistence(timeout: 1))
        openStatusMenu(in: app)
        captureMenu("mac-shortcut-status-cleared", app)
        app.typeKey(customKey, modifierFlags: customModifiers)
        XCTAssertFalse(app.staticTexts[noUploadMessage].waitForExistence(timeout: 1))
        app.typeKey(.escape, modifierFlags: [])

        openGeneralSettings(in: app)
        restoreDefaults(in: app)
        focusHistorySearch(in: app)
        app.typeKey("u", modifierFlags: [.command, .shift])
        expectHarmlessPasteResult(in: app)
        openStatusMenu(in: app)
        captureMenu("mac-shortcut-status-restored", app)
        app.typeKey("u", modifierFlags: [.command, .shift])
        expectHarmlessPasteResult(in: app)
    }

    @MainActor private func fixtureApplication() -> XCUIApplication {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchEnvironment["UPIC_TEST_STORAGE_NAME"] = "uPic-Mac-Shortcut-\(UUID().uuidString)"
        app.launchEnvironment.removeValue(forKey: "UPIC_TEST_DATA_DIR")
        return app
    }

    @MainActor private func createReadyTarget(in app: XCUIApplication) {
        // Upload commands deliberately require a complete selected target.
        // This inert credential only enables the command; the clipboard holds
        // plain text, so no upload, entitlement request, or HTTP can begin.
        let targetName = "Shortcut fixture target"
        selectPage("上传目标", in: app)
        let add = app.buttons["destination.add"]
        XCTAssertTrue(add.waitForExistence(timeout: 5))
        add.click()
        let service = app.buttons["destination.service.see"]
        XCTAssertTrue(service.waitForExistence(timeout: 5))
        service.click()
        let name = app.textFields["destination.name"]
        XCTAssertTrue(name.waitForExistence(timeout: 5))
        name.click(); name.typeKey("a", modifierFlags: .command); name.typeText(targetName)
        let apiKey = app.secureTextFields["destination.field.apiKey"]
        XCTAssertTrue(apiKey.waitForExistence(timeout: 5))
        reveal(apiKey, in: app)
        apiKey.click(); apiKey.typeText("upic-invalid-shortcut-fixture-api-key")
        let save = app.buttons["保存"].firstMatch
        XCTAssertTrue(save.isEnabled)
        save.click()
        expect(save, matching: NSPredicate(format: "exists == true AND enabled == false"))
        selectPage("上传", in: app)
        let target = app.descendants(matching: .any)["upload.destination"].firstMatch
        XCTAssertTrue(target.waitForExistence(timeout: 5))
        expectValue(target, targetName)
        let paste = app.menuBars.menuItems["粘贴并上传"].firstMatch
        expect(paste, matching: NSPredicate(format: "exists == true AND enabled == true"))
    }

    @MainActor private func launchSettings(_ app: XCUIApplication) {
        app.launch()
        XCTAssertTrue(app.descendants(matching: .any)["upload.page"].firstMatch.waitForExistence(timeout: 20))
        XCTAssertTrue(app.staticTexts["连接存储服务"].firstMatch.waitForExistence(timeout: 5))
        selectPage("设置", in: app)
        selectSettingsPane("同步", in: app)
        let status = app.staticTexts["settings.syncStatus"]
        XCTAssertTrue(status.waitForExistence(timeout: 5))
        expect(status, matching: NSPredicate(format: "value == %@", "仅保存在此设备"))
        selectSettingsPane("通用", in: app)
        XCTAssertTrue(recorder("paste", in: app).waitForExistence(timeout: 5))
    }

    @MainActor private func recorder(_ action: String, in app: XCUIApplication) -> XCUIElement {
        // Upstream RecorderCocoa is a native NSSearchField; its stringValue is
        // the shortcut display. No private AX attributes or hierarchy are used.
        app.searchFields["shortcut.recorder." + action]
    }

    @MainActor private func recordCustomShortcut(in field: XCUIElement, app: XCUIApplication) {
        XCTAssertTrue(field.waitForExistence(timeout: 5))
        reveal(field, in: app)
        field.click()
        app.typeKey(customKey, modifierFlags: customModifiers)
        expectValue(field, customDisplay)
    }

    @MainActor private func clear(_ action: String, in app: XCUIApplication) {
        let field = recorder(action, in: app)
        reveal(field, in: app)
        // AppKit exposes this recorder as one search field without a separate
        // clear button. The library's Delete handler invokes its native clear.
        field.click()
        app.typeKey(.delete, modifierFlags: [])
        expectValue(field, "")
        app.typeKey(.escape, modifierFlags: [])
        expect(field, matching: NSPredicate(format: "placeholderValue == %@", "设置快捷键"))
        expectValue(field, "")
    }

    @MainActor private func restoreDefaults(in app: XCUIApplication) {
        let restore = app.buttons["shortcut.restoreDefaults"]
        reveal(restore, in: app)
        XCTAssertTrue(restore.isEnabled)
        restore.click()
        // SwiftUI's confirmation is a Sheet. The identically named Touch Bar
        // button cannot be clicked by a mouse event.
        let confirm = app.sheets.buttons["恢复默认"]
        XCTAssertTrue(confirm.waitForExistence(timeout: 5))
        confirm.click()
        expectValue(recorder("paste", in: app), defaultPaste)
        expectValue(recorder("screenshot", in: app), defaultScreenshot)
    }

    @MainActor private func dismissValidationAlert(in app: XCUIApplication) {
        let okay = modalButton("好", in: app)
        XCTAssertTrue(okay.waitForExistence(timeout: 5))
        okay.click()
        expect(okay, matching: NSPredicate(format: "exists == false"))
        // Upstream deliberately focuses the recorder again after its alert.
        app.typeKey(.escape, modifierFlags: [])
    }

    @MainActor private func seedPlainTextClipboardAndCheckEditing(in app: XCUIApplication) {
        let search = focusHistorySearch(in: app)
        let marker = "uPic harmless clipboard fixture \(UUID().uuidString)"
        search.typeText(marker)
        search.typeKey("a", modifierFlags: .command)
        search.typeKey("c", modifierFlags: .command)
        search.typeText("replacement")
        search.typeKey("a", modifierFlags: .command)
        search.typeKey("v", modifierFlags: .command)
        expectValue(search, marker)
        XCTAssertFalse(app.staticTexts[noUploadMessage].exists)
        XCTAssertEqual(app.alerts.count, 0)
        // Only this plain-text selection is copied. The prior clipboard is
        // never read, retained, or used; no files or images are present.
        captureWindow("mac-shortcut-standard-text-paste", app)
    }

    @discardableResult
    @MainActor private func focusHistorySearch(in app: XCUIApplication) -> XCUIElement {
        app.typeKey("f", modifierFlags: .command)
        let search = app.searchFields["history.search"]
        XCTAssertTrue(search.waitForExistence(timeout: 5))
        return search
    }

    @MainActor private func expectHarmlessPasteResult(in app: XCUIApplication) {
        let message = app.staticTexts[noUploadMessage]
        XCTAssertTrue(message.waitForExistence(timeout: 5))
        let okay = modalButton("好", in: app)
        XCTAssertTrue(okay.waitForExistence(timeout: 5))
        okay.click()
        expect(message, matching: NSPredicate(format: "exists == false"))
        XCTAssertFalse(app.buttons["pro.startTrial"].exists)
    }

    @MainActor private func openStatusMenu(in app: XCUIApplication) {
        let status = app.descendants(matching: .any)["upic.status"].firstMatch
        XCTAssertTrue(status.waitForExistence(timeout: 5))
        status.click()
        XCTAssertTrue(app.menuItems["粘贴并上传"].firstMatch.waitForExistence(timeout: 5))
    }

    @MainActor private func openGeneralSettings(in app: XCUIApplication) {
        selectPage("设置", in: app)
        selectSettingsPane("通用", in: app)
    }

    @MainActor private func selectPage(_ title: String, in app: XCUIApplication) {
        let item = app.toolbars.descendants(matching: .any)
            .matching(NSPredicate(format: "label == %@", title)).firstMatch
        XCTAssertTrue(item.waitForExistence(timeout: 5))
        item.click()
    }

    @MainActor private func selectSettingsPane(_ title: String, in app: XCUIApplication) {
        let pane = app.descendants(matching: .any).matching(NSPredicate(format: "label == %@", title)).firstMatch
        XCTAssertTrue(pane.waitForExistence(timeout: 5))
        pane.click()
    }

    @MainActor private func reveal(_ element: XCUIElement, in app: XCUIApplication) {
        XCTAssertTrue(element.waitForExistence(timeout: 5))
        let scroll = app.scrollViews.firstMatch
        for _ in 0..<4 {
            if element.isHittable && scroll.frame.contains(element.frame) { return }
            scroll.scroll(byDeltaX: 0, deltaY: element.frame.midY > scroll.frame.midY ? -150 : 150)
        }
        XCTAssertTrue(element.isHittable && scroll.frame.contains(element.frame))
    }

    @MainActor private func expectValue(_ element: XCUIElement, _ value: String,
                                       file: StaticString = #filePath, line: UInt = #line) {
        expect(element, matching: NSPredicate(format: "value == %@", value), file: file, line: line)
    }

    @MainActor private func expect(_ element: XCUIElement, matching predicate: NSPredicate,
                                  file: StaticString = #filePath, line: UInt = #line) {
        let expectation = XCTNSPredicateExpectation(predicate: predicate, object: element)
        XCTAssertEqual(XCTWaiter.wait(for: [expectation], timeout: 5), .completed, file: file, line: line)
    }

    @MainActor private func captureWindow(_ name: String, _ app: XCUIApplication) {
        // The native Recorder conflict alert can be the only exposed Dialog,
        // with no Window in XCTest's accessibility query while it is modal.
        if let modal = modalContainer(in: app) {
            attach(name, screenshot: modal.screenshot())
        } else {
            let window = app.windows.firstMatch
            XCTAssertTrue(window.exists)
            attach(name, screenshot: window.screenshot())
        }
    }

    @MainActor private func modalContainer(in app: XCUIApplication) -> XCUIElement? {
        [app.dialogs.firstMatch, app.alerts.firstMatch, app.sheets.firstMatch].first { $0.exists }
    }

    @MainActor private func modalButton(_ title: String, in app: XCUIApplication,
                                      file: StaticString = #filePath, line: UInt = #line) -> XCUIElement {
        // Restrict the search to a real modal surface; never fall back to the
        // application-wide buttons query, which also includes Touch Bar copies.
        for modal in [app.dialogs.firstMatch, app.alerts.firstMatch, app.sheets.firstMatch] where modal.exists {
            let button = modal.buttons[title]
            if button.exists { return button }
        }
        XCTFail("Expected a dialog, alert, or sheet containing “\(title)”.", file: file, line: line)
        return app.dialogs.buttons[title]
    }

    @MainActor private func captureMenu(_ name: String, _ app: XCUIApplication) {
        let menu = app.menus.allElementsBoundByIndex.first { !$0.frame.isEmpty && $0.isHittable }
        XCTAssertNotNil(menu)
        if let menu { attach(name, screenshot: menu.screenshot()) }
    }

    @MainActor private func attach(_ name: String, screenshot: XCUIScreenshot) {
        let attachment = XCTAttachment(screenshot: screenshot)
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
    }
}
#endif
