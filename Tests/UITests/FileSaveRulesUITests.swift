import XCTest

/// Local synthetic configurations only: no trial, upload, network or cloud account.
final class FileSaveRulesUITests: XCTestCase {
    private let r2Name = "保存规则 · R2 fixture"
    private let directoryTemplate = "旅行/blog/{year}/{month}/{day}"
    private let nameTemplate = "{filename}-{random}"

    @MainActor func testCustomRulesRejectTraversalPersistAndDiscardUnsavedChanges() {
        let app = fixtureApplication()
        defer { app.terminate() }
        launchIsolatedLibrary(app)
        beginTarget(service: "r2", name: r2Name, in: app)
        enter("https://fixture.r2.cloudflarestorage.com", into: app.textFields["destination.field.endpoint"], in: app)
        enter("design-assets", into: app.textFields["destination.field.storageBucket"], in: app)
        enter("https://images.example.com", into: app.textFields["destination.field.publicBaseURL"], in: app)
        #if os(macOS)
        let access = app.secureTextFields["destination.field.accessKey"]
        #else
        let access = app.textFields["destination.field.accessKey"]
        #endif
        enter("fixture-access-key", into: access, in: app)
        enter("fixture-secret-key", into: app.secureTextFields["destination.field.secretKey"], in: app)

        chooseCustom("directory", in: app)
        let directory = app.textFields["destination.fileSave.directoryTemplate"]
        replace(directory, with: "../escaped", in: app)
        finishTemplateInput(directory, in: app)
        let validation = app.staticTexts["destination.fileSave.error"].firstMatch
        reveal(validation, in: app)
        expect(validation, NSPredicate(format: "label CONTAINS %@ OR value CONTAINS %@", "上级路径", "上级路径"))
        // Validation happens on Save; an invalid draft must remain editable and
        // must not be admitted as a saved target merely because Save is enabled.
        activate(app.buttons["保存"].firstMatch, in: app)
        XCTAssertTrue(app.descendants(matching: .any)["destination.form"].firstMatch.exists)
        reveal(validation, in: app)
        XCTAssertFalse(app.staticTexts[r2Name].firstMatch.exists)
        assertBytes(directory, equal: "../escaped", in: app, scrollingDown: false)
        capture("file-save-invalid-directory", app)

        replace(directory, with: "旅行/blog/{year}/{month}/", in: app, scrollingDown: false)
        finishTemplateInput(directory, in: app)
        appendVariable("日  {day}", kind: "directory", in: app)
        assertBytes(directory, equal: directoryTemplate, in: app)
        chooseCustom("name", in: app)
        let filename = app.textFields["destination.fileSave.nameTemplate"]
        replace(filename, with: "{filename}-", in: app)
        finishTemplateInput(filename, in: app)
        appendVariable("随机标识  {random}", kind: "name", in: app)
        assertBytes(filename, equal: nameTemplate, in: app)
        assertBytes(directory, equal: directoryTemplate, in: app, scrollingDown: false)
        assertPreview(in: app)
        saveTarget(r2Name, in: app)

        app.terminate(); app.launch()
        openSavedTarget(r2Name, in: app)
        assertSavedRules(in: app)
        capture("file-save-custom-after-relaunch", app)

        // Change only the new directory preference. This catches dirty tracking
        // that accidentally watches connection fields but omits file-save rules.
        replace(directory, with: "discard-me/{year}", in: app, scrollingDown: false)
        finishTemplateInput(directory, in: app)
        #if os(macOS)
        XCTAssertTrue(app.staticTexts["未保存"].exists)
        XCTAssertTrue(app.buttons["保存"].firstMatch.isEnabled)
        activate(app.buttons["取消"].firstMatch, in: app)
        assertSavedRules(in: app)
        XCTAssertFalse(app.buttons["保存"].firstMatch.isEnabled)
        #else
        activate(app.buttons["destination.cancel"], in: app)
        let keepEditing = app.alerts.buttons["destination.continueEditing"].firstMatch
        XCTAssertTrue(keepEditing.waitForExistence(timeout: 5))
        activate(keepEditing, in: app)
        assertBytes(directory, equal: "discard-me/{year}", in: app, scrollingDown: false)
        activate(app.buttons["destination.cancel"], in: app)
        let discard = app.alerts.buttons["destination.discardChanges"].firstMatch
        XCTAssertTrue(discard.waitForExistence(timeout: 5))
        activate(discard, in: app)
        XCTAssertTrue(app.descendants(matching: .any)["destination.form"].firstMatch.waitForNonExistence(timeout: 5))
        #endif

        app.terminate(); app.launch()
        openSavedTarget(r2Name, in: app)
        assertSavedRules(in: app)
    }

    @MainActor func testServerAssignedServiceExplainsWhySaveRulesAreUnavailable() {
        let app = fixtureApplication()
        defer { app.terminate() }
        launchIsolatedLibrary(app)
        let name = "服务端命名 · S.EE fixture"
        beginTarget(service: "see", name: name, in: app)
        enter("fixture-invalid-see-api-key", into: app.secureTextFields["destination.field.apiKey"], in: app)
        assertServerAssigned(in: app)
        saveTarget(name, in: app)
        app.terminate(); app.launch()
        openSavedTarget(name, in: app)
        assertServerAssigned(in: app)
        capture("file-save-server-assigned", app)
    }

    @MainActor private func fixtureApplication() -> XCUIApplication {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchEnvironment["UPIC_TEST_STORAGE_NAME"] = "uPic-File-Save-Rules-UI-\(UUID().uuidString)"
        return app
    }

    @MainActor private func launchIsolatedLibrary(_ app: XCUIApplication) {
        app.launch()
        waitForUpload(app)
        XCTAssertTrue(app.staticTexts["连接存储服务"].firstMatch.waitForExistence(timeout: 5))
        selectPage("设置", in: app)
        #if os(macOS)
        let sync = app.descendants(matching: .any).matching(NSPredicate(format: "label == %@", "同步")).firstMatch
        activate(sync, in: app)
        #endif
        let status = app.descendants(matching: .any)["settings.syncStatus"].firstMatch
        reveal(status, in: app)
        expect(status, NSPredicate(format: "label CONTAINS %@ OR value CONTAINS %@", "仅保存在此设备", "仅保存在此设备"))
        selectPage("上传目标", in: app)
        XCTAssertFalse(app.textFields["destination.name"].exists)
    }

    @MainActor private func beginTarget(service: String, name: String, in app: XCUIApplication) {
        activate(app.buttons["destination.add"], in: app)
        let choice = app.buttons["destination.service.\(service)"]
        XCTAssertTrue(choice.waitForExistence(timeout: 10))
        activate(choice, in: app)
        let field = app.textFields["destination.name"]
        XCTAssertTrue(field.waitForExistence(timeout: 5))
        replace(field, with: name, in: app, hasExistingText: false)
        dismissDoneKeyboard(in: app)
    }

    @MainActor private func saveTarget(_ name: String, in app: XCUIApplication) {
        let save = app.buttons["保存"].firstMatch
        reveal(save, in: app)
        XCTAssertTrue(save.isEnabled)
        activate(save, in: app)
        #if os(iOS)
        XCTAssertTrue(app.descendants(matching: .any)["destination.form"].firstMatch.waitForNonExistence(timeout: 10))
        #else
        expect(save, NSPredicate(format: "enabled == false"))
        #endif
        XCTAssertTrue(app.staticTexts[name].firstMatch.waitForExistence(timeout: 10))
    }

    @MainActor private func openSavedTarget(_ name: String, in app: XCUIApplication) {
        waitForUpload(app)
        selectPage("上传目标", in: app)
        let row = app.staticTexts[name].firstMatch
        XCTAssertTrue(row.waitForExistence(timeout: 10))
        activate(row, in: app)
        let field = app.textFields["destination.name"]
        XCTAssertTrue(field.waitForExistence(timeout: 5))
        assertBytes(field, equal: name, in: app, scrollingDown: false)
    }

    @MainActor private func chooseCustom(_ kind: String, in app: XCUIApplication) {
        let identifier = "destination.fileSave.\(kind)Mode"
        #if os(macOS)
        let picker = app.popUpButtons[identifier].firstMatch
        #else
        let picker = app.buttons[identifier].firstMatch
        #endif
        activate(picker, in: app)
        #if os(macOS)
        // Scope to the actual popup: the status menu also contains 自定义.
        let option = picker.descendants(matching: .menuItem)["自定义"].firstMatch
        #else
        let menu = app.collectionViews.containing(.button, identifier: "自定义").firstMatch
        let option = menu.buttons["自定义"].firstMatch
        #endif
        expect(option, NSPredicate(format: "exists == true AND hittable == true AND enabled == true"))
        click(option)
        expect(picker, NSPredicate(format: "label CONTAINS %@ OR value == %@", "自定义", "自定义"))
        reveal(app.textFields["destination.fileSave.\(kind)Template"], in: app)
    }

    @MainActor private func assertSavedRules(in app: XCUIApplication) {
        for kind in ["directory", "name"] {
            let picker = app.descendants(matching: .any)["destination.fileSave.\(kind)Mode"].firstMatch
            reveal(picker, in: app)
            expect(picker, NSPredicate(format: "label CONTAINS %@ OR value == %@", "自定义", "自定义"))
            assertBytes(app.textFields["destination.fileSave.\(kind)Template"],
                        equal: kind == "directory" ? directoryTemplate : nameTemplate, in: app)
        }
        assertPreview(in: app)
    }

    @MainActor private func appendVariable(_ title: String, kind: String, in app: XCUIApplication) {
        let menu = app.descendants(matching: .any)["destination.fileSave.\(kind)Variables"].firstMatch
        activate(menu, in: app)
        #if os(macOS)
        let option = menu.descendants(matching: .menuItem)[title].firstMatch
        #else
        let collection = app.collectionViews.containing(.button, identifier: title).firstMatch
        let option = collection.buttons[title].firstMatch
        #endif
        expect(option, NSPredicate(format: "exists == true AND hittable == true AND enabled == true"))
        click(option)
    }

    @MainActor private func assertPreview(in app: XCUIApplication) {
        // Selectable Text is exposed as an accessibility container on iOS 27.
        let preview = app.descendants(matching: .any)["destination.fileSave.preview"].firstMatch
        reveal(preview, in: app)
        // The sample date follows the device's current timezone. Assert the
        // complete Unicode path, original stem, random UUID and one extension.
        let pattern = #"^旅行/blog/[0-9]{4}/[0-9]{2}/[0-9]{2}/旅行照片-[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}\.jpg$"#
        expect(preview, NSPredicate(format: "value MATCHES %@", pattern))
        XCTAssertFalse(app.staticTexts["destination.fileSave.error"].firstMatch.exists)
        XCTAssertFalse(app.staticTexts["destination.fileSave.overwriteHint"].firstMatch.exists)
    }

    @MainActor private func assertServerAssigned(in app: XCUIApplication) {
        let explanation = app.descendants(matching: .any)["destination.fileSave.serverAssigned"].firstMatch
        reveal(explanation, in: app)
        let text = "文件地址由此服务生成，不支持自定义目录和文件名。"
        expect(explanation, NSPredicate(format: "label == %@ OR value == %@", text, text))
        for control in ["directoryMode", "nameMode", "directoryTemplate", "nameTemplate", "preview"] {
            XCTAssertFalse(app.descendants(matching: .any)["destination.fileSave.\(control)"].firstMatch.exists)
        }
    }

    @MainActor private func enter(_ value: String, into field: XCUIElement, in app: XCUIApplication) {
        activate(field, in: app)
        field.typeText(value)
        #if os(iOS)
        // Some Chinese keyboards expose the submit key as a checkmark rather
        // than Done. Submit this focused field once and verify it resigns.
        field.typeText("\n")
        XCTAssertTrue(app.keyboards.firstMatch.waitForNonExistence(timeout: 5))
        #endif
    }

    @MainActor private func replace(_ field: XCUIElement, with value: String, in app: XCUIApplication,
                                    scrollingDown: Bool = true, hasExistingText: Bool = true) {
        reveal(field, in: app, scrollingDown: scrollingDown)
        click(field)
        #if os(macOS)
        field.typeKey("a", modifierFlags: .command)
        field.typeText(XCUIKeyboardKey.delete.rawValue)
        #else
        if hasExistingText {
            // iOS Command+A injection previously left only an insertion point.
            // Use the native editing menu and prove the field is empty first.
            // Focusing brings up the keyboard and changes the form geometry.
            // Reveal again before using the native selection gesture, otherwise
            // XCTest can long-press a keyboard key at the field's old location.
            reveal(field, in: app, scrollingDown: scrollingDown)
            field.press(forDuration: 1.1)
            let actions = app.descendants(matching: .any)
                .matching(NSPredicate(format: "label IN %@", ["全选", "Select All"]))
            let available = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
                actions.allElementsBoundByIndex.contains { $0.exists && $0.isHittable }
            }, object: nil)
            XCTAssertEqual(XCTWaiter.wait(for: [available], timeout: 5), .completed)
            guard let action = actions.allElementsBoundByIndex.first(where: { $0.exists && $0.isHittable }) else {
                capture("file-save-selection-unavailable", app)
                XCTFail("The native Select All action must be visible before replacing text.")
                return
            }
            action.tap()
            field.typeText(XCUIKeyboardKey.delete.rawValue)
        }
        #endif
        expect(field, NSPredicate(format: "value == %@ OR value == placeholderValue", ""))
        field.typeText(value)
        assertBytes(field, equal: value, in: app)
    }

    @MainActor private func finishTemplateInput(_ field: XCUIElement, in app: XCUIApplication) {
        #if os(iOS)
        // These single-line template fields use onSubmit to end editing.
        if app.keyboards.firstMatch.exists {
            field.typeText("\n")
            XCTAssertTrue(app.keyboards.firstMatch.waitForNonExistence(timeout: 5))
        }
        #endif
    }

    @MainActor private func dismissDoneKeyboard(in app: XCUIApplication) {
        #if os(iOS)
        let keyboard = app.keyboards.firstMatch
        let done = keyboard.buttons.matching(NSPredicate(format: "identifier == %@ OR label ==[c] %@ OR label == %@", "Done", "done", "完成")).firstMatch
        if done.exists && done.isHittable {
            done.tap()
            XCTAssertTrue(keyboard.waitForNonExistence(timeout: 5))
        }
        #endif
    }

    @MainActor private func assertBytes(_ field: XCUIElement, equal value: String, in app: XCUIApplication,
                                        scrollingDown: Bool = true) {
        reveal(field, in: app, scrollingDown: scrollingDown)
        expect(field, NSPredicate(format: "value == %@", value))
        XCTAssertEqual((field.value as? String).map { Array($0.utf8) }, Array(value.utf8))
    }

    @MainActor private func waitForUpload(_ app: XCUIApplication) {
        XCTAssertTrue(app.descendants(matching: .any)["upload.page"].firstMatch.waitForExistence(timeout: 20))
    }

    @MainActor private func selectPage(_ title: String, in app: XCUIApplication) {
        #if os(macOS)
        let item = app.toolbars.descendants(matching: .any).matching(NSPredicate(format: "label == %@", title)).firstMatch
        #else
        let tab = app.tabBars.buttons[title]
        let item = tab.exists ? tab : app.buttons[title].firstMatch
        #endif
        expect(item, NSPredicate(format: "exists == true AND hittable == true"))
        click(item)
    }

    @MainActor private func activate(_ element: XCUIElement, in app: XCUIApplication) {
        reveal(element, in: app)
        expect(element, NSPredicate(format: "hittable == true AND enabled == true"))
        click(element)
    }

    @MainActor private func click(_ element: XCUIElement) {
        #if os(macOS)
        element.click()
        #else
        element.tap()
        #endif
    }

    @MainActor private func reveal(_ element: XCUIElement, in app: XCUIApplication, scrollingDown: Bool = true) {
        for _ in 0..<12 {
            if visible(element, in: app) { return }
            let form = app.descendants(matching: .any)["destination.form"].firstMatch
            #if os(macOS)
            let scroll = form.exists ? form : app.scrollViews.firstMatch
            scroll.scroll(byDeltaX: 0, deltaY: scrollingDown ? -180 : 180)
            #else
            let collection = app.collectionViews.firstMatch
            let scroll = app.scrollViews.firstMatch
            let frame = form.exists ? form.frame : collection.exists ? collection.frame : scroll.exists ? scroll.frame : app.frame
            let keyboard = app.keyboards.firstMatch
            let top = max(frame.minY + 24, app.frame.minY + 120)
            let bottom = min(frame.maxY - 24, keyboard.exists ? keyboard.frame.minY - 24 : app.frame.maxY - 100)
            XCTAssertGreaterThan(bottom, top)
            let distance: CGFloat
            let down: Bool
            if element.exists && !element.frame.isEmpty {
                let needed = element.frame.maxY > bottom ? element.frame.maxY - bottom + 16 : element.frame.minY - top - 16
                down = needed > 0
                distance = min(max(abs(needed), 50), (bottom - top) * 0.4)
            } else { down = scrollingDown; distance = (bottom - top) * 0.35 }
            let origin = app.coordinate(withNormalizedOffset: .zero)
            let x = min(frame.maxX - 12, app.frame.maxX - 16) - app.frame.minX
            let y = (down ? bottom - 20 : top + 20) - app.frame.minY
            origin.withOffset(CGVector(dx: x, dy: y)).press(forDuration: 0.05,
                thenDragTo: origin.withOffset(CGVector(dx: x, dy: y + (down ? -distance : distance))))
            #endif
        }
        capture("file-save-unreachable-element", app)
        XCTAssertTrue(visible(element, in: app), "Expected a visible element: \(element)")
    }

    @MainActor private func visible(_ element: XCUIElement, in app: XCUIApplication) -> Bool {
        guard element.exists, !element.frame.isEmpty else { return false }
        #if os(macOS)
        if element.elementType == .staticText || ["destination.fileSave.preview", "destination.fileSave.serverAssigned"].contains(element.identifier) {
            // Selectable preview Text may be AX-disabled despite being visible.
            // Only reading text uses geometry; interactive controls require hit testing.
            return app.windows.allElementsBoundByIndex.contains { $0.exists && $0.frame.contains(element.frame) }
                && app.scrollViews.allElementsBoundByIndex.contains { $0.exists && $0.frame.contains(element.frame) }
        }
        return element.isHittable
        #else
        let keyboard = app.keyboards.firstMatch
        return element.isHittable && app.frame.contains(element.frame)
            && (!keyboard.exists || !keyboard.frame.intersects(element.frame))
        #endif
    }

    @MainActor private func expect(_ element: XCUIElement, _ predicate: NSPredicate,
                                   file: StaticString = #filePath, line: UInt = #line) {
        let expectation = XCTNSPredicateExpectation(predicate: predicate, object: element)
        XCTAssertEqual(XCTWaiter.wait(for: [expectation], timeout: 5), .completed, file: file, line: line)
    }

    @MainActor private func capture(_ name: String, _ app: XCUIApplication) {
        let screenshot = XCTAttachment(screenshot: app.screenshot())
        screenshot.name = name; screenshot.lifetime = .keepAlways; add(screenshot)
        let tree = XCTAttachment(string: app.debugDescription)
        tree.name = name + "-AX"; tree.lifetime = .keepAlways; add(tree)
    }
}
