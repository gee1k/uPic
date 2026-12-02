#if os(macOS)
import XCTest

/// Exercises the native target list against a new local-only library per test.
/// Credentials are inert fixtures; no upload or confirmed deletion is performed.
final class MacDestinationEditingUITests: XCTestCase {
    private let targetA = "UI Fixture Alpha"
    private let targetB = "UI Fixture Beta"
    private let editedName = "UI Fixture Alpha Draft"

    @MainActor func testFilteringKeepsDraftAndDisablesHiddenTargetActions() {
        let app = fixtureApplication()
        defer { app.terminate() }
        launchWithTwoTargets(app)
        // Keep Alpha nondefault so both actions are enabled before filtering.
        let setDefault = app.buttons["destination.setDefault"]
        XCTAssertTrue(setDefault.isEnabled)
        setDefault.click()
        expect(setDefault, matching: NSPredicate(format: "enabled == false"))
        XCTAssertEqual(setDefault.label, "默认上传目标")
        selectTarget(targetA, in: app)
        XCTAssertTrue(setDefault.isEnabled)
        XCTAssertEqual(setDefault.label, "设为默认")
        replaceText(app.textFields["destination.name"], with: editedName)

        let search = app.searchFields["destination.search"]
        XCTAssertTrue(search.waitForExistence(timeout: 5))
        replaceText(search, with: "Beta")
        let reveal = app.buttons["destination.revealSelected"]
        XCTAssertTrue(reveal.waitForExistence(timeout: 5))
        XCTAssertTrue(app.staticTexts[targetB].firstMatch.exists)
        XCTAssertFalse(app.staticTexts[targetA].firstMatch.exists)
        XCTAssertEqual(app.textFields["destination.name"].value as? String, editedName)
        XCTAssertTrue(app.staticTexts["正在编辑“\(targetA)”"].exists)
        XCTAssertFalse(app.buttons["destination.delete"].isEnabled)
        XCTAssertFalse(app.buttons["destination.setDefault"].isEnabled)
        capture("mac-target-filter-keeps-hidden-draft", app)

        reveal.click()
        expect(search, matching: NSPredicate(format: "value == %@", ""))
        XCTAssertTrue(app.staticTexts[targetA].firstMatch.waitForExistence(timeout: 5))
        XCTAssertFalse(reveal.exists)
        XCTAssertEqual(app.textFields["destination.name"].value as? String, editedName)
        XCTAssertTrue(app.buttons["destination.delete"].isEnabled)
        XCTAssertTrue(setDefault.isEnabled)
        XCTAssertTrue(app.buttons["保存"].firstMatch.isEnabled)
        XCTAssertTrue(app.staticTexts["未保存"].exists)
    }

    @MainActor func testSwitchingTargetsRequiresExplicitDiscardOfDraft() {
        let app = fixtureApplication()
        defer { app.terminate() }
        launchWithTwoTargets(app)
        selectTarget(targetA, in: app)
        replaceText(app.textFields["destination.name"], with: editedName)

        app.staticTexts[targetB].firstMatch.click()
        // The actual confirmation is a Sheet; AppKit mirrors these buttons in
        // Touch Bar, which is not a mouse-clickable presentation of the alert.
        let keepEditing = app.sheets.buttons["继续编辑"]
        XCTAssertTrue(keepEditing.waitForExistence(timeout: 5))
        XCTAssertTrue(app.sheets.buttons["放弃修改"].exists)
        capture("mac-target-switch-unsaved-confirmation", app)
        keepEditing.click()
        expect(keepEditing, matching: NSPredicate(format: "exists == false"))
        XCTAssertEqual(app.textFields["destination.name"].value as? String, editedName)
        XCTAssertTrue(app.staticTexts["未保存"].exists)

        app.staticTexts[targetB].firstMatch.click()
        let discard = app.sheets.buttons["放弃修改"]
        XCTAssertTrue(discard.waitForExistence(timeout: 5))
        discard.click()
        expect(app.textFields["destination.name"], matching: NSPredicate(format: "value == %@", targetB))
        XCTAssertFalse(app.staticTexts["未保存"].exists)
        selectTarget(targetA, in: app)
        XCTAssertEqual(app.textFields["destination.name"].value as? String, targetA)
        XCTAssertFalse(app.buttons["保存"].firstMatch.isEnabled)
    }

    @MainActor func testRenamingPreservesMatchingFilterAndDefaultTarget() {
        let app = fixtureApplication()
        defer { app.terminate() }
        launchWithTwoTargets(app)
        selectTarget(targetA, in: app)
        let setDefault = app.buttons["destination.setDefault"]
        if setDefault.isEnabled { setDefault.click() }
        expect(setDefault, matching: NSPredicate(format: "enabled == false"))
        XCTAssertEqual(setDefault.label, "默认上传目标")

        let search = app.searchFields["destination.search"]
        replaceText(search, with: "Alpha")
        replaceText(app.textFields["destination.name"], with: editedName)
        let save = app.buttons["保存"].firstMatch
        XCTAssertTrue(save.isEnabled)
        save.click()
        XCTAssertTrue(app.staticTexts[editedName].firstMatch.waitForExistence(timeout: 10))
        expect(save, matching: NSPredicate(format: "exists == true AND enabled == false"))
        XCTAssertEqual(search.value as? String, "Alpha", "Saving a matching target must preserve its list context.")
        XCTAssertFalse(app.staticTexts[targetB].firstMatch.exists)
        XCTAssertEqual(setDefault.label, "默认上传目标")
        XCTAssertFalse(setDefault.isEnabled)
        capture("mac-target-rename-keeps-filter-and-default", app)

        let outsideFilter = "UI Fixture Gamma"
        replaceText(app.textFields["destination.name"], with: outsideFilter)
        save.click()
        XCTAssertTrue(app.staticTexts[outsideFilter].firstMatch.waitForExistence(timeout: 10))
        expect(save, matching: NSPredicate(format: "exists == true AND enabled == false"))
        XCTAssertEqual(search.value as? String, "", "A renamed target that no longer matches must remain visible and selected.")
        XCTAssertTrue(app.staticTexts[targetB].firstMatch.exists)
        XCTAssertEqual(app.textFields["destination.name"].value as? String, outsideFilter)
        XCTAssertEqual(setDefault.label, "默认上传目标")
        XCTAssertFalse(setDefault.isEnabled)
        XCTAssertTrue(app.buttons["destination.delete"].isEnabled)
        capture("mac-target-rename-reveals-nonmatching-selection", app)
    }

    @MainActor func testCancellingDeletionExplainsSyncAndPreservesDraft() {
        let app = fixtureApplication()
        defer { app.terminate() }
        launchWithTwoTargets(app)
        selectTarget(targetA, in: app)

        assertDeletionCanBeCancelled(in: app, hasUnsavedChanges: false)
        XCTAssertEqual(app.textFields["destination.name"].value as? String, targetA)
        XCTAssertFalse(app.buttons["保存"].firstMatch.isEnabled)

        replaceText(app.textFields["destination.name"], with: editedName)
        assertDeletionCanBeCancelled(in: app, hasUnsavedChanges: true)
        XCTAssertEqual(app.textFields["destination.name"].value as? String, editedName)
        XCTAssertTrue(app.buttons["保存"].firstMatch.isEnabled)
        XCTAssertTrue(app.staticTexts["未保存"].exists)
        XCTAssertTrue(app.staticTexts[targetA].firstMatch.exists)
        XCTAssertTrue(app.staticTexts[targetB].firstMatch.exists)
    }

    @MainActor func testClosingAndReopeningWindowKeepsUnsavedTargetDraft() {
        let app = fixtureApplication()
        defer { app.terminate() }
        launchWithTwoTargets(app)
        selectTarget(targetA, in: app)
        replaceText(app.textFields["destination.name"], with: editedName)
        XCTAssertTrue(app.staticTexts["未保存"].exists)

        let window = app.windows.firstMatch
        app.typeKey("w", modifierFlags: .command)
        expect(window, matching: NSPredicate(format: "exists == false"))
        // The menu-bar app remains running. Closing its configuration window
        // must not silently discard an uncommitted in-memory draft.
        let status = app.descendants(matching: .any)["upic.status"].firstMatch
        XCTAssertTrue(status.waitForExistence(timeout: 5) && status.isHittable)
        status.click()
        let reopen = app.menuItems["打开 uPic"].firstMatch
        expect(reopen, matching: NSPredicate(format: "hittable == true"))
        reopen.click()
        XCTAssertTrue(window.waitForExistence(timeout: 10))
        selectPage("上传目标", in: app)
        let name = app.textFields["destination.name"]
        XCTAssertTrue(name.waitForExistence(timeout: 5))
        capture("mac-target-draft-after-window-reopen", app)
        expect(name, matching: NSPredicate(format: "value == %@", editedName))
        XCTAssertTrue(app.staticTexts["未保存"].exists)
        XCTAssertTrue(app.buttons["保存"].firstMatch.isEnabled)
        XCTAssertTrue(app.staticTexts[targetA].firstMatch.exists)
    }

    @MainActor private func fixtureApplication() -> XCUIApplication {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchEnvironment["UPIC_TEST_STORAGE_NAME"] = "uPic-Mac-Target-Editing-\(UUID().uuidString)"
        return app
    }

    @MainActor private func launchWithTwoTargets(_ app: XCUIApplication) {
        app.launch()
        XCTAssertTrue(app.descendants(matching: .any)["upload.page"].firstMatch.waitForExistence(timeout: 20))
        XCTAssertTrue(app.staticTexts["连接存储服务"].firstMatch.waitForExistence(timeout: 5))

        // Fail before creating fixtures if the app did not honor the isolated
        // DEBUG storage directory. A production cloud library must not be used.
        selectPage("设置", in: app)
        let sync = app.descendants(matching: .any)
            .matching(NSPredicate(format: "label == %@", "同步")).firstMatch
        XCTAssertTrue(sync.waitForExistence(timeout: 5))
        sync.click()
        let status = app.staticTexts["settings.syncStatus"]
        XCTAssertTrue(status.waitForExistence(timeout: 5))
        expect(status, matching: NSPredicate(format: "value == %@", "仅保存在此设备"))

        selectPage("上传目标", in: app)
        XCTAssertTrue(app.buttons["destination.add"].waitForExistence(timeout: 5))
        XCTAssertFalse(app.textFields["destination.name"].exists)
        createTarget(targetA, in: app)
        createTarget(targetB, in: app)
    }

    @MainActor private func createTarget(_ name: String, in app: XCUIApplication) {
        app.buttons["destination.add"].click()
        let service = app.buttons["destination.service.see"]
        XCTAssertTrue(service.waitForExistence(timeout: 5))
        service.click()
        let nameField = app.textFields["destination.name"]
        XCTAssertTrue(nameField.waitForExistence(timeout: 5))
        replaceText(nameField, with: name)
        let apiKey = app.secureTextFields["destination.field.apiKey"]
        XCTAssertTrue(apiKey.waitForExistence(timeout: 5))
        reveal(apiKey, in: app)
        replaceText(apiKey, with: "upic-invalid-ui-fixture-api-key")
        let save = app.buttons["保存"].firstMatch
        XCTAssertTrue(save.isEnabled)
        save.click()
        XCTAssertTrue(app.staticTexts[name].firstMatch.waitForExistence(timeout: 10))
        expect(save, matching: NSPredicate(format: "exists == true AND enabled == false"))
    }

    @MainActor private func selectTarget(_ name: String, in app: XCUIApplication) {
        let target = app.staticTexts[name].firstMatch
        XCTAssertTrue(target.waitForExistence(timeout: 5))
        target.click()
        expect(app.textFields["destination.name"], matching: NSPredicate(format: "value == %@", name))
    }

    @MainActor private func assertDeletionCanBeCancelled(in app: XCUIApplication, hasUnsavedChanges: Bool) {
        let delete = app.buttons["destination.delete"]
        XCTAssertTrue(delete.isEnabled)
        delete.click()
        let confirmation = app.sheets.buttons["删除“\(targetA)”"]
        XCTAssertTrue(confirmation.waitForExistence(timeout: 5))
        let message = app.staticTexts.matching(NSPredicate(format: "value CONTAINS %@", "删除会同步到其他设备")).firstMatch
        XCTAssertTrue(message.waitForExistence(timeout: 5))
        let copy = message.value as? String ?? ""
        XCTAssertTrue(copy.contains("已有历史和已上传的文件会保留"))
        XCTAssertEqual(copy.contains("未保存的修改会被放弃"), hasUnsavedChanges)
        capture(hasUnsavedChanges ? "mac-target-delete-dirty-confirmation" : "mac-target-delete-saved-confirmation", app)
        // Escape exercises the native cancel action. Never activate deletion.
        app.typeKey(.escape, modifierFlags: [])
        expect(confirmation, matching: NSPredicate(format: "exists == false"))
        XCTAssertTrue(app.staticTexts[targetA].firstMatch.exists)
        XCTAssertTrue(app.staticTexts[targetB].firstMatch.exists)
    }

    @MainActor private func selectPage(_ title: String, in app: XCUIApplication) {
        let item = app.toolbars.descendants(matching: .any)
            .matching(NSPredicate(format: "label == %@", title)).firstMatch
        XCTAssertTrue(item.waitForExistence(timeout: 5))
        item.click()
    }

    @MainActor private func replaceText(_ element: XCUIElement, with value: String) {
        XCTAssertTrue(element.isHittable)
        element.click()
        element.typeKey("a", modifierFlags: .command)
        element.typeText(value)
        if element.elementType != .secureTextField {
            expect(element, matching: NSPredicate(format: "value == %@", value))
        }
    }

    @MainActor private func reveal(_ element: XCUIElement, in app: XCUIApplication) {
        let form = app.descendants(matching: .any)["destination.form"].firstMatch
        for _ in 0..<4 {
            if element.isHittable && form.frame.contains(element.frame) { return }
            form.scroll(byDeltaX: 0, deltaY: -180)
        }
        XCTAssertTrue(element.isHittable && form.frame.contains(element.frame))
    }

    @MainActor private func expect(_ element: XCUIElement, matching predicate: NSPredicate,
                                   file: StaticString = #filePath, line: UInt = #line) {
        let expectation = XCTNSPredicateExpectation(predicate: predicate, object: element)
        XCTAssertEqual(XCTWaiter.wait(for: [expectation], timeout: 5), .completed, file: file, line: line)
    }

    @MainActor private func capture(_ name: String, _ app: XCUIApplication) {
        let sheet = app.sheets.firstMatch
        let attachment = XCTAttachment(screenshot: sheet.exists ? sheet.screenshot() : app.windows.firstMatch.screenshot())
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
    }
}
#endif
