#if os(iOS)
import Foundation
import UIKit
import XCTest
import UPicData
import UPicDomain
import UPicPlugins

/// Two failed local jobs, never an upload or a purchase. The fixture plugin
/// has no network permissions and the only retry interaction is cancelled.
final class UploadAccessibilityUITests: XCTestCase {
    @MainActor func testAX5FailedJobsShowFullNamesErrorsAndSeparateRetryActions() async throws {
        try await verifyFailedJobLayout(accessibilitySize: true)
    }

    @MainActor func testDefaultFailedJobsKeepIdentityActionsAlignedWhenErrorsExpand() async throws {
        try await verifyFailedJobLayout(accessibilitySize: false)
    }

    @MainActor func testTappingChoosePhotosAndChooseFilesNeverShiftsOrOverlapsHeroCards() async throws {
        continueAfterFailure = true
        let group = try XCTUnwrap(FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: "group.svend.uPic"))
        let directory = group.appendingPathComponent("UploadHeroStabilityFixtures", isDirectory: true)
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        let store = try LibraryStore(directory: directory, allowsCloudSync: false)
        let catalog = try PluginCatalog(rootDirectory: directory.appendingPathComponent("Plugins"))
        let source = directory.appendingPathComponent("synthetic.upicplugin", isDirectory: true)
        try FileManager.default.createDirectory(at: source, withIntermediateDirectories: true)
        let manifest = PluginManifest(id: "test.upic.hero-stability", name: "英雄区稳定性测试", version: "1.0.0",
            publisher: "Local UI tests", description: "No network access")
        XCTAssertTrue(manifest.allowedHosts.isEmpty && manifest.endpointFields.isEmpty)
        try JSONEncoder().encode(manifest).write(to: source.appendingPathComponent("manifest.json"))
        try Data("function prepareUpload(){throw new Error('UI_ONLY');} function finishUpload(){throw new Error('UI_ONLY');}".utf8)
            .write(to: source.appendingPathComponent("plugin.js"))
        let package = try await catalog.install(from: source)
        try await catalog.setTrusted(package, trusted: true)
        let generation = try await store.accountGeneration()
        let target = try await store.saveDestination(Destination(name: "Cloudflare R2", pluginID: manifest.id),
            intent: .create, expectedGeneration: generation)
        let batch = UUID()
        let jobs = ["IMG_1274.png", "IMG_1278.PNG"].enumerated().map { index, name in
            UploadJob(batchID: batch, position: index, destination: target, pluginVersion: manifest.version,
                      filename: name, stagedFileName: UUID().uuidString + ".png", objectKey: name,
                      state: .succeeded, resultURL: "https://example.invalid/\(name)")
        }
        try await store.saveJobs(jobs, expectedGeneration: generation)
        try await store.savePreferences(AppPreferences(defaultDestinationID: target.id, copyAfterUpload: false), expectedGeneration: generation)

        let app = XCUIApplication()
        app.launchEnvironment["UPIC_TEST_DATA_DIR"] = directory.path
        app.launchEnvironment.removeValue(forKey: "UPIC_TEST_STORAGE_NAME")
        app.launchArguments = ["-AppleLanguages", "(zh-Hans)", "-AppleLocale", "zh_CN"]
        defer { app.terminate() }
        app.launch()

        guard require(app.descendants(matching: .any)["upload.page"].firstMatch.waitForExistence(timeout: 20),
                      "Upload page did not open", in: app) else { return }

        let destinationCard = app.buttons["upload.destination"].firstMatch
        let photosButton = app.buttons["upload.choosePhotos"].firstMatch
        let filesButton = app.buttons["upload.chooseFiles"].firstMatch
        let pasteButton = app.buttons["upload.pasteAndUpload"].firstMatch
        let remoteURLButton = app.buttons["upload.fromURL"].firstMatch

        for (label, element) in [("destination", destinationCard), ("choosePhotos", photosButton),
                                 ("chooseFiles", filesButton), ("pasteAndUpload", pasteButton),
                                 ("fromURL", remoteURLButton)] {
            guard require(element.waitForExistence(timeout: 5), "Missing hero control: \(label)", in: app) else { return }
        }

        let baselineDestination = destinationCard.frame
        let baselinePhotos = photosButton.frame
        let baselineFiles = filesButton.frame
        let baselinePaste = pasteButton.frame
        let baselineRemote = remoteURLButton.frame

        func assertHeroLayoutClean(_ phase: String) {
            let dest = destinationCard.frame
            let photos = photosButton.frame
            let files = filesButton.frame
            let paste = pasteButton.frame
            let remote = remoteURLButton.frame

            XCTAssertFalse(dest.intersects(photos), "\(phase): destination card must never overlap Choose Photos")
            XCTAssertFalse(photos.intersects(files), "\(phase): Choose Photos must never overlap Choose Files")
            XCTAssertFalse(photos.intersects(paste), "\(phase): Choose Photos must never overlap Paste & Upload")
            XCTAssertFalse(files.intersects(paste), "\(phase): Choose Files and Paste & Upload must not overlap")
            XCTAssertFalse(files.intersects(remote), "\(phase): Choose Files must never overlap Upload from URL")
            XCTAssertLessThan(dest.maxY, photos.minY, "\(phase): Choose Photos must sit below destination card")
            XCTAssertLessThan(photos.maxY, files.minY, "\(phase): Choose Files must sit below Choose Photos")
            XCTAssertEqual(files.minY, paste.minY, accuracy: 1.5, "\(phase): secondary tiles must remain vertically aligned")
            XCTAssertEqual(dest.minY, baselineDestination.minY, accuracy: 1.5, "\(phase): destination card must not shift vertically")
            XCTAssertEqual(photos.minY, baselinePhotos.minY, accuracy: 1.5, "\(phase): Choose Photos must not shift vertically")
            XCTAssertEqual(files.minY, baselineFiles.minY, accuracy: 1.5, "\(phase): Choose Files must not shift vertically")
            XCTAssertEqual(paste.minY, baselinePaste.minY, accuracy: 1.5, "\(phase): Paste & Upload must not shift vertically")
            XCTAssertEqual(remote.minY, baselineRemote.minY, accuracy: 1.5, "\(phase): Upload from URL must not shift vertically")
        }

        assertHeroLayoutClean("baseline")
        capture("hero-stability-baseline", app)

        for (phase, button) in [("after-choose-files", filesButton), ("after-choose-photos", photosButton)] {
            button.tap()
            XCTAssertFalse(app.descendants(matching: .any)["upload.fileAuthorization"].firstMatch.exists,
                           "\(phase): pre-picker auth must never flash a bottom fileAuthorization dock")
            XCTAssertFalse(app.descendants(matching: .any)["upload.photoAuthorization"].firstMatch.exists,
                           "\(phase): pre-picker auth must never flash a bottom photoAuthorization dock")
            let done = app.buttons["pro.done"].firstMatch
            if done.waitForExistence(timeout: 3) {
                capture("hero-stability-\(phase)-sheet", app)
                done.tap()
            } else {
                let cancel = app.buttons["取消"].firstMatch
                if cancel.waitForExistence(timeout: 2), cancel.isHittable {
                    cancel.tap()
                }
            }
            let restored = XCTNSPredicateExpectation(predicate: NSPredicate(format: "exists == true AND enabled == true"), object: photosButton)
            XCTAssertEqual(XCTWaiter.wait(for: [restored], timeout: 5), .completed, "\(phase): hero controls must recover")
            assertHeroLayoutClean(phase)
            capture("hero-stability-\(phase)", app)
        }

        remoteURLButton.tap()
        let urlField = app.textFields["upload.remoteURL.field"].firstMatch
        guard require(urlField.waitForExistence(timeout: 5), "Remote URL sheet did not present", in: app) else { return }
        XCTAssertFalse(app.buttons["upload.remoteURL.submit"].firstMatch.isEnabled, "Empty Remote URL must keep Upload disabled")
        capture("hero-stability-remote-url-sheet", app)
        app.buttons["upload.remoteURL.cancel"].firstMatch.tap()
        XCTAssertTrue(photosButton.waitForExistence(timeout: 5))
        assertHeroLayoutClean("after-remote-url")
    }

    @MainActor func testCompletedCompressedTaskRowShowsReadableSavingsAndOpensDetailSheet() async throws {
        continueAfterFailure = true
        let group = try XCTUnwrap(FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: "group.svend.uPic"))
        let directory = group.appendingPathComponent("UploadCompletedDetailFixtures", isDirectory: true)
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        let store = try LibraryStore(directory: directory, allowsCloudSync: false)
        let catalog = try PluginCatalog(rootDirectory: directory.appendingPathComponent("Plugins"))
        let source = directory.appendingPathComponent("synthetic.upicplugin", isDirectory: true)
        try FileManager.default.createDirectory(at: source, withIntermediateDirectories: true)
        let manifest = PluginManifest(id: "test.upic.completed-detail", name: "已完成任务详情测试", version: "1.0.0",
            publisher: "Local UI tests", description: "No network access")
        XCTAssertTrue(manifest.allowedHosts.isEmpty && manifest.endpointFields.isEmpty)
        try JSONEncoder().encode(manifest).write(to: source.appendingPathComponent("manifest.json"))
        try Data("function prepareUpload(){throw new Error('UI_ONLY');} function finishUpload(){throw new Error('UI_ONLY');}".utf8)
            .write(to: source.appendingPathComponent("plugin.js"))
        let package = try await catalog.install(from: source)
        try await catalog.setTrusted(package, trusted: true)
        let generation = try await store.accountGeneration()
        let target = try await store.saveDestination(Destination(name: "Cloudflare R2", pluginID: manifest.id),
            intent: .create, expectedGeneration: generation)

        let batch = UUID()
        let compressedJobID = UUID()
        let fallbackJobID = UUID()
        let compressedJob = UploadJob(
            id: compressedJobID,
            batchID: batch,
            position: 0,
            destination: target,
            pluginVersion: manifest.version,
            filename: "IMG_2026_banner_compressed_preview.webp",
            stagedFileName: UUID().uuidString + ".webp",
            objectKey: "IMG_2026_banner_compressed_preview.webp",
            state: .succeeded,
            resultURL: "https://example.invalid/IMG_2026_banner_compressed_preview.webp",
            uploadFilename: "IMG_2026_banner_compressed_preview.webp",
            originalByteCount: 4_200_000,
            uploadedByteCount: 1_100_000
        )
        let fallbackJob = UploadJob(
            id: fallbackJobID,
            batchID: batch,
            position: 1,
            destination: target,
            pluginVersion: manifest.version,
            filename: "report_summary_fallback.pdf",
            stagedFileName: UUID().uuidString + ".pdf",
            objectKey: "report_summary_fallback.pdf",
            state: .succeeded,
            resultURL: "https://example.invalid/report_summary_fallback.pdf",
            uploadFilename: "report_summary_fallback.pdf",
            originalByteCount: 2_000_000,
            uploadedByteCount: 500_000
        )
        let matchingRecord = UploadRecord(
            id: compressedJobID,
            destinationID: target.id,
            destinationName: target.name,
            pluginID: manifest.id,
            filename: compressedJob.filename,
            mimeType: "image/webp",
            byteCount: 1_100_000,
            url: compressedJob.resultURL!,
            originalByteCount: 4_200_000,
            uploadedByteCount: 1_100_000
        )
        try await store.saveRecord(matchingRecord, expectedGeneration: generation)
        try await store.saveJobs([compressedJob, fallbackJob], expectedGeneration: generation)
        try await store.savePreferences(AppPreferences(defaultDestinationID: target.id, copyAfterUpload: false), expectedGeneration: generation)

        let app = XCUIApplication()
        app.launchEnvironment["UPIC_TEST_DATA_DIR"] = directory.path
        app.launchEnvironment.removeValue(forKey: "UPIC_TEST_STORAGE_NAME")
        app.launchArguments = ["-AppleLanguages", "(zh-Hans)", "-AppleLocale", "zh_CN"]
        defer { app.terminate() }
        app.launch()

        guard require(app.descendants(matching: .any)["upload.page"].firstMatch.waitForExistence(timeout: 20),
                      "Upload page did not open", in: app) else { return }

        let filename = app.staticTexts["upload.job.filename.\(compressedJobID.uuidString)"].firstMatch
        guard reveal(filename, in: app) else { return }
        let savings = app.descendants(matching: .any)["upload.job.savings.\(compressedJobID.uuidString)"].firstMatch
        guard require(savings.waitForExistence(timeout: 5), "Compression savings pill must appear for compressed job", in: app) else { return }
        XCTAssertGreaterThan(savings.frame.width, 36, "Compact compression pill must not crush to an unreadable ellipsis")
        XCTAssertFalse(savings.label.contains("…"), "Compression savings label must not truncate")
        XCTAssertTrue(savings.label.contains("-74%"), "Expected -74% savings pill, got: \(savings.label)")

        let copyAs = app.buttons["upload.job.copyAs.\(compressedJobID.uuidString)"].firstMatch
        guard require(copyAs.exists, "Copy As button must remain accessible on completed job", in: app) else { return }
        XCTAssertFalse(savings.frame.intersects(copyAs.frame), "Compression pill must not overlap trailing actions")
        capture("completed-compressed-row", app)

        // Tapping trailing Copy button must copy without opening the Detail sheet.
        let jobContainer = app.descendants(matching: .any)["upload.job.\(compressedJobID.uuidString)"].firstMatch
        let copyButton = jobContainer.buttons["复制链接"].firstMatch
        guard require(copyButton.waitForExistence(timeout: 3), "Copy Link button must exist on completed job row", in: app) else { return }
        copyButton.tap()
        let detailDone = app.buttons["history.detail.done"].firstMatch
        XCTAssertFalse(detailDone.waitForExistence(timeout: 1), "Tapping Copy Link must not open Detail sheet")

        // Tapping the completed job's filename opens HistoryDetailView.
        filename.tap()
        guard require(detailDone.waitForExistence(timeout: 5), "Tapping a completed task row must open Detail sheet", in: app) else { return }
        let detailFilename = app.staticTexts["history.detail.filename"].firstMatch
        XCTAssertTrue(detailFilename.waitForExistence(timeout: 3))
        XCTAssertEqual(detailFilename.label, compressedJob.filename)
        let detailURL = app.staticTexts["history.detail.url"].firstMatch
        XCTAssertTrue(detailURL.waitForExistence(timeout: 3))
        XCTAssertEqual(detailURL.label, compressedJob.resultURL)
        capture("completed-row-detail-sheet", app)
        detailDone.tap()
        let dismissed = await waitUntil(timeout: .seconds(5)) { !detailDone.exists }
        XCTAssertTrue(dismissed, "Detail sheet must dismiss after tapping Done")

        // Tapping the second completed job (fallback UploadRecord without matching history entry) also opens Detail sheet.
        let fallbackName = app.staticTexts["upload.job.filename.\(fallbackJobID.uuidString)"].firstMatch
        guard reveal(fallbackName, in: app) else { return }
        fallbackName.tap()
        guard require(detailDone.waitForExistence(timeout: 5), "Fallback completed task row must also open Detail sheet", in: app) else { return }
        XCTAssertEqual(app.staticTexts["history.detail.filename"].firstMatch.label, fallbackJob.filename)
        detailDone.tap()
    }

    @MainActor func testCancelAndReopenFilesAndPhotosPickersWithoutPreparationDockFlash() async throws {
        continueAfterFailure = true
        let storeKit = try? await LocalStoreKitFixture(forUserInterfaceTesting: true)
        defer { storeKit?.reset() }

        let group = try XCTUnwrap(FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: "group.svend.uPic"))
        let directory = group.appendingPathComponent("UploadPickerReopenFixtures", isDirectory: true)
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        let store = try LibraryStore(directory: directory, allowsCloudSync: false)
        let catalog = try PluginCatalog(rootDirectory: directory.appendingPathComponent("Plugins"))
        let source = directory.appendingPathComponent("synthetic.upicplugin", isDirectory: true)
        try FileManager.default.createDirectory(at: source, withIntermediateDirectories: true)
        let manifest = PluginManifest(id: "test.upic.picker-reopen", name: "选择器重开测试", version: "1.0.0",
            publisher: "Local UI tests", description: "No network access")
        try JSONEncoder().encode(manifest).write(to: source.appendingPathComponent("manifest.json"))
        try Data("function prepareUpload(){throw new Error('UI_ONLY');} function finishUpload(){throw new Error('UI_ONLY');}".utf8)
            .write(to: source.appendingPathComponent("plugin.js"))
        let package = try await catalog.install(from: source)
        try await catalog.setTrusted(package, trusted: true)
        let generation = try await store.accountGeneration()
        let target = try await store.saveDestination(Destination(name: "Cloudflare R2", pluginID: manifest.id),
            intent: .create, expectedGeneration: generation)
        try await store.savePreferences(AppPreferences(defaultDestinationID: target.id, copyAfterUpload: false), expectedGeneration: generation)

        let app = XCUIApplication()
        app.launchEnvironment["UPIC_TEST_DATA_DIR"] = directory.path
        app.launchEnvironment.removeValue(forKey: "UPIC_TEST_STORAGE_NAME")
        app.launchArguments = ["-AppleLanguages", "(zh-Hans)", "-AppleLocale", "zh_CN"]
        defer { app.terminate() }
        app.launch()

        guard require(app.descendants(matching: .any)["upload.page"].firstMatch.waitForExistence(timeout: 20),
                      "Upload page did not open", in: app) else { return }

        // Activate local StoreKit trial when running under the TrialUITests scheme so real
        // system Files & Photos pickers open; otherwise verify clean cancel/reopen of Pro offer.
        var hasActiveTrial = false
        let settingsTab = app.tabBars.buttons["设置"].firstMatch
        if storeKit != nil, settingsTab.waitForExistence(timeout: 5) {
            settingsTab.tap()
            let managePro = app.buttons["管理购买与体验"].firstMatch
            var foundManagePro = false
            for _ in 0..<8 {
                if managePro.exists && managePro.isHittable {
                    foundManagePro = true
                    break
                }
                app.swipeUp()
            }
            if foundManagePro {
                managePro.tap()
                let startTrial = app.buttons["pro.startTrial"].firstMatch
                let proDone = app.buttons["pro.done"].firstMatch
                if await waitUntil(timeout: .seconds(4), condition: { startTrial.exists && startTrial.isEnabled && startTrial.isHittable }),
                   (try? LocalStoreKitFixture.validateApplicationProducts(startTrial.value as? String)) != nil {
                    startTrial.tap()
                    if await waitUntil(timeout: .seconds(8), condition: { !proDone.exists }) {
                        hasActiveTrial = true
                    }
                }
                if proDone.exists && proDone.isHittable {
                    proDone.tap()
                    _ = await waitUntil(timeout: .seconds(5), condition: { !proDone.exists })
                }
            }
            let uploadTab = app.tabBars.buttons["上传"].firstMatch
            guard require(uploadTab.waitForExistence(timeout: 5), "Upload tab missing", in: app) else { return }
            uploadTab.tap()
        }

        let filesButton = app.buttons["upload.chooseFiles"].firstMatch
        let photosButton = app.buttons["upload.choosePhotos"].firstMatch
        guard require(filesButton.waitForExistence(timeout: 5), "Choose Files missing", in: app),
              require(photosButton.waitForExistence(timeout: 5), "Choose Photos missing", in: app) else { return }

        if hasActiveTrial {
            // Files picker: open -> cancel -> MUST reopen cleanly on 2nd tap (Bug #2), never flashing preparation dock (Bug #1).
            for attempt in 1...2 {
                XCTAssertTrue(filesButton.isEnabled, "Choose Files must be enabled before attempt \(attempt)")
                filesButton.tap()
                XCTAssertFalse(app.descendants(matching: .any)["upload.fileAuthorization"].firstMatch.exists,
                               "Opening Files picker must never flash upload.fileAuthorization dock")
                let cancel = await filesPickerCancelButton(in: app)
                guard require(cancel != nil, "Files picker did not present on attempt \(attempt)", in: app) else { return }
                capture("files-picker-attempt-\(attempt)", app)
                cancel!.tap()
                let recovered = await waitUntil(timeout: .seconds(5)) { filesButton.exists && filesButton.isEnabled && filesButton.isHittable }
                XCTAssertTrue(recovered, "Choose Files must remain enabled after cancelling attempt \(attempt)")
            }

            // Photos picker: open -> cancel -> MUST reopen cleanly on 2nd tap without stale notice or dock flash.
            for attempt in 1...2 {
                XCTAssertTrue(photosButton.isEnabled, "Choose Photos must be enabled before attempt \(attempt)")
                photosButton.tap()
                XCTAssertFalse(app.descendants(matching: .any)["upload.photoAuthorization"].firstMatch.exists,
                               "Opening Photos picker must never flash upload.photoAuthorization dock")
                let cancel = await photosPickerCancelButton(in: app)
                guard require(cancel != nil, "Photos picker did not present on attempt \(attempt)", in: app) else { return }
                capture("photos-picker-attempt-\(attempt)", app)
                cancel!.tap()
                let recovered = await waitUntil(timeout: .seconds(5)) { photosButton.exists && photosButton.isEnabled && photosButton.isHittable }
                XCTAssertTrue(recovered, "Choose Photos must remain enabled after cancelling attempt \(attempt)")
                XCTAssertFalse(app.staticTexts["upload.notice"].firstMatch.exists,
                               "Cancelling PhotosPicker must not emit a bogus upload notice")
            }
        } else {
            // Without StoreKit config attached, verify tapping Choose Files twice after dismissing Pro works cleanly
            // and never flashes upload.fileAuthorization.
            for attempt in 1...2 {
                filesButton.tap()
                XCTAssertFalse(app.descendants(matching: .any)["upload.fileAuthorization"].firstMatch.exists)
                let proDone = app.buttons["pro.done"].firstMatch
                guard require(proDone.waitForExistence(timeout: 8), "Pro offer missing on attempt \(attempt)", in: app) else { return }
                proDone.tap()
                let recovered = await waitUntil(timeout: .seconds(5)) { filesButton.exists && filesButton.isEnabled }
                XCTAssertTrue(recovered, "Choose Files must remain enabled after dismissing Pro on attempt \(attempt)")
            }
        }
    }

    @MainActor private func waitUntil(timeout: Duration, condition: () -> Bool) async -> Bool {
        let deadline = ContinuousClock.now.advanced(by: timeout)
        while !condition() {
            guard ContinuousClock.now < deadline else { return false }
            try? await Task.sleep(for: .milliseconds(100))
        }
        return true
    }

    @MainActor private func filesPickerCancelButton(in app: XCUIApplication) async -> XCUIElement? {
        let cancelPredicate = NSPredicate(format: "label == %@ OR label == %@ OR label == %@ OR label == %@",
                                          "取消", "Cancel", "关闭", "Close")
        let deadline = ContinuousClock.now.advanced(by: .seconds(6))
        while ContinuousClock.now < deadline {
            if let button = app.buttons.matching(cancelPredicate).allElementsBoundByIndex.first(where: { $0.isHittable }) {
                return button
            }
            try? await Task.sleep(for: .milliseconds(100))
        }
        return nil
    }

    @MainActor private func photosPickerCancelButton(in app: XCUIApplication) async -> XCUIElement? {
        let cancelPredicate = NSPredicate(format: "label == %@ OR label == %@ OR label == %@ OR label == %@",
                                          "取消", "Cancel", "关闭", "Close")
        let service = XCUIApplication(bundleIdentifier: "com.apple.Photos.PhotosUIService")
        let deadline = ContinuousClock.now.advanced(by: .seconds(6))
        while ContinuousClock.now < deadline {
            for surface in (service.state == .notRunning ? [app] : [service, app]) {
                if let button = surface.buttons.matching(cancelPredicate).allElementsBoundByIndex.first(where: { $0.isHittable }) {
                    return button
                }
            }
            try? await Task.sleep(for: .milliseconds(100))
        }
        return nil
    }

    @MainActor private func verifyFailedJobLayout(accessibilitySize: Bool) async throws {
        continueAfterFailure = true
        let evidence = accessibilitySize ? "failed-job-AX5" : "failed-job-default"
        let group = try XCTUnwrap(FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: "group.svend.uPic"))
        let directory = group.appendingPathComponent("UploadAccessibilityFixtures", isDirectory: true)
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        let store = try LibraryStore(directory: directory, allowsCloudSync: false)
        let catalog = try PluginCatalog(rootDirectory: directory.appendingPathComponent("Plugins"))
        let source = directory.appendingPathComponent("synthetic.upicplugin", isDirectory: true)
        try FileManager.default.createDirectory(at: source, withIntermediateDirectories: true)
        let manifest = PluginManifest(id: "test.upic.accessibility", name: "本机任务测试", version: "1.0.0",
            publisher: "Local UI tests", description: "No network access")
        XCTAssertTrue(manifest.allowedHosts.isEmpty && manifest.endpointFields.isEmpty)
        try JSONEncoder().encode(manifest).write(to: source.appendingPathComponent("manifest.json"))
        try Data("function prepareUpload(){throw new Error('UI_ONLY');} function finishUpload(){throw new Error('UI_ONLY');}".utf8)
            .write(to: source.appendingPathComponent("plugin.js"))
        let package = try await catalog.install(from: source)
        try await catalog.setTrusted(package, trusted: true)
        let generation = try await store.accountGeneration()
        let target = try await store.saveDestination(Destination(name: "本机辅助字号任务测试", pluginID: manifest.id),
            intent: .create, expectedGeneration: generation)
        var originalTarget = target
        originalTarget.imageOptions = ImageOptions(maximumDimension: 2048)
        let batch = UUID()
        let names = ["春季旅行照片整理_海边日出第一张_保留完整文件名称用于辅助字号阅读检查_原始照片.heic",
                     "春季旅行照片整理_山间日出第二张_保留完整文件名称用于辅助字号阅读检查_原始照片.heic"]
        let message = "本机测试：访问凭据需要检查，请确认这个上传目标的访问权限后再决定是否重试。"
        var jobs: [UploadJob] = []
        for (index, name) in names.enumerated() {
            let stagedName = UUID().uuidString + ".txt"
            try Data("inert local layout fixture".utf8).write(to: store.stagingDirectory.appendingPathComponent(stagedName))
            jobs.append(UploadJob(batchID: batch, position: index, destination: originalTarget,
                pluginVersion: manifest.version, filename: name, stagedFileName: stagedName,
                objectKey: stagedName, state: .failed, errorMessage: message))
        }
        try await store.saveJobs(jobs, expectedGeneration: generation)
        try await store.savePreferences(AppPreferences(defaultDestinationID: target.id, copyAfterUpload: false), expectedGeneration: generation)

        let app = XCUIApplication()
        app.launchEnvironment["UPIC_TEST_DATA_DIR"] = directory.path
        app.launchEnvironment.removeValue(forKey: "UPIC_TEST_STORAGE_NAME")
        app.launchArguments = ["-AppleLanguages", "(zh-Hans)", "-AppleLocale", "zh_CN",
                               "-UIPreferredContentSizeCategoryName",
                               (accessibilitySize ? UIContentSizeCategory.accessibilityExtraExtraExtraLarge : .large).rawValue]
        defer { app.terminate() }
        // Both the runner and app own a SwiftData store. Keep this UUID-scoped
        // fixture as evidence rather than unlinking an active SQLite database.
        let location = XCTAttachment(string: "UploadAccessibilityFixtures/\(directory.lastPathComponent)")
        location.name = evidence + " fixture"; location.lifetime = .keepAlways; add(location)
        app.launch()
        guard require(app.descendants(matching: .any)["upload.page"].firstMatch.waitForExistence(timeout: 20),
                      "Upload page did not open", in: app) else { return }
        for job in jobs {
            let name = app.staticTexts["upload.job.filename.\(job.id.uuidString)"].firstMatch
            guard reveal(name, in: app) else { return }
            XCTAssertEqual(name.label, job.filename)
            if accessibilitySize {
                XCTAssertGreaterThan(name.frame.height, 90, "AX5 long filenames must render across multiple lines, not merely expose a truncated label to VoiceOver.")
            }
            capture(evidence + "-name-\(job.position)", app)

            let retry = app.buttons["upload.job.retry.\(job.id.uuidString)"].firstMatch
            var collapsedIdentityOffset: CGFloat?
            if !accessibilitySize {
                guard reveal(retry, in: app) else { return }
                XCTAssertTrue(name.frame.intersects(retry.frame.insetBy(dx: -app.frame.width, dy: 0)),
                              "The retry action must stay in the file identity's vertical region.")
                collapsedIdentityOffset = retry.frame.midY - name.frame.midY
            }

            let disclosure = app.descendants(matching: .any)["upload.job.errorDisclosure.\(job.id.uuidString)"].firstMatch
            guard reveal(disclosure, in: app) else { return }
            guard require(disclosure.elementType == .button,
                          "Error disclosure must expose its native button role, not a separate accessibility container", in: app) else { return }
            // CGRect positions can subtract to 43.999999999999886 for a
            // 44 pt control; tolerate numeric representation, not layout loss.
            XCTAssertGreaterThanOrEqual(disclosure.frame.width + 0.000001, 44)
            XCTAssertGreaterThanOrEqual(disclosure.frame.height + 0.000001, 44)
            let error = app.staticTexts["upload.job.error.\(job.id.uuidString)"].firstMatch
            guard require(disclosure.value as? String == "已折叠" && !error.exists,
                          "Each job must keep its own disclosure state; opening the first error must not expand the second", in: app) else { return }
            disclosure.tap()
            guard require(error.waitForExistence(timeout: 5), "This job's error must expand after its own disclosure is tapped", in: app) else { return }
            XCTAssertEqual(disclosure.value as? String, "已展开")
            guard reveal(error, in: app) else { return }
            XCTAssertEqual(error.label, message)
            XCTAssertGreaterThan(error.frame.height, accessibilitySize ? 40 : 20,
                                 "The complete explanation must have room to wrap.")
            if let collapsedIdentityOffset {
                let aligned = XCTNSPredicateExpectation(predicate: NSPredicate { _, _ in
                    abs((retry.frame.midY - name.frame.midY) - collapsedIdentityOffset) <= 1
                }, object: retry)
                XCTAssertEqual(XCTWaiter.wait(for: [aligned], timeout: 5), .completed,
                               "Expansion must preserve the action's position relative to its file identity after animation.")
                XCTAssertEqual(disclosure.frame.minX, name.frame.minX, accuracy: 1)
                XCTAssertGreaterThanOrEqual(error.frame.minY, retry.frame.maxY - 1)
                XCTAssertGreaterThan(error.frame.maxX, retry.frame.minX,
                                     "Expanded details must use the space beneath the action column.")
            }
            capture(evidence + "-error-\(job.position)", app)

            guard reveal(retry, in: app) else { return }
            XCTAssertGreaterThanOrEqual(retry.frame.width + 0.000001, 44)
            XCTAssertGreaterThanOrEqual(retry.frame.height + 0.000001, 44)
            retry.tap()
            let alert = app.alerts["重试上传"]
            guard require(alert.waitForExistence(timeout: 5), "Retry must explain the changed configuration", in: app) else { return }
            let cancel = alert.buttons["取消"].firstMatch
            guard require(cancel.isHittable, "Retry cancellation must remain visible at AX5", in: app) else { return }
            cancel.tap()
        }
        let snapshot = try await store.snapshot(expectedGeneration: generation)
        XCTAssertEqual(Set(snapshot.jobs.map(\.id)), Set(jobs.map(\.id)))
        XCTAssertTrue(snapshot.jobs.allSatisfy { $0.state == .failed })
        XCTAssertTrue(snapshot.records.isEmpty, "Cancelling retry must not submit or create history.")
    }

    @MainActor private func reveal(_ element: XCUIElement, in app: XCUIApplication) -> Bool {
        for _ in 0..<16 {
            let top = app.navigationBars.firstMatch.exists ? app.navigationBars.firstMatch.frame.maxY + 8 : app.frame.minY + 80
            let bottom = app.tabBars.firstMatch.exists ? app.tabBars.firstMatch.frame.minY - 8 : app.frame.maxY - 40
            let visible = CGRect(x: app.frame.minX, y: top, width: app.frame.width, height: max(1, bottom - top))
            if element.exists, element.isHittable, visible.contains(element.frame) { return true }
            // A full-screen swipe oscillates past a wrapped AX5 paragraph.
            // Move only enough to bring its clipped edge inside the viewport.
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

    @MainActor private func require(_ condition: Bool, _ message: String, in app: XCUIApplication) -> Bool {
        guard condition else { capture("failed-job-AX5-failure", app); XCTFail(message); return false }
        return true
    }
    @MainActor private func capture(_ name: String, _ app: XCUIApplication) {
        let screenshot = XCTAttachment(screenshot: app.screenshot()); screenshot.name = name; screenshot.lifetime = .keepAlways; add(screenshot)
        let tree = XCTAttachment(string: app.debugDescription); tree.name = name + " AX"; tree.lifetime = .keepAlways; add(tree)
    }
}
#endif
