#if os(macOS)
import AppKit
import CoreGraphics
import Darwin
import Foundation
import ImageIO
import UniformTypeIdentifiers
import XCTest
import UPicData
import UPicDomain

/// Real macOS navigation using a UUID-scoped local history store. The thumbnail
/// is generated here and its original URL has an unsupported scheme, so neither
/// preview nor Retry can request a remote image. No upload or purchase is made.
final class MacHistoryPreviewUITests: XCTestCase {
    @MainActor func testHistoryThumbnailAndDetailOpenPreviewAndKeepFallbackOnRetry() async throws {
        continueAfterFailure = true
        let applicationURL = try exactBuiltApplicationURL()
        for running in NSRunningApplication.runningApplications(withBundleIdentifier: "com.svend.uPic.macos") {
            guard running.bundleURL?.resolvingSymlinksInPath() == applicationURL else {
                throw MacHistoryPreviewFixtureError("Another installation is running; never launch this test into its real library.")
            }
        }
        let user = try XCTUnwrap(getpwuid(getuid()))
        let home = URL(fileURLWithPath: String(cString: user.pointee.pw_dir), isDirectory: true)
        let directory = home.appendingPathComponent("Library/Application Support/uPic-UI-Fixtures/MacHistoryPreviewFixtures", isDirectory: true)
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        let store = try LibraryStore(directory: directory, allowsCloudSync: false)
        let generation = try await store.accountGeneration()
        let bytes = try thumbnailPNG()
        let id = UUID()
        let thumbnailName = try await store.writeThumbnail(bytes, for: id)
        let record = UploadRecord(id: id, destinationID: UUID(), destinationName: "本机预览验收",
            pluginID: "test.upic.history-preview", filename: "照片预览.png", mimeType: "image/png",
            byteCount: Int64(bytes.count), url: "upic-preview-fixture://image.png", thumbnailName: thumbnailName,
            createdAt: Date(timeIntervalSince1970: 1_791_374_400))
        try await store.saveRecord(record, expectedGeneration: generation)
        let initial = try await store.snapshot(expectedGeneration: generation)
        XCTAssertEqual(initial.records.map(\.id), [record.id])
        XCTAssertTrue(initial.destinations.isEmpty && initial.jobs.isEmpty)

        let app = XCUIApplication()
        app.launchEnvironment["UPIC_TEST_DATA_DIR"] = directory.path
        app.launchEnvironment.removeValue(forKey: "UPIC_TEST_STORAGE_NAME")
        app.launchArguments = ["-AppleLanguages", "(zh-Hans)", "-AppleLocale", "zh_CN"]
        // Leave only this small synthetic UUID store as reproducible evidence.
        // SwiftData may still own SQLite files during teardown; do not unlink it.
        attach("mac-history-preview-fixture", text: "Exact application: \(applicationURL.path)\nIsolated library: \(directory.path)\nRecord: \(record.id.uuidString)\nOriginal URL: \(record.url)\nPNG bytes: \(bytes.count)\nCloud sync: disabled\nJobs: 0\nDestinations: 0")
        defer { app.terminate() }
        app.launch()
        let running = NSRunningApplication.runningApplications(withBundleIdentifier: "com.svend.uPic.macos")
        guard require(running.count == 1 && running.first?.bundleURL?.resolvingSymlinksInPath() == applicationURL,
                      "Only this exact Debug-UITesting app may run", app: app) else { return }
        let upload = app.descendants(matching: .any)["upload.page"].firstMatch
        let initiallyVisible = upload.waitForExistence(timeout: 4)
        if !initiallyVisible {
            // XCTest can launch with a non-default launch mode. It must respect
            // that suppression; use a real user-facing command for admission.
            guard reopenFromStatusMenu(app) else { return }
        }
        guard require(upload.waitForExistence(timeout: 15),
                      "An explicit window request must show the isolated app's content", app: app) else { return }
        guard await verifyActivationPolicy(.regular, app: app, context: "An open primary window must show its Dock icon") else { return }
        attach("mac-history-preview-initial-window-admission", text:
            "Window visible before explicit opening: \(initiallyVisible)\nIf suppressed: native status-menu open used\nXCTest launch does not prove a default Dock/Finder launch mode.")
        capture("mac-history-preview-initial-window", app: app)
        let history = app.toolbars.descendants(matching: .any)
            .matching(NSPredicate(format: "label == %@", "历史")).firstMatch
        guard require(history.waitForExistence(timeout: 5) && history.isHittable,
                      "The native History toolbar item must be available", app: app) else { return }
        history.click()
        let thumbnail = app.buttons["history.preview.\(record.id.uuidString)"].firstMatch
        guard require(thumbnail.waitForExistence(timeout: 10) && thumbnail.isHittable,
                      "The synthetic history thumbnail must be clickable", app: app) else { return }
        capture("mac-history-preview-list", app: app)
        thumbnail.click()
        guard await verifyPreviewAndRetry(app, evidencePrefix: "mac-history-preview-thumbnail") else { return }
        guard await closePreview(app) else { return }
        guard require(thumbnail.exists && thumbnail.isHittable,
                      "Closing the preview must return to the same history row", app: app) else { return }

        // Select the row's filename, then use the regular detail action. Opening
        // metadata is distinct from clicking the thumbnail's image preview.
        let row = app.staticTexts["history.record.\(record.id.uuidString)"].firstMatch
        guard require(row.waitForExistence(timeout: 5) && row.isHittable,
                      "The synthetic row must remain selectable", app: app) else { return }
        row.click()
        let openSelected = app.buttons["history.openSelected"].firstMatch
        guard await waitUntil("Selecting a row must enable the metadata detail action", app: app,
                              condition: { openSelected.exists && openSelected.isEnabled && openSelected.isHittable }) else { return }
        openSelected.click()
        let filename = app.staticTexts["history.detail.filename"].firstMatch
        let url = app.staticTexts["history.detail.url"].firstMatch
        let detailDone = app.buttons["history.detail.done"].firstMatch
        let detailPreview = app.buttons["history.detail.preview"].firstMatch
        guard require(filename.waitForExistence(timeout: 5) && textValue(filename) == record.filename,
                      "Metadata must show the complete original filename", app: app),
              require(url.exists && textValue(url) == record.url,
                      "Metadata must show only the synthetic unsupported URL", app: app),
              require(detailDone.isHittable && detailPreview.isHittable,
                      "Details must expose a visible preview and closing action", app: app) else { return }
        XCTAssertTrue(app.buttons["history.detail.copy"].firstMatch.exists)
        XCTAssertTrue(app.buttons["history.detail.share"].firstMatch.exists)
        XCTAssertFalse(app.buttons["history.detail.open"].firstMatch.exists,
                       "The unsupported fixture must never expose a browser-opening action")
        capture("mac-history-preview-details", app: app)
        detailPreview.click()
        guard await verifyPreviewAndRetry(app, evidencePrefix: "mac-history-preview-from-details"),
              await closePreview(app) else { return }
        guard require(detailDone.exists && detailDone.isHittable && textValue(filename) == record.filename,
                      "Closing a nested preview must return to its metadata sheet", app: app) else { return }
        capture("mac-history-preview-return-to-details", app: app)
        detailDone.click()
        guard await waitUntil("Metadata sheet must dismiss normally", app: app,
                              condition: { !detailDone.exists && thumbnail.exists && thumbnail.isHittable }) else { return }

        // The Window command remains available while the primary window exists.
        // Closing the primary window removes Dock / app-menu presence; reopen
        // through the status item instead of artificially activating the app.
        guard await verifyActivationPolicy(.regular, app: app, context: "Dismissing detail and preview sheets must retain Dock presence"),
              reopenFromWindowMenu(app),
              await verifyReopenedHistory(app, thumbnail: thumbnail, evidence: "mac-history-preview-native-window-command"),
              await closeMainWindow(app), reopenFromStatusMenu(app) else { return }
        guard await verifyReopenedHistory(app, thumbnail: thumbnail,
                                         evidence: "mac-history-preview-status-window-reopened") else { return }

        // Hide and minimize preserve the still-open primary window's Dock entry.
        app.typeKey("h", modifierFlags: .command)
        guard await waitUntil("Hide must put the app in the background", app: app,
                              condition: { app.state == .runningBackground }),
              await verifyActivationPolicy(.regular, app: app, context: "Hide must keep the Dock entry"),
              reopenFromStatusMenu(app),
              await verifyReopenedHistory(app, thumbnail: thumbnail, evidence: "mac-dock-hidden-window-restored") else { return }
        app.typeKey("m", modifierFlags: .command)
        guard await verifyActivationPolicy(.regular, app: app, context: "Minimize must keep the Dock entry"),
              reopenFromStatusMenu(app),
              await verifyReopenedHistory(app, thumbnail: thumbnail, evidence: "mac-dock-minimized-window-restored"),
              await closeMainWindow(app), reopenFromStatusMenu(app),
              await verifyReopenedHistory(app, thumbnail: thumbnail, evidence: "mac-dock-second-close-reopen") else { return }

        // A background launch deliberately has no scene. The record appears
        // in the status menu before an explicit opening action, proving that
        // model preparation alone must not show a window. This is not a Finder
        // receipt or end-to-end upload test.
        app.terminate()
        app.launchArguments.append("--background-upload")
        app.launch()
        let backgroundStatus = app.descendants(matching: .any)["upic.status"].firstMatch
        guard require(backgroundStatus.waitForExistence(timeout: 10) && backgroundStatus.isHittable,
                      "Background launch must expose its status item", app: app) else { return }
        guard await verifyActivationPolicy(.accessory, app: app,
                                          context: "Background cold launch must have no Dock entry") else { return }
        backgroundStatus.click()
        guard require(app.menuItems[record.filename].firstMatch.waitForExistence(timeout: 10),
                      "Background model preparation must load the synthetic record into the status menu", app: app),
              require(app.windows.count == 0,
                      "Background preparation must preserve main-window suppression", app: app) else { return }
        capture("mac-history-preview-background-launch-suppressed", app: app)
        let backgroundOpen = app.menuItems["打开 uPic"].firstMatch
        guard require(backgroundOpen.exists && backgroundOpen.isHittable,
                      "An explicit status-menu open must remain available during background launch", app: app) else { return }
        backgroundOpen.click()
        guard await verifyReopenedHistory(app, thumbnail: thumbnail,
                                         evidence: "mac-history-preview-background-explicit-open") else { return }

        let result = try await store.snapshot(expectedGeneration: generation)
        XCTAssertEqual(result.records.map(\.id), [record.id])
        XCTAssertEqual(result.records.map(\.url), [record.url])
        XCTAssertEqual(result.records.map(\.filename), [record.filename])
        XCTAssertTrue(result.jobs.isEmpty && result.destinations.isEmpty,
                      "Preview, retry and closing must never create jobs or destinations")
        let remainingThumbnail = try await store.thumbnailData(for: record, expectedGeneration: generation)
        XCTAssertEqual(remainingThumbnail, bytes,
                       "Preview must preserve the original local thumbnail bytes")
        capture("mac-history-preview-closed", app: app)
        attach("mac-history-preview-terminal-state", text: "Preview entry: history thumbnail and metadata thumbnail\nRetry: saved thumbnail preserved\nNested close: returned to metadata\nFinal close: returned to history\nInitial window visible before command: \(initiallyVisible)\nNative Window command: one existing primary window\nStatus menu: reopened after two closes\nDock: regular while open, accessory after close and background cold launch\nHide/minimize: regular, status-menu action restored the same history\nBackground cold launch: loaded record while main window suppressed\nBackground explicit open: opened from status menu\nRecord IDs: \(result.records.map(\.id))\nRecords: \(result.records.count)\nJobs: \(result.jobs.count)\nDestinations: \(result.destinations.count)\nOriginal URL uses an unsupported scheme; no remote request is possible.\nDefault Dock/Finder cold launch is not proven by XCTest.launch.")
    }

    @MainActor func testSpaceKeyOpensAndDismissesPreviewAndRestoresFocus() async throws {
        continueAfterFailure = true
        let applicationURL = try exactBuiltApplicationURL()
        for running in NSRunningApplication.runningApplications(withBundleIdentifier: "com.svend.uPic.macos") {
            guard running.bundleURL?.resolvingSymlinksInPath() == applicationURL else {
                throw MacHistoryPreviewFixtureError("Another installation is running; never launch this test into its real library.")
            }
        }
        let user = try XCTUnwrap(getpwuid(getuid()))
        let home = URL(fileURLWithPath: String(cString: user.pointee.pw_dir), isDirectory: true)
        let directory = home.appendingPathComponent("Library/Application Support/uPic-UI-Fixtures/MacHistoryPreviewFixtures", isDirectory: true)
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        let store = try LibraryStore(directory: directory, allowsCloudSync: false)
        let generation = try await store.accountGeneration()
        let bytes = try thumbnailPNG()
        let id = UUID()
        let thumbnailName = try await store.writeThumbnail(bytes, for: id)
        let record = UploadRecord(id: id, destinationID: UUID(), destinationName: "空格预览验收",
            pluginID: "test.upic.history-preview", filename: "空格快捷键预览.png", mimeType: "image/png",
            byteCount: Int64(bytes.count), url: "upic-preview-fixture://space.png", thumbnailName: thumbnailName,
            createdAt: Date(timeIntervalSince1970: 1_791_374_400))
        try await store.saveRecord(record, expectedGeneration: generation)

        let app = XCUIApplication()
        app.launchEnvironment["UPIC_TEST_DATA_DIR"] = directory.path
        app.launchEnvironment.removeValue(forKey: "UPIC_TEST_STORAGE_NAME")
        app.launchArguments = ["-AppleLanguages", "(zh-Hans)", "-AppleLocale", "zh_CN"]
        defer { app.terminate() }
        app.launch()

        let upload = app.descendants(matching: .any)["upload.page"].firstMatch
        if !upload.waitForExistence(timeout: 4) {
            guard reopenFromStatusMenu(app) else { return }
        }
        guard require(upload.waitForExistence(timeout: 15),
                      "Main window must open for Space preview regression test", app: app) else { return }

        let history = app.toolbars.descendants(matching: .any)
            .matching(NSPredicate(format: "label == %@", "历史")).firstMatch
        guard require(history.waitForExistence(timeout: 5) && history.isHittable,
                      "History toolbar item must be available", app: app) else { return }
        history.click()

        // Ensure deterministic starting state in Grid layout.
        let gridButton = app.descendants(matching: .any)
            .matching(NSPredicate(format: "label == %@", "切换为画廊视图")).firstMatch
        if gridButton.waitForExistence(timeout: 3) && gridButton.isHittable {
            gridButton.click()
        }

        let recordLabel = app.staticTexts["history.record.\(record.id.uuidString)"].firstMatch
        guard require(recordLabel.waitForExistence(timeout: 10) && recordLabel.isHittable,
                      "Synthetic history record must be visible", app: app) else { return }

        let previewDone = app.buttons["history.preview.done"].firstMatch
        let previewImage = app.images["history.preview.image"].firstMatch
        let previewZoom = app.staticTexts["history.preview.zoom"].firstMatch
        let previewCopyAs = app.descendants(matching: .any)["history.preview.copyAs"].firstMatch

        // 1. Grid mode: select record -> Space opens preview -> zoom shortcuts still work ->
        // Space closes preview -> without clicking anything, Space reopens preview -> Esc closes preview.
        recordLabel.click()
        app.typeKey(.space, modifierFlags: [])
        guard require(previewDone.waitForExistence(timeout: 5) && previewImage.waitForExistence(timeout: 5),
                      "Pressing Space on a selected grid record must open HistoryPreviewView", app: app),
              require(previewCopyAs.waitForExistence(timeout: 5) && previewCopyAs.isHittable,
                      "Preview footer must expose Copy As menu", app: app) else { return }

        // Verify zoom shortcuts (⌘+, ⌘-, ⌘0) keep working while Space monitor is active.
        if previewZoom.waitForExistence(timeout: 3) {
            XCTAssertEqual(textValue(previewZoom), "100%")
            app.typeKey("+", modifierFlags: .command)
            guard await waitUntil("⌘+ must zoom in inside HistoryPreviewView", app: app,
                                  condition: { self.textValue(previewZoom) == "150%" }) else { return }
            app.typeKey("-", modifierFlags: .command)
            guard await waitUntil("⌘- must zoom out inside HistoryPreviewView", app: app,
                                  condition: { self.textValue(previewZoom) == "100%" }) else { return }
            app.typeKey("+", modifierFlags: .command)
            guard await waitUntil("⌘+ must zoom in before ⌘0 reset", app: app,
                                  condition: { self.textValue(previewZoom) == "150%" }) else { return }
            app.typeKey("0", modifierFlags: .command)
            guard await waitUntil("⌘0 must reset zoom to 100%", app: app,
                                  condition: { self.textValue(previewZoom) == "100%" }) else { return }
        }

        // Pressing Space inside HistoryPreviewView must dismiss it.
        app.typeKey(.space, modifierFlags: [])
        guard await waitUntil("Pressing Space inside HistoryPreviewView must dismiss it", app: app,
                              condition: { !previewDone.exists && app.sheets.count == 0 }) else { return }
        capture("mac-history-preview-space-closed-grid", app: app)

        // Focus must return cleanly to History grid so Space immediately reopens preview.
        app.typeKey(.space, modifierFlags: [])
        guard require(previewDone.waitForExistence(timeout: 5) && previewImage.waitForExistence(timeout: 5),
                      "Pressing Space again after closing must reopen HistoryPreviewView without clicking", app: app) else { return }

        // Esc must still dismiss preview cleanly.
        app.typeKey(.escape, modifierFlags: [])
        guard await waitUntil("Pressing Esc must still dismiss HistoryPreviewView", app: app,
                              condition: { !previewDone.exists && app.sheets.count == 0 }) else { return }

        // 2. List / Table mode: switch layout -> select row -> Space opens -> Space closes -> Space reopens -> Space closes.
        let listButton = app.descendants(matching: .any)
            .matching(NSPredicate(format: "label == %@", "切换为列表视图")).firstMatch
        if listButton.waitForExistence(timeout: 3) && listButton.isHittable {
            listButton.click()
            let tableRowLabel = app.staticTexts["history.record.\(record.id.uuidString)"].firstMatch
            guard require(tableRowLabel.waitForExistence(timeout: 5) && tableRowLabel.isHittable,
                          "Switching to list view must show the synthetic row", app: app) else { return }
            tableRowLabel.click()
            app.typeKey(.space, modifierFlags: [])
            guard require(previewDone.waitForExistence(timeout: 5) && previewImage.waitForExistence(timeout: 5),
                          "Pressing Space on a selected table row must open HistoryPreviewView", app: app) else { return }
            app.typeKey(.space, modifierFlags: [])
            guard await waitUntil("Pressing Space inside preview opened from table must dismiss it", app: app,
                                  condition: { !previewDone.exists && app.sheets.count == 0 }) else { return }
            app.typeKey(.space, modifierFlags: [])
            guard require(previewDone.waitForExistence(timeout: 5),
                          "Focus must return cleanly to History table so Space reopens preview", app: app) else { return }
            app.typeKey(.space, modifierFlags: [])
            guard await waitUntil("Pressing Space must dismiss reopened table preview", app: app,
                                  condition: { !previewDone.exists && app.sheets.count == 0 }) else { return }
            if gridButton.exists && gridButton.isHittable { gridButton.click() }
        }

        // 3. Nested preview from Details sheet: Space must dismiss ONLY preview and leave Details open.
        let openSelected = app.buttons["history.openSelected"].firstMatch
        guard require(openSelected.waitForExistence(timeout: 5) && openSelected.isEnabled && openSelected.isHittable,
                      "Detail action must remain enabled for the selected record", app: app) else { return }
        openSelected.click()
        let detailDone = app.buttons["history.detail.done"].firstMatch
        let detailPreview = app.buttons["history.detail.preview"].firstMatch
        guard require(detailDone.waitForExistence(timeout: 5) && detailPreview.isHittable,
                      "Details sheet must open with preview action", app: app) else { return }
        detailPreview.click()
        guard require(previewDone.waitForExistence(timeout: 5),
                      "Nested preview must open from Details sheet", app: app) else { return }
        app.typeKey(.space, modifierFlags: [])
        guard await waitUntil("Pressing Space in nested preview must dismiss preview only", app: app,
                              condition: { !previewDone.exists && app.sheets.count == 1 && detailDone.exists && detailDone.isHittable }) else { return }
        app.typeKey(.escape, modifierFlags: [])
        guard await waitUntil("Pressing Esc must dismiss Details sheet", app: app,
                              condition: { !detailDone.exists && app.sheets.count == 0 }) else { return }

        let result = try await store.snapshot(expectedGeneration: generation)
        XCTAssertEqual(result.records.map(\.id), [record.id])
        XCTAssertTrue(result.jobs.isEmpty && result.destinations.isEmpty)
    }

    @MainActor private func verifyPreviewAndRetry(_ app: XCUIApplication, evidencePrefix: String) async -> Bool {
        let image = app.images["history.preview.image"].firstMatch
        let retry = app.buttons["history.preview.retry"].firstMatch
        let done = app.buttons["history.preview.done"].firstMatch
        let copyAs = app.descendants(matching: .any)["history.preview.copyAs"].firstMatch
        guard require(image.waitForExistence(timeout: 5),
                      "The actual local image must be exposed in preview", app: app),
              require(retry.waitForExistence(timeout: 5) && retry.isHittable,
                      "An unavailable original must offer a visible retry", app: app),
              require(done.exists && done.isHittable,
                      "Preview must have a visible closing action", app: app),
              require(copyAs.exists && copyAs.isHittable,
                      "Preview must expose Copy As format menu", app: app) else { return false }
        if let sheet = app.sheets.allElementsBoundByIndex.last {
            XCTAssertTrue(sheet.frame.contains(done.frame), "The complete preview footer must remain inside its sheet")
        }
        XCTAssertGreaterThan(image.frame.width, 200)
        XCTAssertGreaterThan(image.frame.height, 100)
        XCTAssertEqual(image.label, "照片预览.png")
        capture(evidencePrefix + "-fallback", app: app)
        retry.click()
        guard await waitUntil("Retry must finish and keep the saved thumbnail visible", app: app,
                              condition: { image.exists && retry.exists && retry.isHittable
                                  && !app.descendants(matching: .any)["history.preview.loading"].firstMatch.exists }) else { return false }
        XCTAssertTrue(done.isHittable)
        capture(evidencePrefix + "-retry", app: app)
        return true
    }

    @MainActor private func closePreview(_ app: XCUIApplication) async -> Bool {
        let done = app.buttons["history.preview.done"].firstMatch
        guard require(done.exists && done.isHittable, "Preview must remain dismissible", app: app) else { return false }
        done.click()
        return await waitUntil("Preview must close without leaving a stale presentation", app: app,
                               condition: { !done.exists })
    }

    @MainActor private func closeMainWindow(_ app: XCUIApplication) async -> Bool {
        guard require(app.windows.count == 1 && app.sheets.count == 0,
                      "Only the main window may remain before a lifecycle close", app: app) else { return false }
        app.typeKey("w", modifierFlags: .command)
        guard await waitUntil("Closing the main window must leave the process without a content window", app: app,
                               condition: { app.windows.count == 0 &&
                                   (app.state == .runningForeground || app.state == .runningBackground) }) else { return false }
        return await verifyActivationPolicy(.accessory, app: app, context: "Closing the primary window must hide its Dock icon")
    }

    @MainActor private func reopenFromStatusMenu(_ app: XCUIApplication) -> Bool {
        let status = app.descendants(matching: .any)["upic.status"].firstMatch
        guard require(status.waitForExistence(timeout: 5) && status.isHittable,
                      "The status item must remain available with no Dock icon", app: app) else { return false }
        status.click()
        let open = app.menuItems["打开 uPic"].firstMatch
        guard require(open.waitForExistence(timeout: 5) && open.isHittable,
                      "The status menu must expose its primary-window action", app: app) else { return false }
        open.click()
        return true
    }

    @MainActor private func verifyActivationPolicy(_ expected: NSApplication.ActivationPolicy,
                                                  app: XCUIApplication, context: String) async -> Bool {
        let passed = await waitUntil(context, app: app) {
            let running = NSRunningApplication.runningApplications(withBundleIdentifier: "com.svend.uPic.macos")
            return running.count == 1 && running.first?.activationPolicy == expected
        }
        if passed { attach("mac-dock-policy", text: "\(context): \(expected.rawValue)") }
        return passed
    }

    @MainActor private func reopenFromWindowMenu(_ app: XCUIApplication) -> Bool {
        app.activate()
        let windowMenu = app.menuBars.menuBarItems.matching(
            NSPredicate(format: "title IN %@", ["Window", "窗口"])).firstMatch
        guard require(windowMenu.waitForExistence(timeout: 5),
                      "The native Window menu must be available", app: app) else { return false }
        windowMenu.click()
        let reopen = windowMenu.menuItems["uPic"].firstMatch
        guard require(reopen.waitForExistence(timeout: 5) && reopen.isHittable,
                      "The uPic window command must be clickable", app: app) else { return false }
        reopen.click()
        return true
    }

    @MainActor private func verifyReopenedHistory(_ app: XCUIApplication, thumbnail: XCUIElement,
                                                 evidence: String) async -> Bool {
        guard require(app.windows.firstMatch.waitForExistence(timeout: 10) && app.windows.count == 1,
                      "A reopen command must create exactly one content window", app: app) else { return false }
        guard await verifyActivationPolicy(.regular, app: app,
                                          context: "Reopening the primary window must restore Dock presence") else { return false }
        let history = app.toolbars.descendants(matching: .any)
            .matching(NSPredicate(format: "label == %@", "历史")).firstMatch
        guard require(history.waitForExistence(timeout: 5) && history.isHittable,
                      "The reopened content must have native navigation", app: app) else { return false }
        history.click()
        guard require(thumbnail.waitForExistence(timeout: 10) && thumbnail.isHittable,
                      "Reopening must preserve the same synthetic history", app: app) else { return false }
        capture(evidence, app: app)
        return true
    }

    @MainActor private func waitUntil(_ message: String, app: XCUIApplication, condition: () -> Bool) async -> Bool {
        let deadline = ContinuousClock.now.advanced(by: .seconds(8))
        while !condition() {
            guard ContinuousClock.now < deadline else { return require(false, message, app: app) }
            try? await Task.sleep(for: .milliseconds(100))
        }
        return true
    }

    @MainActor private func require(_ condition: Bool, _ message: String, app: XCUIApplication) -> Bool {
        guard condition else { capture("mac-history-preview-failure", app: app); XCTFail(message); return false }
        return true
    }

    @MainActor private func capture(_ name: String, app: XCUIApplication) {
        attach(name + "-accessibility", text: app.debugDescription)
        // A native sheet may extend below its host window. Capture the active
        // (deepest) sheet itself, so the preview footer is never cropped away.
        let window = app.windows.firstMatch
        let menu = app.menus.allElementsBoundByIndex.first { !$0.frame.isEmpty && $0.isHittable }
        let surface = app.sheets.allElementsBoundByIndex.last ?? (window.exists ? window : menu)
        if let surface, surface.exists {
            let screenshot = XCTAttachment(screenshot: surface.screenshot())
            screenshot.name = name; screenshot.lifetime = .keepAlways; add(screenshot)
        }
    }

    @MainActor private func attach(_ name: String, text: String) {
        let attachment = XCTAttachment(string: text)
        attachment.name = name; attachment.lifetime = .keepAlways; add(attachment)
    }

    @MainActor private func textValue(_ element: XCUIElement) -> String {
        // AppKit text exposes AXValue whereas labelled images expose AXLabel.
        element.value as? String ?? element.label
    }

    private func thumbnailPNG() throws -> Data {
        let context = try XCTUnwrap(CGContext(data: nil, width: 240, height: 160, bitsPerComponent: 8,
            bytesPerRow: 240 * 4, space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        context.setFillColor(CGColor(red: 0.05, green: 0.65, blue: 0.7, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: 240, height: 160))
        context.setFillColor(CGColor(gray: 1, alpha: 1))
        context.fill(CGRect(x: 80, y: 50, width: 80, height: 60))
        let image = try XCTUnwrap(context.makeImage())
        let data = NSMutableData()
        let destination = try XCTUnwrap(CGImageDestinationCreateWithData(data, UTType.png.identifier as CFString, 1, nil))
        CGImageDestinationAddImage(destination, image, nil)
        guard CGImageDestinationFinalize(destination) else { throw MacHistoryPreviewFixtureError("Cannot create synthetic PNG thumbnail.") }
        return data as Data
    }

    private func exactBuiltApplicationURL() throws -> URL {
        var ancestor = Bundle(for: Self.self).bundleURL.resolvingSymlinksInPath()
        while ancestor.path != "/" && ancestor.pathExtension != "app" { ancestor.deleteLastPathComponent() }
        guard ancestor.lastPathComponent.hasSuffix("-Runner.app"),
              ancestor.deletingLastPathComponent().lastPathComponent == "Debug-UITesting" else {
            throw MacHistoryPreviewFixtureError("The exact Debug-UITesting runner cannot be resolved.")
        }
        let expected = ancestor.deletingLastPathComponent().appendingPathComponent("uPic.app", isDirectory: true)
            .resolvingSymlinksInPath()
        guard let bundle = Bundle(url: expected), bundle.bundleIdentifier == "com.svend.uPic.macos",
              let executable = bundle.executableURL, FileManager.default.isExecutableFile(atPath: executable.path) else {
            throw MacHistoryPreviewFixtureError("The matching test app is unavailable; never fall back to an installed application.")
        }
        return expected
    }
}

private struct MacHistoryPreviewFixtureError: LocalizedError {
    let message: String
    init(_ message: String) { self.message = message }
    var errorDescription: String? { message }
}
#endif
