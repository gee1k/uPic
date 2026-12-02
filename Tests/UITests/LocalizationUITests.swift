import XCTest

/// Launches both languages against fresh, local-only libraries. No configuration
/// is saved and no upload, purchase, account, or system-language setting is changed.
final class LocalizationUITests: XCTestCase {
    @MainActor func testEnglishNavigation() {
        verifyNavigation(language: "en", locale: "en_US", english: true)
    }

    @MainActor func testSimplifiedChineseNavigation() {
        verifyNavigation(language: "zh-Hans", locale: "zh_CN", english: false)
    }

    @MainActor private func verifyNavigation(language: String, locale: String, english: Bool) {
        continueAfterFailure = false
        let app = XCUIApplication()
        app.launchEnvironment["UPIC_TEST_STORAGE_NAME"] = "uPic-Localization-\(language)-\(UUID().uuidString)"
        app.launchArguments = ["-AppleLanguages", "(\(language))", "-AppleLocale", locale]
        app.launch()
        defer { app.terminate() }
        func copy(_ chinese: String, _ englishCopy: String) -> String { english ? englishCopy : chinese }

        XCTAssertTrue(app.descendants(matching: .any)["upload.page"].firstMatch.waitForExistence(timeout: 20))
        assertText(copy("连接存储服务", "Connect a Storage Service"), app)
        assertText(copy("添加上传目标，将文件上传到你的存储空间。", "Add a destination to upload files to your storage."), app)
        capture(language + "-upload", app)

        selectPage(copy("历史", "History"), app)
        assertText(copy("还没有上传记录", "No uploads yet"), app)
        capture(language + "-history", app)

        selectPage(copy("上传目标", "Destinations"), app)
        let addDestination = app.buttons["destination.add"].firstMatch
        XCTAssertTrue(addDestination.waitForExistence(timeout: 5))
        activate(addDestination)
        let cos = app.buttons["destination.service.cos"].firstMatch
        reveal(cos, in: app)
        XCTAssertTrue(cos.label.contains(copy("腾讯云 COS", "Tencent Cloud COS")),
                      "Built-in service metadata must follow the requested app language.")
        capture(language + "-services", app)

        // These labels now come from the plugin package, not the host translation table.
        activate(cos)
        XCTAssertTrue(app.textFields["destination.name"].firstMatch.waitForExistence(timeout: 5))
        assertText(copy("上传地址", "Upload Endpoint"), app)
        assertText(copy("公开访问地址", "Public URL"), app)
        assertText("SecretId", app)
        capture(language + "-cos-plugin-fields", app)
        activate(app.buttons[copy("取消", "Cancel")].firstMatch)
        XCTAssertTrue(app.descendants(matching: .any)["destination.form"].firstMatch.waitForNonExistence(timeout: 5))
        activate(addDestination)

        let r2 = app.buttons["destination.service.r2"].firstMatch
        reveal(r2, in: app)
        activate(r2)
        XCTAssertTrue(app.textFields["destination.name"].firstMatch.waitForExistence(timeout: 5))
        assertText(copy("账户 API 地址", "Account API Endpoint"), app)
        assertText(copy("存储桶名称", "Bucket Name"), app)
        XCTAssertTrue(app.textFields["destination.field.endpoint"].firstMatch.exists)
        XCTAssertTrue(app.textFields["destination.field.storageBucket"].firstMatch.exists)
        capture(language + "-r2-fields", app)
        // A selected service without user input is a pristine draft. Cancel it
        // rather than creating a target merely to test localization.
        activate(app.buttons[copy("取消", "Cancel")].firstMatch)
        XCTAssertTrue(app.descendants(matching: .any)["destination.form"].firstMatch.waitForNonExistence(timeout: 5))

        selectPage(copy("设置", "Settings"), app)
        assertText(copy("复制格式", "Copy Format"), app)
        capture(language + "-settings", app)
        #if os(macOS)
        selectPage(copy("插件", "Plugins"), app)
        #else
        let plugins = app.buttons["settings.plugins"].firstMatch
        reveal(plugins, in: app)
        activate(plugins)
        #endif
        let install = app.descendants(matching: .any)["plugin.install"].firstMatch
        XCTAssertTrue(install.waitForExistence(timeout: 10))
        XCTAssertTrue(install.label.contains(copy("安装插件", "Install Plugin")))
        let cosDetails = app.buttons["plugin.details.app.upic.cos"].firstMatch
        reveal(cosDetails, in: app)
        XCTAssertTrue(cosDetails.label.contains(copy("腾讯云 COS", "Tencent Cloud COS")))
        capture(language + "-plugins", app)
        activate(cosDetails)
        assertText(copy("上传到腾讯云 COS 存储桶，使用自己的域名分享。",
                        "Upload to Tencent Cloud COS and share using your own domain."), app)
        capture(language + "-cos-plugin-details", app)
    }

    @MainActor private func assertText(_ text: String, _ app: XCUIApplication,
                                       file: StaticString = #filePath, line: UInt = #line) {
        XCTAssertTrue(app.staticTexts[text].firstMatch.waitForExistence(timeout: 5),
                      "Expected localized product copy: \(text)", file: file, line: line)
    }

    @MainActor private func selectPage(_ title: String, _ app: XCUIApplication) {
        #if os(macOS)
        let item = app.toolbars.descendants(matching: .any)
            .matching(NSPredicate(format: "label == %@", title)).firstMatch
        #else
        let tab = app.tabBars.buttons[title]
        let item = tab.exists ? tab : app.buttons[title].firstMatch
        #endif
        XCTAssertTrue(item.waitForExistence(timeout: 5))
        activate(item)
        #if os(iOS)
        let selected = XCTNSPredicateExpectation(predicate: NSPredicate(format: "isSelected == true"), object: item)
        XCTAssertEqual(XCTWaiter.wait(for: [selected], timeout: 5), .completed)
        #endif
    }

    @MainActor private func reveal(_ element: XCUIElement, in app: XCUIApplication) {
        for _ in 0..<6 {
            if element.exists && element.isHittable { return }
            #if os(macOS)
            let scroll = app.scrollViews.firstMatch
            let downward = !element.exists || element.frame.minY > scroll.frame.midY
            scroll.scroll(byDeltaX: 0, deltaY: downward ? -180 : 180)
            #else
            let scroll = app.collectionViews.firstMatch.exists ? app.collectionViews.firstMatch : app.scrollViews.firstMatch
            let downward = !element.exists || element.frame.minY > scroll.frame.midY
            if downward { scroll.swipeUp() } else { scroll.swipeDown() }
            #endif
        }
        XCTAssertTrue(element.exists && element.isHittable, "Localized review element must be visible: \(element)")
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
        let screenshot = XCTAttachment(screenshot: app.windows.firstMatch.screenshot())
        #else
        let screenshot = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        #endif
        screenshot.name = "localization-" + name
        screenshot.lifetime = .keepAlways
        add(screenshot)
        let accessibility = XCTAttachment(string: app.debugDescription)
        accessibility.name = "localization-" + name + "-accessibility"
        accessibility.lifetime = .keepAlways
        add(accessibility)
    }
}
