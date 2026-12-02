import Darwin
import Foundation
import XCTest
import UPicData
import UPicDomain
import UPicPlugins

/// Opt-in loopback fixture for the shipping status-menu controller. It creates
/// a fresh library and a public synthetic file, never reads user configuration.
final class StatusManualFixtureTests: XCTestCase {
    func testGenerateStatusFixtureWhenRequested() async throws {
        guard let origin = ProcessInfo.processInfo.environment["UPIC_STATUS_FIXTURE_ORIGIN"] else {
            throw XCTSkip("Manual status fixture requires explicit loopback origin.")
        }
        let endpoint = try XCTUnwrap(URL(string: origin))
        XCTAssertEqual(endpoint.scheme, "http")
        XCTAssertEqual(endpoint.host, "127.0.0.1")
        XCTAssertNotNil(endpoint.port)
        XCTAssertTrue(endpoint.path.isEmpty)
        let user = try XCTUnwrap(getpwuid(getuid()))
        let home = URL(fileURLWithPath: String(cString: user.pointee.pw_dir))
        let directory = home.appendingPathComponent("Library/Application Support/uPic-UI-Fixtures")
            .appendingPathComponent("StatusManual-" + UUID().uuidString)
        let store = try LibraryStore(directory: directory, allowsCloudSync: false)
        let catalog = try PluginCatalog(rootDirectory: directory.appendingPathComponent("Plugins"))
        let source = directory.appendingPathComponent("loopback.upicplugin")
        try FileManager.default.createDirectory(at: source, withIntermediateDirectories: true)
        let manifest = PluginManifest(id: "test.upic.status", name: "状态栏本机验收", version: "1.0.0",
            publisher: "Local acceptance", description: "Public synthetic bytes to loopback only",
            endpointFields: ["endpoint"], fields: [.init(id: "endpoint", label: "本机地址", required: true)])
        try JSONEncoder().encode(manifest).write(to: source.appendingPathComponent("manifest.json"))
        let script = #"""
        function prepareUpload(ctx) {
          return {url:ctx.config.endpoint + '/upload', method:'PUT', headers:{}, body:{kind:'file'}, idempotent:false};
        }
        function finishUpload(ctx) {
          if(ctx.response.status!==200) throw new Error('LOOPBACK_REJECTED');
          var result=JSON.parse(ctx.response.body);
          if(result.sha256!==ctx.file.sha256 || result.byteCount!==ctx.file.size) throw new Error('BYTE_MISMATCH');
          return {url:result.url, remoteID:result.sha256};
        }
        """#
        try Data(script.utf8).write(to: source.appendingPathComponent("plugin.js"))
        let package = try await catalog.install(from: source)
        try await catalog.setTrusted(package, trusted: true)
        let generation = try await store.accountGeneration()
        let target = try await store.saveDestination(Destination(name: "本机进度验收", pluginID: manifest.id,
            configuration: ["endpoint": origin, "allowInsecureHTTP": "true"]), intent: .create,
            expectedGeneration: generation)
        try await store.savePreferences(AppPreferences(defaultDestinationID: target.id, copyAfterUpload: false),
                                        expectedGeneration: generation)
        let input = directory.appendingPathComponent("public-status-fixture.bin")
        let block = Data((0..<8192).map { UInt8(truncatingIfNeeded: $0) })
        var data = Data(); for _ in 0..<1024 { data.append(block) }
        try data.write(to: input, options: .withoutOverwriting)
        let metadata = ["directory": directory.path, "input": input.path, "origin": origin]
        try JSONSerialization.data(withJSONObject: metadata).write(to: directory.appendingPathComponent("status-fixture.json"))
        print("STATUS_MANUAL_FIXTURE " + directory.path)
    }
}
