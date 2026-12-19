import Foundation
import Testing
import UPicDomain
@testable import UPicPlugins

private let validScript = """
function prepareUpload(ctx) {
  return {url:'https://uploads.example.com/object',method:'PUT',headers:{},body:{kind:'file'},idempotent:true};
}
function finishUpload(ctx) { return {url: 'https://cdn.example.com/' + ctx.objectKey, remoteID: String(ctx.response.status)}; }
"""
private func context(config: [String: String] = [:]) -> PluginContext {
    PluginContext(config: config, secrets: ["token": "never-log-this-secret"],
                  file: UploadFileInfo(name: "cat.png", size: 3, mimeType: "image/png", sha256: "hash", md5: "hash"),
                  objectKey: "cat.png", now: Date(timeIntervalSince1970: 100))
}
private struct Fixture {
    let root: URL
    let source: URL
    let catalog: PluginCatalog
    init(script: String = validScript, version: String = "1.0.0", entry: String = "plugin.js") throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent("upic-plugin-test-\(UUID())")
        source = root.appendingPathComponent("source")
        try FileManager.default.createDirectory(at: source, withIntermediateDirectories: true)
        let manifest = PluginManifest(id: "example.test", name: "Test", version: version, entry: entry,
                                      allowedHosts: ["uploads.example.com", "*.storage.example.com"],
                                      endpointFields: ["endpoint"], fields: [PluginField(id: "endpoint", label: "Endpoint")])
        try JSONEncoder().encode(manifest).write(to: source.appendingPathComponent("manifest.json"))
        try Data(script.utf8).write(to: source.appendingPathComponent("plugin.js"))
        catalog = try PluginCatalog(rootDirectory: root.appendingPathComponent("installed"))
    }
    func clean() { try? FileManager.default.removeItem(at: root) }
}

@Test func hooksReceiveContextAndReturnPreparedUpload() async throws {
    let fixture = try Fixture(); defer { fixture.clean() }
    let plugin = try await fixture.catalog.install(from: fixture.source, trust: true)
    let runtime = QuickJSPluginRuntime(catalog: fixture.catalog)
    let prepared = try await runtime.prepare(plugin: plugin, context: context())
    #expect(prepared.url == "https://uploads.example.com/object")
    let result = try await runtime.finish(plugin: plugin, context: context(), prepared: prepared,
                                          response: PluginResponse(status: 201, body: "{}"))
    #expect(result.url == "https://cdn.example.com/cat.png")
    #expect(result.remoteID == "201")
}

@Test func thirdPartyTrustIsLocalAndContentBound() async throws {
    let fixture = try Fixture(); defer { fixture.clean() }
    let plugin = try await fixture.catalog.install(from: fixture.source)
    let runtime = QuickJSPluginRuntime(catalog: fixture.catalog)
    await #expect(throws: PluginFailure.untrusted) { try await runtime.prepare(plugin: plugin, context: context()) }
    try await fixture.catalog.setTrusted(plugin, trusted: true)
    _ = try await runtime.prepare(plugin: plugin, context: context())
    let reloaded = try PluginCatalog(rootDirectory: fixture.root.appendingPathComponent("installed"))
    #expect(try await reloaded.isTrusted(plugin))
    let otherDevice = try PluginCatalog(rootDirectory: fixture.root.appendingPathComponent("other-device"))
    let other = try await otherDevice.install(from: fixture.source)
    #expect(try await !otherDevice.isTrusted(other))
    try Data((validScript + "\n// altered").utf8).write(to: plugin.directory.appendingPathComponent("plugin.js"))
    await #expect(throws: PluginFailure.changedPackage) { try await runtime.prepare(plugin: plugin, context: context()) }
}

@Test func packageCannotForgeBundledTrustOrEscapeDirectory() async throws {
    let fixture = try Fixture(); defer { fixture.clean() }
    var plugin = try await fixture.catalog.install(from: fixture.source)
    plugin.isBundled = true
    let forged = plugin
    await #expect(throws: PluginFailure.untrusted) {
        try await QuickJSPluginRuntime(catalog: fixture.catalog).prepare(plugin: forged, context: context())
    }
    let bad = try Fixture(entry: "../outside.js"); defer { bad.clean() }
    await #expect(throws: (any Error).self) { try await bad.catalog.install(from: bad.source) }
    try FileManager.default.createSymbolicLink(at: fixture.source.appendingPathComponent("escape.js"), withDestinationURL: URL(fileURLWithPath: "/etc/passwd"))
    await #expect(throws: (any Error).self) { try await fixture.catalog.install(from: fixture.source) }
}

@Test func upgradesPreserveTaskVersionAndRefuseSameVersionReplacement() async throws {
    let fixture = try Fixture(); defer { fixture.clean() }
    let old = try await fixture.catalog.install(from: fixture.source, trust: true)
    var manifest = try JSONDecoder().decode(PluginManifest.self, from: Data(contentsOf: fixture.source.appendingPathComponent("manifest.json")))
    manifest.version = "1.1.0"
    try JSONEncoder().encode(manifest).write(to: fixture.source.appendingPathComponent("manifest.json"))
    let new = try await fixture.catalog.install(from: fixture.source)
    #expect(try await fixture.catalog.package(id: old.manifest.id).manifest.version == "1.0.0")
    #expect(try await fixture.catalog.package(id: old.manifest.id, version: "1.0.0") == old)
    #expect(try await fixture.catalog.isTrusted(old))
    #expect(try await !fixture.catalog.isTrusted(new))
    _ = try await QuickJSPluginRuntime(catalog: fixture.catalog).prepare(plugin: old, context: context())
    try Data((validScript + "\n// replaced").utf8).write(to: fixture.source.appendingPathComponent("plugin.js"))
    await #expect(throws: PluginFailure.alreadyInstalled) { try await fixture.catalog.install(from: fixture.source) }
    manifest.allowedHosts.append("evil.example.com")
    #expect(PluginCatalog.requiresUpgradeApproval(from: old.manifest, to: manifest))
}

@Test(arguments: ["while(true) {}", "function prepareUpload(ctx) { while(true) {} }", "function prepareUpload(ctx) { return {toJSON() { while(true) {} }}; }"])
func infiniteScriptsAreInterrupted(script: String) async throws {
    let fixture = try Fixture(script: script); defer { fixture.clean() }
    let plugin = try await fixture.catalog.install(from: fixture.source, trust: true)
    let runtime = QuickJSPluginRuntime(catalog: fixture.catalog, limits: PluginRuntimeLimits(timeoutMilliseconds: 100))
    let start = ContinuousClock.now
    await #expect(throws: PluginFailure.interrupted) { try await runtime.prepare(plugin: plugin, context: context()) }
    #expect(start.duration(to: .now) < .seconds(3))
}

@Test func cancellationInterruptsRunningScript() async throws {
    let fixture = try Fixture(script: "function prepareUpload(ctx) { while(true) {} }"); defer { fixture.clean() }
    let plugin = try await fixture.catalog.install(from: fixture.source, trust: true)
    let runtime = QuickJSPluginRuntime(catalog: fixture.catalog, limits: PluginRuntimeLimits(timeoutMilliseconds: 10_000))
    let task = Task { try await runtime.prepare(plugin: plugin, context: context()) }
    try await Task.sleep(for: .milliseconds(50))
    let start = ContinuousClock.now
    task.cancel()
    await #expect(throws: (any Error).self) { try await task.value }
    #expect(start.duration(to: .now) < .seconds(5))
}

@Test(arguments: [
    "function prepareUpload(ctx) { return new Array(100000000).fill(1); }",
    "function prepareUpload(ctx) { function recurse(){return 1+recurse()} recurse(); }",
    "async function prepareUpload(ctx) { return {}; }",
    "function prepareUpload(ctx) { throw new Error(ctx.secrets.token); }"
])
func resourceAndHookFailuresStayContained(script: String) async throws {
    let fixture = try Fixture(script: script); defer { fixture.clean() }
    let plugin = try await fixture.catalog.install(from: fixture.source, trust: true)
    do {
        _ = try await QuickJSPluginRuntime(catalog: fixture.catalog, limits: PluginRuntimeLimits(memoryBytes: 4 * 1024 * 1024)).prepare(plugin: plugin, context: context())
        Issue.record("Unsafe hook unexpectedly succeeded")
    } catch {
        #expect(!error.localizedDescription.contains("never-log-this-secret"))
        #expect(error is PluginFailure)
    }
}

@Test func cryptoBridgeMatchesPublishedVectorsAndHasNoAmbientCapabilities() async throws {
    let script = """
    function prepareUpload(ctx) {
      const c = uPic.crypto;
      if (typeof fetch !== 'undefined' || typeof require !== 'undefined' || typeof process !== 'undefined' || typeof std !== 'undefined' || typeof os !== 'undefined') throw Error('ambient capability');
      return {url:'https://uploads.example.com/x',method:'PUT',body:{kind:'file'},idempotent:true,headers:{
        sha256:c.digest('sha256','abc'),sha1:c.digest('sha1','abc'),md5:c.digest('md5','abc'),
        hmac:c.hmac('sha256','key','The quick brown fox jumps over the lazy dog'),
        hmacHex:c.hmac('sha256','6b6579','The quick brown fox jumps over the lazy dog','hex','hex'),
        hmacSHA1:c.hmac('sha1','key','The quick brown fox jumps over the lazy dog'),
        hmacMD5:c.hmac('md5','key','The quick brown fox jumps over the lazy dog'),
        base64:c.base64('abc'), digestBase64:c.digest('sha256','abc','base64')
      }};
    }
    """
    let fixture = try Fixture(script: script); defer { fixture.clean() }
    let plugin = try await fixture.catalog.install(from: fixture.source, trust: true)
    let prepared = try await QuickJSPluginRuntime(catalog: fixture.catalog).prepare(plugin: plugin, context: context())
    #expect(prepared.headers["sha256"] == "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad")
    #expect(prepared.headers["sha1"] == "a9993e364706816aba3e25717850c26c9cd0d89d")
    #expect(prepared.headers["md5"] == "900150983cd24fb0d6963f7d28e17f72")
    #expect(prepared.headers["hmac"] == "f7bc83f430538424b13298e6aa6fb143ef4d59a14946175997479dbc2d1a3cd8")
    #expect(prepared.headers["hmacHex"] == prepared.headers["hmac"])
    #expect(prepared.headers["hmacSHA1"] == "de7c9b85b8b78aa6bc8a7a36f70a90701c9db4d9")
    #expect(prepared.headers["hmacMD5"] == "80070713463e7749b90c2dc24911e275")
    #expect(prepared.headers["base64"] == "YWJj")
    #expect(prepared.headers["digestBase64"] == "ungWv48Bz+pBQUDeXa4iI7ADYaOWF3qctBD/YfIAFa0=")
}

@Test(arguments: ["app.upic.s3", "app.upic.webdav", "example.third-party"])
func httpRequestsStayOnTheConfiguredOrigin(pluginID: String) throws {
    let manifest = PluginManifest(id: pluginID, name: "Storage", endpointFields: ["endpoint"])
    let plugin = PluginPackage(manifest: manifest, directory: URL(fileURLWithPath: "/unused"))
    let url = try #require(URL(string: "http://storage.example:9000/photos/key"))
    try PluginNetworkPolicy.validate(url: url, plugin: plugin, configuration: ["endpoint": "http://storage.example:9000/photos"])
    for endpoint in ["https://storage.example:9000/photos", "http://other.example:9000/photos",
                     "http://storage.example:9001/photos", "http://user@storage.example:9000/photos"] {
        #expect(throws: PluginFailure.networkDenied) {
            try PluginNetworkPolicy.validate(url: url, plugin: plugin, configuration: ["endpoint": endpoint])
        }
    }
}

@Test func networkTargetsAreBoundToManifestAndUserEndpoint() throws {
    let manifest = PluginManifest(id: "example.test", name: "Test", allowedHosts: ["uploads.example.com", "*.storage.example.com"], endpointFields: ["endpoint"])
    let plugin = PluginPackage(manifest: manifest, directory: URL(fileURLWithPath: "/unused"))
    for value in ["https://uploads.example.com/x", "https://bucket.storage.example.com/x"] {
        try PluginNetworkPolicy.validate(url: #require(URL(string: value)), plugin: plugin, configuration: [:])
    }
    for value in ["http://uploads.example.com/x", "https://uploads.example.com.evil.test/x", "https://storage.example.com/x", "https://uploads.example.com:444/x", "https://user:password@uploads.example.com/x", "file:///etc/passwd"] {
        #expect(throws: PluginFailure.networkDenied) { try PluginNetworkPolicy.validate(url: #require(URL(string: value)), plugin: plugin, configuration: [:]) }
    }
    let local = try #require(URL(string: "http://localhost:9000/bucket/key"))
    try PluginNetworkPolicy.validate(url: local, plugin: plugin, configuration: ["endpoint": "http://localhost:9000"])
    for config in [["endpoint": "http://localhost:9001"], ["other": "http://localhost:9000"]] {
        #expect(throws: PluginFailure.networkDenied) { try PluginNetworkPolicy.validate(url: local, plugin: plugin, configuration: config) }
    }
    let ftp = try #require(URL(string: "ftp://localhost:9000/key"))
    #expect(throws: PluginFailure.networkDenied) {
        try PluginNetworkPolicy.validate(url: ftp, plugin: plugin, configuration: ["endpoint": ftp.absoluteString])
    }
    var request = PreparedUpload(url: "https://uploads.example.com/x", method: "PUT", headers: ["Authorization": "secret\r\nInjected: yes"], body: UploadBody(kind: .file))
    #expect(throws: PluginFailure.invalidRequest) { try PluginNetworkPolicy.validate(request, plugin: plugin, configuration: [:]) }
    request.headers = ["Host": "evil.test"]
    #expect(throws: PluginFailure.invalidRequest) { try PluginNetworkPolicy.validate(request, plugin: plugin, configuration: [:]) }
    request.headers = ["host": "uploads.example.com"]
    try PluginNetworkPolicy.validate(request, plugin: plugin, configuration: [:])
    request.url = "https://uploads.example.com:80/x"
    request.headers = ["host": "uploads.example.com:80"]
    try PluginNetworkPolicy.validate(request, plugin: plugin, configuration: ["endpoint": "https://uploads.example.com:80"])

    // IPv6 literals must use bracketed authority in the Host header (RFC 9110 §7.2).
    request.url = "http://[::1]:9000/bucket/x"
    request.headers = ["host": "[::1]:9000"]
    try PluginNetworkPolicy.validate(request, plugin: plugin, configuration: ["endpoint": "http://[::1]:9000/bucket"])
    request.headers = ["host": "::1:9000"]
    #expect(throws: PluginFailure.invalidRequest) {
        try PluginNetworkPolicy.validate(request, plugin: plugin, configuration: ["endpoint": "http://[::1]:9000/bucket"])
    }
    request.url = "http://[::1]:80/bucket/x"
    request.headers = ["host": "[::1]"]
    try PluginNetworkPolicy.validate(request, plugin: plugin, configuration: ["endpoint": "http://[::1]/bucket"])
    request.url = "https://[2001:db8::1]:8443/bucket/x"
    request.headers = ["host": "[2001:db8::1]:8443"]
    try PluginNetworkPolicy.validate(request, plugin: plugin, configuration: ["endpoint": "https://[2001:db8::1]:8443/bucket"])
}

@Test func malformedHostAndPluginVersionsAreRejected() async throws {
    for version in ["../1.0", "1.0", "1.0.0/../../escape", "01.0.0"] {
        let fixture = try Fixture(version: version); defer { fixture.clean() }
        await #expect(throws: (any Error).self) { try await fixture.catalog.install(from: fixture.source) }
    }
    let fixture = try Fixture(); defer { fixture.clean() }
    var manifest = try JSONDecoder().decode(PluginManifest.self, from: Data(contentsOf: fixture.source.appendingPathComponent("manifest.json")))
    manifest.minHostVersion = "2.1"
    try JSONEncoder().encode(manifest).write(to: fixture.source.appendingPathComponent("manifest.json"))
    await #expect(throws: (any Error).self) { try await fixture.catalog.install(from: fixture.source) }
}

@Test func bundledPackagesSurviveAppReplacementAndRetainProvenance() async throws {
    let fixture = try Fixture(); defer { fixture.clean() }
    let installedRoot = fixture.root.appendingPathComponent("installed")
    let firstApp = try PluginCatalog(rootDirectory: installedRoot, bundledDirectories: [fixture.source])
    let old = try await firstApp.package(id: "example.test")
    #expect(old.isBundled)
    #expect(old.directory != fixture.source)
    #expect(try await firstApp.automaticUpdatesEnabled(for: old.manifest.id))
    var manifest = old.manifest; manifest.version = "2.0.0"
    try JSONEncoder().encode(manifest).write(to: fixture.source.appendingPathComponent("manifest.json"))
    let nextApp = try PluginCatalog(rootDirectory: installedRoot, bundledDirectories: [fixture.source])
    try FileManager.default.removeItem(at: fixture.source)
    #expect(try await nextApp.package(id: old.manifest.id).manifest.version == "2.0.0")
    #expect(try await nextApp.package(id: old.manifest.id, version: "1.0.0") == old)
    _ = try await QuickJSPluginRuntime(catalog: nextApp).prepare(plugin: old, context: context())
}

@Test func independentCatalogInstancesRefreshAndDoNotLoseConcurrentWrites() async throws {
    let fixture = try Fixture(); defer { fixture.clean() }
    let secondSource = fixture.root.appendingPathComponent("source-two")
    try FileManager.default.copyItem(at: fixture.source, to: secondSource)
    var manifest = try JSONDecoder().decode(PluginManifest.self, from: Data(contentsOf: secondSource.appendingPathComponent("manifest.json")))
    manifest.id = "example.second"
    try JSONEncoder().encode(manifest).write(to: secondSource.appendingPathComponent("manifest.json"))
    let second = try PluginCatalog(rootDirectory: fixture.root.appendingPathComponent("installed"))
    async let a = fixture.catalog.install(from: fixture.source, trust: true)
    async let b = second.install(from: secondSource, trust: true)
    let (firstPackage, secondPackage) = try await (a, b)
    #expect(try await fixture.catalog.list().count == 2)
    #expect(try await second.list().count == 2)
    async let revoke: Void = fixture.catalog.setTrusted(firstPackage, trusted: false)
    async let prefer: Void = second.setAutomaticUpdates(for: secondPackage.manifest.id, enabled: true)
    _ = try await (revoke, prefer)
    #expect(try await !second.isTrusted(firstPackage))
    #expect(try await fixture.catalog.automaticUpdatesEnabled(for: secondPackage.manifest.id))
    #expect(try await fixture.catalog.sourceURL(for: firstPackage.manifest.id) == nil)
}

@Test func firstTrustBindsUpdateSourceAndCannotSilentlyChangeIt() async throws {
    let fixture = try Fixture(); defer { fixture.clean() }
    let firstURL = "https://updates.example.com/test.json"
    var manifest = try JSONDecoder().decode(PluginManifest.self, from: Data(contentsOf: fixture.source.appendingPathComponent("manifest.json")))
    manifest.updateURL = firstURL
    try JSONEncoder().encode(manifest).write(to: fixture.source.appendingPathComponent("manifest.json"))
    let initial = try await fixture.catalog.install(from: fixture.source)
    #expect(try await fixture.catalog.updateSource(for: manifest.id) == nil)
    try await fixture.catalog.setTrusted(initial, trusted: true)
    #expect(try await fixture.catalog.updateSource(for: manifest.id)?.indexURL == firstURL)
    manifest.version = "1.1.0"
    manifest.updateURL = "https://other.example.com/test.json"
    #expect(PluginCatalog.requiresUpgradeApproval(from: initial.manifest, to: manifest))
    try JSONEncoder().encode(manifest).write(to: fixture.source.appendingPathComponent("manifest.json"))
    _ = try await fixture.catalog.install(from: fixture.source, trust: true)
    #expect(try await fixture.catalog.updateSource(for: manifest.id) == nil)
    #expect(try await !fixture.catalog.automaticUpdatesEnabled(for: manifest.id))
}

@Test func restorationRejectsAnotherPluginBeforeInstallingIt() async throws {
    let fixture = try Fixture(); defer { fixture.clean() }
    await #expect(throws: (any Error).self) { try await fixture.catalog.install(from: fixture.source, expectedID: "example.required") }
    #expect(try await fixture.catalog.list().isEmpty)
}

@Test func manualRollbackSurvivesNewInstallsAndOtherCatalogInstancesUntilAutomaticUpdatesAreExplicitlyEnabled() async throws {
    let fixture = try Fixture(); defer { fixture.clean() }
    let old = try await fixture.catalog.install(from: fixture.source, trust: true)
    var manifest = old.manifest; manifest.version = "2.0.0"
    try JSONEncoder().encode(manifest).write(to: fixture.source.appendingPathComponent("manifest.json"))
    let newer = try await fixture.catalog.install(from: fixture.source, trust: true)
    try await fixture.catalog.setAutomaticUpdates(for: old.manifest.id, enabled: true)
    let secondProcess = try PluginCatalog(rootDirectory: fixture.root.appendingPathComponent("installed"))
    _ = try await secondProcess.setSelectedVersion(for: old.manifest.id, version: "1.0.0")
    #expect(try await fixture.catalog.package(id: old.manifest.id) == old)
    #expect(try await !fixture.catalog.automaticUpdatesEnabled(for: old.manifest.id))
    #expect(try await fixture.catalog.package(id: old.manifest.id, version: newer.manifest.version) == newer)
    manifest.version = "3.0.0"
    try JSONEncoder().encode(manifest).write(to: fixture.source.appendingPathComponent("manifest.json"))
    let newest = try await fixture.catalog.install(from: fixture.source, trust: true)
    let restarted = try PluginCatalog(rootDirectory: fixture.root.appendingPathComponent("installed"))
    #expect(try await restarted.package(id: old.manifest.id) == old)
    #expect(try await restarted.listInstalledVersions(for: old.manifest.id).map(\.manifest.version) == ["3.0.0", "2.0.0", "1.0.0"])
    try await restarted.setAutomaticUpdates(for: old.manifest.id, enabled: true)
    #expect(try await secondProcess.selectedVersion(for: old.manifest.id) == nil)
    #expect(try await secondProcess.package(id: old.manifest.id) == newest)
}

@Test func rollbackRejectsUnreviewedMissingAndModifiedPackagesWithoutChangingSelection() async throws {
    let fixture = try Fixture(); defer { fixture.clean() }
    let trusted = try await fixture.catalog.install(from: fixture.source, trust: true)
    var manifest = trusted.manifest; manifest.version = "2.0.0"
    try JSONEncoder().encode(manifest).write(to: fixture.source.appendingPathComponent("manifest.json"))
    let pending = try await fixture.catalog.install(from: fixture.source)
    await #expect(throws: PluginFailure.untrusted) {
        try await fixture.catalog.setSelectedVersion(for: pending.manifest.id, version: pending.manifest.version)
    }
    await #expect(throws: PluginFailure.notInstalled) {
        try await fixture.catalog.setSelectedVersion(for: trusted.manifest.id, version: "9.0.0")
    }
    #expect(try await fixture.catalog.package(id: trusted.manifest.id) == trusted)
    #expect(try await fixture.catalog.selectedVersion(for: trusted.manifest.id) == nil)
    try Data((validScript + "\n// modified after approval").utf8).write(to: trusted.directory.appendingPathComponent("plugin.js"))
    await #expect(throws: PluginFailure.changedPackage) {
        try await fixture.catalog.setSelectedVersion(for: trusted.manifest.id, version: trusted.manifest.version)
    }
}

@Test func disablingPreservesPinnedExecutionButTrustRevocationStillBlocksIt() async throws {
    let fixture = try Fixture(); defer { fixture.clean() }
    let plugin = try await fixture.catalog.install(from: fixture.source, trust: true)
    try await fixture.catalog.setAutomaticUpdates(for: plugin.manifest.id, enabled: true)
    try await fixture.catalog.setEnabled(false, for: plugin.manifest.id)
    let second = try PluginCatalog(rootDirectory: fixture.root.appendingPathComponent("installed"))
    #expect(try await !second.isEnabled(for: plugin.manifest.id))
    #expect(try await !second.automaticUpdatesEnabled(for: plugin.manifest.id))
    await #expect(throws: PluginFailure.disabled) { try await second.package(id: plugin.manifest.id) }
    await #expect(throws: PluginFailure.disabled) { try await second.setAutomaticUpdates(for: plugin.manifest.id, enabled: true) }
    let pinned = try await second.package(id: plugin.manifest.id, version: plugin.manifest.version)
    _ = try await QuickJSPluginRuntime(catalog: second).prepare(plugin: pinned, context: context())
    #expect(FileManager.default.fileExists(atPath: pinned.directory.path))
    try await fixture.catalog.setTrusted(plugin, trusted: false)
    await #expect(throws: PluginFailure.untrusted) { try await second.requireExecutionAuthorization(for: pinned) }
    await #expect(throws: PluginFailure.untrusted) { try await QuickJSPluginRuntime(catalog: second).prepare(plugin: pinned, context: context()) }
    try await second.setEnabled(true, for: plugin.manifest.id)
    #expect(try await !second.automaticUpdatesEnabled(for: plugin.manifest.id))
    #expect(try await !second.isTrusted(plugin))
}

@Test func bundledRefreshDoesNotResetDisabledStateOrManualVersionSelection() async throws {
    let fixture = try Fixture(); defer { fixture.clean() }
    let installedRoot = fixture.root.appendingPathComponent("bundled-lifecycle")
    let first = try PluginCatalog(rootDirectory: installedRoot, bundledDirectories: [fixture.source])
    let plugin = try await first.package(id: "example.test")
    _ = try await first.setSelectedVersion(for: plugin.manifest.id, version: "1.0.0")
    try await first.setEnabled(false, for: plugin.manifest.id)
    var manifest = plugin.manifest; manifest.version = "2.0.0"
    try JSONEncoder().encode(manifest).write(to: fixture.source.appendingPathComponent("manifest.json"))
    let restarted = try PluginCatalog(rootDirectory: installedRoot, bundledDirectories: [fixture.source])
    #expect(try await !restarted.isEnabled(for: plugin.manifest.id))
    #expect(try await restarted.selectedVersion(for: plugin.manifest.id) == "1.0.0")
    #expect(try await !restarted.automaticUpdatesEnabled(for: plugin.manifest.id))
    #expect(try await restarted.package(id: plugin.manifest.id, version: "1.0.0") == plugin)
    try await restarted.setEnabled(true, for: plugin.manifest.id)
    #expect(try await restarted.package(id: plugin.manifest.id).manifest.version == "1.0.0")
    #expect(try await !restarted.automaticUpdatesEnabled(for: plugin.manifest.id))
    let bundledCurrent = try await restarted.package(id: plugin.manifest.id, version: "2.0.0")
    try await restarted.setTrusted(bundledCurrent, trusted: false)
    let nextLaunch = try PluginCatalog(rootDirectory: installedRoot, bundledDirectories: [fixture.source])
    #expect(try await !nextLaunch.isTrusted(bundledCurrent))
}
