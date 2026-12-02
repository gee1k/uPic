import XCTest

/// Exercises only local settings in a fresh isolated library. No upload,
/// clipboard access, purchase, or production configuration is needed.
final class OutputTemplateUITests: XCTestCase {
    private let initialTemplate = "{url}"
    private let savedTemplate = "Image: {filename} | {url}"
    private let preview = "Image: photo.jpg | https://example.com/photo.jpg"

    @MainActor func testEmptyAndWhitespaceDraftsCannotReplaceTheSavedTemplate() {
        let app = fixtureApplication()
        defer { app.terminate() }
        launchSettings(app)
        chooseCustomFormat(in: app)
        expectValue(templateField(in: app), initialTemplate)

        replaceTemplate(with: "", in: app)
        assertInvalidDraft(in: app)
        capture("output-template-empty-draft", app)
        activate(app.buttons["settings.outputTemplate.revert"], in: app)
        expectValue(templateField(in: app), initialTemplate)
        XCTAssertFalse(app.buttons["settings.outputTemplate.save"].isEnabled)

        replaceTemplate(with: "   ", in: app)
        assertInvalidDraft(in: app)
        capture("output-template-whitespace-draft", app)
        // Reuse the same storage name. The invalid draft must not have replaced
        // the saved template even after the process exits.
        app.terminate()
        launchSettings(app)
        let field = templateField(in: app)
        reveal(field, in: app)
        expectValue(field, initialTemplate)
        XCTAssertFalse(app.descendants(matching: .any)["settings.outputTemplate.validation"].firstMatch.exists)
        XCTAssertFalse(app.buttons["settings.outputTemplate.save"].isEnabled)
    }

    @MainActor func testPreviewSaveRelaunchAndRevertUseTheExactTemplate() {
        let app = fixtureApplication()
        defer { app.terminate() }
        launchSettings(app)
        chooseCustomFormat(in: app)
        replaceTemplate(with: savedTemplate, in: app)
        let example = app.descendants(matching: .any)["settings.outputTemplate.preview"].firstMatch
        reveal(example, in: app)
        expectText(example, preview)
        let save = app.buttons["settings.outputTemplate.save"]
        reveal(save, in: app)
        XCTAssertTrue(save.isEnabled)
        capture("output-template-preview", app)
        activate(save, in: app)
        expect(save, matching: NSPredicate(format: "enabled == false"))
        XCTAssertTrue(app.staticTexts["已保存"].firstMatch.waitForExistence(timeout: 5))
        // A Form row previously invoked both Revert and Save, reporting success
        // for the old template. Verify the exact saved draft before relaunch too.
        let savedField = templateField(in: app)
        reveal(savedField, in: app, scrollingDown: false)
        expectValue(savedField, savedTemplate)
        reveal(example, in: app)
        expectText(example, preview)
        capture("output-template-saved-exact", app)

        app.terminate()
        launchSettings(app)
        let field = templateField(in: app)
        reveal(field, in: app)
        expectValue(field, savedTemplate)
        reveal(example, in: app)
        expectText(example, preview)

        replaceTemplate(with: "Unsaved {url}", in: app)
        XCTAssertTrue(app.buttons["settings.outputTemplate.save"].isEnabled)
        activate(app.buttons["settings.outputTemplate.revert"], in: app)
        expectValue(field, savedTemplate)
        expectText(example, preview)
        XCTAssertFalse(app.buttons["settings.outputTemplate.save"].isEnabled)
        capture("output-template-reverted-to-saved", app)
    }

    @MainActor private func fixtureApplication() -> XCUIApplication {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchEnvironment["UPIC_TEST_STORAGE_NAME"] = "uPic-Output-Template-UI-\(UUID().uuidString)"
        return app
    }

    @MainActor private func launchSettings(_ app: XCUIApplication) {
        app.launch()
        XCTAssertTrue(app.descendants(matching: .any)["upload.page"].firstMatch.waitForExistence(timeout: 20))
        #if os(macOS)
        let settings = app.toolbars.descendants(matching: .any)
            .matching(NSPredicate(format: "label == %@", "设置")).firstMatch
        activate(settings, in: app)
        selectSettingsPane("同步", in: app)
        let status = app.staticTexts["settings.syncStatus"]
        XCTAssertTrue(status.waitForExistence(timeout: 5))
        expect(status, matching: NSPredicate(format: "value == %@", "仅保存在此设备"))
        selectSettingsPane("通用", in: app)
        #else
        let tab = app.tabBars.buttons["设置"]
        activate(tab.exists ? tab : app.buttons["设置"].firstMatch, in: app)
        let status = app.descendants(matching: .any)["settings.syncStatus"].firstMatch
        reveal(status, in: app)
        expect(status, matching: NSPredicate(format: "label CONTAINS %@", "仅保存在此设备"))
        scrollToTop(in: app)
        #endif
    }

    @MainActor private func chooseCustomFormat(in app: XCUIApplication) {
        #if os(macOS)
        let format = app.popUpButtons["复制格式"].firstMatch
        #else
        let format = app.buttons.matching(NSPredicate(format: "label BEGINSWITH %@", "复制格式")).firstMatch
        #endif
        activate(format, in: app)
        #if os(macOS)
        // The status item also owns an identically titled, hidden menu item.
        // Use the open PopUpButton's actual child menu, as observed in AX.
        let custom = format.descendants(matching: .menuItem)["自定义"].firstMatch
        #else
        // Round 9 AX exposes the native picker in its own CollectionView.
        // Resolve that visible menu, rather than a title anywhere in the form.
        let menu = app.collectionViews.containing(.button, identifier: "自定义").firstMatch
        let custom = menu.buttons["自定义"].firstMatch
        #endif
        XCTAssertTrue(custom.waitForExistence(timeout: 5))
        // A native menu is outside the form's scrolling surface.
        #if os(macOS)
        expect(custom, matching: NSPredicate(format: "exists == true AND hittable == true"))
        XCTAssertFalse(custom.frame.isEmpty, "The format menu must be open on screen before selection.")
        custom.click()
        #else
        let choiceReady = XCTNSPredicateExpectation(
            predicate: NSPredicate(format: "exists == true AND hittable == true AND enabled == true"), object: custom)
        let readyResult = XCTWaiter.wait(for: [choiceReady], timeout: 5)
        if readyResult != .completed { captureInputFailure("format-menu-unavailable", app) }
        XCTAssertEqual(readyResult, .completed, "Select the visible native format option.")
        guard readyResult == .completed else { return }
        XCTAssertTrue(app.frame.contains(custom.frame), "The native format choice must be on screen.")
        custom.tap()
        let selected = XCTNSPredicateExpectation(
            predicate: NSPredicate(format: "label CONTAINS %@ OR value == %@", "自定义", "自定义"), object: format)
        let selectionResult = XCTWaiter.wait(for: [selected], timeout: 5)
        if selectionResult != .completed { captureInputFailure("format-not-selected", app) }
        XCTAssertEqual(selectionResult, .completed, "The picker must actually switch to Custom before opening its editor.")
        guard selectionResult == .completed else { return }
        #endif
        let editorExists = templateField(in: app).waitForExistence(timeout: 5)
        if !editorExists { captureInputFailure("format-editor-missing", app) }
        XCTAssertTrue(editorExists)
    }

    @MainActor private func templateField(in app: XCUIApplication) -> XCUIElement {
        // A vertical SwiftUI TextField may expose a native text view. Its
        // explicit identifier avoids depending on that platform-specific type.
        app.descendants(matching: .any)["settings.outputTemplate"].firstMatch
    }

    @MainActor private func replaceTemplate(with value: String, in app: XCUIApplication) {
        let field = templateField(in: app)
        reveal(field, in: app, scrollingDown: false)
        activate(field, in: app)
        #if os(macOS)
        field.typeKey("a", modifierFlags: .command)
        field.typeText(XCUIKeyboardKey.delete.rawValue)
        #else
        let previous = field.value as? String
        if previous != "" && previous != field.placeholderValue {
            // Round 7's recording showed synthetic Command+A leaving a caret,
            // so Delete removed only "{" and new text preceded the old "url}".
            // Use the visible native editing action and verify the clear before
            // typing. Failure must stop here instead of appending to stale text.
            field.press(forDuration: 1.1)
            let selectAll = app.descendants(matching: .any)
                .matching(NSPredicate(format: "label IN %@", ["全选", "Select All"]))
            let menuVisible = XCTNSPredicateExpectation(
                predicate: NSPredicate { _, _ in
                    selectAll.allElementsBoundByIndex.contains { $0.exists && $0.isHittable }
                }, object: nil)
            let menuResult = XCTWaiter.wait(for: [menuVisible], timeout: 5)
            if menuResult != .completed { captureInputFailure("selection-menu", app) }
            XCTAssertEqual(menuResult, .completed, "The native Select All action must be visible.")
            guard let action = selectAll.allElementsBoundByIndex.first(where: { $0.exists && $0.isHittable }) else {
                XCTFail("The native Select All action disappeared before selection.")
                return
            }
            action.tap()
            field.typeText(XCUIKeyboardKey.delete.rawValue)
        }
        #endif
        recordInput(field, expected: "", phase: "after-clear")
        let empty = XCTNSPredicateExpectation(
            predicate: NSPredicate(format: "value == %@ OR value == placeholderValue", ""), object: field)
        let clearResult = XCTWaiter.wait(for: [empty], timeout: 5)
        if clearResult != .completed { captureInputFailure("clear", app) }
        XCTAssertEqual(clearResult, .completed, "Replacing a template requires a completely empty field first.")
        guard clearResult == .completed else { return }
        if !value.isEmpty { field.typeText(value) }
        recordInput(field, expected: value, phase: "after-type")
        let actual = field.value as? String
        let emptyPlaceholder = value.isEmpty && actual == field.placeholderValue
        if actual != value && !emptyPlaceholder {
            captureInputFailure("mismatch", app)
        }
        if value.isEmpty {
            expect(field, matching: NSPredicate(format: "value == %@ OR value == placeholderValue", ""))
        } else {
            expectValue(field, value)
        }
    }

    @MainActor private func captureInputFailure(_ phase: String, _ app: XCUIApplication) {
        capture("output-template-input-\(phase)", app)
        let tree = XCTAttachment(string: app.debugDescription)
        tree.name = "output-template-input-\(phase)-AX"; tree.lifetime = .keepAlways; add(tree)
    }

    @MainActor private func recordInput(_ field: XCUIElement, expected: String, phase: String) {
        // These tests have already verified their isolated fixture library.
        // Capture exact synthetic input to distinguish selection failure,
        // truncation, punctuation substitution, and a delayed UI update.
        let actual = field.value as? String
        let evidence: [String: Any] = [
            "phase": phase,
            "expected": expected,
            "actual": actual as Any? ?? NSNull(),
            "placeholder": field.placeholderValue as Any? ?? NSNull(),
            "expectedUTF8": Array(expected.utf8),
            "actualUTF8": actual.map { Array($0.utf8) } as Any? ?? NSNull(),
            "expectedScalars": expected.unicodeScalars.map(\.value),
            "actualScalars": actual.map { $0.unicodeScalars.map(\.value) } as Any? ?? NSNull()
        ]
        let text = (try? JSONSerialization.data(withJSONObject: evidence, options: [.prettyPrinted, .sortedKeys]))
            .flatMap { String(data: $0, encoding: .utf8) } ?? String(describing: evidence)
        let attachment = XCTAttachment(string: text)
        attachment.name = "output-template-input-\(phase)"; attachment.lifetime = .keepAlways; add(attachment)
        print("OutputTemplate \(phase): expected=\(expected.debugDescription) actual=\(String(reflecting: actual))")
    }

    @MainActor private func assertInvalidDraft(in app: XCUIApplication) {
        let validation = app.descendants(matching: .any)["settings.outputTemplate.validation"].firstMatch
        reveal(validation, in: app)
        expectText(validation, "模板不能为空。输入内容后再保存。")
        let save = app.buttons["settings.outputTemplate.save"]
        reveal(save, in: app)
        XCTAssertFalse(save.isEnabled)
        XCTAssertFalse(app.descendants(matching: .any)["settings.outputTemplate.preview"].firstMatch.exists)
    }

    #if os(macOS)
    @MainActor private func selectSettingsPane(_ title: String, in app: XCUIApplication) {
        let pane = app.descendants(matching: .any)
            .matching(NSPredicate(format: "label == %@", title)).firstMatch
        activate(pane, in: app)
    }
    #endif

    @MainActor private func activate(_ element: XCUIElement, in app: XCUIApplication) {
        reveal(element, in: app)
        #if os(macOS)
        element.click()
        #else
        element.tap()
        #endif
    }

    @MainActor private func reveal(_ element: XCUIElement, in app: XCUIApplication, scrollingDown: Bool = true) {
        for _ in 0..<8 {
            if visible(element, in: app) { return }
            #if os(macOS)
            app.scrollViews.firstMatch.scroll(byDeltaX: 0, deltaY: scrollingDown ? -180 : 180)
            #else
            scroll(in: app, down: scrollingDown)
            #endif
        }
        capture("output-template-unreachable-control", app)
        let tree = XCTAttachment(string: app.debugDescription)
        tree.name = "output-template-accessibility"; tree.lifetime = .keepAlways; add(tree)
        XCTAssertTrue(visible(element, in: app), "Expected visible control: \(element)")
    }

    @MainActor private func visible(_ element: XCUIElement, in app: XCUIApplication) -> Bool {
        guard element.exists else { return false }
        #if os(macOS)
        if element.elementType == .staticText {
            // Selectable SwiftUI Text is exposed as a disabled StaticText on
            // macOS even when its entire text is visible. It is read here,
            // never clicked; retain strict hit testing for all controls.
            let frame = element.frame
            return !frame.isEmpty
                && app.windows.allElementsBoundByIndex.contains { $0.exists && $0.frame.contains(frame) }
                && app.scrollViews.allElementsBoundByIndex.contains { $0.exists && $0.frame.contains(frame) }
        }
        #endif
        guard element.isHittable else { return false }
        #if os(iOS)
        guard app.frame.contains(element.frame) else { return false }
        let keyboard = app.keyboards.firstMatch
        return !keyboard.exists || !keyboard.frame.intersects(element.frame)
        #else
        return true
        #endif
    }

    #if os(iOS)
    @MainActor private func scrollToTop(in app: XCUIApplication) {
        for _ in 0..<3 { scroll(in: app, down: false) }
    }

    @MainActor private func scroll(in app: XCUIApplication, down: Bool) {
        let collection = app.collectionViews.firstMatch
        let scroll = app.scrollViews.firstMatch
        let frame = collection.exists ? collection.frame : scroll.exists ? scroll.frame : app.frame
        let keyboard = app.keyboards.firstMatch
        let top = max(frame.minY + 24, app.frame.minY + 120)
        let bottom = min(frame.maxY - 24, keyboard.exists ? keyboard.frame.minY - 24 : app.frame.maxY - 100)
        XCTAssertGreaterThan(bottom, top, "The form needs a visible scroll area above the keyboard.")
        let upper = top + (bottom - top) * 0.2
        let lower = top + (bottom - top) * 0.8
        let origin = app.coordinate(withNormalizedOffset: .zero)
        let from = origin.withOffset(CGVector(dx: frame.midX, dy: down ? lower : upper))
        let to = origin.withOffset(CGVector(dx: frame.midX, dy: down ? upper : lower))
        from.press(forDuration: 0.05, thenDragTo: to)
    }
    #endif

    @MainActor private func expectValue(_ element: XCUIElement, _ value: String) {
        expect(element, matching: NSPredicate(format: "value == %@", value))
    }

    @MainActor private func expectText(_ element: XCUIElement, _ value: String) {
        #if os(macOS)
        expect(element, matching: NSPredicate(format: "value == %@", value))
        #else
        expect(element, matching: NSPredicate(format: "label == %@", value))
        #endif
    }

    @MainActor private func expect(_ element: XCUIElement, matching predicate: NSPredicate,
                                  file: StaticString = #filePath, line: UInt = #line) {
        let expectation = XCTNSPredicateExpectation(predicate: predicate, object: element)
        XCTAssertEqual(XCTWaiter.wait(for: [expectation], timeout: 5), .completed, file: file, line: line)
    }

    @MainActor private func capture(_ name: String, _ app: XCUIApplication) {
        let attachment = XCTAttachment(screenshot: app.screenshot())
        attachment.name = name; attachment.lifetime = .keepAlways; add(attachment)
    }
}
