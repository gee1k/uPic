#if os(macOS)
import XCTest

final class MacEditingUITests: XCTestCase {
    /// Reads existing history only. Text editing must keep the native responder
    /// chain even while a table record is selected.
    @MainActor func testHistorySearchAndKeyboardDoNotHijackTextEditing() throws {
        guard ProcessInfo.processInfo.environment["UPIC_INTERFACE_REVIEW_EXISTING"] == "1" else {
            throw XCTSkip("Explicitly opt in to the read-only existing-history review.")
        }
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launch()
        defer { app.terminate() }
        XCTAssertTrue(app.descendants(matching: .any)["upload.page"].firstMatch.waitForExistence(timeout: 20))
        app.typeKey("f", modifierFlags: .command)
        let search = app.searchFields["history.search"]
        XCTAssertTrue(search.waitForExistence(timeout: 5))
        let marker = "uPic-no-such-file-\(UUID().uuidString)"
        app.typeText(marker)
        XCTAssertEqual(search.value as? String, marker)
        XCTAssertTrue(app.staticTexts["没有匹配的记录"].firstMatch.waitForExistence(timeout: 5))
        // SwiftUI Table is exposed as an AXOutline on macOS. Its column
        // headers remain visible while the empty-state overlay is shown.
        XCTAssertTrue(app.outlines.firstMatch.exists)
        let screenshot = XCTAttachment(screenshot: app.windows.firstMatch.screenshot())
        screenshot.name = "mac-history-search-empty"
        screenshot.lifetime = .keepAlways
        add(screenshot)
        app.buttons["清除搜索"].click()
        let firstRecord = app.descendants(matching: .any)
            .matching(NSPredicate(format: "identifier BEGINSWITH %@", "history.record.")).firstMatch
        XCTAssertTrue(firstRecord.waitForExistence(timeout: 5))
        firstRecord.click()
        let details = app.buttons["history.openSelected"]
        XCTAssertTrue(details.isEnabled)
        app.typeKey("f", modifierFlags: .command)
        // Keep the selected row visible while editing. Return and Copy must
        // still belong to the native search editor, not the selected record.
        search.typeText("png")
        app.typeKey(.return, modifierFlags: [])
        XCTAssertFalse(app.buttons["完成"].firstMatch.exists)
        search.typeKey("a", modifierFlags: .command)
        search.typeKey("c", modifierFlags: .command)
        search.typeText("replacement")
        search.typeKey("a", modifierFlags: .command)
        search.typeKey("v", modifierFlags: .command)
        XCTAssertEqual(search.value as? String, "png")
        // Clicking the same already-selected row must move focus back out of
        // the search field, even though the table's selection ID is unchanged.
        firstRecord.click()
        app.typeKey(.return, modifierFlags: [])
        XCTAssertTrue(app.buttons["完成"].firstMatch.waitForExistence(timeout: 5))
        app.buttons["完成"].firstMatch.click()
        app.typeKey("f", modifierFlags: .command)
        search.typeKey("a", modifierFlags: .command)
        search.typeText(marker)
        search.typeKey("a", modifierFlags: .command)
        search.typeKey("c", modifierFlags: .command)
        search.typeText("replacement")
        search.typeKey("a", modifierFlags: .command)
        search.typeKey("v", modifierFlags: .command)
        XCTAssertEqual(search.value as? String, marker)
        app.buttons["清除搜索"].click()
        XCTAssertTrue(firstRecord.waitForExistence(timeout: 5))
        firstRecord.click()
        app.typeKey(.return, modifierFlags: [])
        XCTAssertTrue(app.buttons["完成"].firstMatch.waitForExistence(timeout: 5))
        let copy = app.buttons["复制链接"].firstMatch
        copy.click()
        XCTAssertTrue(app.buttons["已复制"].firstMatch.waitForExistence(timeout: 2))
        app.buttons["完成"].firstMatch.click()
        XCTAssertFalse(app.buttons["完成"].firstMatch.exists)
    }

    @MainActor func testMainWindowReopensFromStatusMenuAfterClosing() throws {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchEnvironment["UPIC_TEST_STORAGE_NAME"] = "uPic-Mac-Window-\(UUID().uuidString)"
        app.launch()
        defer { app.terminate() }
        let heading = app.descendants(matching: .any)["upload.page"].firstMatch
        XCTAssertTrue(heading.waitForExistence(timeout: 20))
        app.typeKey("w", modifierFlags: .command)
        let closed = XCTNSPredicateExpectation(predicate: NSPredicate(format: "exists == false"), object: heading)
        XCTAssertEqual(XCTWaiter.wait(for: [closed], timeout: 5), .completed)

        // A closed primary window leaves only the status item. Its action must
        // rebuild the SwiftUI window and restore normal Dock activation.
        let status = app.descendants(matching: .any)["upic.status"].firstMatch
        XCTAssertTrue(status.waitForExistence(timeout: 5) && status.isHittable)
        status.click()
        let reopen = app.menuItems["打开 uPic"].firstMatch
        let clickable = XCTNSPredicateExpectation(predicate: NSPredicate(format: "hittable == true"), object: reopen)
        XCTAssertEqual(XCTWaiter.wait(for: [clickable], timeout: 5), .completed)
        reopen.click()
        XCTAssertTrue(heading.waitForExistence(timeout: 10))
        XCTAssertEqual(app.windows.count, 1)
        let uploadTab = app.toolbars.descendants(matching: .any)
            .matching(NSPredicate(format: "label == %@", "上传")).firstMatch
        XCTAssertTrue(uploadTab.waitForExistence(timeout: 5))
        XCTAssertTrue(uploadTab.isHittable)
        let screenshot = XCTAttachment(screenshot: app.windows.firstMatch.screenshot())
        screenshot.name = "mac-main-window-reopened"
        screenshot.lifetime = .keepAlways
        add(screenshot)
    }

    @MainActor func testCommandVPastesTextWithoutStartingUpload() throws {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchEnvironment["UPIC_TEST_STORAGE_NAME"] = "uPic-Mac-Editing-\(UUID().uuidString)"
        app.launch()
        defer { app.terminate() }
        XCTAssertTrue(app.descendants(matching: .any)["upload.page"].firstMatch.waitForExistence(timeout: 20))
        let targets = app.toolbars.descendants(matching: .any)
            .matching(NSPredicate(format: "label == %@", "上传目标")).firstMatch
        XCTAssertTrue(targets.waitForExistence(timeout: 5))
        targets.click()
        let addTarget = app.buttons["destination.add"]
        XCTAssertTrue(addTarget.waitForExistence(timeout: 5))
        addTarget.click()
        let service = app.buttons["destination.service.cos"]
        XCTAssertTrue(service.waitForExistence(timeout: 5)); service.click()
        let name = app.textFields["destination.name"]
        XCTAssertTrue(name.waitForExistence(timeout: 5))
        name.click()
        name.typeKey("a", modifierFlags: .command)
        let fixture = "uPic text paste fixture"
        name.typeText(fixture)
        name.typeKey("a", modifierFlags: .command)
        name.typeKey("c", modifierFlags: .command)
        // The clipboard is populated only from this disposable test field. Do
        // not read, save, or assert against the user's prior clipboard contents.
        name.typeText("replace this text")
        XCTAssertEqual(name.value as? String, "replace this text")
        name.typeKey("a", modifierFlags: .command)
        name.typeKey("v", modifierFlags: .command)
        let pasted = XCTNSPredicateExpectation(predicate: NSPredicate(format: "value == %@", fixture), object: name)
        XCTAssertEqual(XCTWaiter.wait(for: [pasted], timeout: 5), .completed)
        XCTAssertEqual(name.value as? String, fixture)
        XCTAssertFalse(app.staticTexts["剪贴板中没有可上传的文件或图片。"].exists)
        XCTAssertFalse(app.buttons["pro.startTrial"].exists)
        XCTAssertEqual(app.alerts.count, 0)
        let screenshot = XCTAttachment(screenshot: app.windows.firstMatch.screenshot())
        screenshot.name = "mac-command-v-edits-text"
        screenshot.lifetime = .keepAlways
        add(screenshot)
        // Cancel the inline draft through its bottom action bar.
        let cancel = app.buttons["取消"].firstMatch
        XCTAssertTrue(cancel.waitForExistence(timeout: 5))
        cancel.click()
        let editorClosed = XCTNSPredicateExpectation(predicate: NSPredicate(format: "exists == false"), object: name)
        XCTAssertEqual(XCTWaiter.wait(for: [editorClosed], timeout: 5), .completed)
    }
}
#endif
