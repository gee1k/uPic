import Darwin
import Foundation
import XCTest
import UPicData
import UPicDomain
import UPicPlugins

/// Explicitly opted-in fixture generator for native Finder acceptance. This
/// creates a new UUID library only; it never launches an app or uploads a file.
final class FinderManualFixtureTests: XCTestCase {
    func testGenerateIsolatedManualFixtureWhenRequested() async throws {
        guard ProcessInfo.processInfo.environment["UPIC_FINDER_FIXTURE_GENERATE"] == "1" else {
            throw XCTSkip("Manual fixture generation requires explicit opt-in.")
        }
        let user = try XCTUnwrap(getpwuid(getuid()))
        let home = URL(fileURLWithPath: String(cString: user.pointee.pw_dir), isDirectory: true)
        let directory = home.appendingPathComponent("Library/Application Support/uPic-UI-Fixtures", isDirectory: true)
            .appendingPathComponent("FinderManual-20261003-" + UUID().uuidString, isDirectory: true)
        let store = try LibraryStore(directory: directory, allowsCloudSync: false)
        let catalog = try PluginCatalog(rootDirectory: directory.appendingPathComponent("Plugins"))
        let manifest = PluginManifest(id: "test.upic.finder-menu", name: "访达入口验收", version: "1.0.0",
            publisher: "Local manual acceptance", description: "Fails before any network request",
            fields: [PluginField(id: "marker", label: "测试标记", required: true)])
        XCTAssertTrue(manifest.allowedHosts.isEmpty)
        XCTAssertTrue(manifest.endpointFields.isEmpty)
        XCTAssertNil(manifest.updateURL)
        let source = directory.appendingPathComponent("synthetic.upicplugin", isDirectory: true)
        try FileManager.default.createDirectory(at: source, withIntermediateDirectories: true)
        try JSONEncoder().encode(manifest).write(to: source.appendingPathComponent("manifest.json"))
        try Data("function prepareUpload(){throw new Error('FINDER_MENU_FIXTURE');} function finishUpload(){throw new Error('UNREACHABLE');}".utf8)
            .write(to: source.appendingPathComponent("plugin.js"))
        let package = try await catalog.install(from: source)
        try await catalog.setTrusted(package, trusted: true)
        let generation = try await store.accountGeneration()
        let suffix = String(directory.lastPathComponent.suffix(8))
        let defaultTarget = try await store.saveDestination(Destination(name: "默认目标 · Finder \(suffix)", pluginID: manifest.id,
            configuration: ["marker": "default"], createdAt: Date(timeIntervalSince1970: 1_700_000_000)),
            intent: .create, expectedGeneration: generation)
        let selectedTarget = try await store.saveDestination(Destination(name: "当前目标 · Finder \(suffix)", pluginID: manifest.id,
            configuration: ["marker": "selected"], createdAt: Date(timeIntervalSince1970: 1_700_000_001)),
            intent: .create, expectedGeneration: generation)
        try await store.savePreferences(AppPreferences(defaultDestinationID: defaultTarget.id, copyAfterUpload: false),
            expectedGeneration: generation)
        let input = URL(fileURLWithPath: "/private/tmp/uPic-Finder-Manual-20261003/input", isDirectory: true)
        try FileManager.default.createDirectory(at: input, withIntermediateDirectories: true)
        let filenames = ["single.txt", "旅行, 100% & #.txt", "第二个文件.txt"]
        for filename in filenames {
            let file = input.appendingPathComponent(filename)
            let data = Data("Public uPic Finder fixture: \(filename)\nNo credentials or network requests.\n".utf8)
            // Never overwrite unrelated input if this helper is invoked again.
            if FileManager.default.fileExists(atPath: file.path) {
                XCTAssertEqual(try Data(contentsOf: file), data)
            } else { try data.write(to: file, options: .withoutOverwriting) }
        }
        let snapshot = try await store.snapshot(expectedGeneration: generation)
        XCTAssertEqual(snapshot.destinations.count, 2)
        XCTAssertTrue(snapshot.jobs.isEmpty)
        XCTAssertTrue(snapshot.records.isEmpty)
        let metadata: [String: Any] = ["directory": directory.path, "defaultName": defaultTarget.name,
            "defaultID": defaultTarget.id.uuidString, "selectedName": selectedTarget.name,
            "selectedID": selectedTarget.id.uuidString, "inputs": filenames.map { input.appendingPathComponent($0).path },
            "pluginID": manifest.id, "failureMarker": "FINDER_MENU_FIXTURE", "allowsCloudSync": false]
        let json = try JSONSerialization.data(withJSONObject: metadata, options: [.prettyPrinted, .sortedKeys])
        try json.write(to: directory.appendingPathComponent("finder-manual-fixture.json"), options: .withoutOverwriting)
        print("FINDER_MANUAL_FIXTURE " + directory.path)
    }
}
