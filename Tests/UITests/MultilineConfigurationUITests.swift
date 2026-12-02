import Darwin
import Foundation
import XCTest
import UPicData
import UPicDomain
import UPicPlugins

/// Public synthetic text only. The plugin has no network permissions and these
/// tests never start a trial or submit an upload.
final class MultilineConfigurationUITests: XCTestCase {
    private static let initialPEM = "-----BEGIN PUBLIC KEY-----\nU1lOVEhFVElDLUlOSVRJQUw=\n-----END PUBLIC KEY-----\n"
    private static let editedPEM = "-----BEGIN PUBLIC KEY-----\nU1lOVEhFVElDLUVESVRFRA==\n-----END PUBLIC KEY-----\n"
    private static let crlfPEM = "-----BEGIN PUBLIC KEY-----\r\nU1lOVEhFVElDLUNSTEY=\r\n-----END PUBLIC KEY-----\r\n"

    @MainActor func testSecretDraftCancelRevertApplySaveAndRelaunch() async throws {
        let (fixture, app) = try await prepare(initial: Self.initialPEM)
        launchEditor(app, target: fixture.targetName)
        assertMaskedSummary(in: app)
        openMultiline(in: app)
        guard replaceEditorText(Self.editedPEM, in: app) else { return }
        activate(app.buttons["destination.multiline.cancel"], in: app)
        expectEditorClosed(in: app)
        try await fixture.assertPersisted(Self.initialPEM)

        openMultiline(in: app)
        expectValue(editor(in: app), Self.initialPEM)
        guard replaceEditorText("discard this synthetic draft", in: app) else { return }
        activate(app.buttons["destination.multiline.revert"], in: app)
        expectValue(editor(in: app), Self.initialPEM)
        guard replaceEditorText(Self.editedPEM, in: app) else { return }
        activate(app.buttons["destination.multiline.apply"], in: app)
        expectEditorClosed(in: app)
        assertMaskedSummary(in: app)
        // Applying changes the destination form, not its persisted record.
        try await fixture.assertPersisted(Self.initialPEM)
        capture("multiline-applied-secret-summary", app)
        activate(destinationSave(in: app), in: app)
        try await fixture.waitForPersisted(Self.editedPEM)

        app.terminate()
        launchEditor(app, target: fixture.targetName)
        assertMaskedSummary(in: app)
        openMultiline(in: app)
        expectValue(editor(in: app), Self.editedPEM)
        try await fixture.assertPersisted(Self.editedPEM)
        capture("multiline-LF-after-relaunch", app)
    }

    @MainActor func testCRLFAndTrailingNewlineSurviveRevertApplyAndUnrelatedSave() async throws {
        let (fixture, app) = try await prepare(initial: Self.crlfPEM)
        launchEditor(app, target: fixture.targetName)
        openMultiline(in: app)
        // The CRLF bytes originate in persisted data, not synthesized Return
        // key events. Revert must recover that exact original string.
        guard replaceEditorText("discard synthetic edit", in: app) else { return }
        activate(app.buttons["destination.multiline.revert"], in: app)
        activate(app.buttons["destination.multiline.apply"], in: app)
        expectEditorClosed(in: app)
        let renamed = fixture.targetName + " renamed"
        guard replaceText(app.textFields["destination.name"], with: renamed, in: app) else { return }
        activate(destinationSave(in: app), in: app)
        try await fixture.waitForPersisted(Self.crlfPEM, name: renamed)
        app.terminate()
        launchEditor(app, target: renamed)
        assertMaskedSummary(in: app)
        openMultiline(in: app)
        // Applying without editing must also preserve native CRLF input.
        activate(app.buttons["destination.multiline.apply"], in: app)
        expectEditorClosed(in: app)
        try await fixture.assertPersisted(Self.crlfPEM, name: renamed)
        capture("multiline-CRLF-after-relaunch", app)
    }

    #if os(macOS)
    @MainActor func testImportingPublicCRLFTextFilePreservesExactBytes() async throws {
        let (fixture, app) = try await prepare(initial: Self.initialPEM)
        let source = fixture.directory.appendingPathComponent("public-synthetic-key.pem")
        try Data(Self.crlfPEM.utf8).write(to: source)
        launchEditor(app, target: fixture.targetName)
        openMultiline(in: app)
        activate(app.buttons["destination.multiline.import"], in: app)
        // The real NSOpenPanel publishes title "打开" with an empty label.
        // Scope stable AppKit identifiers to the observed open-panel sheet.
        let panel = app.sheets["open-panel"].firstMatch
        let open = panel.buttons["OKButton"].firstMatch
        let pickerOpened = open.waitForExistence(timeout: 5)
        captureFilePickerState("opened", app)
        XCTAssertTrue(pickerOpened, "The real file picker must open before Go to Folder.")
        guard pickerOpened else { return }
        app.typeKey("g", modifierFlags: [.command, .shift])
        let pathField = panel.descendants(matching: .textField)["PathTextField"].firstMatch
        let pathExists = pathField.waitForExistence(timeout: 5)
        XCTAssertTrue(pathExists)
        guard pathExists else { captureFilePickerState("path-missing", app); return }
        guard expect(pathField, matching: NSPredicate(format: "exists == true AND hittable == true AND enabled == true")) else {
            captureFilePickerState("path-unavailable", app); return
        }
        pathField.click()
        pathField.typeKey("a", modifierFlags: .command)
        pathField.typeText(source.path)
        app.typeKey(.return, modifierFlags: [])
        guard expect(open, matching: NSPredicate(format: "exists == true AND hittable == true AND enabled == true")) else {
            captureFilePickerState("open-unavailable", app); return
        }
        open.click()
        guard expect(open, matching: NSPredicate(format: "exists == false")) else {
            captureFilePickerState("not-dismissed", app); return
        }
        let apply = app.buttons["destination.multiline.apply"]
        guard expect(apply, matching: NSPredicate(format: "exists == true AND enabled == true")) else {
            captureFilePickerState("editor-not-ready", app); return
        }
        let canRevert = app.buttons["destination.multiline.revert"].waitForExistence(timeout: 5)
        XCTAssertTrue(canRevert)
        guard canRevert else { captureFilePickerState("revert-missing", app); return }
        capture("multiline-imported-public-CRLF", app)
        activate(apply, in: app)
        expectEditorClosed(in: app)
        try await fixture.assertPersisted(Self.initialPEM)
        activate(destinationSave(in: app), in: app)
        try await fixture.waitForPersisted(Self.crlfPEM)
        app.terminate()
        launchEditor(app, target: fixture.targetName)
        try await fixture.assertPersisted(Self.crlfPEM)
        assertMaskedSummary(in: app)
    }

    @MainActor private func captureFilePickerState(_ phase: String, _ app: XCUIApplication) {
        capture("multiline-file-picker-\(phase)", app)
        let tree = XCTAttachment(string: app.debugDescription)
        tree.name = "multiline-file-picker-\(phase)-AX"; tree.lifetime = .keepAlways; add(tree)
    }
    #endif

    @MainActor private func prepare(initial: String) async throws -> (MultilineUIFixture, XCUIApplication) {
        // Immediate XCTest interruption while this MainActor async test owns
        // the actor can block its MainActor async teardown. Record failures and
        // return normally from critical input helpers so cleanup can run.
        continueAfterFailure = true
        let fixture = try MultilineUIFixture()
        let app = XCUIApplication()
        addTeardownBlock { @MainActor in try await fixture.close(app: app) }
        try await fixture.seed(initial: initial)
        app.launchEnvironment["UPIC_TEST_DATA_DIR"] = fixture.directory.path
        app.launchEnvironment.removeValue(forKey: "UPIC_TEST_STORAGE_NAME")
        app.launchArguments = ["-AppleLanguages", "(zh-Hans)", "-AppleLocale", "zh_CN"]
        let location = XCTAttachment(string: "MultilineConfigurationFixtures/\(fixture.directory.lastPathComponent)")
        location.name = "Isolated multiline fixture"; location.lifetime = .keepAlways; add(location)
        return (fixture, app)
    }

    @MainActor private func launchEditor(_ app: XCUIApplication, target: String) {
        app.launch()
        XCTAssertTrue(app.descendants(matching: .any)["upload.page"].firstMatch.waitForExistence(timeout: 20))
        #if os(macOS)
        let page = app.toolbars.descendants(matching: .any).matching(NSPredicate(format: "label == %@", "上传目标")).firstMatch
        #else
        let tab = app.tabBars.buttons["上传目标"]
        let page = tab.exists ? tab : app.buttons["上传目标"].firstMatch
        #endif
        activate(page, in: app)
        let targetRow = app.staticTexts[target].firstMatch
        XCTAssertTrue(targetRow.waitForExistence(timeout: 10))
        activate(targetRow, in: app)
        XCTAssertTrue(app.textFields["destination.name"].waitForExistence(timeout: 5))
        expectValue(app.textFields["destination.name"], target)
    }

    @MainActor private func openMultiline(in app: XCUIApplication) {
        activate(app.buttons["destination.multiline.privateKey"], in: app)
        XCTAssertTrue(editor(in: app).waitForExistence(timeout: 5))
        XCTAssertTrue(app.staticTexts["编辑时显示完整内容。"].firstMatch.exists)
        XCTAssertTrue(app.staticTexts["保留全部换行和 BEGIN/END 行。"].firstMatch.exists)
        XCTAssertTrue(app.staticTexts["应用后，请保存上传目标。"].firstMatch.exists)
    }
    @MainActor private func editor(in app: XCUIApplication) -> XCUIElement {
        app.textViews["destination.multiline.editor"].firstMatch
    }
    @MainActor private func destinationSave(in app: XCUIApplication) -> XCUIElement {
        #if os(iOS)
        app.navigationBars.buttons["保存"].firstMatch
        #else
        app.windows.firstMatch.buttons["保存"].firstMatch
        #endif
    }
    @MainActor private func replaceEditorText(_ value: String, in app: XCUIApplication) -> Bool {
        replaceText(editor(in: app), with: value, in: app)
    }
    @MainActor private func replaceText(_ field: XCUIElement, with value: String, in app: XCUIApplication) -> Bool {
        reveal(field, in: app, down: false)
        guard visible(field, in: app) else { return false }
        activate(field, in: app)
        #if os(macOS)
        field.typeKey("a", modifierFlags: .command)
        field.typeText(XCUIKeyboardKey.delete.rawValue)
        #else
        let previous = field.value as? String
        if previous != "" && previous != field.placeholderValue {
            // Synthetic Command+A did not select the existing text in the
            // simulator recording. Use the native selection action, and fail
            // before typing if the old contents were not completely removed.
            field.press(forDuration: 1.1)
            let selectAll = app.descendants(matching: .any)
                .matching(NSPredicate(format: "label IN %@", ["全选", "Select All"]))
            let menuVisible = XCTNSPredicateExpectation(
                predicate: NSPredicate { _, _ in
                    selectAll.allElementsBoundByIndex.contains { $0.exists && $0.isHittable }
                }, object: nil)
            let menuResult = XCTWaiter.wait(for: [menuVisible], timeout: 5)
            if menuResult != .completed { captureInputFailure("selection-menu", field: field, expected: "", app: app) }
            XCTAssertEqual(menuResult, .completed, "The native Select All action must be visible.")
            guard menuResult == .completed else { return false }
            guard let action = selectAll.allElementsBoundByIndex.first(where: { $0.exists && $0.isHittable }) else {
                XCTFail("The native Select All action disappeared before selection.")
                return false
            }
            action.tap()
            field.typeText(XCUIKeyboardKey.delete.rawValue)
        }
        #endif
        let empty = XCTNSPredicateExpectation(
            predicate: NSPredicate(format: "value == %@ OR value == placeholderValue", ""), object: field)
        let clearResult = XCTWaiter.wait(for: [empty], timeout: 5)
        if clearResult != .completed { captureInputFailure("clear", field: field, expected: "", app: app) }
        XCTAssertEqual(clearResult, .completed, "Replacing fixture text requires a completely empty field first.")
        guard clearResult == .completed else { return false }
        if !value.isEmpty { field.typeText(value) }
        let exact = XCTNSPredicateExpectation(predicate: NSPredicate(format: "value == %@", value), object: field)
        let inputResult = XCTWaiter.wait(for: [exact], timeout: 5)
        if inputResult != .completed { captureInputFailure("typed", field: field, expected: value, app: app) }
        XCTAssertEqual(inputResult, .completed, "The complete synthetic input must match exactly.")
        return inputResult == .completed
    }
    @MainActor private func captureInputFailure(_ phase: String, field: XCUIElement, expected: String, app: XCUIApplication) {
        // Only this suite's public synthetic PEM/name is captured. Preserve
        // CR and LF in evidence; never normalize the seeded or expected value.
        let actual = field.value as? String
        let evidence: [String: Any] = [
            "phase": phase,
            "field": field.identifier,
            "expected": expected,
            "actual": actual as Any? ?? NSNull(),
            "expectedUTF8": Array(expected.utf8),
            "actualUTF8": actual.map { Array($0.utf8) } as Any? ?? NSNull()
        ]
        let text = (try? JSONSerialization.data(withJSONObject: evidence, options: [.prettyPrinted, .sortedKeys]))
            .flatMap { String(data: $0, encoding: .utf8) } ?? String(describing: evidence)
        let values = XCTAttachment(string: text)
        values.name = "multiline-input-\(phase)-bytes"; values.lifetime = .keepAlways; add(values)
        capture("multiline-input-\(phase)", app)
        let tree = XCTAttachment(string: app.debugDescription)
        tree.name = "multiline-input-\(phase)-AX"; tree.lifetime = .keepAlways; add(tree)
    }
    @MainActor private func expectEditorClosed(in app: XCUIApplication) {
        expect(editor(in: app), matching: NSPredicate(format: "exists == false"))
    }
    @MainActor private func assertMaskedSummary(in app: XCUIApplication) {
        let summary = app.descendants(matching: .any)["destination.field.privateKey"].firstMatch
        reveal(summary, in: app)
        #if os(macOS)
        expect(summary, matching: NSPredicate(format: "value == %@", "已设置 · 3 行"))
        #else
        expect(summary, matching: NSPredicate(format: "label == %@", "已设置 · 3 行"))
        #endif
        XCTAssertFalse(app.secureTextFields["destination.field.privateKey"].exists)
        XCTAssertFalse(app.textFields["destination.field.privateKey"].exists)
        XCTAssertFalse(app.staticTexts.matching(NSPredicate(format: "label CONTAINS %@ OR value CONTAINS %@", "BEGIN PUBLIC KEY", "BEGIN PUBLIC KEY")).firstMatch.exists)
    }

    @MainActor private func activate(_ element: XCUIElement, in app: XCUIApplication) {
        reveal(element, in: app)
        #if os(macOS)
        element.click()
        #else
        element.tap()
        #endif
    }
    @MainActor private func reveal(_ element: XCUIElement, in app: XCUIApplication, down: Bool = true) {
        for _ in 0..<8 {
            if visible(element, in: app) { return }
            #if os(macOS)
            app.scrollViews.firstMatch.scroll(byDeltaX: 0, deltaY: down ? -180 : 180)
            #else
            let form = app.descendants(matching: .any)["destination.form"].firstMatch
            let frame = form.exists ? form.frame : app.frame
            let keyboard = app.keyboards.firstMatch
            let top = max(frame.minY + 24, app.frame.minY + 120)
            let bottom = min(frame.maxY - 24, keyboard.exists ? keyboard.frame.minY - 24 : app.frame.maxY - 100)
            XCTAssertGreaterThan(bottom, top)
            let origin = app.coordinate(withNormalizedOffset: .zero)
            let upper = top + (bottom - top) * 0.2
            let lower = top + (bottom - top) * 0.8
            origin.withOffset(CGVector(dx: frame.midX, dy: down ? lower : upper)).press(forDuration: 0.05,
                thenDragTo: origin.withOffset(CGVector(dx: frame.midX, dy: down ? upper : lower)))
            #endif
        }
        capture("multiline-unreachable-control", app)
        let tree = XCTAttachment(string: app.debugDescription)
        tree.name = "Multiline AX"; tree.lifetime = .keepAlways; add(tree)
        XCTAssertTrue(visible(element, in: app), "Expected visible control: \(element)")
    }
    @MainActor private func visible(_ element: XCUIElement, in app: XCUIApplication) -> Bool {
        guard element.exists, element.isHittable else { return false }
        #if os(iOS)
        let keyboard = app.keyboards.firstMatch
        return app.frame.contains(element.frame) && (!keyboard.exists || !keyboard.frame.intersects(element.frame))
        #else
        return true
        #endif
    }
    @MainActor private func expectValue(_ element: XCUIElement, _ value: String) {
        expect(element, matching: NSPredicate(format: "value == %@", value))
    }
    @discardableResult
    @MainActor private func expect(_ element: XCUIElement, matching predicate: NSPredicate,
                                  file: StaticString = #filePath, line: UInt = #line) -> Bool {
        let result = XCTWaiter.wait(for: [XCTNSPredicateExpectation(predicate: predicate, object: element)], timeout: 5)
        XCTAssertEqual(result, .completed, file: file, line: line)
        return result == .completed
    }
    @MainActor private func capture(_ name: String, _ app: XCUIApplication) {
        let image = XCTAttachment(screenshot: app.screenshot()); image.name = name; image.lifetime = .keepAlways; add(image)
    }
}

@MainActor private final class MultilineUIFixture {
    let directory: URL
    let targetName = "Multiline UI Fixture"
    private let destinationID = UUID()
    private var retainedStore: LibraryStore?
    private weak var observedStore: LibraryStore?
    private var generation: UUID?

    init() throws {
        #if os(macOS)
        // macOS protects app-group containers by provisioning identity. The
        // separate UITesting host and runner share only this synthetic namespace.
        let user = try XCTUnwrap(getpwuid(getuid()))
        let home = URL(fileURLWithPath: String(cString: user.pointee.pw_dir), isDirectory: true)
        let group = home.appendingPathComponent("Library/Application Support/uPic-UI-Fixtures", isDirectory: true)
        #else
        let group = try XCTUnwrap(FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: "group.svend.uPic"))
        #endif
        directory = group.appendingPathComponent("MultilineConfigurationFixtures", isDirectory: true).appendingPathComponent(UUID().uuidString)
        let store = try LibraryStore(directory: directory, allowsCloudSync: false)
        retainedStore = store; observedStore = store
    }

    func seed(initial: String) async throws {
        let store = try XCTUnwrap(retainedStore)
        let catalog = try PluginCatalog(rootDirectory: directory.appendingPathComponent("Plugins"))
        let source = directory.appendingPathComponent("synthetic.upicplugin")
        try FileManager.default.createDirectory(at: source, withIntermediateDirectories: true)
        // JSON is the external authoring contract under test, including the
        // explicit protocol-2 feature declaration required for multiline input.
        let manifest = #"""
        {"id":"test.upic.multiline-ui","name":"多行文本测试","version":"1.0.0","sdkVersion":2,
         "publisher":"Local UI tests","description":"Synthetic text only; no network",
         "entry":"plugin.js","allowedHosts":[],"endpointFields":[],"requiredCapabilities":["config.multiline"],
         "fields":[{"id":"privateKey","label":"签名凭据","type":"secret","required":true,"multiline":true,"help":"保留全部换行和 BEGIN/END 行。"}]}
        """#
        try Data(manifest.utf8).write(to: source.appendingPathComponent("manifest.json"))
        try Data("function prepareUpload(){throw new Error('UI_ONLY_NO_UPLOAD');} function finishUpload(){throw new Error('UI_ONLY_NO_UPLOAD');}".utf8)
            .write(to: source.appendingPathComponent("plugin.js"))
        let package = try await catalog.install(from: source)
        XCTAssertTrue(package.manifest.allowedHosts.isEmpty && package.manifest.endpointFields.isEmpty)
        try await catalog.setTrusted(package, trusted: true)
        let generation = try await store.accountGeneration()
        self.generation = generation
        _ = try await store.saveDestination(Destination(id: destinationID, name: targetName, pluginID: package.manifest.id,
            configuration: ["privateKey": initial], configuredPluginVersion: package.manifest.version), intent: .create, expectedGeneration: generation)
        try await store.savePreferences(AppPreferences(defaultDestinationID: destinationID, copyAfterUpload: false), expectedGeneration: generation)
    }

    func assertPersisted(_ text: String, name: String? = nil, file: StaticString = #filePath, line: UInt = #line) async throws {
        let destination = try await readDestination()
        XCTAssertEqual(Data((destination.configuration["privateKey"] ?? "").utf8), Data(text.utf8),
                       "UTF-8 bytes, including CR/LF and trailing newlines, must match exactly.", file: file, line: line)
        if let name { XCTAssertEqual(destination.name, name, file: file, line: line) }
    }
    func waitForPersisted(_ text: String, name: String? = nil) async throws {
        let deadline = ContinuousClock.now.advanced(by: .seconds(10))
        while ContinuousClock.now < deadline {
            let destination = try await readDestination()
            if Data((destination.configuration["privateKey"] ?? "").utf8) == Data(text.utf8), name == nil || destination.name == name { return }
            try await Task.sleep(for: .milliseconds(50))
        }
        try await assertPersisted(text, name: name)
    }
    private func readDestination() async throws -> Destination {
        let store = try XCTUnwrap(retainedStore)
        let generation = try XCTUnwrap(generation)
        let snapshot = try await store.snapshot(expectedGeneration: generation)
        XCTAssertTrue(snapshot.jobs.isEmpty && snapshot.records.isEmpty, "This fixture must never upload.")
        return try XCTUnwrap(snapshot.destinations.first { $0.id == destinationID })
    }

    func close(app: XCUIApplication) async throws {
        app.terminate()
        retainedStore = nil
        let deadline = ContinuousClock.now.advanced(by: .seconds(10))
        while true {
            let filesAreOpen: Bool
            do { filesAreOpen = try hasOpenFixtureFiles() }
            catch {
                XCTFail("Cannot inspect open fixture files; preserving the fixture: \(error.localizedDescription)")
                return
            }
            if observedStore == nil && !filesAreOpen { break }
            guard ContinuousClock.now < deadline else {
                XCTFail("Fixture database is still open; preserving it instead of unlinking a live SQLite store.")
                return
            }
            try await Task.sleep(for: .milliseconds(20))
        }
        try FileManager.default.removeItem(at: directory)
    }
    private func hasOpenFixtureFiles() throws -> Bool {
        let prefix = directory.resolvingSymlinksInPath().path + "/"
        // The process limit can be a million. Enumerate only descriptors that
        // are currently open; failure to inspect must never authorize deletion.
        let descriptors = try FileManager.default.contentsOfDirectory(atPath: "/dev/fd").compactMap(Int32.init)
        for descriptor in descriptors {
            var path = [CChar](repeating: 0, count: Int(MAXPATHLEN))
            let result = path.withUnsafeMutableBufferPointer { fcntl(descriptor, F_GETPATH, $0.baseAddress!) }
            let bytes = path.prefix { $0 != 0 }.map { UInt8(bitPattern: $0) }
            if result == 0 {
                // F_GETPATH may report /private/var where Foundation returns
                // /var. Compare paths canonicalized by the same API.
                let file = URL(fileURLWithPath: String(decoding: bytes, as: UTF8.self))
                    .resolvingSymlinksInPath().path
                if file.hasPrefix(prefix) { return true }
            }
        }
        return false
    }
}
