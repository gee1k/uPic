#if os(macOS)
import AppKit
import Darwin
import Foundation
import Synchronization
import XCTest
import UPicData
import UPicDomain
import UPicPlugins

/// Real Launch Services delivery to this build only. Both destinations use a
/// plugin with no network permissions which throws before preparing a request.
final class MacSystemIngressUITests: XCTestCase {
    @MainActor private var stageTrace: [String] = []

    @MainActor func testSystemFileOpenAdmitsOneJobForSelectedTarget() async throws {
        try await exerciseSystemFileOpen(filenames: ["local.txt"])
    }

    @MainActor func testSystemMultiFileOpenPreservesOneOrderedBatchForSelectedTarget() async throws {
        try await exerciseSystemFileOpen(filenames: ["旅行, 100% & #.txt", "第二个文件.txt"])
    }

    @MainActor private func exerciseSystemFileOpen(filenames: [String]) async throws {
        let storeKit = try await LocalStoreKitFixture(forUserInterfaceTesting: true)
        defer { storeKit.reset() }
        // Return normally on critical failures so the async test releases the
        // app and SwiftData objects rather than stranding MainActor teardown.
        continueAfterFailure = true
        stageTrace = ["setup.begin"]
        defer {
            let trace = XCTAttachment(string: stageTrace.joined(separator: "\n"))
            trace.name = "System file-open stages and identities"; trace.lifetime = .keepAlways; add(trace)
        }
        let applicationURL = try exactBuiltApplicationURL()
        stageTrace.append("build.application=\(applicationURL.path)")
        let bundleID = try XCTUnwrap(Bundle(url: applicationURL)?.bundleIdentifier)
        for running in NSRunningApplication.runningApplications(withBundleIdentifier: bundleID) {
            guard running.bundleURL?.resolvingSymlinksInPath() == applicationURL else {
                throw IngressFixtureError("Another installation is running; stop this test rather than targeting it.")
            }
        }

        let user = try XCTUnwrap(getpwuid(getuid()))
        let home = URL(fileURLWithPath: String(cString: user.pointee.pw_dir), isDirectory: true)
        // This is the existing, explicitly entitled Mac UI-test namespace.
        // It never opens the real AppGroup library or a CloudKit container.
        let directory = home.appendingPathComponent("Library/Application Support/uPic-UI-Fixtures/MacSystemIngressFixtures", isDirectory: true)
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        let store = try LibraryStore(directory: directory, allowsCloudSync: false)
        let catalog = try PluginCatalog(rootDirectory: directory.appendingPathComponent("Plugins"))
        let manifest = PluginManifest(id: "test.upic.system-file-open", name: "系统文件打开测试", version: "1.0.0",
            publisher: "Local UI tests", description: "Always fails before any HTTP request",
            fields: [PluginField(id: "marker", label: "测试标记", required: true)])
        guard manifest.allowedHosts.isEmpty, manifest.endpointFields.isEmpty, manifest.updateURL == nil else {
            throw IngressFixtureError("The fixture must have no network or update permissions.")
        }
        let source = directory.appendingPathComponent("synthetic.upicplugin", isDirectory: true)
        try FileManager.default.createDirectory(at: source, withIntermediateDirectories: true)
        try JSONEncoder().encode(manifest).write(to: source.appendingPathComponent("manifest.json"))
        try Data("function prepareUpload(){throw new Error('SYSTEM_FILE_OPEN_FIXTURE');} function finishUpload(){throw new Error('UNREACHABLE');}".utf8)
            .write(to: source.appendingPathComponent("plugin.js"))
        let package = try await traced("catalog.install") { try await catalog.install(from: source) }
        try await traced("catalog.trust") { try await catalog.setTrusted(package, trusted: true) }
        let generation = try await store.accountGeneration()
        let fixtureID = String(directory.lastPathComponent.prefix(8))
        let defaultTarget = try await store.saveDestination(Destination(name: "默认目标 · \(fixtureID)", pluginID: manifest.id,
            configuration: ["marker": "default"], createdAt: Date(timeIntervalSince1970: 1_700_000_000)),
            intent: .create, expectedGeneration: generation)
        let selectedTarget = try await store.saveDestination(Destination(name: "当前目标 · \(fixtureID)", pluginID: manifest.id,
            configuration: ["marker": "selected"], createdAt: Date(timeIntervalSince1970: 1_700_000_001)),
            intent: .create, expectedGeneration: generation)
        try await store.savePreferences(AppPreferences(defaultDestinationID: defaultTarget.id, copyAfterUpload: false),
            expectedGeneration: generation)

        // The input is outside the app's entitled fixture namespace. Its real
        // system open event must grant access before the app can stage it.
        let inputDirectory = FileManager.default.temporaryDirectory
            .appendingPathComponent("uPic-SystemOpen-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: inputDirectory, withIntermediateDirectories: true)
        let inputs = filenames.map { inputDirectory.appendingPathComponent($0) }
        let contents = filenames.map { Data("Public uPic system file-open fixture: \($0)\r\nSelected target only.\n".utf8) }
        for (input, bytes) in zip(inputs, contents) { try bytes.write(to: input) }

        let app = XCUIApplication()
        app.launchEnvironment["UPIC_TEST_DATA_DIR"] = directory.path
        app.launchEnvironment.removeValue(forKey: "UPIC_TEST_STORAGE_NAME")
        app.launchArguments = ["-AppleLanguages", "(zh-Hans)", "-AppleLocale", "zh_CN"]
        defer { app.terminate() }
        // Preserve these tiny UUID-scoped inputs and stores as evidence; do not
        // unlink a SQLite file while either process still owns its container.
        let location = XCTAttachment(string: "Library: \(directory.path)\nPublic inputs: \(inputs.map(\.path).joined(separator: "\n"))\nExact app: \(applicationURL.path)")
        location.name = "System file-open isolated fixture"; location.lifetime = .keepAlways; add(location)
        app.launch()
        stageTrace.append("app.launched fixture=\(directory.lastPathComponent)")
        guard require(app.descendants(matching: .any)["upload.page"].firstMatch.waitForExistence(timeout: 20),
                      "The isolated app must open its upload page", app: app) else { return }
        let instances = NSRunningApplication.runningApplications(withBundleIdentifier: bundleID)
            .filter { $0.bundleURL?.resolvingSymlinksInPath() == applicationURL }
        guard require(instances.count == 1, "There must be one instance of this exact built app", app: app),
              let processID = instances.first?.processIdentifier else { return }
        stageTrace.append("app.identity pid=\(processID) expectedTarget=\(selectedTarget.id)")
        let target = app.descendants(matching: .any)["upload.destination"].firstMatch
        guard await waitUntil("The isolated default target must appear", app: app, condition: {
            target.exists && target.value as? String == defaultTarget.name
        }) else { return }

        guard selectPage("设置", app: app) else { return }
        let manage = app.buttons["管理购买与体验"]
        guard reveal(manage, app: app) else { return }
        manage.click()
        let trial = app.buttons["pro.startTrial"]
        guard await waitUntil("The verified local free-trial product must enable its App Store action", app: app,
                              condition: { trial.exists && trial.isHittable && trial.isEnabled }) else { return }
        try LocalStoreKitFixture.validateApplicationProducts(trial.value as? String)
        trial.click()
        guard await waitUntil("The verified StoreKit trial must dismiss the offer", app: app,
                              condition: { !app.buttons["pro.done"].exists }) else { return }
        let activeTrial = app.descendants(matching: .any).matching(NSPredicate(
            format: "label CONTAINS %@ OR value CONTAINS %@", "体验还剩", "体验还剩")).firstMatch
        guard require(activeTrial.waitForExistence(timeout: 5), "The StoreKit trial must become active", app: app),
              selectPage("上传", app: app) else { return }

        guard require(target.exists && target.isHittable, "Target selection must be available", app: app) else { return }
        target.click()
        // The native Menu/Picker exposes its default item ordering to keyboard
        // navigation: unselected, then the two creation-ordered fixture targets.
        app.typeKey(.home, modifierFlags: [])
        app.typeKey(.downArrow, modifierFlags: [])
        app.typeKey(.downArrow, modifierFlags: [])
        app.typeKey(.return, modifierFlags: [])
        guard await waitUntil("Choose the non-default target before delivering the system event", app: app,
                              condition: { target.value as? String == selectedTarget.name }) else { return }
        let beforeOpen = try await readSnapshot(store, generation: generation, stage: "before-system-open")
        guard require(beforeOpen.jobs.isEmpty && beforeOpen.records.isEmpty,
                      "The UUID fixture must be empty before the system event", app: app) else { return }

        let configuration = NSWorkspace.OpenConfiguration()
        configuration.allowsRunningApplicationSubstitution = false
        configuration.createsNewApplicationInstance = false
        configuration.promptsUserIfNeeded = false
        configuration.addsToRecentItems = false
        configuration.environment = app.launchEnvironment
        let callback = expectation(description: "Launch Services delivers the file to this exact app")
        let outcome = Mutex<Result<OpenedApplication, IngressFixtureError>?>(nil)
        NSWorkspace.shared.open(inputs, withApplicationAt: applicationURL, configuration: configuration) { opened, error in
            let result: Result<OpenedApplication, IngressFixtureError>
            if let error {
                result = .failure(IngressFixtureError("NSWorkspace.open " + workspaceErrorDescription(error as NSError)))
            }
            else if let opened, let url = opened.bundleURL {
                result = .success(OpenedApplication(url: url.resolvingSymlinksInPath(), processID: opened.processIdentifier))
            } else { result = .failure(IngressFixtureError("System file-open returned no app identity.")) }
            outcome.withLock { $0 = result }
            callback.fulfill()
        }
        await fulfillment(of: [callback], timeout: 15)
        let opened = try await traced("workspace.callback") { try XCTUnwrap(outcome.withLock { $0 }).get() }
        stageTrace.append("workspace.identity pid=\(opened.processID) url=\(opened.url.path)")
        guard require(opened.url == applicationURL && opened.processID == processID,
                      "Launch Services must reuse the isolated app, never another installed copy", app: app) else { return }

        var jobs: [UploadJob] = []
        var terminalSince: ContinuousClock.Instant?
        var stabilized = false
        var snapshotNumber = 0
        let deadline = ContinuousClock.now.advanced(by: .seconds(25))
        while ContinuousClock.now < deadline {
            snapshotNumber += 1
            jobs = try await readSnapshot(store, generation: generation, stage: "after-system-open-\(snapshotNumber)").jobs
            guard require(jobs.count <= inputs.count, "One system event must not be admitted by both URL handlers", app: app) else { return }
            if jobs.count == inputs.count && jobs.allSatisfy({ $0.state == .failed }) {
                if terminalSince == nil { terminalSince = .now }
                if let terminalSince, ContinuousClock.now - terminalSince >= .seconds(3) { stabilized = true; break }
            } else { terminalSince = nil }
            try await Task.sleep(for: .milliseconds(100))
        }
        guard require(stabilized && jobs.count == inputs.count, "Exactly one job per input must reach the inert plugin", app: app) else { return }
        XCTAssertEqual(Set(jobs.map(\.batchID)).count, 1, "One native array event must remain one upload batch")
        let ordered = jobs.sorted { $0.position < $1.position }
        for (index, job) in ordered.enumerated() {
            XCTAssertEqual(job.state, .failed)
            XCTAssertEqual(job.errorMessage, PluginFailure.executionFailed.localizedDescription)
            XCTAssertEqual(job.destination.id, selectedTarget.id)
            XCTAssertEqual(job.destination.revision, selectedTarget.revision)
            XCTAssertEqual(job.destination.configuration, selectedTarget.configuration)
            XCTAssertNotEqual(job.destination.id, defaultTarget.id)
            XCTAssertEqual(job.filename, filenames[index])
            XCTAssertEqual(job.pluginVersion, manifest.version)
            XCTAssertEqual(job.position, index)
            XCTAssertEqual(try Data(contentsOf: store.stagingDirectory.appendingPathComponent(job.stagedFileName)), contents[index])
            XCTAssertEqual(try Data(contentsOf: inputs[index]), contents[index], "Staging must not modify the source file")
        }
        let snapshot = try await readSnapshot(store, generation: generation, stage: "final-stable-result")
        XCTAssertEqual(snapshot.jobs.count, inputs.count)
        XCTAssertTrue(snapshot.records.isEmpty)
        XCTAssertEqual(snapshot.preferences.defaultDestinationID, defaultTarget.id,
                       "The event must use the explicit selection without changing the saved default")
        capture("system-file-open-\(inputs.count)-failed-jobs", app: app)
    }

    @MainActor private func traced<Value>(_ stage: String, operation: () async throws -> Value) async throws -> Value {
        stageTrace.append("\(stage).begin")
        do {
            let value = try await operation()
            stageTrace.append("\(stage).end")
            return value
        } catch {
            let cocoa = error as NSError
            let message = "[SystemIngress \(stage)] domain=\(cocoa.domain) code=\(cocoa.code): \(cocoa.localizedDescription)"
            stageTrace.append(message)
            XCTFail(message)
            throw error
        }
    }

    @MainActor private func readSnapshot(_ store: LibraryStore, generation: UUID, stage: String) async throws -> LibrarySnapshot {
        let snapshot = try await traced(stage) { try await store.snapshot(expectedGeneration: generation) }
        let jobs = snapshot.jobs.map { "\($0.id):\($0.destination.id):\($0.state.rawValue)" }.joined(separator: ",")
        stageTrace.append("\(stage).identity generation=\(generation) jobs=[\(jobs)] records=\(snapshot.records.count)")
        return snapshot
    }

    /// XCTest's bundle lives in Runner.app/Contents/PlugIns. Only its sibling
    /// uPic.app from this build products directory is a permitted system target.
    private func exactBuiltApplicationURL() throws -> URL {
        var ancestor = Bundle(for: Self.self).bundleURL.resolvingSymlinksInPath()
        while ancestor.path != "/" && ancestor.pathExtension != "app" {
            ancestor.deleteLastPathComponent()
        }
        guard ancestor.lastPathComponent.hasSuffix("-Runner.app"),
              ["Debug-UITesting", "Debug"].contains(ancestor.deletingLastPathComponent().lastPathComponent) else {
            throw IngressFixtureError("Cannot resolve this XCTest runner's build products directory.")
        }
        let expected = ancestor.deletingLastPathComponent().appendingPathComponent("uPic.app", isDirectory: true)
            .resolvingSymlinksInPath()
        guard expected.deletingLastPathComponent() == ancestor.deletingLastPathComponent(),
              let bundle = Bundle(url: expected), bundle.bundleIdentifier == "com.svend.uPic.macos",
              let executable = bundle.executableURL, FileManager.default.isExecutableFile(atPath: executable.path) else {
            throw IngressFixtureError("This build's exact uPic.app is unavailable; do not fall back to /Applications.")
        }
        return expected
    }

    @MainActor private func selectPage(_ title: String, app: XCUIApplication) -> Bool {
        let page = app.toolbars.descendants(matching: .any).matching(NSPredicate(format: "label == %@", title)).firstMatch
        guard require(page.waitForExistence(timeout: 5) && page.isHittable, "Missing native toolbar page: \(title)", app: app) else { return false }
        page.click(); return true
    }
    @MainActor private func reveal(_ element: XCUIElement, app: XCUIApplication) -> Bool {
        for _ in 0..<8 {
            if element.exists && element.isHittable { return true }
            app.scrollViews.firstMatch.scroll(byDeltaX: 0, deltaY: -160)
        }
        return require(false, "Required control must be visible", app: app)
    }
    @MainActor private func waitUntil(_ message: String, app: XCUIApplication, condition: () -> Bool) async -> Bool {
        let deadline = ContinuousClock.now.advanced(by: .seconds(10))
        while !condition() {
            guard ContinuousClock.now < deadline else { return require(false, message, app: app) }
            try? await Task.sleep(for: .milliseconds(100))
        }
        return true
    }
    @MainActor private func require(_ condition: Bool, _ message: String, app: XCUIApplication) -> Bool {
        guard condition else { capture("system-file-open-failure", app: app); XCTFail(message); return false }
        return true
    }
    @MainActor private func capture(_ name: String, app: XCUIApplication) {
        let screenshot = XCTAttachment(screenshot: app.screenshot()); screenshot.name = name; screenshot.lifetime = .keepAlways; add(screenshot)
        let tree = XCTAttachment(string: app.debugDescription); tree.name = name + " AX"; tree.lifetime = .keepAlways; add(tree)
    }
}

/// The top-level Cocoa error often hides the Launch Services cause. Keep only
/// bounded error descriptions, never dump arbitrary userInfo or environment.
private func workspaceErrorDescription(_ error: NSError) -> String {
    var visited = Set<ObjectIdentifier>()
    func describe(_ error: NSError, depth: Int) -> [String] {
        guard depth < 6, visited.insert(ObjectIdentifier(error)).inserted else { return [] }
        var messages = ["domain=\(error.domain) code=\(error.code): \(error.localizedDescription)"]
        if let reason = error.localizedFailureReason { messages.append("reason=\(reason)") }
        if let underlying = error.userInfo[NSUnderlyingErrorKey] as? NSError {
            messages += describe(underlying, depth: depth + 1).map { "underlying " + $0 }
        }
        if let detailed = error.userInfo[NSMultipleUnderlyingErrorsKey] as? [NSError] {
            for underlying in detailed.prefix(4) {
                messages += describe(underlying, depth: depth + 1).map { "underlying " + $0 }
            }
        }
        return messages
    }
    return describe(error, depth: 0).joined(separator: " | ")
}

private struct OpenedApplication: Sendable {
    let url: URL
    let processID: pid_t
}
private struct IngressFixtureError: LocalizedError, Sendable {
    let message: String
    init(_ message: String) { self.message = message }
    var errorDescription: String? { message }
}
#endif
