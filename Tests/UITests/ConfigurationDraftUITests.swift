#if os(iOS)
import XCTest

/// Unsaved form navigation only; no credentials, cloud library, or uploads.
final class ConfigurationDraftUITests: XCTestCase {
    @MainActor func testCancelKeepsInputUntilDiscardAndUneditedFormClosesDirectly() {
        let app = launchIsolatedApp()
        defer { app.terminate() }
        openR2Editor(in: app)
        let name = app.textFields["destination.name"]
        let cancel = app.buttons["destination.cancel"]
        let dialog = app.alerts["放弃未保存的修改？"].firstMatch

        // Selecting a service supplies defaults; it is not an edit by itself.
        tapVisible(cancel, in: app)
        XCTAssertTrue(name.waitForNonExistence(timeout: 5))
        XCTAssertFalse(dialog.exists)

        openR2Editor(in: app)
        tapVisible(name, in: app)
        name.typeText("未保存的 R2")
        tapVisible(cancel, in: app)
        XCTAssertTrue(dialog.waitForExistence(timeout: 5))
        let keepEditing = dialog.buttons["destination.continueEditing"].firstMatch
        XCTAssertTrue(keepEditing.waitForExistence(timeout: 5))
        tapVisible(keepEditing, in: app)
        XCTAssertTrue(keepEditing.waitForNonExistence(timeout: 5))
        XCTAssertEqual(name.value as? String, "未保存的 R2")

        tapVisible(cancel, in: app)
        let discard = dialog.buttons["destination.discardChanges"].firstMatch
        XCTAssertTrue(discard.waitForExistence(timeout: 5))
        capture("cancel-unsaved-configuration", app)
        tapVisible(discard, in: app)
        XCTAssertTrue(name.waitForNonExistence(timeout: 5))

        openR2Editor(in: app)
        assertEmpty(name)
        tapVisible(cancel, in: app)
        XCTAssertTrue(name.waitForNonExistence(timeout: 5))
    }

    @MainActor func testChangingServiceRequiresExplicitDiscard() {
        let app = launchIsolatedApp()
        defer { app.terminate() }
        openR2Editor(in: app)
        let name = app.textFields["destination.name"]
        tapVisible(name, in: app)
        name.typeText("保留这份草稿")
        let changeService = app.buttons["destination.changeService"]
        let dialog = app.alerts["放弃未保存的修改？"].firstMatch

        tapVisible(changeService, in: app)
        XCTAssertTrue(dialog.waitForExistence(timeout: 5))
        let keepEditing = dialog.buttons["destination.continueEditing"].firstMatch
        XCTAssertTrue(keepEditing.waitForExistence(timeout: 5))
        tapVisible(keepEditing, in: app)
        XCTAssertTrue(keepEditing.waitForNonExistence(timeout: 5))
        XCTAssertEqual(name.value as? String, "保留这份草稿")
        XCTAssertFalse(app.buttons["destination.service.r2"].exists)

        tapVisible(changeService, in: app)
        let discard = dialog.buttons["destination.discardChanges"].firstMatch
        XCTAssertTrue(discard.waitForExistence(timeout: 5))
        capture("change-service-unsaved-configuration", app)
        tapVisible(discard, in: app)
        let r2 = app.buttons["destination.service.r2"]
        XCTAssertTrue(r2.waitForExistence(timeout: 5))
        XCTAssertFalse(name.exists)
        tapVisible(r2, in: app)
        XCTAssertTrue(name.waitForExistence(timeout: 5))
        // Even reselecting the same service must start fresh after explicit discard.
        assertEmpty(name)
        tapVisible(app.buttons["destination.cancel"], in: app)
        XCTAssertTrue(name.waitForNonExistence(timeout: 5))
        XCTAssertFalse(discard.exists)
    }

    @MainActor private func launchIsolatedApp() -> XCUIApplication {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchEnvironment["UPIC_TEST_STORAGE_NAME"] = "uPic-Draft-UI-\(UUID().uuidString)"
        app.launch()
        XCTAssertTrue(app.descendants(matching: .any)["upload.page"].firstMatch.waitForExistence(timeout: 20))
        let tab = app.tabBars.buttons["上传目标"]
        let page = tab.exists ? tab : app.buttons["上传目标"].firstMatch
        XCTAssertTrue(page.waitForExistence(timeout: 5))
        tapVisible(page, in: app)
        return app
    }

    @MainActor private func openR2Editor(in app: XCUIApplication) {
        let add = app.buttons["destination.add"]
        XCTAssertTrue(add.waitForExistence(timeout: 5))
        tapVisible(add, in: app)
        let r2 = app.buttons["destination.service.r2"]
        XCTAssertTrue(r2.waitForExistence(timeout: 5))
        tapVisible(r2, in: app)
        XCTAssertTrue(app.textFields["destination.name"].waitForExistence(timeout: 5))
    }

    @MainActor private func assertEmpty(_ field: XCUIElement,
                                      file: StaticString = #filePath, line: UInt = #line) {
        let value = field.value as? String ?? ""
        // UIKit may report the prompt as the value of an empty text field.
        XCTAssertTrue(value.isEmpty || value == field.placeholderValue, "A discarded draft must not reappear.", file: file, line: line)
    }

    @MainActor private func tapVisible(_ element: XCUIElement, in app: XCUIApplication,
                                     file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertTrue(element.isHittable && app.frame.contains(element.frame), file: file, line: line)
        let keyboard = app.keyboards.firstMatch
        if keyboard.exists {
            XCTAssertFalse(keyboard.frame.intersects(element.frame), "The control must not be behind the keyboard.", file: file, line: line)
        }
        element.tap()
    }

    @MainActor private func capture(_ name: String, _ app: XCUIApplication) {
        let attachment = XCTAttachment(screenshot: app.screenshot())
        attachment.name = name; attachment.lifetime = .keepAlways; add(attachment)
    }
}
#endif
