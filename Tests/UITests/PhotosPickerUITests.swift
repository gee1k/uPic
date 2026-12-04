#if os(iOS)
import CoreGraphics
import CryptoKit
import Foundation
import ImageIO
import UniformTypeIdentifiers
import XCTest
import UPicData
import UPicDomain
import UPicPlugins

/// Run only on the dedicated, signed-out simulator seeded by
/// Scripts/generate-photo-fixtures.swift and simctl addmedia. No real upload:
/// this test's plugin declares no network access and throws before preparing one.
final class PhotosPickerUITests: XCTestCase {
    private let dedicatedSimulator = "EC283AED-A04E-4F84-9E2C-29413CC84645"

    @MainActor func testPhotosPickerPreservesCThenAThenBAndOriginalMediaFormats() async throws {
        let environment = ProcessInfo.processInfo.environment
        guard environment["UPIC_PHOTOS_FIXTURES_READY"] == "1" || environment["SIMULATOR_UDID"] == dedicatedSimulator else {
            throw XCTSkip("Set UPIC_PHOTOS_FIXTURES_READY=1 on a signed-out simulator seeded by Scripts/generate-photo-fixtures.swift (or use \(dedicatedSimulator))")
        }
        // Objective-C stop-on-failure unwinding can strand an async XCTest
        // before Swift defer releases its app/store. Fail, then return normally.
        continueAfterFailure = true
        let storeKit = try await LocalStoreKitFixture(forUserInterfaceTesting: true)
        defer { storeKit.reset() }
        let group = try XCTUnwrap(FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: "group.svend.uPic"))
        let directory = group.appendingPathComponent("PhotosPickerFixtures", isDirectory: true).appendingPathComponent(UUID().uuidString)
        let store = try LibraryStore(directory: directory, allowsCloudSync: false)
        let catalog = try PluginCatalog(rootDirectory: directory.appendingPathComponent("Plugins"))
        try await installNonNetworkingPlugin(in: directory, catalog: catalog)
        let generation = try await store.accountGeneration()
        let destination = try await store.saveDestination(
            Destination(name: "照片顺序测试", pluginID: "test.upic.photos-picker"), intent: .create, expectedGeneration: generation)
        var preferences = AppPreferences()
        preferences.defaultDestinationID = destination.id
        preferences.copyAfterUpload = false
        try await store.savePreferences(preferences, expectedGeneration: generation)

        let app = XCUIApplication()
        app.launchEnvironment["UPIC_TEST_DATA_DIR"] = directory.path
        app.launchEnvironment.removeValue(forKey: "UPIC_TEST_STORAGE_NAME")
        app.launchArguments = ["-AppleLanguages", "(zh-Hans)", "-AppleLocale", "zh_CN"]
        defer { app.terminate() }
        // The test runner and app both own a SwiftData container for this fresh
        // UUID. Preserve it as evidence; never unlink it while either is alive.
        let location = XCTAttachment(string: "Isolated PhotosPicker fixture: PhotosPickerFixtures/\(directory.lastPathComponent)")
        location.name = "Photos fixture library"; location.lifetime = .keepAlways; add(location)
        app.launch()
        guard require(app.descendants(matching: .any)["upload.page"].firstMatch.waitForExistence(timeout: 20),
                      "Upload page did not open", app: app) else { return }
        guard selectTab("设置", in: app) else { return }
        let pro = app.buttons["管理购买与体验"]
        guard reveal(pro, in: app) else { return }; pro.tap()
        let startTrial = app.buttons["pro.startTrial"]
        guard require(startTrial.waitForExistence(timeout: 5), "Start trial button missing", app: app),
              reveal(startTrial, in: app) else { return }
        guard await waitUntil("Verified local App Store products must enable the free trial", in: app,
                              condition: { startTrial.isEnabled && startTrial.isHittable }) else { return }
        try LocalStoreKitFixture.validateApplicationProducts(startTrial.value as? String)
        startTrial.tap()
        guard await waitUntil("Trial sheet to dismiss after a verified StoreKit trial", in: app,
                              condition: { !app.buttons["pro.done"].exists }) else { return }
        // Verify that the production button actually acquired the strict local
        // StoreKit trial. No paid-access override or local timer grants access.
        let trialText = app.descendants(matching: .any).matching(NSPredicate(format: "label CONTAINS %@", "体验还剩")).firstMatch
        guard require(trialText.waitForExistence(timeout: 5), "StoreKit trial did not become active", app: app),
              selectTab("上传", in: app) else { return }
        let photos = app.buttons["upload.choosePhotos"].exists ? app.buttons["upload.choosePhotos"] : app.buttons["选择照片"]
        guard require(photos.waitForExistence(timeout: 5), "Photos button missing", app: app) else { return }
        let destinationButton = app.buttons["upload.destination"].firstMatch
        if destinationButton.exists {
            XCTAssertFalse(destinationButton.frame.intersects(photos.frame), "Destination card must not overlap Choose Photos")
        }
        photos.tap()
        XCTAssertFalse(app.descendants(matching: .any)["upload.photoAuthorization"].firstMatch.exists,
                       "Opening PhotosPicker must never flash a pre-picker preparation dock")
        // System PhotosPicker may live in PhotosUIService, whose image elements
        // are not cells in the underlying app's collection view.
        capturePicker("photos-picker-open", app)
        guard await waitUntil("All three uniquely named synthetic photos to be visible", in: app,
                              condition: { FixtureColor.allCases.allSatisfy { self.nativeFixture($0, in: app)?.isHittable == true } }) else { return }
        capturePicker("photos-picker-before-selection", app)
        for color in [FixtureColor.blue, .red, .green] {
            guard let photo = nativeFixture(color, in: app),
                  require(photo.isHittable && !photo.isSelected,
                          "Synthetic fixture \(color.photoTitle) must be visible and initially unselected", app: app) else { return }
            photo.tap()
            // Selection badges cover part of the fixture's rendered text.
            // The native image label and selected state remain accessible.
            guard await waitUntil("The picker to select \(color.photoTitle)", in: app,
                                  condition: { self.nativeFixture(color, in: app)?.isSelected == true }) else { return }
        }
        capturePicker("photos-picker-selected-C-A-B", app)
        guard let addButton = confirmationButton(in: app),
              require(addButton.isEnabled, "Photos confirmation is disabled", app: app) else {
            capturePicker("photos-picker-confirmation-missing", app)
            XCTFail("Photos confirmation button missing or disabled")
            return
        }
        addButton.tap()

        var jobs: [UploadJob] = []
        let deadline = ContinuousClock.now.advanced(by: .seconds(20))
        while ContinuousClock.now < deadline {
            jobs = try await store.snapshot(expectedGeneration: generation).jobs.sorted { $0.position < $1.position }
            if jobs.count == 3, jobs.allSatisfy(\.state.isTerminal) { break }
            try await Task.sleep(for: .milliseconds(50))
        }
        guard require(jobs.count == 3, "Expected exactly three admitted photo jobs; got \(jobs.count)", app: app) else { return }
        XCTAssertEqual(jobs.map(\.position), [0, 1, 2])
        XCTAssertEqual(Set(jobs.map(\.batchID)).count, 1)
        XCTAssertTrue(jobs.allSatisfy { $0.state == .failed && $0.errorMessage == PluginFailure.executionFailed.localizedDescription },
                      "All three files must reach the deliberately non-networking plugin; script exceptions remain redacted")
        let completedSnapshot = try await store.snapshot(expectedGeneration: generation)
        XCTAssertTrue(completedSnapshot.records.isEmpty)
        let expectedTypes = [UTType.heic, .png, .jpeg]
        let expectedColors: [FixtureColor] = [.blue, .red, .green]
        var evidence: [MediaEvidence] = []
        for (index, job) in jobs.enumerated() {
            guard index < expectedTypes.count else { XCTFail("Unexpected extra photo job"); break }
            let file = store.stagingDirectory.appendingPathComponent(job.stagedFileName)
            let data = try Data(contentsOf: file)
            let source = try XCTUnwrap(CGImageSourceCreateWithData(data as CFData, nil))
            let type = try XCTUnwrap(CGImageSourceGetType(source) as String?)
            let image = try XCTUnwrap(CGImageSourceCreateImageAtIndex(source, 0, nil))
            XCTAssertEqual(type, expectedTypes[index].identifier)
            XCTAssertEqual(UTType(filenameExtension: (job.filename.components(separatedBy: ".").last ?? "").lowercased())?.preferredMIMEType,
                           expectedTypes[index].preferredMIMEType)
            XCTAssertEqual(image.width, 900); XCTAssertEqual(image.height, 600)
            XCTAssertEqual(try fixtureColor(in: data), expectedColors[index])
            XCTAssertEqual(job.destination.imageOptions, ImageOptions())
            evidence.append(MediaEvidence(position: job.position, filename: job.filename, contentType: type,
                width: image.width, height: image.height, byteCount: data.count,
                sha256: SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()))
        }
        let encoder = JSONEncoder(); encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        let media = XCTAttachment(data: try encoder.encode(evidence), uniformTypeIdentifier: UTType.json.identifier)
        media.name = "C-A-B staged native media"; media.lifetime = .keepAlways; add(media)
        capture("photos-picker-ordered-queue", app)
    }

    @MainActor private func installNonNetworkingPlugin(in directory: URL, catalog: PluginCatalog) async throws {
        let source = directory.appendingPathComponent("synthetic.upicplugin")
        try FileManager.default.createDirectory(at: source, withIntermediateDirectories: true)
        let manifest = PluginManifest(id: "test.upic.photos-picker", name: "照片测试", version: "1.0.0",
            publisher: "Local UI tests", description: "Only verifies imported media; no network permissions")
        XCTAssertTrue(manifest.allowedHosts.isEmpty && manifest.endpointFields.isEmpty)
        try JSONEncoder().encode(manifest).write(to: source.appendingPathComponent("manifest.json"))
        try Data("function prepareUpload() { throw new Error('SYNTHETIC_PHOTO_PICKER'); }\nfunction finishUpload() { throw new Error('Never called'); }".utf8)
            .write(to: source.appendingPathComponent("plugin.js"))
        let package = try await catalog.install(from: source)
        try await catalog.setTrusted(package, trusted: true)
    }

    @MainActor private func selectTab(_ title: String, in app: XCUIApplication) -> Bool {
        let tab = app.tabBars.buttons[title]
        guard require(tab.waitForExistence(timeout: 5), "Tab missing: \(title)", app: app) else { return false }
        tab.tap(); return true
    }
    @MainActor private func reveal(_ element: XCUIElement, in app: XCUIApplication) -> Bool {
        for _ in 0..<10 {
            if element.exists && element.isHittable { return true }
            app.swipeUp()
        }
        return require(element.exists && element.isHittable, "Control is not visible", app: app)
    }
    @MainActor private func require(_ condition: Bool, _ message: String, app: XCUIApplication) -> Bool {
        guard condition else { capture("photos-picker-failure", app); XCTFail(message); return false }
        return true
    }
    @MainActor private func waitUntil(_ description: String, in app: XCUIApplication, condition: () -> Bool) async -> Bool {
        let deadline = ContinuousClock.now.advanced(by: .seconds(10))
        while !condition() {
            guard ContinuousClock.now < deadline else {
                capturePicker("photos-picker-wait-failure", app); XCTFail(description); return false
            }
            try? await Task.sleep(for: .milliseconds(100))
        }
        return true
    }
    @MainActor private func pickerSurfaces(in app: XCUIApplication) -> [XCUIApplication] {
        // Verified from the iOS 27 simulator runtime's PhotosUIService Info.plist.
        // Query the running system picker without launching the Photos app.
        let service = XCUIApplication(bundleIdentifier: "com.apple.Photos.PhotosUIService")
        return service.state == .notRunning ? [app] : [service, app]
    }
    @MainActor private func capturePicker(_ name: String, _ app: XCUIApplication) {
        capture(name, app)
        for surface in pickerSurfaces(in: app) where surface !== app {
            let tree = XCTAttachment(string: surface.debugDescription)
            tree.name = name + " PhotosUIService AX"; tree.lifetime = .keepAlways; add(tree)
        }
    }
    @MainActor private func nativeFixture(_ color: FixtureColor, in app: XCUIApplication) -> XCUIElement? {
        // Photos exposes the TIFF description authored by the fixture generator
        // as an image label. Match that identity, never a library position or
        // a localized date. More than one matching fixture is an ambiguous seed.
        let predicate = NSPredicate(format: "label CONTAINS %@", color.photoTitle)
        for surface in pickerSurfaces(in: app) {
            let matches = surface.images.matching(predicate)
            if matches.count > 1 { return nil }
            if matches.count == 1 { return matches.element(boundBy: 0) }
        }
        return nil
    }
    @MainActor private func confirmationButton(in app: XCUIApplication) -> XCUIElement? {
        let labels = NSPredicate(format: "label BEGINSWITH %@ OR label BEGINSWITH %@ OR label == %@ OR label == %@",
                                 "添加", "Add", "完成", "Done")
        for surface in pickerSurfaces(in: app) {
            if let button = surface.buttons.matching(labels).allElementsBoundByIndex.first(where: { $0.isHittable }) { return button }
        }
        return nil
    }
    @MainActor private func capture(_ name: String, _ app: XCUIApplication) {
        let image = XCTAttachment(screenshot: app.screenshot()); image.name = name; image.lifetime = .keepAlways; add(image)
        let tree = XCTAttachment(string: app.debugDescription); tree.name = name + " AX"; tree.lifetime = .keepAlways; add(tree)
    }
}

private enum FixtureColor: String, CaseIterable {
    case red, green, blue

    var photoTitle: String {
        switch self {
        case .red: "Synthetic uPic fixture A"
        case .green: "Synthetic uPic fixture B"
        case .blue: "Synthetic uPic fixture C"
        }
    }
}
private struct MediaEvidence: Codable {
    let position: Int
    let filename: String
    let contentType: String
    let width: Int
    let height: Int
    let byteCount: Int
    let sha256: String
}
private func fixtureColor(in data: Data) throws -> FixtureColor? {
    let source = try XCTUnwrap(CGImageSourceCreateWithData(data as CFData, nil))
    let image = try XCTUnwrap(CGImageSourceCreateImageAtIndex(source, 0, nil))
    let colorSpace = try XCTUnwrap(CGColorSpace(name: CGColorSpace.sRGB))
    let context = try XCTUnwrap(CGContext(data: nil, width: 32, height: 32, bitsPerComponent: 8, bytesPerRow: 128,
        space: colorSpace, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
    context.draw(image, in: CGRect(x: 0, y: 0, width: 32, height: 32))
    let pixels = try XCTUnwrap(context.data).assumingMemoryBound(to: UInt8.self)
    var votes = [0, 0, 0]
    for index in 0..<(32 * 32) {
        let channels = (0..<3).map { Double(pixels[index * 4 + $0]) }
        for color in 0..<3 where channels[color] > 60 && (0..<3).filter({ $0 != color }).allSatisfy({ channels[color] > channels[$0] * 1.5 }) {
            votes[color] += 1
        }
    }
    guard let best = votes.indices.max(by: { votes[$0] < votes[$1] }), votes[best] > 256 else { return nil }
    return [FixtureColor.red, .green, .blue][best]
}

#endif
