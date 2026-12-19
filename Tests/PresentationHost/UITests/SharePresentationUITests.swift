import Foundation
import XCTest
import StoreKitTest
#if os(iOS)
import UIKit
#endif

#if os(macOS)
/// Review-only native offer captures. The runner owns a local StoreKit session;
/// no paid/free purchase and no live Apple account is used.
final class StoreCommerceCaptureUITests: XCTestCase {
    override func setUpWithError() throws {
        try XCTSkipUnless(ProcessInfo.processInfo.environment["XCODE_SCHEME_NAME"]?.contains("StoreCapture") == true, "Store asset capture is opt-in.")
    }
    @MainActor func testPurchaseOfferCaptures() async throws {
        continueAfterFailure = false
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let configuration = try XCTUnwrap(Bundle(for: Self.self).url(forResource: "commerce-macos", withExtension: "storekit"))
        let session = try SKTestSession(contentsOf: configuration)
        session.resetToDefaultState(); session.clearTransactions(); session.disableDialogs = true
        try await session.setSimulatedError(nil, forAPI: .loadProducts)
        defer { session.clearTransactions() }
        for english in [false, true] {
            let app = XCUIApplication()
            app.launchArguments = ["--store-screenshots", "--store-commerce", "-AppleLanguages", english ? "(en)" : "(zh-Hans)", "-AppleLocale", english ? "en_US" : "zh_CN"]
            app.launchEnvironment["UPIC_LIVE_ICLOUD_TEST"] = "1"
            app.launchEnvironment["UPIC_STORE_CAPTURE_DIR"] = root.appendingPathComponent("Store/2.0.0/in-app-purchases/screenshots/macos/" + (english ? "en-US" : "zh-Hans")).path
            app.launch(); app.activate()
            let purchase = app.buttons["pro.purchase"]
            XCTAssertTrue(purchase.waitForExistence(timeout: 25), app.debugDescription)
            XCTAssertTrue(purchase.label.contains("7.99"))
            XCTAssertTrue(app.buttons["pro.startTrial"].exists)
            app.typeKey("k", modifierFlags: [.command, .option, .control])
            let output = URL(fileURLWithPath: app.launchEnvironment["UPIC_STORE_CAPTURE_DIR"]!).appendingPathComponent("offer.png")
            let saved = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in FileManager.default.fileExists(atPath: output.path) }, object: nil)
            XCTAssertEqual(XCTWaiter.wait(for: [saved], timeout: 5), .completed)
            app.terminate()
        }
    }
}

final class MacStoreScreenshotCaptureUITests: XCTestCase {
    override func setUpWithError() throws {
        try XCTSkipUnless(ProcessInfo.processInfo.environment["XCODE_SCHEME_NAME"]?.contains("StoreCapture") == true, "Store asset capture is opt-in.")
    }
    @MainActor func testNativeStoreScreenshots() throws {
        continueAfterFailure = false
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        for english in [false, true] {
            let app = XCUIApplication()
            let folder = root.appendingPathComponent("Store/2.0.0/captures/macos-native/" + (english ? "en-US" : "zh-Hans"))
            app.launchArguments = ["--store-screenshots", "-AppleLanguages", english ? "(en)" : "(zh-Hans)", "-AppleLocale", english ? "en_US" : "zh_CN"]
            app.launchEnvironment["UPIC_LIVE_ICLOUD_TEST"] = "1"
            app.launchEnvironment["UPIC_STORE_CAPTURE_DIR"] = folder.path
            app.launch(); app.activate()
            defer { app.terminate() }
            XCTAssertTrue(app.staticTexts["upload.job.filename.00000000-0000-0000-0000-000000000201"].waitForExistence(timeout: 25))
            capture("01-upload", folder: folder, app: app)
            app.toolbars.buttons[english ? "History" : "历史"].click()
            let row = app.outlines.descendants(matching: .tableRow).matching(NSPredicate(format: "value CONTAINS %@", english ? "Summer coast" : "夏日海岸")).firstMatch
            XCTAssertTrue(row.waitForExistence(timeout: 10), app.debugDescription)
            capture("02-history", folder: folder, app: app)
            row.click(); app.typeKey(.return, modifierFlags: [])
            XCTAssertTrue(app.images["history.preview.image"].waitForExistence(timeout: 10))
            let loaded = XCTNSPredicateExpectation(predicate: NSPredicate(format: "exists == false"), object: app.descendants(matching: .any)["history.preview.loading"])
            XCTAssertEqual(XCTWaiter.wait(for: [loaded], timeout: 12), .completed)
            XCTAssertFalse(app.buttons["history.preview.retry"].exists)
            capture("03-preview", folder: folder, app: app)
            app.buttons["history.preview.done"].click()
            app.toolbars.buttons[english ? "Destinations" : "上传目标"].click()
            XCTAssertTrue(app.textFields["destination.name"].waitForExistence(timeout: 10))
            capture("04-targets", folder: folder, app: app)
            app.buttons[english ? "Image Processing" : "图片处理"].click()
            app.scrollViews["destination.form"].scroll(byDeltaX: 0, deltaY: -800)
            XCTAssertTrue(app.checkBoxes[english ? "Remove Location and Descriptions" : "移除位置与描述信息"].isHittable, app.debugDescription)
            capture("05-naming", folder: folder, app: app)
            app.toolbars.buttons[english ? "Plugins" : "插件"].click()
            XCTAssertTrue(app.staticTexts[english ? "Installed Plugins" : "已安装插件"].waitForExistence(timeout: 10))
            capture("06-plugins", folder: folder, app: app)
            app.terminate()
        }
    }
    @MainActor private func capture(_ name: String, folder: URL, app: XCUIApplication) {
        let file = folder.appendingPathComponent(name + ".png")
        let previous = (try? file.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast
        app.typeKey("k", modifierFlags: [.command, .option, .control])
        let saved = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
            guard let modified = try? file.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate else { return false }
            return modified > previous
        }, object: nil)
        XCTAssertEqual(XCTWaiter.wait(for: [saved], timeout: 5), .completed)
    }
}
#endif

/// Strict accessibility/layout acceptance through the system's UI-test bridge.
/// The app hosts the production row, but never uploads or copies real data.
final class SharePresentationUITests: XCTestCase {
    #if os(macOS)
    @MainActor func testSingleResultPanelHasOneCopyActionAndFixedFooter() throws {
        let app = XCUIApplication()
        app.launchArguments = ["--share-panel-preview", "-AppleLanguages", "(zh-Hans)", "-AppleLocale", "zh_CN"]
        defer { app.terminate() }
        app.launch(); app.activate()
        let copy = app.buttons["share.copySuccessful"]
        XCTAssertTrue(copy.waitForExistence(timeout: 10))
        let savings = app.descendants(matching: .any)
            .matching(NSPredicate(format: "identifier BEGINSWITH %@", "share.job.savings."))
            .firstMatch
        XCTAssertTrue(savings.waitForExistence(timeout: 5))
        XCTAssertTrue(text(savings).contains("→"))
        XCTAssertTrue(text(savings).contains("(-74%)"))
        XCTAssertTrue(app.windows.firstMatch.frame.contains(savings.frame))
        XCTAssertEqual(app.buttons.matching(identifier: "share.copySuccessful").count, 1)
        XCTAssertTrue(app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@", "share.job.copy.")).allElementsBoundByIndex.isEmpty)
        XCTAssertTrue(app.buttons["share.close"].isHittable)
        XCTAssertTrue(app.buttons["share.shareSuccessful"].isHittable)
        XCTAssertTrue(app.windows.firstMatch.frame.contains(copy.frame))
        copy.click()
        let copied = XCTNSPredicateExpectation(predicate: NSPredicate(format: "label == %@", "已复制"), object: copy)
        XCTAssertEqual(XCTWaiter.wait(for: [copied], timeout: 2), .completed)
        capture("compact-share-result", app)
    }

    @MainActor func testHistoryPanelKeepsFullFilenameURLAndActionsVisible() throws {
        let app = XCUIApplication()
        app.launchArguments = ["--history-panel-preview", "-AppleLanguages", "(zh-Hans)", "-AppleLocale", "zh_CN"]
        defer { app.terminate() }
        app.launch(); app.activate()
        let filename = app.staticTexts["history.detail.filename"]
        XCTAssertTrue(filename.waitForExistence(timeout: 10))
        XCTAssertEqual(text(filename), "截图-5533754F-BEDB-462C-98F7-1A60767EC85A.png")
        XCTAssertGreaterThan(filename.frame.height, 20, "The complete long name must visibly wrap.")
        XCTAssertTrue(app.windows.firstMatch.frame.contains(filename.frame))
        XCTAssertTrue(app.windows.firstMatch.frame.contains(app.staticTexts["history.detail.url"].frame))
        for identifier in ["history.detail.copy", "history.detail.share", "history.detail.done"] {
            XCTAssertTrue(app.buttons[identifier].isHittable, identifier)
        }
        XCTAssertTrue(app.links["history.detail.open"].isHittable)
        capture("history-detail-panel", app)
    }
    #endif

    @MainActor func testLargeTextShareResultsExposeFullNamesAndIndependentActions() throws {
        continueAfterFailure = true
        let app = XCUIApplication()
        app.launchArguments = ["-AppleLanguages", "(zh-Hans)", "-AppleLocale", "zh_CN"]
        defer { app.terminate() }
        app.launch()
        #if os(macOS)
        app.activate()
        XCTAssertTrue(app.windows.firstMatch.waitForExistence(timeout: 10))
        #endif
        let results = app.descendants(matching: .any)["component.results"].firstMatch
        guard require(results.waitForExistence(timeout: 15), "The component review app must open its result list", app) else { return }

        let fixtures = [
            (SharePresentationFixtures.successID, SharePresentationFixtures.successName, "已完成"),
            (SharePresentationFixtures.failureID, SharePresentationFixtures.failureName, SharePresentationFixtures.failureMessage)
        ]
        for (id, filename, statusText) in fixtures {
            let name = app.staticTexts["share.job.filename.\(id.uuidString)"].firstMatch
            guard reveal(name, in: app, results: results) else { return }
            XCTAssertEqual(text(name), filename, "The distinct suffix and extension must remain in the actual accessibility element.")
            XCTAssertGreaterThan(name.frame.height, 65, "A full AX label alone is insufficient: the long filename must visibly wrap.")
            XCTAssertLessThanOrEqual(name.frame.width, 361)
            capture("share-result-name-\(id.uuidString)", app)

            let status = app.staticTexts["share.job.status.\(id.uuidString)"].firstMatch
            guard reveal(status, in: app, results: results) else { return }
            XCTAssertEqual(text(status), statusText)
            capture("share-result-status-\(id.uuidString)", app)

            let copy = app.buttons["share.job.copy.\(id.uuidString)"].firstMatch
            if id == SharePresentationFixtures.successID {
                let savings = app.descendants(matching: .any)["share.job.savings.\(id.uuidString)"].firstMatch
                guard reveal(savings, in: app, results: results) else { return }
                XCTAssertTrue(text(savings).contains("→"), "Compression savings must expose full size transition: \(text(savings))")
                XCTAssertTrue(text(savings).contains("(-74%)"), "Compression savings must expose saved percentage: \(text(savings))")
                XCTAssertLessThanOrEqual(savings.frame.width, 361)
                capture("share-result-savings-\(id.uuidString)", app)
                guard reveal(copy, in: app, results: results, requiresHittable: true) else { return }
                XCTAssertEqual(copy.label, "复制链接")
                #if os(iOS)
                XCTAssertGreaterThanOrEqual(copy.frame.height, 44)
                XCTAssertGreaterThanOrEqual(copy.frame.width, 44)
                #endif
                #if os(macOS)
                copy.click()
                #else
                copy.tap()
                #endif
                // The confirmation resets after two seconds. Read it as soon
                // as the tap completes, before XCTest's first predicate poll.
                let copied = copy.label == "已复制" || copy.wait(for: \.label, toEqual: "已复制", timeout: 2)
                guard require(copied,
                              "The actual component button must acknowledge its successful synthetic action", app) else { return }
                XCTAssertEqual(text(app.staticTexts["component.copyCount"].firstMatch), "合成复制次数：1")
                capture("share-result-synthetic-copy-acknowledgement", app)
            } else {
                let failure = app.descendants(matching: .any)["share.job.failure.\(id.uuidString)"].firstMatch
                guard reveal(failure, in: app, results: results) else { return }
                XCTAssertEqual(text(failure), "上传失败")
                XCTAssertFalse(copy.exists, "A failed result must not offer to copy a nonexistent link.")
                XCTAssertEqual(text(app.staticTexts["component.copyCount"].firstMatch), "合成复制次数：1")
            }
        }
    }

    @MainActor private func text(_ element: XCUIElement) -> String {
        #if os(macOS)
        if !element.label.isEmpty { return element.label }
        if let value = element.value as? String, !value.isEmpty { return value }
        #endif
        return element.label
    }

    @MainActor private func viewport(_ app: XCUIApplication, results: XCUIElement) -> CGRect {
        #if os(macOS)
        // XCUIApplication's macOS frame is not a content viewport. The native
        // window and scroll view provide the actual visible screen bounds.
        var visible = results.frame.intersection(app.windows.firstMatch.frame)
        #else
        var visible = results.frame.intersection(app.frame)
        #endif
        let footer = app.staticTexts["component.copyCount"].firstMatch
        if footer.exists { visible.size.height = max(1, min(visible.maxY, footer.frame.minY) - visible.minY) }
        #if os(iOS)
        let bar = app.navigationBars.firstMatch
        if bar.exists, bar.frame.maxY > visible.minY {
            let bottom = visible.maxY
            visible.origin.y = bar.frame.maxY
            visible.size.height = max(1, bottom - visible.minY)
        }
        #endif
        return visible.insetBy(dx: 1, dy: 4)
    }

    @MainActor private func reveal(_ element: XCUIElement, in app: XCUIApplication, results: XCUIElement,
                                   requiresHittable: Bool = false) -> Bool {
        for _ in 0..<18 {
            let visible = viewport(app, results: results)
            // Native macOS StaticText is readable but need not accept pointer
            // input. Buttons must be hittable; all text must be fully visible.
            #if os(macOS)
            let acceptsInput = !requiresHittable || element.isHittable
            #else
            let acceptsInput = element.isHittable
            #endif
            if element.exists, acceptsInput, !element.frame.isEmpty, visible.contains(element.frame) { return true }
            let needed: CGFloat
            if !element.exists { needed = visible.height * 0.4 }
            else if element.frame.maxY > visible.maxY { needed = element.frame.maxY - visible.maxY + 16 }
            else { needed = element.frame.minY - visible.minY - 16 }
            let distance = min(max(abs(needed), 8), visible.height * 0.4)
            #if os(macOS)
            let scroll = app.scrollViews.firstMatch
            guard require(scroll.exists, "The component host must expose its native scroll view", app) else { return false }
            scroll.scroll(byDeltaX: 0, deltaY: needed > 0 ? -distance : distance)
            #else
            let start = CGPoint(x: visible.midX, y: needed > 0 ? visible.maxY - 20 : visible.minY + 20)
            let end = CGPoint(x: start.x, y: start.y + (needed > 0 ? -distance : distance))
            let origin = app.coordinate(withNormalizedOffset: .zero)
            origin.withOffset(CGVector(dx: start.x - app.frame.minX, dy: start.y - app.frame.minY))
                .press(forDuration: 0.1, thenDragTo: origin.withOffset(CGVector(dx: end.x - app.frame.minX, dy: end.y - app.frame.minY)),
                       withVelocity: .slow, thenHoldForDuration: 0.2)
            #endif
        }
        return require(false, "The complete element must be visible and hittable inside the results viewport: \(element.identifier)", app)
    }

    @MainActor private func require(_ condition: Bool, _ message: String, _ app: XCUIApplication) -> Bool {
        guard condition else { capture("share-result-failure", app); XCTFail(message); return false }
        return true
    }

    @MainActor private func capture(_ name: String, _ app: XCUIApplication) {
        let screenshot = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        screenshot.name = name; screenshot.lifetime = .keepAlways; add(screenshot)
        let tree = XCTAttachment(string: app.debugDescription)
        tree.name = name + " AX"; tree.lifetime = .keepAlways; add(tree)
    }
}

/// The actual upload/history pages, with inert records in a UUID-scoped library.
final class ActivityPagePolishUITests: XCTestCase {
    override func setUpWithError() throws { continueAfterFailure = false }

    @MainActor func testBatchHistoryDeletionRequiresConfirmation() {
        let app = XCUIApplication()
        defer { app.terminate() }
        launch(app, page: "history-list", english: false, large: false, minimum: true)
        let toggle = app.buttons["history.multiSelectToggle"].firstMatch
        XCTAssertTrue(toggle.waitForExistence(timeout: 5))
        activate(toggle)
        let selectAll = app.buttons["history.batch.selectAll"].firstMatch
        let clear = app.buttons["history.batch.clear"].firstMatch
        let delete = app.buttons["history.batch.delete"].firstMatch
        XCTAssertTrue(delete.waitForExistence(timeout: 5))
        XCTAssertFalse(delete.isEnabled)
        activate(selectAll)
        XCTAssertTrue(delete.wait(for: \.isEnabled, toEqual: true, timeout: 3), app.debugDescription)
        #if os(macOS)
        // AppKit can report an enabled SwiftUI button as non-hittable.
        // Check visibility here and exercise its actual click below.
        XCTAssertTrue(app.windows.firstMatch.frame.contains(delete.frame), app.debugDescription)
        #else
        XCTAssertTrue(delete.wait(for: \.isHittable, toEqual: true, timeout: 3), app.debugDescription)
        #endif
        activate(clear)
        XCTAssertFalse(delete.isEnabled)
        activate(selectAll)
        activate(delete)
        let title = app.staticTexts["删除所选的 3 条历史记录？"].firstMatch
        XCTAssertTrue(title.waitForExistence(timeout: 5), app.debugDescription)
        XCTAssertFalse(app.buttons["同时删除远端文件"].exists)
        #if os(macOS)
        // The application-level button query also returns Touch Bar proxies.
        let confirmationButtons = app.windows.buttons
        #else
        let confirmationButtons = app.buttons
        #endif
        activate(confirmationButtons["取消"].firstMatch)
        XCTAssertTrue(title.waitForNonExistence(timeout: 5))
        XCTAssertTrue(delete.isEnabled)
        #if os(macOS)
        app.typeKey(.delete, modifierFlags: [])
        #else
        activate(delete)
        #endif
        XCTAssertTrue(title.waitForExistence(timeout: 5), app.debugDescription)
        activate(confirmationButtons["删除 3 条记录"].firstMatch)
        XCTAssertTrue(app.staticTexts["还没有上传记录"].firstMatch.waitForExistence(timeout: 5), app.debugDescription)
        XCTAssertFalse(delete.exists)
    }

    #if os(macOS)
    @MainActor func testMacErrorsStayBelowIdentityAtBothWindowSizes() throws {
        let app = XCUIApplication()
        defer { app.terminate() }
        let ids = ["00000000-0000-0000-0000-000000000201", "00000000-0000-0000-0000-000000000202"]
        for minimum in [false, true] {
            for english in [false, true] {
                let suffix = (english ? "-en" : "-zh") + (minimum ? "-minimum" : "-normal")
                let measurementsURL = URL(fileURLWithPath: "/private/tmp", isDirectory: true)
                    .appendingPathComponent("upic-error-layout-window-\(UUID().uuidString).json")
                defer { try? FileManager.default.removeItem(at: measurementsURL) }
                launch(app, page: "upload-failures", english: english, large: false, minimum: minimum,
                       geometryPath: measurementsURL.path)
                let measurements = try Data(contentsOf: measurementsURL)
                let attachment = XCTAttachment(data: measurements, uniformTypeIdentifier: "public.json")
                attachment.name = "errors" + suffix + " native-window-geometry"; attachment.lifetime = .keepAlways; add(attachment)
                let dimensions = try XCTUnwrap(JSONSerialization.jsonObject(with: measurements) as? [String: [String: Double]])
                XCTAssertEqual(try XCTUnwrap(dimensions["contentLayoutRect"]?["width"]), minimum ? 720 : 760, accuracy: 1)
                XCTAssertEqual(try XCTUnwrap(dimensions["contentLayoutRect"]?["height"]), minimum ? 432 : 480, accuracy: 1)
                for id in ids {
                    let disclosure = app.disclosureTriangles["upload.job.errorDisclosure." + id]
                    showMac(disclosure, in: app)
                    let row = app.descendants(matching: .any)["upload.job." + id].firstMatch
                    let filename = app.staticTexts["upload.job.filename." + id]
                    let retry = app.buttons["upload.job.retry." + id]
                    let retryOffset = retry.frame.midY - filename.frame.minY
                    XCTAssertEqual(String(describing: disclosure.value ?? ""), "0")
                    disclosure.click()
                    let error = app.descendants(matching: .any)["upload.job.error." + id].firstMatch
                    showMac(error, in: app)
                    XCTAssertEqual(String(describing: disclosure.value ?? ""), "1")
                    XCTAssertTrue(String(describing: error.value ?? error.label).contains("access permissions"))
                    waitForIdentityOffset(retry, filename: filename, offset: retryOffset)
                    XCTAssertEqual(retry.frame.midY - filename.frame.minY, retryOffset, accuracy: 1)
                    assertDefaultIdentity(row, filename: filename, action: retry, details: disclosure)
                    XCTAssertGreaterThan(error.frame.width, row.frame.width * 0.75)
                    XCTAssertTrue(row.staticTexts["upload.retry.configurationNotice"].exists)
                    geometry("expanded-filename-" + id.suffix(3) + suffix, filename)
                    geometry("expanded-retry-" + id.suffix(3) + suffix, retry)
                    geometry("expanded-error-" + id.suffix(3) + suffix, error)
                    capture("failure-expanded-" + id.suffix(3) + suffix, app)
                }
                let first = app.disclosureTriangles["upload.job.errorDisclosure." + ids[0]]
                showMac(first, in: app)
                first.click()
                let second = app.disclosureTriangles["upload.job.errorDisclosure." + ids[1]]
                XCTAssertEqual(String(describing: first.value ?? ""), "0")
                XCTAssertEqual(String(describing: second.value ?? ""), "1")
                let retry = app.buttons["upload.job.retry." + ids[1]]
                showMac(retry, in: app)
                retry.click()
                let sheet = app.sheets.firstMatch
                XCTAssertTrue(sheet.waitForExistence(timeout: 5))
                let cancel = sheet.buttons[english ? "Cancel" : "取消"].firstMatch
                XCTAssertTrue(cancel.waitForExistence(timeout: 5))
                capture("retry-confirmation" + suffix, app)
                cancel.click()
                let dismissed = XCTNSPredicateExpectation(predicate: NSPredicate(format: "exists == false"), object: sheet)
                XCTAssertEqual(XCTWaiter.wait(for: [dismissed], timeout: 3), .completed)
                XCTAssertTrue(retry.waitForExistence(timeout: 5))
                XCTAssertTrue(retry.isHittable)
                XCTAssertEqual(String(describing: second.value ?? ""), "1")
                XCTAssertTrue(app.descendants(matching: .any)["upload.job." + ids[1]].firstMatch
                    .staticTexts[english ? "Upload Failed" : "上传失败"].exists)
                app.terminate()

                launch(app, page: "upload-feedback", english: english, large: false, minimum: minimum)
                for id in [ids[1], "00000000-0000-0000-0000-000000000203"] {
                    let disclosure = app.disclosureTriangles["upload.job.errorDisclosure." + id]
                    showMac(disclosure, in: app)
                    XCTAssertEqual(disclosure.label, english ? "Details" : "详情")
                    disclosure.click()
                    let error = app.descendants(matching: .any)["upload.job.error." + id].firstMatch
                    showMac(error, in: app)
                    XCTAssertEqual(String(describing: error.value ?? error.label), id.hasSuffix("202")
                        ? (english ? "This upload stopped. If the data reached your storage service, the remote file may still exist." : "已停止此任务。若数据已经送达存储服务，远端文件可能仍然存在。")
                        : (english ? "This file may already be uploaded. Upload again?" : "远端可能已经有这个文件。确认重新上传？"))
                    capture("terminal-explanation-" + id.suffix(3) + suffix, app)
                }
                let completed = app.descendants(matching: .any)["upload.job.00000000-0000-0000-0000-000000000204"].firstMatch
                let copy = completed.buttons[english ? "Copy Link" : "复制链接"].firstMatch
                showMac(copy, in: app)
                XCTAssertTrue(copy.isHittable)
                capture("completed-copy-action" + suffix, app)
                app.terminate()
            }
        }
    }

    @MainActor private func showMac(_ element: XCUIElement, in app: XCUIApplication) {
        for _ in 0..<20 {
            let visible = app.scrollViews.firstMatch.frame.intersection(app.windows.firstMatch.frame).insetBy(dx: 1, dy: 2)
            if element.exists, element.isHittable, visible.contains(element.frame) { return }
            let downward = !element.exists || element.frame.maxY > visible.maxY
            app.scrollViews.firstMatch.scroll(byDeltaX: 0, deltaY: downward ? -60 : 60)
        }
        capture("mac-error-layout-visibility-failure", app)
        XCTFail("The complete error text or control must be visible inside the task scroll area.")
    }

    @MainActor func testMacActivityPagesAtNormalAndMinimumSize() throws {
        let app = XCUIApplication()
        defer { app.terminate() }
        for minimum in [false, true] {
            for page in ["upload-empty", "upload-ready", "upload-active", "upload-feedback", "history-empty", "history-list"] {
                let suffix = minimum ? "-en-minimum" : "-zh-normal"
                let measurementsURL = URL(fileURLWithPath: "/private/tmp", isDirectory: true)
                    .appendingPathComponent("upic-activity-window-\(UUID().uuidString).json")
                defer { try? FileManager.default.removeItem(at: measurementsURL) }
                launch(app, page: page, english: minimum, large: false, minimum: minimum,
                       geometryPath: measurementsURL.path)
                XCTAssertEqual(app.windows.firstMatch.frame.width, minimum ? 720 : 760, accuracy: 1)
                let measurements = try Data(contentsOf: measurementsURL)
                let attachment = XCTAttachment(data: measurements, uniformTypeIdentifier: "public.json")
                attachment.name = page + suffix + " native-window-geometry"; attachment.lifetime = .keepAlways; add(attachment)
                let dimensions = try XCTUnwrap(JSONSerialization.jsonObject(with: measurements) as? [String: [String: Double]])
                XCTAssertEqual(try XCTUnwrap(dimensions["contentViewBounds"]?["width"]), minimum ? 720 : 760, accuracy: 1)
                XCTAssertEqual(try XCTUnwrap(dimensions["contentLayoutRect"]?["width"]), minimum ? 720 : 760, accuracy: 1)
                XCTAssertEqual(try XCTUnwrap(dimensions["contentLayoutRect"]?["height"]), minimum ? 432 : 480, accuracy: 1)
                XCTAssertGreaterThan(try XCTUnwrap(dimensions["windowFrame"]?["height"]), minimum ? 432 : 480)
                capture(page + suffix, app)
                if page == "upload-active" {
                    geometry("mac-task-cancel" + (minimum ? "-en-minimum" : "-zh-normal"),
                             app.buttons["upload.job.cancel.00000000-0000-0000-0000-000000000201"])
                }
                if page == "upload-feedback" {
                    let disclosure = app.disclosureTriangles["upload.job.errorDisclosure.00000000-0000-0000-0000-000000000201"]
                    XCTAssertTrue(disclosure.isHittable)
                    geometry("mac-error-disclosure" + (minimum ? "-en-minimum" : "-zh-normal"), disclosure)
                    XCTAssertEqual(String(describing: disclosure.value ?? ""), "0")
                    activate(disclosure)
                    let error = app.descendants(matching: .any)["upload.job.error.00000000-0000-0000-0000-000000000201"].firstMatch
                    XCTAssertTrue(error.waitForExistence(timeout: 3))
                    XCTAssertEqual(String(describing: disclosure.value ?? ""), "1")
                    XCTAssertTrue(String(describing: error.value ?? error.label).contains("access permissions"))
                    capture(page + (minimum ? "-expanded-en-minimum" : "-expanded-zh-normal"), app)
                }
                app.terminate()
            }
        }
    }
    #endif

    #if os(iOS)
    @MainActor func testRecordAdaptiveDefaultPages() throws {
        try recordAdaptiveDefaultPages(landscapes: [false, true])
    }
    @MainActor func testRecordAdaptiveLandscapePages() throws {
        try recordAdaptiveDefaultPages(landscapes: [true])
    }
    @MainActor func testAdaptiveTaskAndHistoryInteractions() throws {
        try adaptiveTaskAndHistoryInteractions(historyOnlyInPortrait: false)
    }
    @MainActor func testAdaptiveHistoryAndLandscapeInteractions() throws {
        try adaptiveTaskAndHistoryInteractions(historyOnlyInPortrait: true)
    }
    @MainActor func testAdaptiveRemainingPhoneInteractions() throws {
        try adaptiveTaskAndHistoryInteractions(historyOnlyInPortrait: false, largeOnly: true)
    }
    @MainActor func testAdaptiveLargeTextRetryCancelAndHistory() throws {
        let app = XCUIApplication()
        defer { app.terminate(); XCUIDevice.shared.orientation = .portrait }
        XCUIDevice.shared.orientation = .landscapeLeft
        let suffix = "-en-AX3-landscape"
        let firstID = "00000000-0000-0000-0000-000000000201"
        let secondID = "00000000-0000-0000-0000-000000000202"
        launch(app, page: "upload-failures", english: true, large: true, adaptive: true)
        assertOrientation(app, landscape: true)
        let retry = app.buttons["upload.job.retry." + secondID]
        showAdaptive(retry, in: app)
        retry.tap()
        let alert = app.alerts["Retry Upload"]
        XCTAssertTrue(alert.waitForExistence(timeout: 5))
        capture("adaptive-retry-alert-before-scroll" + suffix, app)
        revealAdaptiveCancel(in: alert, english: true, app: app)
        alert.buttons["Cancel"].tap()
        XCTAssertFalse(alert.exists)
        XCTAssertTrue(retry.exists)
        capture("adaptive-retry-cancelled" + suffix, app)
        app.terminate()

        launch(app, page: "upload-active", english: true, large: true, adaptive: true)
        assertOrientation(app, landscape: true)
        let cancel = app.buttons["upload.job.cancel." + firstID]
        showAdaptive(cancel, in: app)
        XCTAssertGreaterThanOrEqual(cancel.frame.height + 0.000001, 44)
        XCTAssertGreaterThanOrEqual(cancel.frame.width + 0.000001, 44)
        capture("adaptive-active" + suffix, app)
        cancel.tap()
        XCTAssertTrue(app.staticTexts["Cancelled"].firstMatch.waitForExistence(timeout: 5))
        XCTAssertFalse(cancel.exists)
        showAdaptive(app.buttons["upload.job.cancel." + secondID], in: app)
        capture("adaptive-task-cancelled" + suffix, app)
        app.terminate()

        verifyAdaptiveLargeTextHistory(app, suffix: suffix)
    }
    @MainActor func testAdaptiveLargeTextHistory() {
        let app = XCUIApplication()
        defer { app.terminate(); XCUIDevice.shared.orientation = .portrait }
        XCUIDevice.shared.orientation = .landscapeLeft
        verifyAdaptiveLargeTextHistory(app, suffix: "-en-AX3-landscape")
    }
    @MainActor private func verifyAdaptiveLargeTextHistory(_ app: XCUIApplication, suffix: String) {
        launch(app, page: "history-list", english: true, large: true, adaptive: true)
        assertOrientation(app, landscape: true)
        let recordID = "00000000-0000-0000-0000-000000000101"
        let filename = app.staticTexts["history.filename." + recordID]
        showAdaptive(filename, in: app)
        XCTAssertEqual(filename.label, "设计稿_首页视觉方案与长文件名检查.pdf")
        capture("adaptive-history-list" + suffix, app)
        let details = app.buttons["history.details." + recordID]
        showAdaptive(details, in: app)
        details.tap()
        let detailName = app.staticTexts["history.detail.filename"]
        XCTAssertTrue(detailName.waitForExistence(timeout: 5))
        showAdaptive(detailName, in: app)
        XCTAssertEqual(detailName.label, "设计稿_首页视觉方案与长文件名检查.pdf")
        capture("adaptive-history-detail" + suffix, app)
        let copy = app.buttons["history.detail.copy"]
        showAdaptive(copy, in: app)
        XCTAssertGreaterThanOrEqual(copy.frame.height + 0.000001, 44)
        XCTAssertFalse(app.links["history.detail.open"].exists)
        copy.tap()
        let copied = XCTNSPredicateExpectation(predicate: NSPredicate(format: "label == %@", "Copied"), object: copy)
        XCTAssertEqual(XCTWaiter.wait(for: [copied], timeout: 2), .completed)
        capture("adaptive-history-copied" + suffix, app)
        app.buttons["history.detail.done"].tap()
        XCTAssertFalse(detailName.exists)
        XCTAssertTrue(filename.exists)
    }
    @MainActor private func revealAdaptiveCancel(in alert: XCUIElement, english: Bool, app: XCUIApplication) {
        let cancel = alert.buttons[english ? "Cancel" : "取消"]
        for _ in 0..<12 {
            if cancel.exists, alert.frame.intersection(app.frame).insetBy(dx: 2, dy: 2).contains(cancel.frame), cancel.isHittable {
                capture("adaptive-retry-alert-cancel-visible", app)
                return
            }
            alert.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.85)).press(forDuration: 0.1,
                thenDragTo: alert.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.55)),
                withVelocity: .slow, thenHoldForDuration: 0.2)
        }
        capture("adaptive-retry-alert-cancel-failure", app)
        XCTFail("The native confirmation must expose its cancel action through scrolling.")
    }
    @MainActor private func adaptiveTaskAndHistoryInteractions(historyOnlyInPortrait: Bool, largeOnly: Bool = false) throws {
        let app = XCUIApplication()
        defer { app.terminate(); XCUIDevice.shared.orientation = .portrait }
        let variants: [(landscape: Bool, english: Bool, large: Bool)] = UIDevice.current.userInterfaceIdiom == .pad
            ? [(false, false, true), (true, true, true)]
            : [(true, true, false), (true, true, true)]
        let ids = ["00000000-0000-0000-0000-000000000201", "00000000-0000-0000-0000-000000000202"]
        let names = ["设计素材_首页长文件名和错误反馈检查.pdf", "Product presentation draft and final layout review.pdf"]
        for variant in variants {
            if largeOnly && !variant.large { continue }
            XCUIDevice.shared.orientation = variant.landscape ? .landscapeLeft : .portrait
            let suffix = (variant.english ? "-en" : "-zh") + (variant.large ? "-AX3" : "-default")
                + (variant.landscape ? "-landscape" : "-portrait")
            if !historyOnlyInPortrait || variant.landscape {
                launch(app, page: "upload-failures", english: variant.english, large: variant.large, adaptive: true)
                assertOrientation(app, landscape: variant.landscape)
                geometry("adaptive" + suffix + " viewport", app)
                for (index, id) in ids.enumerated() {
                    let filename = app.staticTexts["upload.job.filename." + id]
                    showAdaptive(filename, in: app)
                    XCTAssertEqual(filename.label, names[index])
                    if variant.large { XCTAssertGreaterThan(filename.frame.height, 35) }
                    let disclosure = app.buttons["upload.job.errorDisclosure." + id]
                    showAdaptive(disclosure, in: app)
                    XCTAssertGreaterThanOrEqual(disclosure.frame.height + 0.000001, 44)
                    XCTAssertEqual(disclosure.value as? String, variant.english ? "Collapsed" : "已折叠")
                    disclosure.tap()
                    let error = app.staticTexts["upload.job.error." + id]
                    XCTAssertTrue(error.waitForExistence(timeout: 3))
                    XCTAssertEqual(error.label, "UI fixture: check the upload target's access permissions before retrying. 本机测试：请检查上传目标的访问权限后再重试。")
                    // A long paragraph may exceed a phone's landscape viewport.
                    // Verify its beginning and end through native scrolling.
                    showAdaptive(error, in: app, top: true)
                    capture("adaptive-error-" + id.suffix(3) + "-begin" + suffix, app)
                    showAdaptive(error, in: app, top: false)
                    capture("adaptive-error-" + id.suffix(3) + "-end" + suffix, app)
                    let retry = app.buttons["upload.job.retry." + id]
                    showAdaptive(retry, in: app)
                    XCTAssertGreaterThanOrEqual(retry.frame.height + 0.000001, 44)
                    XCTAssertGreaterThanOrEqual(retry.frame.width + 0.000001, 44)
                    if !variant.large {
                        let row = app.descendants(matching: .any)["upload.job." + id].firstMatch
                        assertDefaultIdentity(row, filename: filename, action: retry, details: disclosure)
                    }
                }
                let first = app.buttons["upload.job.errorDisclosure." + ids[0]]
                showAdaptive(first, in: app)
                first.tap()
                XCTAssertEqual(first.value as? String, variant.english ? "Collapsed" : "已折叠")
                let second = app.buttons["upload.job.errorDisclosure." + ids[1]]
                XCTAssertEqual(second.value as? String, variant.english ? "Expanded" : "已展开")
                let retry = app.buttons["upload.job.retry." + ids[1]]
                showAdaptive(retry, in: app)
                retry.tap()
                let alert = app.alerts[variant.english ? "Retry Upload" : "重试上传"]
                XCTAssertTrue(alert.waitForExistence(timeout: 5))
                revealAdaptiveCancel(in: alert, english: variant.english, app: app)
                alert.buttons[variant.english ? "Cancel" : "取消"].tap()
                XCTAssertFalse(alert.exists)
                XCTAssertTrue(retry.exists)
                capture("adaptive-retry-cancelled" + suffix, app)
                app.terminate()

                launch(app, page: "upload-active", english: variant.english, large: variant.large, adaptive: true)
                assertOrientation(app, landscape: variant.landscape)
                let cancel = app.buttons["upload.job.cancel." + ids[0]]
                showAdaptive(cancel, in: app)
                XCTAssertGreaterThanOrEqual(cancel.frame.height + 0.000001, 44)
                XCTAssertGreaterThanOrEqual(cancel.frame.width + 0.000001, 44)
                capture("adaptive-active" + suffix, app)
                cancel.tap()
                XCTAssertTrue(app.staticTexts[variant.english ? "Cancelled" : "已取消"].firstMatch.waitForExistence(timeout: 5))
                XCTAssertFalse(cancel.exists)
                let otherCancel = app.buttons["upload.job.cancel." + ids[1]]
                showAdaptive(otherCancel, in: app)
                capture("adaptive-task-cancelled" + suffix, app)
                app.terminate()
            }

            launch(app, page: "history-list", english: variant.english, large: variant.large, adaptive: true)
            assertOrientation(app, landscape: variant.landscape)
            let recordID = "00000000-0000-0000-0000-000000000101"
            let filename = app.staticTexts["history.filename." + recordID]
            showAdaptive(filename, in: app)
            XCTAssertEqual(filename.label, "设计稿_首页视觉方案与长文件名检查.pdf")
            capture("adaptive-history-list" + suffix, app)
            let details = app.buttons["history.details." + recordID]
            showAdaptive(details, in: app)
            details.tap()
            let detailName = app.staticTexts["history.detail.filename"]
            XCTAssertTrue(detailName.waitForExistence(timeout: 5))
            showAdaptive(detailName, in: app)
            XCTAssertEqual(detailName.label, "设计稿_首页视觉方案与长文件名检查.pdf")
            capture("adaptive-history-detail" + suffix, app)
            let copy = app.buttons["history.detail.copy"]
            showAdaptive(copy, in: app)
            XCTAssertGreaterThanOrEqual(copy.frame.height + 0.000001, 44)
            XCTAssertFalse(app.links["history.detail.open"].exists)
            copy.tap()
            let copied = XCTNSPredicateExpectation(predicate: NSPredicate(format: "label == %@", variant.english ? "Copied" : "已复制"), object: copy)
            XCTAssertEqual(XCTWaiter.wait(for: [copied], timeout: 2), .completed)
            capture("adaptive-history-copied" + suffix, app)
            let done = app.buttons["history.detail.done"]
            XCTAssertTrue(done.isHittable)
            done.tap()
            XCTAssertFalse(detailName.exists)
            XCTAssertTrue(filename.exists)
            app.terminate()
        }
    }

    @MainActor private func assertOrientation(_ app: XCUIApplication, landscape: Bool) {
        let rotated = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
            landscape ? app.frame.width > app.frame.height : app.frame.height > app.frame.width
        }, object: app)
        XCTAssertEqual(XCTWaiter.wait(for: [rotated], timeout: 5), .completed,
                       "The native app must have the requested orientation.")
    }
    @MainActor private func recordAdaptiveDefaultPages(landscapes: [Bool]) throws {
        let app = XCUIApplication()
        defer { app.terminate(); XCUIDevice.shared.orientation = .portrait }
        for landscape in landscapes {
            XCUIDevice.shared.orientation = landscape ? .landscapeLeft : .portrait
            for page in ["upload-active", "upload-feedback", "history-list", "history-empty"] {
                launch(app, page: page, english: landscape, large: false, adaptive: true)
                let rotated = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
                    landscape ? app.frame.width > app.frame.height : app.frame.height > app.frame.width
                }, object: app)
                XCTAssertEqual(XCTWaiter.wait(for: [rotated], timeout: 5), .completed,
                               "Record the actual viewport; an orientation request alone is insufficient.")
                let suffix = (landscape ? "-en-landscape" : "-zh-portrait")
                geometry(page + suffix + " viewport", app)
                capture(page + suffix, app)
                if page == "upload-feedback" {
                    let disclosure = app.buttons["upload.job.errorDisclosure.00000000-0000-0000-0000-000000000201"]
                    showAdaptive(disclosure, in: app)
                    disclosure.tap()
                    let error = app.staticTexts["upload.job.error.00000000-0000-0000-0000-000000000201"]
                    showAdaptive(error, in: app)
                    XCTAssertTrue(error.label.contains("access permissions"))
                    capture(page + "-expanded" + suffix, app)
                }
                app.terminate()
            }
        }
    }

    @MainActor private func adaptiveScroll(_ app: XCUIApplication, identifier: String) -> XCUIElement {
        let collections = app.collectionViews.allElementsBoundByIndex + app.scrollViews.allElementsBoundByIndex
        let detailNavigation = app.navigationBars.matching(NSPredicate(format: "identifier IN %@", ["文件详情", "File Details"])).firstMatch
        if detailNavigation.exists {
            let closestWidth = collections.map { abs($0.frame.width - detailNavigation.frame.width) }.min() ?? 0
            if let form = collections.last(where: {
                abs($0.frame.width - detailNavigation.frame.width) <= closestWidth + 1
            }) { return form }
        }
        // A sidebarAdaptable TabView contributes its own CollectionView.
        // Select the known upload list rather than relying on a descendant
        // query, which can resolve outside the indexed sidebar element.
        let upload = app.collectionViews["upload.page"]
        if identifier.hasPrefix("upload."), upload.exists { return upload }
        return collections.max(by: { $0.frame.width < $1.frame.width }) ?? app.collectionViews.firstMatch
    }
    @MainActor private func adaptiveViewport(_ app: XCUIApplication, identifier: String) -> CGRect {
        let scroll = adaptiveScroll(app, identifier: identifier)
        var frame = scroll.frame.intersection(app.frame).insetBy(dx: 1, dy: 4)
        let bars = app.navigationBars.allElementsBoundByIndex
        let closestWidth = bars.map { abs($0.frame.width - scroll.frame.width) }.min() ?? 0
        let detailNavigation = app.navigationBars.matching(NSPredicate(format: "identifier IN %@", ["文件详情", "File Details"])).firstMatch
        let navigation = detailNavigation.exists ? detailNavigation
            : bars.last { abs($0.frame.width - scroll.frame.width) <= closestWidth + 1 }
        if let navigation, navigation.frame.maxY > frame.minY, navigation.frame.maxY < frame.maxY {
            let bottom = frame.maxY
            frame.origin.y = navigation.frame.maxY + 4
            frame.size.height = bottom - frame.minY
        }
        let tabs = app.tabBars.firstMatch
        if !detailNavigation.exists, tabs.exists, tabs.frame.minY > frame.midY, tabs.frame.minY < frame.maxY {
            frame.size.height = tabs.frame.minY - 4 - frame.minY
        }
        return frame
    }

    @MainActor private func showAdaptive(_ element: XCUIElement, in app: XCUIApplication, top: Bool? = nil) {
        let identifier = element.exists ? element.identifier : ""
        for _ in 0..<30 {
            let visible = adaptiveViewport(app, identifier: identifier)
            var target = element.exists ? element.frame : .zero
            if let top, element.exists {
                let line = min(target.height, 20)
                if !top { target.origin.y = target.maxY - line }
                target.size.height = line
            }
            if element.exists, visible.contains(target), element.isHittable { return }
            let needed: CGFloat
            if !element.exists { needed = visible.height * 0.35 }
            else if target.maxY > visible.maxY { needed = target.maxY - visible.maxY + 12 }
            else { needed = target.minY - visible.minY - 12 }
            // Shorter drags can stay below native scroll recognition and leave
            // a half-point of the action outside the measured viewport.
            let distance = min(max(abs(needed), 24), visible.height * 0.4)
            // History's floating tab overlay extends above its AX frame.
            // Start its drags in the content center; retain the established
            // upload gesture, which must also reveal initially unloaded rows.
            // Neither path touches iPadOS's bottom-right resize handle.
            let startY = identifier.hasPrefix("history.") ? visible.midY
                : (needed > 0 ? visible.maxY - 30 : visible.minY + 30)
            let start = CGPoint(x: visible.midX, y: startY)
            let origin = app.coordinate(withNormalizedOffset: .zero)
            origin.withOffset(CGVector(dx: start.x - app.frame.minX, dy: start.y - app.frame.minY)).press(forDuration: 0.1,
                thenDragTo: origin.withOffset(CGVector(dx: start.x - app.frame.minX, dy: start.y - app.frame.minY + (needed > 0 ? -distance : distance))),
                withVelocity: .slow, thenHoldForDuration: 0.2)
        }
        capture("adaptive-visibility-failure", app)
        XCTFail("The complete text or control must be readable inside the current native viewport.")
    }

    @MainActor func testPreparationAndTaskCancellationAtDefaultAndLargeText() throws {
        let app = XCUIApplication()
        defer { app.terminate() }
        for (english, large) in [(false, false), (true, false), (false, true), (true, true)] {
            let suffix = (english ? "-en" : "-zh") + (large ? "-AX3" : "-default")
            launch(app, page: "upload-empty", english: english, large: large)
            let add = app.buttons[english ? "Add Destination" : "添加上传目标"].firstMatch
            XCTAssertTrue(add.isHittable)
            XCTAssertGreaterThanOrEqual(add.frame.height, 44)
            capture("empty-upload" + suffix, app)
            app.terminate()

            launch(app, page: "upload-preparing", english: english, large: large)
            let status = app.staticTexts["upload.dropPreparation.status"]
            let cancel = app.buttons["upload.dropPreparation.cancel"]
            XCTAssertTrue(status.waitForExistence(timeout: 5))
            XCTAssertEqual(status.label, english ? "Receiving files 0/1" : "正在接收文件 0/1")
            XCTAssertTrue(viewport(app).contains(status.frame), "Preparation must be visible before scrolling past disabled sources.")
            XCTAssertTrue(viewport(app).contains(cancel.frame))
            XCTAssertTrue(cancel.isHittable)
            XCTAssertGreaterThanOrEqual(cancel.frame.width, 44)
            XCTAssertGreaterThanOrEqual(cancel.frame.height, 44)
            capture("preparation-visible" + suffix, app)
            cancel.tap()
            let photos = app.buttons[english ? "Choose Photos" : "选择照片"].firstMatch
            let restored = XCTNSPredicateExpectation(predicate: NSPredicate(format: "enabled == true"), object: photos)
            XCTAssertEqual(XCTWaiter.wait(for: [restored], timeout: 5), .completed)
            XCTAssertFalse(status.exists)
            capture("preparation-cancelled" + suffix, app)
            app.terminate()

            launch(app, page: "upload-active", english: english, large: large)
            let first = app.buttons["upload.job.cancel.00000000-0000-0000-0000-000000000201"]
            show(first, in: app)
            XCTAssertGreaterThanOrEqual(first.frame.width, 44)
            XCTAssertGreaterThanOrEqual(first.frame.height, 44)
            if large { first.tap() }
            else {
                // The old glyph was only 20 pt high. This point lies outside
                // that glyph, inside the new 44 pt label's upper edge.
                first.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.1)).tap()
            }
            let cancelled = app.staticTexts[english ? "Cancelled" : "已取消"].firstMatch
            XCTAssertTrue(cancelled.waitForExistence(timeout: 5))
            XCTAssertFalse(first.exists)
            XCTAssertTrue(app.buttons["upload.job.cancel.00000000-0000-0000-0000-000000000202"].exists,
                          "Cancelling one task must leave the other queued task active.")
            capture("task-cancelled" + suffix, app)
            app.terminate()
        }
    }

    @MainActor func testFailureDisclosuresAreIndependentAndRetryCanBeCancelled() throws {
        let app = XCUIApplication()
        defer { app.terminate() }
        for (english, large) in [(false, false), (true, false), (false, true), (true, true)] {
            let suffix = (english ? "-en" : "-zh") + (large ? "-AX3" : "-default")
            launch(app, page: "upload-failures", english: english, large: large)
            let ids = ["00000000-0000-0000-0000-000000000201", "00000000-0000-0000-0000-000000000202"]
            for id in ids {
                let disclosure = app.buttons["upload.job.errorDisclosure." + id]
                show(disclosure, in: app)
                let row = app.descendants(matching: .any)["upload.job." + id].firstMatch
                let filename = app.staticTexts["upload.job.filename." + id]
                let retry = app.buttons["upload.job.retry." + id]
                let retryOffset = retry.frame.midY - filename.frame.minY
                XCTAssertEqual(disclosure.label, english ? "Error Details" : "错误详情")
                XCTAssertEqual(disclosure.value as? String, english ? "Collapsed" : "已折叠")
                // AX subtraction can report 44 as 43.999999999999886.
                XCTAssertGreaterThanOrEqual(disclosure.frame.height + 0.000001, 44)
                disclosure.tap()
                let error = app.staticTexts["upload.job.error." + id]
                show(error, in: app)
                XCTAssertTrue(error.label.contains("本机测试：请检查上传目标的访问权限后再重试。"))
                if !large {
                    waitForIdentityOffset(retry, filename: filename, offset: retryOffset)
                    XCTAssertEqual(retry.frame.midY - filename.frame.minY, retryOffset, accuracy: 1,
                                   "Expanding details must keep the action aligned with the file identity.")
                    assertDefaultIdentity(row, filename: filename, action: retry, details: disclosure)
                    XCTAssertGreaterThan(error.frame.width, row.frame.width * 0.75,
                                         "The long paragraph must use the space beneath the action column.")
                    geometry("expanded-row-" + id.suffix(3) + suffix, row)
                    geometry("expanded-filename-" + id.suffix(3) + suffix, filename)
                    geometry("expanded-retry-" + id.suffix(3) + suffix, retry)
                    geometry("expanded-error-" + id.suffix(3) + suffix, error)
                }
                XCTAssertTrue(row.staticTexts["upload.retry.configurationNotice"].exists)
                capture("failure-expanded-" + id.suffix(3) + suffix, app)
            }
            let first = app.buttons["upload.job.errorDisclosure." + ids[0]]
            show(first, in: app)
            XCTAssertEqual(first.value as? String, english ? "Expanded" : "已展开")
            first.tap()
            let second = app.buttons["upload.job.errorDisclosure." + ids[1]]
            show(second, in: app)
            XCTAssertEqual(second.value as? String, english ? "Expanded" : "已展开")
            let retry = app.buttons["upload.job.retry." + ids[1]]
            show(retry, in: app)
            XCTAssertGreaterThanOrEqual(retry.frame.width + 0.000001, 44)
            XCTAssertGreaterThanOrEqual(retry.frame.height + 0.000001, 44)
            retry.tap()
            let alert = app.alerts[english ? "Retry Upload" : "重试上传"]
            XCTAssertTrue(alert.waitForExistence(timeout: 5))
            alert.buttons[english ? "Cancel" : "取消"].tap()
            XCTAssertFalse(alert.exists)
            XCTAssertTrue(retry.exists)
            capture("retry-cancelled" + suffix, app)
            app.terminate()

            launch(app, page: "upload-feedback", english: english, large: large)
            for id in ids.dropFirst() + ["00000000-0000-0000-0000-000000000203"] {
                let disclosure = app.buttons["upload.job.errorDisclosure." + id]
                show(disclosure, in: app)
                XCTAssertEqual(disclosure.label, english ? "Details" : "详情")
                disclosure.tap()
                let explanation = app.staticTexts["upload.job.error." + id]
                show(explanation, in: app)
                XCTAssertEqual(explanation.label, id.hasSuffix("202")
                    ? (english ? "This upload stopped. If the data reached your storage service, the remote file may still exist." : "已停止此任务。若数据已经送达存储服务，远端文件可能仍然存在。")
                    : (english ? "This file may already be uploaded. Upload again?" : "远端可能已经有这个文件。确认重新上传？"))
                capture("terminal-explanation-" + id.suffix(3) + suffix, app)
            }
            let completed = app.descendants(matching: .any)["upload.job.00000000-0000-0000-0000-000000000204"].firstMatch
            let copy = completed.buttons[english ? "Copy Link" : "复制链接"].firstMatch
            show(copy, in: app)
            XCTAssertGreaterThanOrEqual(copy.frame.height + 0.000001, 44)
            copy.tap()
            XCTAssertTrue(completed.buttons[english ? "Copied" : "已复制"].firstMatch.waitForExistence(timeout: 2))
            capture("completed-copy-feedback" + suffix, app)
            app.terminate()
        }
    }

    @MainActor private func viewport(_ app: XCUIApplication) -> CGRect {
        var frame = app.frame.insetBy(dx: 1, dy: 4)
        let bottom = app.tabBars.firstMatch.frame.minY - 4
        frame.origin.y = app.navigationBars.firstMatch.frame.maxY + 4
        frame.size.height = bottom - frame.minY
        return frame
    }
    @MainActor private func show(_ element: XCUIElement, in app: XCUIApplication) {
        for attempt in 0..<30 {
            let visible = viewport(app)
            if element.exists, element.isHittable, visible.contains(element.frame) { return }
            let needed: CGFloat
            if !element.exists { needed = visible.height * 0.35 }
            else if element.frame.maxY > visible.maxY { needed = element.frame.maxY - visible.maxY + 16 }
            else { needed = element.frame.minY - visible.minY - 16 }
            let distance = min(max(abs(needed), attempt == 0 ? 8 : 120), visible.height * 0.4)
            let start = CGPoint(x: visible.minX + 8, y: needed > 0 ? visible.maxY - 20 : visible.minY + 20)
            let end = CGPoint(x: start.x, y: start.y + (needed > 0 ? -distance : distance))
            let origin = app.coordinate(withNormalizedOffset: .zero)
            origin.withOffset(CGVector(dx: start.x, dy: start.y)).press(forDuration: 0.1,
                thenDragTo: origin.withOffset(CGVector(dx: end.x, dy: end.y)), withVelocity: .slow, thenHoldForDuration: 0.2)
        }
        capture("activity-visibility-failure", app)
        XCTFail("The complete text or control must be visible and hittable.")
    }
    #endif

    @MainActor private func waitForIdentityOffset(_ action: XCUIElement, filename: XCUIElement, offset: CGFloat) {
        // List scrolling and the disclosure animate independently. Measure
        // after their relative geometry settles, with the same one-point bound.
        let aligned = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
            abs(action.frame.midY - filename.frame.minY - offset) <= 1
        }, object: action)
        XCTAssertEqual(XCTWaiter.wait(for: [aligned], timeout: 3), .completed)
    }

    @MainActor private func assertDefaultIdentity(_ row: XCUIElement, filename: XCUIElement,
                                                  action: XCUIElement, details: XCUIElement) {
        XCTAssertLessThan(action.frame.minY, filename.frame.maxY)
        XCTAssertGreaterThan(action.frame.maxY, filename.frame.minY)
        let icon = row.images.firstMatch
        XCTAssertTrue(icon.exists)
        XCTAssertLessThan(icon.frame.minY, filename.frame.maxY)
        XCTAssertGreaterThan(icon.frame.maxY, filename.frame.minY)
        XCTAssertGreaterThanOrEqual(details.frame.minY + 1, max(action.frame.maxY, filename.frame.maxY))
        XCTAssertEqual(details.frame.minX, filename.frame.minX, accuracy: 1)
        XCTAssertEqual(details.frame.maxX, row.frame.maxX, accuracy: 1)
    }

    @MainActor func testRecordActivityBaseline() throws {
        let app = XCUIApplication()
        defer { app.terminate() }
        for page in ["upload-empty", "upload-ready", "upload-preparing", "upload-active", "upload-feedback", "upload-recent", "history-empty", "history-list"] {
            launch(app, page: page, english: false, large: false)
            capture(page + "-zh-default", app)
            if page == "upload-active" {
                let cancel = app.buttons["upload.job.cancel.00000000-0000-0000-0000-000000000201"]
                XCTAssertTrue(cancel.exists)
                geometry("default-cancel", cancel)
            }
            if page == "upload-feedback" {
                let disclosure = app.buttons["upload.job.errorDisclosure.00000000-0000-0000-0000-000000000201"]
                XCTAssertTrue(disclosure.exists)
                geometry("default-error-disclosure", disclosure)
                let retry = app.buttons["upload.job.retry.00000000-0000-0000-0000-000000000201"]
                geometry("default-retry", retry)
                activate(disclosure)
                capture(page + "-error-expanded-zh-default", app)
            }
            app.terminate()
        }
        for page in ["upload-preparing", "upload-active", "upload-feedback", "upload-recent", "history-list"] {
            launch(app, page: page, english: true, large: true)
            capture(page + "-en-AX3", app)
            app.terminate()
        }
    }

    @MainActor private func launch(_ app: XCUIApplication, page: String, english: Bool, large: Bool,
                                  minimum: Bool = false, geometryPath: String? = nil, adaptive: Bool = false) {
        app.launchArguments = ["--ui-polish-page", page, "-AppleLanguages", english ? "(en)" : "(zh-Hans)", "-AppleLocale", english ? "en_US" : "zh_CN"]
        if english { app.launchArguments.append("--light-appearance") }
        if large { app.launchArguments.append("--accessibility-text") }
        if minimum { app.launchArguments.append("--minimum-window") }
        if let geometryPath { app.launchArguments += ["--window-geometry-path", geometryPath] }
        if adaptive { app.launchArguments.append("--adaptive-review") }
        #if os(iOS)
        app.launchArguments += ["-UIPreferredContentSizeCategoryName", (large ? UIContentSizeCategory.accessibilityExtraLarge : .large).rawValue]
        #endif
        app.launch()
        #if os(macOS)
        app.activate()
        #endif
        let ready: XCUIElement
        if page == "history-empty" { ready = app.staticTexts[english ? "No uploads yet" : "还没有上传记录"].firstMatch }
        else if page == "history-list" {
            #if os(macOS)
            ready = app.descendants(matching: .any)["history.record.00000000-0000-0000-0000-000000000101"].firstMatch
            #else
            ready = app.staticTexts["设计稿_首页视觉方案与长文件名检查.pdf"].firstMatch
            #endif
        }
        else { ready = app.descendants(matching: .any)["upload.page"].firstMatch }
        XCTAssertTrue(ready.waitForExistence(timeout: 15), "The actual fixture page must open: " + page)
        XCTAssertFalse(app.staticTexts["polish.fixtureFailure"].exists)
        #if os(iOS)
        if page == "upload-preparing" {
            XCTAssertTrue(app.descendants(matching: .any)["upload.dropPreparation"].firstMatch.waitForExistence(timeout: 5))
        }
        #endif
    }

    @MainActor private func geometry(_ name: String, _ element: XCUIElement) {
        let attachment = XCTAttachment(string: "\(name): \(element.frame), hittable=\(element.isHittable)")
        attachment.name = name + " geometry"; attachment.lifetime = .keepAlways; add(attachment)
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
        let shot = XCTAttachment(screenshot: app.windows.firstMatch.screenshot())
        #else
        let shot = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        #endif
        shot.name = name; shot.lifetime = .keepAlways; add(shot)
        let tree = XCTAttachment(string: app.debugDescription)
        tree.name = name + " AX"; tree.lifetime = .keepAlways; add(tree)
    }
}

/// Geometry and actual screenshots of the production form/result components.
final class UIPolishUITests: XCTestCase {
    @MainActor func testFormAppearanceAndExpandedControls() throws {
        let app = XCUIApplication()
        defer { app.terminate() }
        for light in [false, true] {
            app.launchArguments = ["--ui-polish-form-preview", "-AppleLanguages", "(zh-Hans)", "-AppleLocale", "zh_CN"]
            if light { app.launchArguments.append("--light-appearance") }
            app.launch()
            #if os(macOS)
            app.activate()
            #endif
            let preview = app.descendants(matching: .any)["destination.fileSave.preview"].firstMatch
            XCTAssertTrue(preview.waitForExistence(timeout: 10))
            capture(light ? "polish-form-light" : "polish-form-dark", app)
            #if os(iOS)
            let resize = app.switches["destination.image.resize"]
            let compress = app.switches["destination.image.compress"]
            let heights = ["resize", "compress", "convert", "stripLocation"].map {
                app.switches["destination.image.\($0)"].frame.height
            }
            for height in heights {
                XCTAssertEqual(height, heights[0], accuracy: 1, "All image toggles must preserve the native row height.")
            }
            reveal(resize, in: app)
            XCTAssertTrue(resize.isHittable)
            resize.switches.firstMatch.tap()
            reveal(compress, in: app)
            compress.switches.firstMatch.tap()
            let dimension = app.steppers["destination.image.maximumDimension"]
            XCTAssertTrue(dimension.exists)
            XCTAssertTrue(app.sliders["destination.image.quality"].exists)
            let privacy = app.switches["destination.image.stripLocation"]
            reveal(privacy, in: app)
            let edges = ["resize", "compress", "convert", "stripLocation"].map {
                app.switches["destination.image.\($0)"].switches.firstMatch.frame.maxX
            }
            for edge in edges { XCTAssertEqual(edge, edges[0], accuracy: 1, "Switches must retain one trailing edge, including the help row.") }
            capture(light ? "polish-expanded-light" : "polish-expanded-dark", app)
            #endif
            app.terminate()
        }
    }

    #if os(iOS)
    @MainActor func testLargeTextFormShowsExplanationBelowControls() throws {
        let app = XCUIApplication()
        defer { app.terminate() }
        app.launchArguments = ["--ui-polish-form-preview", "--accessibility-text", "-AppleLanguages", "(zh-Hans)", "-AppleLocale", "zh_CN"]
        app.launch()
        let privacy = app.switches["destination.image.stripLocation"]
        reveal(privacy, in: app)
        XCTAssertTrue(privacy.switches.firstMatch.isHittable)
        let explanation = app.descendants(matching: .any)["destination.image.help"].firstMatch
        reveal(explanation, in: app)
        XCTAssertTrue(explanation.exists)
        XCTAssertEqual(explanation.label, "移除照片中的位置和描述信息，保留颜色与方向。所有处理只影响上传副本。")
        XCTAssertTrue(app.frame.contains(explanation.frame))
        XCTAssertGreaterThanOrEqual(explanation.frame.minY + 1, privacy.frame.maxY)
        XCTAssertFalse(app.buttons["destination.image.help"].exists)
        capture("polish-form-accessibility", app)
    }

    @MainActor func testFileSaveDescriptionsUseNativeFooters() throws {
        let app = XCUIApplication()
        defer { app.terminate() }
        for (argument, identifier) in [("--original-name", "destination.fileSave.overwriteHint"),
                                       ("--server-assigned", "destination.fileSave.serverAssigned")] {
            app.launchArguments = ["--ui-polish-form-preview", argument, "--light-appearance", "-AppleLanguages", "(zh-Hans)", "-AppleLocale", "zh_CN"]
            app.launch()
            let explanation = app.descendants(matching: .any)[identifier].firstMatch
            XCTAssertTrue(explanation.waitForExistence(timeout: 10))
            XCTAssertTrue(explanation.isHittable)
            XCTAssertFalse(app.buttons[identifier].exists)
            XCTAssertLessThanOrEqual(explanation.frame.maxY, app.buttons["destination.imageProcessing"].frame.minY)
            if argument == "--server-assigned" {
                XCTAssertFalse(app.descendants(matching: .any)["destination.fileSave.nameMode"].exists)
            } else {
                let preview = app.descendants(matching: .any)["destination.fileSave.preview"].firstMatch
                XCTAssertGreaterThanOrEqual(explanation.frame.minY, preview.frame.maxY)
            }
            capture(argument == "--original-name" ? "polish-original-name-footer" : "polish-server-assigned-footer", app)
            app.terminate()
        }
    }

    @MainActor func testSingleResultActionGeometryAndCopyFeedback() throws {
        let app = XCUIApplication()
        defer { app.terminate() }
        app.launchArguments = ["--ui-polish-share-preview", "-AppleLanguages", "(zh-Hans)", "-AppleLocale", "zh_CN"]
        app.launch()
        let copy = app.buttons["share.copySuccessful"]
        let share = app.buttons["share.shareSuccessful"]
        XCTAssertTrue(copy.waitForExistence(timeout: 10))
        let status = app.staticTexts.matching(NSPredicate(format: "identifier BEGINSWITH %@", "share.job.status.")).firstMatch
        let savings = app.descendants(matching: .any).matching(NSPredicate(format: "identifier BEGINSWITH %@", "share.job.savings.")).firstMatch
        XCTAssertTrue(status.waitForExistence(timeout: 5))
        XCTAssertTrue(savings.waitForExistence(timeout: 5))
        XCTAssertEqual(status.label, "已完成")
        XCTAssertTrue(savings.label.contains("→"))
        XCTAssertTrue(savings.label.contains("(-74%)"))
        XCTAssertTrue(app.frame.contains(savings.frame))
        XCTAssertEqual(status.frame.midY, savings.frame.midY, accuracy: 8, "Default iPhone share row should pair status and compression savings cleanly on one baseline.")
        XCTAssertLessThanOrEqual(status.frame.maxX, savings.frame.minX + 16)
        XCTAssertTrue(copy.isHittable)
        XCTAssertTrue(share.isHittable)
        XCTAssertGreaterThanOrEqual(copy.frame.height, 44)
        XCTAssertEqual(copy.frame.height, share.frame.height, accuracy: 1)
        XCTAssertEqual(copy.frame.minX, share.frame.minX, accuracy: 1)
        XCTAssertTrue(app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@", "share.job.copy.")).allElementsBoundByIndex.isEmpty)
        copy.tap()
        let copied = XCTNSPredicateExpectation(predicate: NSPredicate(format: "label == %@", "已复制"), object: copy)
        XCTAssertEqual(XCTWaiter.wait(for: [copied], timeout: 2), .completed)
        reveal(app.staticTexts["polish.copyCount"], in: app)
        XCTAssertEqual(app.staticTexts["polish.copyCount"].label, "Synthetic copy count: 1")
        capture("polish-single-result-dark", app)
        app.terminate()
        app.launchArguments = ["--ui-polish-share-preview", "--long-name", "--light-appearance", "--accessibility-text", "-AppleLanguages", "(en)", "-AppleLocale", "en_US"]
        app.launch()
        let filename = app.staticTexts.matching(NSPredicate(format: "identifier BEGINSWITH %@", "share.job.filename.")).firstMatch
        XCTAssertTrue(filename.waitForExistence(timeout: 10))
        XCTAssertEqual(filename.label, SharePresentationFixtures.successName)
        XCTAssertGreaterThan(filename.frame.height, 65)
        let axSavings = app.descendants(matching: .any).matching(NSPredicate(format: "identifier BEGINSWITH %@", "share.job.savings.")).firstMatch
        reveal(axSavings, in: app)
        XCTAssertTrue(axSavings.label.contains("→"))
        XCTAssertTrue(axSavings.label.contains("(-74%)"))
        XCTAssertLessThanOrEqual(axSavings.frame.maxX, app.frame.maxX)
        capture("polish-single-result-english-accessibility", app)
        reveal(app.buttons["share.shareSuccessful"], in: app)
        XCTAssertTrue(app.buttons["share.copySuccessful"].isHittable)
        XCTAssertTrue(app.buttons["share.shareSuccessful"].isHittable)
        capture("polish-actions-english-accessibility", app)
        app.terminate()
        app.launchArguments = ["--ui-polish-share-preview", "--multi-results", "--light-appearance", "-AppleLanguages", "(zh-Hans)", "-AppleLocale", "zh_CN"]
        app.launch()
        let multiSavings = app.descendants(matching: .any).matching(NSPredicate(format: "identifier BEGINSWITH %@", "share.job.savings.")).firstMatch
        XCTAssertTrue(multiSavings.waitForExistence(timeout: 10))
        XCTAssertTrue(multiSavings.label.contains("(-74%)"))
        XCTAssertEqual(app.descendants(matching: .any).matching(NSPredicate(format: "identifier BEGINSWITH %@", "share.job.savings.")).count, 1,
                       "Only compressed jobs should render a compression savings row.")
        capture("polish-multi-result-compressed-light", app)
    }

    @MainActor private func reveal(_ element: XCUIElement, in app: XCUIApplication) {
        for _ in 0..<8 {
            if element.exists, element.isHittable, app.frame.contains(element.frame) { return }
            app.swipeUp()
        }
        XCTAssertTrue(element.exists && element.isHittable && app.frame.contains(element.frame), element.identifier)
    }
    #endif

    @MainActor private func capture(_ name: String, _ app: XCUIApplication) {
        let screenshot = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        screenshot.name = name; screenshot.lifetime = .keepAlways; add(screenshot)
        let tree = XCTAttachment(string: app.debugDescription)
        tree.name = name + " AX"; tree.lifetime = .keepAlways; add(tree)
    }
}

/// Remaining production pages, backed only by the host's private fixture.
final class IsolatedPagePolishUITests: XCTestCase {
    override func setUpWithError() throws { continueAfterFailure = false }
    @MainActor func testSettingsLayoutInChineseEnglishAndLargeText() throws {
        try matrix(page: "settings") { app, english, large in
            let status = app.descendants(matching: .any)["settings.syncStatus"].firstMatch
            XCTAssertTrue(status.waitForExistence(timeout: 15))
            show(status, in: app)
            XCTAssertTrue(status.label.contains(english ? "Sync Status" : "同步状态"))
            capture("settings-top", app, english, large)
            let details = app.buttons["settings.syncDetails"]
            show(details, in: app); details.tap()
            let explanation = app.staticTexts[english
                ? "Settings, credentials, and history sync automatically. Original files do not use iCloud storage."
                : "配置、访问凭据和历史自动同步。原文件不占用 iCloud 空间。"]
            show(explanation, in: app)
            capture("settings-sync-footer", app, english, large)
            let clear = app.buttons.matching(NSPredicate(format: "label == %@", english ? "Clear Local Thumbnail Cache" : "清理本机缩略图缓存")).firstMatch
            show(clear, in: app); clear.tap()
            let message = app.staticTexts["settings.cacheDescription"]
            show(message, in: app)
            XCTAssertEqual(message.label, english ? "Local cache cleared. Your history is unchanged." : "已清理本机缓存，已有历史不受影响。")
            capture("settings-cache-footer", app, english, large)
        }
    }

    @MainActor func testProLayoutWithoutStoreKitInChineseEnglishAndLargeText() throws {
        try matrix(page: "pro") { app, english, large in
            let status = app.descendants(matching: .any)["pro.status"].firstMatch
            XCTAssertTrue(status.waitForExistence(timeout: 15))
            show(status, in: app)
            capture("pro-top", app, english, large)
            let trial = app.buttons["pro.startTrial"]
            show(trial, in: app)
            XCTAssertEqual(trial.label, english ? "Start a 7-Day Free Trial" : "开始 7 天免费体验")
            XCTAssertFalse(trial.isEnabled, "This isolated host has no StoreKit product and must not purchase.")
            let restore = app.buttons["pro.restore"]
            show(restore, in: app)
            XCTAssertEqual(restore.label, english ? "Restore Purchases" : "恢复购买")
            XCTAssertGreaterThanOrEqual(restore.frame.height, 44)
            let explanation = app.staticTexts[english ? "No subscription or automatic renewal." : "没有订阅，也不会自动续费。"]
            show(explanation, in: app)
            capture("pro-explanation", app, english, large)
        }
    }

    @MainActor func testConnectionAndCredentialLayoutInChineseEnglishAndLargeText() throws {
        try matrix(page: "connection") { app, english, large in
            let endpoint = app.textFields["destination.field.endpoint"]
            XCTAssertTrue(endpoint.waitForExistence(timeout: 15))
            show(endpoint, in: app)
            XCTAssertEqual(endpoint.value as? String, "https://example.invalid")
            capture("connection-top", app, english, large)
            let help = app.descendants(matching: .any)["destination.help.endpoint"].firstMatch
            show(help, in: app)
            XCTAssertGreaterThan(help.label.count, 20)
            capture("connection-help", app, english, large)
            let eye = app.buttons["destination.reveal.secretKey"]
            show(eye, in: app); eye.tap()
            let secret = app.textFields["destination.field.secretKey"]
            show(secret, in: app)
            XCTAssertEqual(secret.value as? String, "UI_FIXTURE_SECRET_NOT_A_CREDENTIAL")
            capture("credentials-revealed", app, english, large)
            eye.tap()
            XCTAssertTrue(app.secureTextFields["destination.field.secretKey"].exists)
            let temporary = app.buttons["destination.temporaryCredentials"]
            show(temporary, in: app)
            XCTAssertEqual(temporary.value as? String, english ? "Expanded" : "已展开")
            temporary.tap()
            let collapsed = XCTNSPredicateExpectation(predicate: NSPredicate(format: "value == %@", english ? "Collapsed" : "已折叠"), object: temporary)
            XCTAssertEqual(XCTWaiter.wait(for: [collapsed], timeout: 2), .completed)
            XCTAssertFalse(app.descendants(matching: .any)["destination.help.sessionToken"].exists)
            temporary.tap()
            let tokenHelp = app.descendants(matching: .any)["destination.help.sessionToken"].firstMatch
            show(tokenHelp, in: app)
            XCTAssertTrue(tokenHelp.label.contains(english ? "Automatic renewal is not supported." : "本版不自动刷新临时凭据。"))
            capture("credentials-temporary-footer", app, english, large)
        }
    }

    @MainActor func testPluginDetailsLayoutInChineseEnglishAndLargeText() throws {
        try matrix(page: "plugins") { app, english, large in
            let details = app.buttons["plugin.details.app.upic.s3"]
            XCTAssertTrue(details.waitForExistence(timeout: 15))
            show(details, in: app)
            #if os(macOS)
            details.click()
            #else
            details.tap()
            #endif
            let identifier = app.staticTexts["plugin.identifier"]
            XCTAssertTrue(identifier.waitForExistence(timeout: 10))
            show(identifier, in: app)
            // The selectable ID and its localized label are separate accessibility elements.
            XCTAssertTrue(app.staticTexts[english ? "Plugin ID" : "插件标识"].exists)
            #if os(macOS)
            XCTAssertEqual(identifier.value as? String, "app.upic.s3")
            #else
            XCTAssertEqual(identifier.label, "app.upic.s3")
            if large {
                XCTAssertGreaterThan(app.staticTexts[english ? "Publisher" : "发布者"].frame.height, 30,
                                     "The presented sheet must actually use the requested accessibility text size.")
            }
            #endif
            capture("plugin-details", app, english, large)
            let description = app.staticTexts[english
                ? "Connect Cloudflare R2, Amazon S3, MinIO, and other S3-compatible services."
                : "支持 Cloudflare R2、Amazon S3、MinIO 与其他 S3 兼容服务。"]
            show(description, in: app)
            capture("plugin-description", app, english, large)
        }
    }

    @MainActor private func matrix(page: String, check: (XCUIApplication, Bool, Bool) throws -> Void) throws {
        let app = XCUIApplication()
        defer { app.terminate() }
        for (english, large) in [(false, false), (true, false), (false, true), (true, true)] {
            app.launchArguments = ["--ui-polish-page", page, "-AppleLanguages", english ? "(en)" : "(zh-Hans)", "-AppleLocale", english ? "en_US" : "zh_CN"]
            #if os(iOS)
            // Set the process's UIKit size too: presented sheets do not inherit
            // this host's SwiftUI-only dynamicTypeSize override on iOS 26.5.
            app.launchArguments += ["-UIPreferredContentSizeCategoryName",
                                    (large ? UIContentSizeCategory.accessibilityExtraLarge : .large).rawValue]
            #endif
            if english { app.launchArguments.append("--light-appearance") }
            if large { app.launchArguments.append("--accessibility-text") }
            app.launch()
            if app.staticTexts["polish.fixtureFailure"].waitForExistence(timeout: 1) {
                XCTFail(app.staticTexts["polish.fixtureFailure"].label)
                return
            }
            try check(app, english, large)
            app.terminate()
        }
    }

    @MainActor private func show(_ element: XCUIElement, in app: XCUIApplication) {
        #if os(macOS)
        XCTAssertTrue(element.waitForExistence(timeout: 5), app.debugDescription)
        let sheet = app.sheets.firstMatch
        let viewport = sheet.exists ? sheet.frame : app.windows.firstMatch.frame
        XCTAssertFalse(element.frame.isEmpty)
        XCTAssertTrue(viewport.contains(element.frame), app.debugDescription)
        if element.elementType == .button && element.isEnabled {
            XCTAssertTrue(element.wait(for: \.isHittable, toEqual: true, timeout: 5), app.debugDescription)
        }
        #else
        for attempt in 0..<24 {
            var visible = app.frame.insetBy(dx: 1, dy: 4)
            if let bar = app.navigationBars.allElementsBoundByIndex.last {
                let bottom = visible.maxY
                visible.origin.y = max(visible.minY, bar.frame.maxY + 4)
                visible.size.height = bottom - visible.minY
            }
            if element.exists, element.isHittable, visible.contains(element.frame) { return }
            let needed: CGFloat
            if !element.exists { needed = visible.height * 0.35 }
            else if element.frame.maxY > visible.maxY { needed = element.frame.maxY - visible.maxY + 16 }
            else { needed = element.frame.minY - visible.minY - 16 }
            let distance = min(max(abs(needed), attempt == 0 ? 8 : 120), visible.height * 0.4)
            // Begin in the Form's outside gutter. A slow press/drag over an
            // editable field selects text instead of scrolling the form.
            // Stay clear of the home indicator and system edge gestures.
            let start = CGPoint(x: visible.minX + 12, y: needed > 0 ? visible.maxY - 72 : visible.minY + 32)
            let end = CGPoint(x: start.x, y: start.y + (needed > 0 ? -distance : distance))
            let origin = app.coordinate(withNormalizedOffset: .zero)
            origin.withOffset(CGVector(dx: start.x, dy: start.y)).press(forDuration: 0.1,
                thenDragTo: origin.withOffset(CGVector(dx: end.x, dy: end.y)), withVelocity: .slow, thenHoldForDuration: 0.2)
        }
        capture("remaining-page-failure", app, false, false)
        XCTFail("Complete element must be visible and hittable.")
        #endif
    }
    @MainActor private func capture(_ name: String, _ app: XCUIApplication, _ english: Bool, _ large: Bool) {
        let suffix = (english ? "-en" : "-zh") + (large ? "-AX3" : "-default")
        let shot = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        shot.name = name + suffix; shot.lifetime = .keepAlways; add(shot)
        let tree = XCTAttachment(string: app.debugDescription)
        tree.name = name + suffix + " AX"; tree.lifetime = .keepAlways; add(tree)
    }
}

#if os(iOS)
/// Reproducible App Store source captures from production views. Content comes
/// only from the standalone host's explicit, disposable demonstration library.
final class StoreScreenshotUITests: XCTestCase {
    override func setUpWithError() throws {
        continueAfterFailure = false
        try XCTSkipUnless(ProcessInfo.processInfo.environment["XCODE_SCHEME_NAME"]?.contains("StoreCapture") == true, "Store asset capture is opt-in.")
    }
    @MainActor func testStorePurchaseReviewCapture() async throws {
        XCUIDevice.shared.orientation = .portrait
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let configuration = try XCTUnwrap(Bundle(for: Self.self).url(forResource: "commerce-ios", withExtension: "storekit"))
        let session = try SKTestSession(contentsOf: configuration)
        session.resetToDefaultState(); session.clearTransactions(); session.disableDialogs = true
        try await session.setSimulatedError(nil, forAPI: .loadProducts)
        defer { session.clearTransactions() }
        for english in [false, true] {
            let app = XCUIApplication()
            app.launchArguments = ["--store-screenshots", "--store-commerce", "-AppleLanguages", english ? "(en)" : "(zh-Hans)",
                                   "-AppleLocale", english ? "en_US" : "zh_CN"]
            app.launchEnvironment["UPIC_LIVE_ICLOUD_TEST"] = "1"
            app.launch()
            defer { app.terminate() }
            let purchase = app.buttons["pro.purchase"]
            XCTAssertTrue(purchase.waitForExistence(timeout: 25), app.debugDescription)
            XCTAssertTrue(purchase.label.contains("4.99"), "Capture uses the ASC US reference price in local StoreKit.")
            XCTAssertTrue(app.buttons["pro.startTrial"].exists, app.debugDescription)
            capture("07-purchase-offer", app, english)
            // Capture the offer only. Never trigger a paid or free purchase.
            app.terminate()
        }
    }
    @MainActor func testStoreScreenshots() throws {
        XCUIDevice.shared.orientation = .portrait
        for english in [false, true] {
            let app = XCUIApplication()
            app.launchArguments = ["--store-screenshots", "-AppleLanguages", english ? "(en)" : "(zh-Hans)",
                                   "-AppleLocale", english ? "en_US" : "zh_CN"]
            app.launchEnvironment["UPIC_LIVE_ICLOUD_TEST"] = "1"
            app.launch()
            let filename = app.staticTexts["upload.job.filename.00000000-0000-0000-0000-000000000201"]
            XCTAssertTrue(filename.waitForExistence(timeout: 25), app.debugDescription)
            capture("01-upload", app, english)
            tab(english ? "History" : "历史", app)
            let preview = app.buttons["history.preview.00000000-0000-0000-0000-000000000101"]
            XCTAssertTrue(preview.waitForExistence(timeout: 10), app.debugDescription)
            capture("02-history", app, english)
            preview.tap()
            let image = app.images["history.preview.image"]
            XCTAssertTrue(image.waitForExistence(timeout: 10), app.debugDescription)
            let loading = app.descendants(matching: .any)["history.preview.loading"]
            let loaded = XCTNSPredicateExpectation(predicate: NSPredicate(format: "exists == false"), object: loading)
            XCTAssertEqual(XCTWaiter.wait(for: [loaded], timeout: 12), .completed)
            XCTAssertFalse(app.buttons["history.preview.retry"].exists, "Original demo image must actually load.")
            capture("03-preview", app, english)
            app.buttons["history.preview.done"].tap()
            tab(english ? "Destinations" : "上传目标", app)
            let target = app.buttons.matching(NSPredicate(format: "label CONTAINS %@", english ? "My Photos" : "照片空间")).firstMatch
            XCTAssertTrue(target.waitForExistence(timeout: 10), app.debugDescription)
            capture("04-targets", app, english)
            target.tap()
            let endpoint = app.textFields["destination.field.endpoint"]
            XCTAssertTrue(endpoint.waitForExistence(timeout: 10), app.debugDescription)
            let directory = app.buttons["destination.fileSave.directoryMode"]
            let scrollForm = app.scrollViews["destination.form"]
            let collectionForm = app.collectionViews["destination.form"]
            let container = scrollForm.exists ? scrollForm : (collectionForm.exists ? collectionForm : app.scrollViews.firstMatch)
            for _ in 0..<8 {
                if directory.isHittable && app.descendants(matching: .any)["destination.fileSave.preview"].isHittable { break }
                container.swipeUp()
            }
            XCTAssertTrue(app.descendants(matching: .any)["destination.fileSave.preview"].isHittable, app.debugDescription)
            let imageOptions = app.buttons["destination.imageProcessing"].exists
                ? app.buttons["destination.imageProcessing"]
                : app.buttons[english ? "Image Processing" : "图片处理"].firstMatch
            let expandedValue = english ? "Expanded" : "已展开"
            if imageOptions.exists && imageOptions.isHittable && (imageOptions.value as? String) != expandedValue {
                imageOptions.tap()
            }
            container.swipeUp()
            capture("05-naming", app, english)
            app.buttons["destination.cancel"].tap()
            tab(english ? "Settings" : "设置", app)
            let plugins = app.buttons["settings.plugins"]
            XCTAssertTrue(plugins.waitForExistence(timeout: 10), app.debugDescription)
            plugins.tap()
            let service = app.staticTexts[english ? "S3-Compatible Storage" : "S3 兼容存储"]
            XCTAssertTrue(service.waitForExistence(timeout: 10), app.debugDescription)
            capture("06-plugins", app, english)
            app.terminate()
        }
    }
    @MainActor private func tab(_ title: String, _ app: XCUIApplication) {
        let bar = app.tabBars.buttons[title]
        let button = bar.exists ? bar : app.buttons[title].firstMatch
        XCTAssertTrue(button.waitForExistence(timeout: 10), app.debugDescription)
        // iPad's compact top strip can overlay a paging affordance on the
        // left of the final tab; use the tab's visible trailing hit region.
        button.coordinate(withNormalizedOffset: CGVector(dx: 0.85, dy: 0.5)).tap()
    }
    @MainActor private func capture(_ name: String, _ app: XCUIApplication, _ english: Bool) {
        let screenshot = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
        let attachmentName = "store-" + (english ? "en-" : "zh-Hans-") + name
        screenshot.name = attachmentName
        screenshot.lifetime = .keepAlways; add(screenshot)
        let tree = XCTAttachment(string: app.debugDescription)
        tree.name = attachmentName + " AX"; tree.lifetime = .keepAlways; add(tree)
    }
}
#endif
