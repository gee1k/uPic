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

    @MainActor func testPreviewBottomZoomBarLayoutAndActions() async throws {
        continueAfterFailure = true
        let group = try XCTUnwrap(FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: "group.svend.uPic"))
        let directory = group.appendingPathComponent("HistoryPreviewZoomBarFixtures", isDirectory: true)
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        let store = try LibraryStore(directory: directory, allowsCloudSync: false)
        let generation = try await store.accountGeneration()
        let bytes = UIGraphicsImageRenderer(size: CGSize(width: 320, height: 240)).pngData { context in
            UIColor.systemBlue.setFill(); context.fill(CGRect(x: 0, y: 0, width: 320, height: 240))
            UIColor.white.setFill(); context.fill(CGRect(x: 100, y: 80, width: 120, height: 80))
        }
        let id = UUID()
        let thumbnail = try await store.writeThumbnail(bytes, for: id)
        // Use an RFC 2606 .invalid HTTPS URL so HistoryPreviewRequest.isPublicLink(_:) is true
        // and all three right-side toolbar buttons (Copy, Copy As, Open in Browser) render.
        let record = UploadRecord(id: id, destinationID: UUID(), destinationName: "缩放栏验收",
            pluginID: "test.upic.history-preview", filename: "upic-test-758a83b7.png", mimeType: "image/png",
            byteCount: 2048, url: "https://history-preview-fixture.invalid/upic-test-758a83b7.png", thumbnailName: thumbnail)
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
        let zoomOut = app.buttons["history.preview.zoomOut"].firstMatch
        let zoomLabel = app.staticTexts["history.preview.zoom"].firstMatch
        let zoomIn = app.buttons["history.preview.zoomIn"].firstMatch
        let zoomFit = app.buttons["history.preview.fit"].firstMatch
        let copy = app.buttons["history.preview.copy"].firstMatch
        let copyAs = app.descendants(matching: .any)["history.preview.copyAs"].firstMatch
        let open = app.descendants(matching: .any)["history.preview.open"].firstMatch

        guard require(image.waitForExistence(timeout: 5), "Preview image must appear", in: app),
              require(zoomOut.waitForExistence(timeout: 5), "Zoom Out button must exist", in: app),
              require(zoomLabel.waitForExistence(timeout: 5), "Zoom readout must exist", in: app),
              require(zoomIn.waitForExistence(timeout: 5), "Zoom In button must exist", in: app),
              require(zoomFit.waitForExistence(timeout: 5), "Fit button must exist", in: app),
              require(copy.waitForExistence(timeout: 5), "Copy button must exist", in: app),
              require(copyAs.waitForExistence(timeout: 5), "Copy As menu must exist", in: app),
              require(open.waitForExistence(timeout: 5), "Open in Browser button must exist", in: app) else { return }

        XCTAssertEqual(zoomLabel.label, "100%")
        XCTAssertFalse(zoomOut.isEnabled, "Zoom Out should be disabled at 100%")
        XCTAssertFalse(zoomFit.isEnabled, "Fit should be disabled at 100%")
        XCTAssertTrue(zoomIn.isEnabled, "Zoom In should be enabled at 100%")

        // Verify single-row alignment with no vertical squeezing or horizontal overlap.
        XCTAssertLessThanOrEqual(zoomFit.frame.height, 44, "Fit control must not wrap vertically")
        XCTAssertLessThanOrEqual(zoomLabel.frame.height, 44, "Zoom readout must not wrap vertically")
        XCTAssertEqual(zoomOut.frame.midY, zoomFit.frame.midY, accuracy: 6, "Zoom controls must stay aligned on one row")
        XCTAssertEqual(zoomLabel.frame.midY, zoomIn.frame.midY, accuracy: 6, "Zoom readout and zoom buttons must align")
        XCTAssertLessThanOrEqual(zoomOut.frame.maxX, zoomLabel.frame.minX + 1)
        XCTAssertLessThanOrEqual(zoomLabel.frame.maxX, zoomIn.frame.minX + 1)
        XCTAssertLessThanOrEqual(zoomIn.frame.maxX, zoomFit.frame.minX + 1)
        XCTAssertLessThan(zoomFit.frame.maxX, copy.frame.minX, "Zoom pill must not collide with action pill")
        capture("history-preview-zoombar-100", app)

        zoomIn.tap()
        guard await waitUntil("Zoom In must update zoom readout to 150%", in: app,
                              condition: { zoomLabel.label == "150%" && zoomOut.isEnabled && zoomFit.isEnabled }) else { return }
        capture("history-preview-zoombar-150", app)

        zoomFit.tap()
        guard await waitUntil("Fit must reset zoom readout back to 100%", in: app,
                              condition: { zoomLabel.label == "100%" && !zoomOut.isEnabled && !zoomFit.isEnabled }) else { return }

        let done = app.buttons["history.preview.done"].firstMatch
        done.tap()
        guard await waitUntil("Preview must dismiss", in: app, condition: { !done.exists }) else { return }
    }

    @MainActor func testEmptyFilterStateKeepsFilterBarVisibleAndInteractive() async throws {
        continueAfterFailure = true
        let group = try XCTUnwrap(FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: "group.svend.uPic"))
        let directory = group.appendingPathComponent("HistoryFilterEmptyFixtures", isDirectory: true)
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        let store = try LibraryStore(directory: directory, allowsCloudSync: false)
        let generation = try await store.accountGeneration()
        let record = UploadRecord(destinationID: UUID(), destinationName: "筛选栏验收",
            pluginID: "test.upic.history-filter", filename: "filter-check.png", mimeType: "image/png",
            byteCount: 1024, url: "https://history-filter-fixture.invalid/filter-check.png")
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

        let recordName = app.staticTexts["history.filename.\(record.id.uuidString)"].firstMatch
        let allChip = app.buttons["history.filter.type.all"].firstMatch
        let imagesChip = app.buttons["history.filter.type.images"].firstMatch
        let videosChip = app.buttons["history.filter.type.videos"].firstMatch
        let filesChip = app.buttons["history.filter.type.files"].firstMatch
        guard require(recordName.waitForExistence(timeout: 10), "Initial record must be visible", in: app),
              require(allChip.exists && imagesChip.exists && videosChip.exists && filesChip.exists,
                      "All media type filter chips must be visible", in: app) else { return }

        // Select a category with 0 matches: filter bar must remain visible above the empty state.
        videosChip.tap()
        let emptyHeading = app.staticTexts["没有匹配的记录"].firstMatch
        let resetButton = app.buttons["history.empty.reset"].firstMatch
        guard require(emptyHeading.waitForExistence(timeout: 5), "Empty filter state must appear for 0 matches", in: app),
              require(resetButton.waitForExistence(timeout: 5), "Reset filters button must appear", in: app) else { return }
        XCTAssertTrue(allChip.exists && allChip.isHittable, "All filter chip must stay visible in 0-match state")
        XCTAssertTrue(imagesChip.exists && imagesChip.isHittable, "Images filter chip must stay visible in 0-match state")
        XCTAssertTrue(videosChip.exists && videosChip.isHittable, "Videos filter chip must stay visible in 0-match state")
        XCTAssertTrue(filesChip.exists, "Files filter chip must stay present in 0-match state")
        XCTAssertLessThan(videosChip.frame.maxY, emptyHeading.frame.minY, "Filter bar must remain above empty state")
        capture("history-empty-filter-videos", app)

        // Switching directly to Images from the 0-match state must restore the matching record without reset.
        imagesChip.tap()
        guard require(recordName.waitForExistence(timeout: 5), "Tapping Images chip must immediately show matching image", in: app) else { return }

        // Selecting Other Files (0 matches) and tapping Reset Filters must also restore records.
        filesChip.tap()
        guard require(resetButton.waitForExistence(timeout: 5), "Reset filters button must appear for Files 0-match state", in: app) else { return }
        resetButton.tap()
        guard require(recordName.waitForExistence(timeout: 5), "Reset filters must restore all records", in: app) else { return }
    }

    @MainActor func testCompressedHistoryDisplaysSavingsAcrossGridListAndDetail() async throws {
        continueAfterFailure = true
        let group = try XCTUnwrap(FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: "group.svend.uPic"))
        let directory = group.appendingPathComponent("HistoryCompressionFixtures", isDirectory: true)
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        let store = try LibraryStore(directory: directory, allowsCloudSync: false)
        let generation = try await store.accountGeneration()
        let bytes = UIGraphicsImageRenderer(size: CGSize(width: 240, height: 160)).pngData { context in
            UIColor.systemIndigo.setFill(); context.fill(CGRect(x: 0, y: 0, width: 240, height: 160))
            UIColor.white.setFill(); context.fill(CGRect(x: 70, y: 50, width: 100, height: 60))
        }
        let compressedID = UUID()
        let thumbnail = try await store.writeThumbnail(bytes, for: compressedID)
        let compressed = UploadRecord(
            id: compressedID,
            destinationID: UUID(),
            destinationName: "Cloudflare R2",
            pluginID: "test.upic.history-compression",
            filename: "compressed-photo.webp",
            mimeType: "image/webp",
            byteCount: 1_100_000,
            url: "https://history-compression-fixture.invalid/compressed-photo.webp",
            thumbnailName: thumbnail,
            createdAt: Date(timeIntervalSince1970: 1_796_201_400),
            originalByteCount: 4_200_000,
            uploadedByteCount: 1_100_000
        )
        let plain = UploadRecord(
            id: UUID(),
            destinationID: compressed.destinationID,
            destinationName: "Cloudflare R2",
            pluginID: "test.upic.history-compression",
            filename: "notes.txt",
            mimeType: "text/plain",
            byteCount: 2_048,
            url: "https://history-compression-fixture.invalid/notes.txt",
            createdAt: Date(timeIntervalSince1970: 1_796_200_800)
        )
        try await store.saveRecord(compressed, expectedGeneration: generation)
        try await store.saveRecord(plain, expectedGeneration: generation)

        let app = XCUIApplication()
        app.launchEnvironment["UPIC_TEST_DATA_DIR"] = directory.path
        app.launchEnvironment.removeValue(forKey: "UPIC_TEST_STORAGE_NAME")
        app.launchArguments = ["-AppleLanguages", "(zh-Hans)", "-AppleLocale", "zh_CN"]
        defer { app.terminate() }
        app.launch()

        let history = app.tabBars.buttons["历史"].firstMatch
        guard require(history.waitForExistence(timeout: 20), "History tab must be available", in: app) else { return }
        history.tap()

        let layoutToggle = app.buttons["history.layoutToggle"].firstMatch
        guard require(layoutToggle.waitForExistence(timeout: 10) && layoutToggle.isHittable, "Layout toggle must exist", in: app) else { return }
        if layoutToggle.label == "切换为画廊视图" {
            layoutToggle.tap()
        }

        let gridSavings = app.descendants(matching: .any)["history.savings.\(compressed.id.uuidString)"].firstMatch
        guard require(gridSavings.waitForExistence(timeout: 10), "Compressed grid card must expose savings badge", in: app) else { return }
        XCTAssertTrue(gridSavings.label.contains("→"))
        XCTAssertTrue(gridSavings.label.contains("(-74%)"))
        XCTAssertFalse(app.descendants(matching: .any)["history.savings.\(plain.id.uuidString)"].firstMatch.exists)
        capture("history-compressed-grid", app)

        // Toggle to list layout and verify non-truncated compression row.
        layoutToggle.tap()
        let listSavings = app.descendants(matching: .any)["history.savings.\(compressed.id.uuidString)"].firstMatch
        guard require(listSavings.waitForExistence(timeout: 5), "Compressed list row must expose savings", in: app) else { return }
        XCTAssertTrue(listSavings.label.contains("→"))
        XCTAssertTrue(listSavings.label.contains("(-74%)"))
        XCTAssertTrue(app.frame.contains(listSavings.frame))
        capture("history-compressed-list", app)

        // Open detail sheet and verify full compression savings display.
        let details = app.buttons["history.details.\(compressed.id.uuidString)"].firstMatch
        guard require(details.waitForExistence(timeout: 5) && details.isHittable, "Detail trigger must exist", in: app) else { return }
        details.tap()
        let detailSavings = app.descendants(matching: .any)["history.detail.savings"].firstMatch
        guard require(detailSavings.waitForExistence(timeout: 5), "Detail sheet must expose compression savings", in: app) else { return }
        XCTAssertTrue(detailSavings.label.contains("→"))
        XCTAssertTrue(detailSavings.label.contains("(-74%)"))
        XCTAssertTrue(app.frame.contains(detailSavings.frame))
        capture("history-compressed-detail", app)

        app.buttons["history.detail.done"].firstMatch.tap()
        // Restore default grid mode so subsequent tests start cleanly.
        if layoutToggle.waitForExistence(timeout: 5) && layoutToggle.isHittable {
            layoutToggle.tap()
        }
    }

    @MainActor func testHistoryContextMenuStaysStableAcrossPollIntervals() async throws {
        continueAfterFailure = true
        XCUIDevice.shared.orientation = .portrait
        let group = try XCTUnwrap(FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: "group.svend.uPic"))
        let directory = group.appendingPathComponent("HistoryContextMenuFixtures", isDirectory: true)
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        let store = try LibraryStore(directory: directory, allowsCloudSync: false)
        let generation = try await store.accountGeneration()
        let bytes = UIGraphicsImageRenderer(size: CGSize(width: 240, height: 180)).pngData { context in
            UIColor.systemBlue.setFill(); context.fill(CGRect(x: 0, y: 0, width: 240, height: 180))
            UIColor.white.setFill(); context.fill(CGRect(x: 60, y: 50, width: 120, height: 80))
        }
        let id = UUID()
        let thumbnail = try await store.writeThumbnail(bytes, for: id)
        let record = UploadRecord(
            id: id,
            destinationID: UUID(),
            destinationName: "Cloudflare R2",
            pluginID: "test.upic.history-context-menu",
            filename: "IMG_2589.png",
            mimeType: "image/png",
            byteCount: 8_192,
            url: "https://history-context-menu-fixture.invalid/IMG_2589.png",
            thumbnailName: thumbnail
        )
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

        let card = app.descendants(matching: .any)["history.record.\(record.id.uuidString)"].firstMatch
        guard require(card.waitForExistence(timeout: 10), "History card must appear", in: app) else { return }
        card.press(forDuration: 1.2)

        let openInBrowser = app.buttons["在浏览器中打开"].firstMatch
        let copyAction = app.buttons["复制链接"].firstMatch
        let shareAction = app.buttons["分享链接"].firstMatch
        let deleteAction = app.buttons["删除历史记录"].firstMatch
        guard require(openInBrowser.waitForExistence(timeout: 5), "Context menu must show Open in Browser", in: app),
              require(copyAction.exists && shareAction.exists && deleteAction.exists, "Context menu actions must all appear", in: app) else { return }
        capture("history-context-menu-open", app)

        let initialFrame = openInBrowser.frame
        // Hold the context menu open across >3 poll cycles (AppModel polls every 1s).
        // Unchanged polls must not invalidate SwiftUI state or recreate the menu.
        for sample in 1...6 {
            try await Task.sleep(for: .milliseconds(500))
            guard require(openInBrowser.exists && openInBrowser.isHittable,
                          "Context menu must remain open and hittable on sample \(sample)", in: app) else { return }
            XCTAssertEqual(openInBrowser.frame.minY, initialFrame.minY, accuracy: 2,
                           "Context menu row geometry must stay stable across poll intervals")
        }
        capture("history-context-menu-after-3s", app)
    }

    @MainActor func testAX5HistoryShowsFullNamesCopyControlsAndReadableDetails() async throws {
        continueAfterFailure = true
        XCUIDevice.shared.orientation = .portrait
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
            XCTAssertGreaterThanOrEqual(copy.frame.width, 43.9)
            XCTAssertGreaterThanOrEqual(copy.frame.height, 43.9)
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
