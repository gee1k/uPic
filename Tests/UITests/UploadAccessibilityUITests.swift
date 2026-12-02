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
