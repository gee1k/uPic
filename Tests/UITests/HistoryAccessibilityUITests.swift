#if os(iOS)
import Foundation
import UIKit
import XCTest
import UPicData
import UPicDomain

/// Local synthetic history only. No jobs, credentials, cloud container or
/// uploads. Copy uses the simulator pasteboard and restores its previous items.
final class HistoryAccessibilityUITests: XCTestCase {
    /// Smoke the real iOS assertion/persistence branch across system Home
    /// transitions. This complements expiry injection; it is not device soak QA.
    @MainActor func testRepeatedBackgroundTransitionsPreserveLocalHistory() async throws {
        continueAfterFailure = true
        let group = try XCTUnwrap(FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: "group.svend.uPic"))
        let directory = group.appendingPathComponent("BackgroundLockFixtures", isDirectory: true)
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        let store = try LibraryStore(directory: directory, allowsCloudSync: false)
        let generation = try await store.accountGeneration()
        let record = UploadRecord(destinationID: UUID(), destinationName: "本机后台切换验收",
            pluginID: "test.upic.background-lock", filename: "background-fixture.txt", mimeType: "text/plain",
            byteCount: 24, url: "upic-background-fixture://record")
        try await store.saveRecord(record, expectedGeneration: generation)
        let app = XCUIApplication()
        app.launchEnvironment["UPIC_TEST_DATA_DIR"] = directory.path
        app.launchEnvironment.removeValue(forKey: "UPIC_TEST_STORAGE_NAME")
        app.launchArguments = ["-AppleLanguages", "(zh-Hans)", "-AppleLocale", "zh_CN"]
        defer { app.terminate() }
        app.launch()
        let history = app.tabBars.buttons["历史"].firstMatch
        guard require(history.waitForExistence(timeout: 20), "History tab must be available", in: app) else { return }
        history.tap()
        for index in 0..<5 {
            XCUIDevice.shared.press(.home)
            var observedStates: [String] = []
            // Home animation and XCTest's process snapshot are asynchronous.
            // Sample once per poll (two reads can straddle a state change),
            // require an actual background state, and retain every sample.
            let survived = await waitUntil("App must survive the Home transition", in: app, condition: {
                let state = app.state
                observedStates.append(String(describing: state))
                return state == .runningBackground || state == .runningBackgroundSuspended
            })
            let states = XCTAttachment(string: "Cycle \(index + 1): \(observedStates.joined(separator: ", "))")
            states.name = "Background transition \(index + 1) states"
            states.lifetime = .keepAlways; add(states)
            guard survived else { return }
            try await Task.sleep(for: .milliseconds(500))
            app.activate()
            guard require(app.staticTexts["history.filename.\(record.id.uuidString)"].firstMatch.waitForExistence(timeout: 5),
                          "History must remain readable after returning", in: app) else { return }
        }
        capture("history-background-five-transitions", app)
        let result = try await store.snapshot(expectedGeneration: generation)
        XCTAssertEqual(result.records.map(\.id), [record.id])
        XCTAssertTrue(result.jobs.isEmpty && result.destinations.isEmpty)
    }

    /// Uses only a generated local thumbnail and an intentionally unsupported
    /// URL. Opening metadata/preview cannot access real history or a server.
    @MainActor func testThumbnailPreviewAndDetailActionsShareConsistentGeometry() async throws {
        continueAfterFailure = true
        let group = try XCTUnwrap(FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: "group.svend.uPic"))
        let directory = group.appendingPathComponent("HistoryPreviewFixtures", isDirectory: true)
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        let store = try LibraryStore(directory: directory, allowsCloudSync: false)
        let generation = try await store.accountGeneration()
        let bytes = UIGraphicsImageRenderer(size: CGSize(width: 240, height: 160)).pngData { context in
            UIColor.systemTeal.setFill(); context.fill(CGRect(x: 0, y: 0, width: 240, height: 160))
            UIColor.white.setFill(); context.fill(CGRect(x: 80, y: 50, width: 80, height: 60))
        }
        let id = UUID()
        let thumbnail = try await store.writeThumbnail(bytes, for: id)
        let record = UploadRecord(id: id, destinationID: UUID(), destinationName: "本机预览验收",
            pluginID: "test.upic.history-preview", filename: "照片预览.png", mimeType: "image/png",
            byteCount: 1024, url: "upic-preview-fixture://image.png", thumbnailName: thumbnail)
        try await store.saveRecord(record, expectedGeneration: generation)
        let app = XCUIApplication()
        app.launchEnvironment["UPIC_TEST_DATA_DIR"] = directory.path
        app.launchEnvironment.removeValue(forKey: "UPIC_TEST_STORAGE_NAME")
        app.launchArguments = ["-AppleLanguages", "(zh-Hans)", "-AppleLocale", "zh_CN"]
        defer { app.terminate() }
        app.launch()
        let history = app.tabBars.buttons["历史"].firstMatch
        guard require(history.waitForExistence(timeout: 20), "History tab must be available", in: app) else { return }
        history.tap()
        let preview = app.buttons["history.preview.\(record.id.uuidString)"].firstMatch
        guard require(preview.waitForExistence(timeout: 10) && preview.isHittable, "Thumbnail must open preview", in: app) else { return }
        preview.tap()
        let image = app.images["history.preview.image"].firstMatch
        let retry = app.buttons["history.preview.retry"].firstMatch
        guard require(image.waitForExistence(timeout: 5), "Saved thumbnail must remain visible when the original link is unavailable", in: app),
              require(retry.waitForExistence(timeout: 5), "Unavailable original must offer retry", in: app) else { return }
        capture("history-preview-thumbnail-fallback", app)
        retry.tap()
        guard require(image.exists, "Retry must preserve the saved thumbnail", in: app) else { return }
        let previewDone = app.buttons["history.preview.done"].firstMatch
        previewDone.tap()
        guard await waitUntil("Preview must dismiss", in: app, condition: { !previewDone.exists }) else { return }
        let details = app.buttons["history.details.\(record.id.uuidString)"].firstMatch
        details.tap()
        let copy = app.buttons["history.detail.copy"].firstMatch
        let share = app.buttons["history.detail.share"].firstMatch
        guard require(copy.waitForExistence(timeout: 5) && share.exists, "Detail actions must be available", in: app) else { return }
        XCTAssertGreaterThanOrEqual(copy.frame.height, 44)
        XCTAssertEqual(copy.frame.height, share.frame.height, accuracy: 1, "Copy and share use identical row geometry")
        XCTAssertEqual(copy.frame.minX, share.frame.minX, accuracy: 1)
        capture("history-detail-aligned-actions", app)
        let detailPreview = app.buttons["history.detail.preview"].firstMatch
        detailPreview.tap()
        guard require(app.images["history.preview.image"].firstMatch.waitForExistence(timeout: 5), "Detail thumbnail must also open preview", in: app) else { return }
        app.buttons["history.preview.done"].firstMatch.tap()
        app.buttons["history.detail.done"].firstMatch.tap()
        let result = try await store.snapshot(expectedGeneration: generation)
        XCTAssertEqual(result.records.map(\.id), [record.id])
        XCTAssertTrue(result.jobs.isEmpty && result.destinations.isEmpty)
    }

    @MainActor func testAX5HistoryShowsFullNamesCopyControlsAndReadableDetails() async throws {
        continueAfterFailure = true
        let previousPasteboardItems = UIPasteboard.general.items
        defer { UIPasteboard.general.items = previousPasteboardItems }
        let group = try XCTUnwrap(FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: "group.svend.uPic"))
        let directory = group.appendingPathComponent("HistoryAccessibilityFixtures", isDirectory: true)
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        let store = try LibraryStore(directory: directory, allowsCloudSync: false)
        let generation = try await store.accountGeneration()
        let destinationID = UUID()
        let destinationName = "仅保存在本机的旅行照片历史测试上传目标"
        let names = ["旅行照片归档_海边日出第一张_完整文件名辅助字号检查_原始照片.heic",
                     "旅行照片归档_山间日出第二张_完整文件名辅助字号检查_原始照片.heic"]
        var records: [UploadRecord] = []
        for (index, name) in names.enumerated() {
            let record = UploadRecord(destinationID: destinationID, destinationName: destinationName,
                pluginID: "test.upic.history-accessibility", filename: name, mimeType: "image/heic",
                byteCount: 1024, url: "https://history-fixture.invalid/\(index).heic",
                createdAt: Date(timeIntervalSince1970: 1_700_000_000 - Double(index)))
            try await store.saveRecord(record, expectedGeneration: generation)
            records.append(record)
        }
        let app = XCUIApplication()
        app.launchEnvironment["UPIC_TEST_DATA_DIR"] = directory.path
        app.launchEnvironment.removeValue(forKey: "UPIC_TEST_STORAGE_NAME")
        app.launchArguments = ["-AppleLanguages", "(zh-Hans)", "-AppleLocale", "zh_CN",
                               "-UIPreferredContentSizeCategoryName", UIContentSizeCategory.accessibilityExtraExtraExtraLarge.rawValue]
        defer { app.terminate() }
        // Keep this isolated fixture as evidence. Do not unlink a SwiftData
        // store while either the runner or the app may still have it open.
        let location = XCTAttachment(string: "HistoryAccessibilityFixtures/\(directory.lastPathComponent)")
        location.name = "History AX5 fixture"; location.lifetime = .keepAlways; add(location)
        app.launch()
        let history = app.tabBars.buttons["历史"].firstMatch
        guard require(history.waitForExistence(timeout: 20), "History tab must be available", in: app),
              await waitUntil("History tab must be hittable", in: app, condition: { history.isHittable }) else { return }
        history.tap()

        for (index, record) in records.enumerated() {
            let row = app.descendants(matching: .any)["history.record.\(record.id.uuidString)"].firstMatch
            let name = app.staticTexts["history.filename.\(record.id.uuidString)"].firstMatch
            guard reveal(name, in: app) else { return }
            XCTAssertEqual(name.label, record.filename)
            XCTAssertGreaterThan(name.frame.height, 90, "AX5 must visibly wrap the filename, not only expose its full accessibility label.")
            capture("history-AX5-filename-\(index)", app)

            let destination = row.staticTexts.matching(NSPredicate(format: "label == %@", destinationName)).firstMatch
            guard reveal(destination, in: app) else { return }
            XCTAssertEqual(destination.label, destinationName)
            XCTAssertGreaterThan(destination.frame.height, 40, "Long upload-target metadata must also have room to wrap.")
            let copy = row.buttons.matching(NSPredicate(format: "label == %@", "复制链接")).firstMatch
            guard reveal(copy, in: app) else { return }
            XCTAssertGreaterThanOrEqual(copy.frame.width, 44)
            XCTAssertGreaterThanOrEqual(copy.frame.height, 44)
            capture("history-AX5-copy-\(index)", app)
            // The name belongs to the row's detail button. Activate its visible
            // text instead of requiring a potentially tall whole row on screen.
            guard reveal(name, in: app) else { return }
            name.tap()
            let detailName = app.staticTexts["history.detail.filename"].firstMatch
            guard require(detailName.waitForExistence(timeout: 5), "History details did not open", in: app),
                  reveal(detailName, in: app, inDetails: true) else { return }
            XCTAssertEqual(detailName.label, record.filename)
            XCTAssertGreaterThan(detailName.frame.height, 90)
            capture("history-AX5-detail-\(index)", app)
            let detailCopy = app.buttons["history.detail.copy"].firstMatch
            guard reveal(detailCopy, in: app, inDetails: true) else { return }
            XCTAssertGreaterThanOrEqual(detailCopy.frame.height, 44)
            detailCopy.tap()
            guard await waitUntil("Successful copy should acknowledge the action", in: app,
                                  condition: { detailCopy.label == "已复制" }) else { return }
            // The background UI-test runner cannot read another foreground
            // app's pasteboard on iOS. NativeOutputClipboardTests verifies the
            // real write/read in the app-hosted process; here verify the action
            // and its visible acknowledgement at the largest Dynamic Type.
            capture("history-AX5-copy-feedback-\(index)", app)
            let done = app.buttons["history.detail.done"].firstMatch
            guard require(done.waitForExistence(timeout: 5) && done.isHittable,
                          "Details must have a visible Done action", in: app) else { return }
            done.tap()
            guard await waitUntil("Details should dismiss", in: app, condition: { !done.exists }) else { return }
        }
        let snapshot = try await store.snapshot(expectedGeneration: generation)
        XCTAssertEqual(Set(snapshot.records.map(\.id)), Set(records.map(\.id)))
        XCTAssertEqual(snapshot.records.map(\.filename).sorted(), names.sorted())
        XCTAssertTrue(snapshot.jobs.isEmpty && snapshot.destinations.isEmpty,
                      "Inspecting synthetic history must not create upload jobs or targets.")
    }

    @MainActor private func reveal(_ element: XCUIElement, in app: XCUIApplication, inDetails: Bool = false) -> Bool {
        for _ in 0..<16 {
            let navigation = inDetails ? app.navigationBars["文件详情"].firstMatch : app.navigationBars.firstMatch
            let top = navigation.exists ? navigation.frame.maxY + 8 : app.frame.minY + 80
            let bottom = !inDetails && app.tabBars.firstMatch.exists ? app.tabBars.firstMatch.frame.minY - 8 : app.frame.maxY - 40
            let visible = CGRect(x: app.frame.minX, y: top, width: app.frame.width, height: max(1, bottom - top))
            if element.exists, element.isHittable, visible.contains(element.frame) { return true }
            // Match the corrected upload helper: small, edge-directed motion
            // avoids oscillating past a paragraph at the largest Dynamic Type.
            let needed: CGFloat
            if !element.exists { needed = visible.height * 0.4 }
            else if element.frame.maxY > visible.maxY { needed = element.frame.maxY - visible.maxY + 16 }
            else { needed = element.frame.minY - visible.minY - 16 }
            let distance = min(max(abs(needed), 60), visible.height * 0.45)
            let start = CGPoint(x: app.frame.midX, y: needed > 0 ? visible.maxY - 25 : visible.minY + 25)
            let end = CGPoint(x: app.frame.midX, y: start.y + (needed > 0 ? -distance : distance))
            app.coordinate(withNormalizedOffset: .zero).withOffset(CGVector(dx: start.x, dy: start.y))
                .press(forDuration: 0.05, thenDragTo: app.coordinate(withNormalizedOffset: .zero).withOffset(CGVector(dx: end.x, dy: end.y)))
        }
        return require(false, "Expected the entire control within the visible scroll region", in: app)
    }
    @MainActor private func waitUntil(_ message: String, in app: XCUIApplication, condition: () -> Bool) async -> Bool {
        let deadline = ContinuousClock.now.advanced(by: .seconds(5))
        while !condition() {
            guard ContinuousClock.now < deadline else { return require(false, message, in: app) }
            try? await Task.sleep(for: .milliseconds(100))
        }
        return true
    }
    @MainActor private func require(_ condition: Bool, _ message: String, in app: XCUIApplication) -> Bool {
        guard condition else { capture("history-AX5-failure", app); XCTFail(message); return false }
        return true
    }
    @MainActor private func capture(_ name: String, _ app: XCUIApplication) {
        let screenshot = XCTAttachment(screenshot: app.screenshot()); screenshot.name = name; screenshot.lifetime = .keepAlways; add(screenshot)
        let tree = XCTAttachment(string: app.debugDescription); tree.name = name + " AX"; tree.lifetime = .keepAlways; add(tree)
    }
}
#endif
