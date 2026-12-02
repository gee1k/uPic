import XCTest

/// Real editor validation against a fresh local library. These tests never save
/// a complete target, enter a credential, or request an upload.
final class ConfigurationValidationUITests: XCTestCase {
    @MainActor func testR2RequiredFieldsShowNearbyErrorsAndPreserveInput() async throws {
        let app = launchIsolatedApp()
        defer { app.terminate() }
        try await openEditor(service: "r2", in: app)

        save(in: app)
        try await assertIssue("endpoint", containing: "请填写账户 API 地址", in: app)
        try await enter("https://fixture.r2.cloudflarestorage.com", field: "endpoint", in: app)
        assertIssueCleared("endpoint", in: app)

        save(in: app)
        try await assertIssue("storageBucket", containing: "请填写存储桶名称", in: app)
        try await enter("validation-assets", field: "storageBucket", in: app)
        assertIssueCleared("storageBucket", in: app)

        save(in: app)
        try await assertIssue("publicBaseURL", containing: "请填写公开访问地址", in: app)
        try await enter("https://images.example.invalid", field: "publicBaseURL", in: app)
        assertIssueCleared("publicBaseURL", in: app)

        save(in: app)
        try await assertIssue("accessKey", containing: "请填写Access Key ID", in: app)
        capture("r2-required-access-key-nearby", app)

        // Read each input only after bringing its actual editor into the viewport.
        for (fieldID, expected) in [
            ("publicBaseURL", "https://images.example.invalid"),
            ("storageBucket", "validation-assets"),
            ("endpoint", "https://fixture.r2.cloudflarestorage.com")
        ] {
            let field = app.textFields["destination.field.\(fieldID)"]
            try await reveal(field, in: app)
            XCTAssertEqual(field.value as? String, expected)
        }
        XCTAssertFalse(app.alerts.firstMatch.exists, "Field validation belongs beside the input, not in a generic alert.")
    }

    @MainActor func testS3RejectsEncodedPathSeparatorBesideAddress() async throws {
        let app = launchIsolatedApp()
        defer { app.terminate() }
        try await openEditor(service: "s3", in: app)
        let address = "https://storage.example.invalid/base%2Ftenant"
        try await enter(address, field: "endpoint", in: app)

        save(in: app)
        try await assertIssue("endpoint", containing: "编码后的斜杠或反斜杠", in: app)
        let endpoint = app.textFields["destination.field.endpoint"]
        try await reveal(endpoint, in: app)
        XCTAssertEqual(endpoint.value as? String, address, "A rejected address must remain editable without being rewritten.")
        XCTAssertFalse(issue("publicBaseURL", in: app).exists)
        capture("s3-encoded-separator-rejected", app)
    }

    @MainActor func testS3RejectsOverflowingPortWithoutChangingInput() async throws {
        let app = launchIsolatedApp()
        defer { app.terminate() }
        try await openEditor(service: "s3", in: app)
        let address = "https://storage.example.invalid:999999999999999999999999"
        try await enter(address, field: "endpoint", in: app)
        save(in: app)
        try await assertIssue("endpoint", containing: "地址无效", in: app)
        let endpoint = app.textFields["destination.field.endpoint"]
        try await reveal(endpoint, in: app)
        XCTAssertEqual(endpoint.value as? String, address)
        XCTAssertFalse(issue("publicBaseURL", in: app).exists)
        capture("s3-invalid-port-nearby", app)
    }

    @MainActor func testS3AllowsLiteralPercentEncodedSlashWithoutRewritingIt() async throws {
        let app = launchIsolatedApp()
        defer { app.terminate() }
        try await openEditor(service: "s3", in: app)
        let address = "https://storage.example.invalid/base%252Ftenant"
        try await enter(address, field: "endpoint", in: app)

        save(in: app)
        // Reaching the next required input proves this address passed validation;
        // merely observing the absence of an endpoint error would be insufficient.
        try await assertIssue("publicBaseURL", containing: "请填写公开访问地址", in: app)
        XCTAssertFalse(issue("endpoint", in: app).exists)
        let endpoint = app.textFields["destination.field.endpoint"]
        try await reveal(endpoint, in: app)
        XCTAssertEqual(endpoint.value as? String, address)
    }

    @MainActor private func launchIsolatedApp() -> XCUIApplication {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchEnvironment["UPIC_TEST_STORAGE_NAME"] = "uPic-Validation-UI-\(UUID().uuidString)"
        app.launch()
        XCTAssertTrue(app.descendants(matching: .any)["upload.page"].firstMatch.waitForExistence(timeout: 20))
        return app
    }

    @MainActor private func openEditor(service: String, in app: XCUIApplication) async throws {
        #if os(macOS)
        let page = app.toolbars.descendants(matching: .any)
            .matching(NSPredicate(format: "label == %@", "上传目标")).firstMatch
        #else
        let tab = app.tabBars.buttons["上传目标"]
        let page = tab.exists ? tab : app.buttons["上传目标"].firstMatch
        #endif
        XCTAssertTrue(page.waitForExistence(timeout: 5))
        activate(page)
        #if os(macOS)
        let add = app.buttons["destination.add"]
        #else
        let add = app.buttons["添加上传目标"].firstMatch
        #endif
        XCTAssertTrue(add.waitForExistence(timeout: 5))
        activate(add)
        let choice = app.buttons["destination.service.\(service)"]
        try await reveal(choice, in: app)
        activate(choice)
        XCTAssertTrue(app.textFields["destination.name"].waitForExistence(timeout: 5))
    }

    @MainActor private func save(in app: XCUIApplication) {
        let button = app.buttons["保存"].firstMatch
        XCTAssertTrue(button.isEnabled && button.isHittable)
        activate(button)
    }

    @MainActor private func enter(_ text: String, field fieldID: String, in app: XCUIApplication) async throws {
        let field = app.textFields["destination.field.\(fieldID)"]
        try await reveal(field, in: app)
        activate(field)
        field.typeText(text)
        let actual = field.value as? String
        if actual != text {
            capture("validation-input-value-mismatch", app)
            let hierarchy = XCTAttachment(string: app.debugDescription)
            hierarchy.name = "validation-input-value-mismatch-accessibility"
            hierarchy.lifetime = .keepAlways
            add(hierarchy)
        }
        XCTAssertEqual(actual, text)
    }

    @MainActor private func issue(_ fieldID: String, in app: XCUIApplication) -> XCUIElement {
        app.descendants(matching: .any)["destination.validation.\(fieldID)"].firstMatch
    }

    @MainActor private func assertIssue(_ fieldID: String, containing message: String, in app: XCUIApplication,
                                       file: StaticString = #filePath, line: UInt = #line) async throws {
        let error = issue(fieldID, in: app)
        XCTAssertTrue(error.waitForExistence(timeout: 5), file: file, line: line)
        // AppKit exposes StaticText content as AXValue, while UIKit uses AXLabel.
        let text = error.label + (error.value as? String ?? "")
        XCTAssertTrue(text.contains(message), "Unexpected validation text: \(text)", file: file, line: line)
        #if os(iOS)
        XCTAssertTrue(error.label.contains(message), "VoiceOver must announce the explanation, not only the error symbol.", file: file, line: line)
        #endif
        // Do not scroll here: both platforms should reveal the erroneous row
        // automatically, including when a software keyboard reduces its viewport.
        for _ in 0..<30 {
            if isVisible(error, in: app) { break }
            try await Task.sleep(for: .milliseconds(100))
        }
        XCTAssertTrue(isVisible(error, in: app), "Validation must scroll fully into the visible form.", file: file, line: line)
        let field = app.descendants(matching: .any)["destination.field.\(fieldID)"].firstMatch
        XCTAssertTrue(isVisible(field, in: app), "The erroneous input must be visible beside its explanation.", file: file, line: line)
        XCTAssertLessThanOrEqual(field.frame.maxY, error.frame.minY + 2, file: file, line: line)
        XCTAssertLessThan(error.frame.minY - field.frame.maxY, 70, "The explanation should be in the same field row.", file: file, line: line)
    }

    @MainActor private func assertIssueCleared(_ fieldID: String, in app: XCUIApplication,
                                              file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertTrue(issue(fieldID, in: app).waitForNonExistence(timeout: 5), file: file, line: line)
    }

    @MainActor private func scrollContainer(for element: XCUIElement, in app: XCUIApplication) -> XCUIElement {
        let form = app.descendants(matching: .any)["destination.form"].firstMatch
        if form.exists { return form }
        // macOS keeps the target list beside the service picker. Using the first
        // scroll view would measure and scroll the unrelated, empty target list.
        let containingScroll = app.scrollViews.containing(.any, identifier: element.identifier).firstMatch
        if containingScroll.exists { return containingScroll }
        let servicePicker = app.scrollViews.containing(.button, identifier: "destination.service.r2").firstMatch
        if servicePicker.exists { return servicePicker }
        let collection = app.collectionViews.firstMatch
        return collection.exists ? collection : app.scrollViews.firstMatch
    }

    @MainActor private func viewport(for element: XCUIElement, in app: XCUIApplication) -> CGRect {
        #if os(macOS)
        let windowFrame = app.windows.firstMatch.frame
        #else
        let windowFrame = app.frame
        #endif
        let scroll = scrollContainer(for: element, in: app)
        let content = scroll.exists ? scroll.frame : windowFrame
        var visible = content.intersection(windowFrame)
        #if os(iOS)
        let navigation = app.navigationBars.firstMatch
        if navigation.exists, navigation.frame.intersects(visible) {
            let bottom = visible.maxY
            visible.origin.y = max(visible.minY, navigation.frame.maxY)
            visible.size.height = max(0, bottom - visible.minY)
        }
        let keyboard = app.keyboards.firstMatch
        if keyboard.exists, keyboard.frame.intersects(visible) {
            visible.size.height = max(0, keyboard.frame.minY - visible.minY)
        }
        #endif
        return visible.insetBy(dx: 2, dy: 2)
    }

    @MainActor private func isVisible(_ element: XCUIElement, in app: XCUIApplication) -> Bool {
        element.exists && element.isHittable && !element.frame.isEmpty && viewport(for: element, in: app).contains(element.frame)
    }

    @MainActor private func reveal(_ element: XCUIElement, in app: XCUIApplication,
                                  file: StaticString = #filePath, line: UInt = #line) async throws {
        for _ in 0..<10 {
            if isVisible(element, in: app) { return }
            let visible = viewport(for: element, in: app)
            let down = !element.exists || element.frame.minY >= visible.minY
            #if os(macOS)
            scrollContainer(for: element, in: app).scroll(byDeltaX: 0, deltaY: down ? -160 : 160)
            #else
            XCTAssertGreaterThan(visible.height, 80, "No usable scroll viewport.", file: file, line: line)
            let upper = visible.minY + visible.height * 0.2
            let lower = visible.minY + visible.height * 0.8
            let origin = app.coordinate(withNormalizedOffset: .zero)
            let from = origin.withOffset(CGVector(dx: visible.midX - app.frame.minX, dy: (down ? lower : upper) - app.frame.minY))
            let to = origin.withOffset(CGVector(dx: visible.midX - app.frame.minX, dy: (down ? upper : lower) - app.frame.minY))
            from.press(forDuration: 0.05, thenDragTo: to)
            #endif
            try await Task.sleep(for: .milliseconds(100))
        }
        capture("validation-element-outside-viewport", app)
        XCTAssertTrue(isVisible(element, in: app), "Expected the entire control inside the visible form: \(element.identifier)", file: file, line: line)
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
        #else
        let attachment = XCTAttachment(screenshot: app.screenshot())
        #endif
        attachment.name = name; attachment.lifetime = .keepAlways; add(attachment)
    }
}
