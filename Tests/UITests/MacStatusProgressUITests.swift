#if os(macOS)
import AppKit
import Foundation
import XCTest

/// Opt-in acceptance of the real menu-bar controller and upload transport.
/// StatusManualFixtureTests supplies a fresh local-only library and public bytes.
final class MacStatusProgressUITests: XCTestCase {
    @MainActor func testFinderLineIconMenuWhenRequested() throws {
        guard ProcessInfo.processInfo.environment["UPIC_STATUS_FINDER_REVIEW"] == "1" else {
            throw XCTSkip("Requires the explicitly opened public status fixture in Finder.")
        }
        continueAfterFailure = false
        let finder = XCUIApplication(bundleIdentifier: "com.apple.finder")
        finder.activate()
        let file = finder.textFields.matching(NSPredicate(format: "value == %@", "public-status-fixture.bin")).firstMatch
        XCTAssertTrue(file.waitForExistence(timeout: 10))
        file.rightClick()
        XCTAssertTrue(finder.menuItems["通过 uPic 上传"].firstMatch.waitForExistence(timeout: 10))
        capture("finder-line-icon-final", finder)
        finder.typeKey(.escape, modifierFlags: [])
    }

    @MainActor func testLoopbackProgressWhileMainWindowClosed() async throws {
        guard let root = ProcessInfo.processInfo.environment["UPIC_STATUS_FIXTURE_DIRECTORY"] else {
            throw XCTSkip("Requires an explicitly generated loopback status fixture.")
        }
        continueAfterFailure = false
        let storeKit = try await LocalStoreKitFixture(forUserInterfaceTesting: true)
        defer { storeKit.reset() }
        XCTAssertTrue(root.contains("/Library/Application Support/uPic-UI-Fixtures/StatusManual-"))
        let directory = URL(fileURLWithPath: root)
        let metadata = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(contentsOf:
            directory.appendingPathComponent("status-fixture.json"))) as? [String: String])
        XCTAssertEqual(metadata["directory"], root)
        let origin = try XCTUnwrap(URL(string: try XCTUnwrap(metadata["origin"])))
        XCTAssertEqual(origin.scheme, "http"); XCTAssertEqual(origin.host, "127.0.0.1")
        let input = directory.appendingPathComponent("public-status-fixture.bin")
        XCTAssertEqual(metadata["input"], input.path)
        let app = XCUIApplication()
        app.launchEnvironment["UPIC_TEST_DATA_DIR"] = root
        app.launchArguments = ["-AppleLanguages", "(zh-Hans)", "-AppleLocale", "zh_CN"]
        app.launch(); defer { app.terminate() }
        let page = app.descendants(matching: .any)["upload.page"].firstMatch
        XCTAssertTrue(page.waitForExistence(timeout: 20))
        let target = app.descendants(matching: .any)["upload.destination"].firstMatch
        XCTAssertEqual(target.value as? String, "本机进度验收")
        let status = app.descendants(matching: .any)["upic.status"].firstMatch
        XCTAssertTrue(status.waitForExistence(timeout: 5))
        XCTAssertEqual(status.value as? String, "uPic", "Old outcomes must not replay on launch")

        app.toolbars.buttons["设置"].click()
        let manage = app.buttons["管理购买与体验"]
        XCTAssertTrue(manage.waitForExistence(timeout: 5)); manage.click()
        let trial = app.buttons["pro.startTrial"]
        XCTAssertTrue(trial.waitForExistence(timeout: 5))
        let availableTrial = XCTNSPredicateExpectation(
            predicate: NSPredicate(format: "enabled == true AND hittable == true"), object: trial)
        await fulfillment(of: [availableTrial], timeout: 20)
        try LocalStoreKitFixture.validateApplicationProducts(trial.value as? String)
        trial.click()
        XCTAssertTrue(app.buttons["pro.done"].waitForNonExistence(timeout: 10),
                      "Only a verified StoreKit trial may authorize the real status upload.")
        app.toolbars.buttons["上传"].click()

        let applicationURL = try XCTUnwrap(Bundle.main.builtInPlugInsURL)
            .deletingLastPathComponent().deletingLastPathComponent()
        // The UI runner is embedded beside the app, not inside its Contents.
        let hostURL = applicationURL.deletingLastPathComponent().appendingPathComponent("uPic.app")
        XCTAssertTrue(FileManager.default.fileExists(atPath: hostURL.appendingPathComponent("Contents/MacOS/uPic").path))
        let configuration = NSWorkspace.OpenConfiguration()
        configuration.allowsRunningApplicationSubstitution = false
        configuration.addsToRecentItems = false
        let delivered = expectation(description: "Loopback fixture reaches the exact host")
        NSWorkspace.shared.open([input], withApplicationAt: hostURL, configuration: configuration) { _, error in
            XCTAssertNil(error); delivered.fulfill()
        }
        await fulfillment(of: [delivered], timeout: 15)
        let uploading = XCTNSPredicateExpectation(predicate: NSPredicate(format: "value BEGINSWITH %@", "正在上传"), object: status)
        await fulfillment(of: [uploading], timeout: 20)
        capture("status-progress-window-open", app)
        app.typeKey("w", modifierFlags: .command)
        let closed = XCTNSPredicateExpectation(predicate: NSPredicate(format: "exists == false"), object: page)
        await fulfillment(of: [closed], timeout: 5)
        XCTAssertTrue(status.exists)
        status.click()
        let progress = app.menuItems.matching(NSPredicate(format: "title BEGINSWITH %@", "正在上传")).firstMatch
        XCTAssertTrue(progress.waitForExistence(timeout: 5))
        capture("status-progress-main-window-closed", app)
        progress.click()
        XCTAssertTrue(page.waitForExistence(timeout: 5), "Progress item must reopen the upload page")

        let completed = XCTNSPredicateExpectation(predicate: NSPredicate(format: "value == %@", "已上传 1 个文件"), object: status)
        await fulfillment(of: [completed], timeout: 100)
        status.click(); capture("status-progress-completed", app)
        app.typeKey(.escape, modifierFlags: [])
        let idle = XCTNSPredicateExpectation(predicate: NSPredicate(format: "value == %@", "uPic"), object: status)
        await fulfillment(of: [idle], timeout: 10)
        capture("status-progress-restored-idle", app)
    }

    @MainActor private func capture(_ name: String, _ app: XCUIApplication) {
        let image = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        image.name = name; image.lifetime = .keepAlways; add(image)
        let state = XCTAttachment(string: app.debugDescription)
        state.name = name + "-accessibility"; state.lifetime = .keepAlways; add(state)
    }
}
#endif
