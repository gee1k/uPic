import Foundation
import CryptoKit
import Testing
import UPicDomain
@testable import UPicPlugins

private struct ZipEntry {
    var name: String
    var data: Data = Data()
    var attributes: UInt32 = 0
}
private func crc32(_ data: Data) -> UInt32 {
    var crc: UInt32 = 0xffffffff
    for byte in data {
        crc ^= UInt32(byte)
        for _ in 0..<8 { crc = (crc >> 1) ^ (crc & 1 == 1 ? 0xedb88320 : 0) }
    }
    return crc ^ 0xffffffff
}
private func zip(_ entries: [ZipEntry]) -> Data {
    func integer(_ value: UInt32, _ count: Int) -> Data { Data((0..<count).map { UInt8(truncatingIfNeeded: value >> ($0 * 8)) }) }
    var body = Data(), central = Data()
    for entry in entries {
        let name = Data(entry.name.utf8), offset = body.count, crc = crc32(entry.data)
        body += integer(0x04034b50, 4)
        for value: UInt32 in [20, 0, 0, 0, 0] { body += integer(value, 2) }
        for value in [crc, UInt32(entry.data.count), UInt32(entry.data.count)] { body += integer(value, 4) }
        body += integer(UInt32(name.count), 2); body += integer(0, 2)
        body += name; body += entry.data
        central += integer(0x02014b50, 4)
        for value: UInt32 in [0x0314, 20, 0, 0, 0, 0] { central += integer(value, 2) }
        for value in [crc, UInt32(entry.data.count), UInt32(entry.data.count)] { central += integer(value, 4) }
        for value in [UInt32(name.count), 0, 0, 0, 0] { central += integer(value, 2) }
        central += integer(entry.attributes, 4); central += integer(UInt32(offset), 4); central += name
    }
    var end = integer(0x06054b50, 4)
    for value in [UInt32(0), 0, UInt32(entries.count), UInt32(entries.count)] { end += integer(value, 2) }
    end += integer(UInt32(central.count), 4); end += integer(UInt32(body.count), 4); end += integer(0, 2)
    return body + central + end
}

@Test func archiveInstallsWithoutFilesystemExtractor() async throws {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent("upic-archive-test-\(UUID())")
    defer { try? FileManager.default.removeItem(at: root) }
    let catalog = try PluginCatalog(rootDirectory: root)
    let manifest = PluginManifest(id: "example.zip", name: "Zip", allowedHosts: ["upload.example.com"])
    let archive = zip([
        ZipEntry(name: "manifest.json", data: try JSONEncoder().encode(manifest)),
        ZipEntry(name: "plugin.js", data: Data("function prepareUpload(ctx) { return {}; }".utf8))
    ])
    let source = root.appendingPathComponent("test.upicplugin")
    try archive.write(to: source)
    let package = try await catalog.install(from: source)
    #expect(package.manifest.id == manifest.id)
    #expect(try await !catalog.isTrusted(package))
}

@Test(arguments: ["../escape.js", "/escape.js", "safe/../../escape.js", "safe\\escape.js", "a//b.js", "a/./b.js", "%2e%2e/escape.js", "C:/escape.js"])
func archiveRejectsTraversal(name: String) throws {
    #expect(throws: (any Error).self) { try PluginArchive.decode(zip([ZipEntry(name: name)])) }
}

@Test func archiveRejectsLinksDuplicatesCorruptionAndBombSizes() throws {
    #expect(throws: (any Error).self) { try PluginArchive.decode(zip([ZipEntry(name: "evil", attributes: 0xa1ff0000)])) }
    #expect(throws: (any Error).self) { try PluginArchive.decode(zip([ZipEntry(name: "plugin.js"), ZipEntry(name: "PLUGIN.js")])) }
    #expect(throws: (any Error).self) { try PluginArchive.decode(zip([ZipEntry(name: "a"), ZipEntry(name: "a/b.js")])) }
    var corrupt = zip([ZipEntry(name: "hello.js", data: Data("hello".utf8))])
    corrupt[38] ^= 0xff
    #expect(throws: (any Error).self) { try PluginArchive.decode(corrupt) }
    var bomb = zip([ZipEntry(name: "bomb.js")])
    let centralOffset = 30 + "bomb.js".utf8.count
    bomb[centralOffset + 24] = 0xff; bomb[centralOffset + 25] = 0xff; bomb[centralOffset + 26] = 0xff
    #expect(throws: (any Error).self) { try PluginArchive.decode(bomb) }
    #expect(throws: (any Error).self) { try PluginArchive.decode(Data([0x50, 0x4b])) }
}

@Test func archiveAcceptsRealDeflate() throws {
    // ZIP_DEFLATED produced by Python zipfile, with a known hello payload.
    let base64 = "UEsDBBQAAAAIAAAAIQCGphA2BwAAAAUAAAAIAAAAaGVsbG8uanPLSM3JyQcAUEsBAhQDFAAAAAgAAAAhAIamEDYHAAAABQAAAAgAAAAAAAAAAAAAAIABAAAAAGhlbGxvLmpzUEsFBgAAAAABAAEANgAAAC0AAAAAAA=="
    let decoded = try PluginArchive.decode(#require(Data(base64Encoded: base64)))
    #expect(decoded["hello.js"] == Data("hello".utf8))
}

private struct SignedUpdateFixture {
    let root: URL
    let catalog: PluginCatalog
    let key = Curve25519.Signing.PrivateKey()
    var source: PluginUpdateSource {
        PluginUpdateSource(pluginID: "example.signed", indexURL: "https://updates.example.com/signed.json",
                           publicKeyBase64: key.publicKey.rawRepresentation.base64EncodedString())
    }
    init() throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent("upic-signed-test-\(UUID())")
        catalog = try PluginCatalog(rootDirectory: root)
    }
    func manifest(_ version: String) -> PluginManifest {
        PluginManifest(id: source.pluginID, name: "Signed", version: version, updateURL: source.indexURL,
                       updatePublicKey: source.publicKeyBase64, allowedHosts: ["upload.example.com"])
    }
    func archive(_ manifest: PluginManifest) throws -> Data {
        zip([ZipEntry(name: "manifest.json", data: try JSONEncoder().encode(manifest)),
             ZipEntry(name: "plugin.js", data: Data("function prepareUpload(ctx) { return {}; }".utf8))])
    }
    func signed(_ manifest: PluginManifest, offerID: String? = nil, signatureKey: Curve25519.Signing.PrivateKey? = nil) throws -> (Data, Data) {
        let archive = try archive(manifest)
        let offer = PluginUpdateOffer(id: offerID ?? manifest.id, version: manifest.version,
                                      packageURL: "https://downloads.example.com/\(manifest.version).upicplugin?access=private-token",
                                      sha256: PackageValidation.digest(archive))
        let payload = try JSONEncoder().encode(offer)
        return (try JSONEncoder().encode(SignedPluginUpdate(payload: payload, signature: try (signatureKey ?? key).signature(for: payload))), archive)
    }
    func initialInstall() async throws -> PluginPackage {
        let file = root.appendingPathComponent("initial.upicplugin")
        try archive(manifest("1.0.0")).write(to: file)
        return try await catalog.install(from: file, trust: true)
    }
    func clean() { try? FileManager.default.removeItem(at: root) }
}

@Suite struct PluginExactRepairTests {
    @Test(arguments: ["scriptMissing", "scriptChanged", "manifestChanged", "directoryMissing", "parentMissing", "regularFile", "symlink"])
    func originalZIPRepairsPinnedVersionWithoutChangingCatalog(damage: String) async throws {
        let fixture = try ExactRepairFixture(); defer { fixture.clean() }
        let original = try await fixture.catalog.install(from: fixture.archive, trust: true)
        _ = try await fixture.catalog.setSelectedVersion(for: original.manifest.id, version: original.manifest.version)
        // A newer trusted version must not replace the queued task's old snapshot.
        let newerURL = try fixture.writeArchive(version: "2.0.0")
        _ = try await fixture.catalog.install(from: newerURL, trust: true)
        let before = try Data(contentsOf: fixture.stateURL)
        let sourceBefore = try await fixture.catalog.updateSource(for: original.manifest.id)
        let outside = fixture.root.appendingPathComponent("outside")
        try FileManager.default.createDirectory(at: outside, withIntermediateDirectories: true)
        let marker = outside.appendingPathComponent("preserve.txt")
        try Data("outside package".utf8).write(to: marker)
        switch damage {
        case "scriptMissing": try FileManager.default.removeItem(at: original.directory.appendingPathComponent("plugin.js"))
        case "scriptChanged": try Data("// corrupted".utf8).write(to: original.directory.appendingPathComponent("plugin.js"))
        case "manifestChanged": try Data("{".utf8).write(to: original.directory.appendingPathComponent("manifest.json"))
        case "parentMissing": try FileManager.default.removeItem(at: original.directory.deletingLastPathComponent())
        default:
            try FileManager.default.removeItem(at: original.directory)
            if damage == "regularFile" { try Data("not a directory".utf8).write(to: original.directory) }
            if damage == "symlink" { try FileManager.default.createSymbolicLink(at: original.directory, withDestinationURL: outside) }
        }
        await #expect(throws: (any Error).self) { try await fixture.catalog.requireExecutionAuthorization(for: original) }

        let repaired = try await fixture.catalog.install(from: fixture.archive, trust: true)

        #expect(repaired == original)
        #expect(try Data(contentsOf: fixture.stateURL) == before)
        #expect(try await fixture.catalog.selectedVersion(for: original.manifest.id) == "1.0.0")
        #expect(try await fixture.catalog.package(id: original.manifest.id) == original)
        #expect(try await fixture.catalog.updateSource(for: original.manifest.id) == sourceBefore)
        #expect(try await !fixture.catalog.automaticUpdatesEnabled(for: original.manifest.id))
        #expect(try Data(contentsOf: marker) == Data("outside package".utf8))
        let secondProcess = try PluginCatalog(rootDirectory: fixture.installed)
        let pinned = try await secondProcess.package(id: original.manifest.id, version: "1.0.0")
        try await secondProcess.requireExecutionAuthorization(for: pinned)
        let runtime = QuickJSPluginRuntime(catalog: secondProcess)
        let prepared = try await runtime.prepare(plugin: original, context: fixture.context)
        let result = try await runtime.finish(plugin: original, context: fixture.context, prepared: prepared,
            response: PluginResponse(status: 201, body: ""))
        #expect(result.url == "https://cdn.example.invalid/a.png")
        #expect(result.remoteID == "original-version")
        #expect(try FileManager.default.contentsOfDirectory(atPath: fixture.installed.path).allSatisfy { !$0.hasPrefix("repair-") })
    }

    @Test func exactRepairDoesNotGrantRevokedTrustOrRestoreUpdateAuthorization() async throws {
        let fixture = try ExactRepairFixture(); defer { fixture.clean() }
        let original = try await fixture.catalog.install(from: fixture.archive, trust: true)
        _ = try await fixture.catalog.setSelectedVersion(for: original.manifest.id, version: "1.0.0")
        try await fixture.catalog.revokeUpdateSource(for: original.manifest.id)
        try await fixture.catalog.setTrusted(original, trusted: false)
        try await fixture.catalog.setEnabled(false, for: original.manifest.id)
        let before = try Data(contentsOf: fixture.stateURL)
        try FileManager.default.removeItem(at: original.directory.appendingPathComponent("plugin.js"))

        let repaired = try await fixture.catalog.install(from: fixture.archive, trust: true)

        #expect(try Data(contentsOf: fixture.stateURL) == before)
        #expect(try await !fixture.catalog.isTrusted(repaired))
        #expect(try await fixture.catalog.updateSource(for: original.manifest.id) == nil)
        #expect(try await !fixture.catalog.isEnabled(for: original.manifest.id))
        await #expect(throws: PluginFailure.untrusted) { try await fixture.catalog.requireExecutionAuthorization(for: original) }
        await #expect(throws: PluginFailure.untrusted) {
            try await QuickJSPluginRuntime(catalog: fixture.catalog).prepare(plugin: original, context: fixture.context)
        }
    }

    @Test func differentSameVersionContentCannotRepairOrAlterTheCatalog() async throws {
        let fixture = try ExactRepairFixture(); defer { fixture.clean() }
        let original = try await fixture.catalog.install(from: fixture.archive, trust: true)
        let before = try Data(contentsOf: fixture.stateURL)
        let damaged = Data("// damaged registered bytes".utf8)
        let entry = original.directory.appendingPathComponent("plugin.js")
        try damaged.write(to: entry)
        let changed = try fixture.writeArchive(version: "1.0.0", scriptSuffix: "\n// publisher changed same version")

        await #expect(throws: PluginFailure.alreadyInstalled) { try await fixture.catalog.install(from: changed, trust: true) }

        #expect(try Data(contentsOf: fixture.stateURL) == before)
        #expect(try Data(contentsOf: entry) == damaged)
    }

    @Test func failedAtomicRepairLeavesExistingBytesAndCatalogUntouched() async throws {
        let fixture = try ExactRepairFixture(); defer { fixture.clean() }
        let original = try await fixture.catalog.install(from: fixture.archive, trust: true)
        let before = try Data(contentsOf: fixture.stateURL)
        let damaged = Data("// damaged registered bytes".utf8)
        let entry = original.directory.appendingPathComponent("plugin.js")
        try damaged.write(to: entry)
        let parent = original.directory.deletingLastPathComponent()
        try FileManager.default.setAttributes([.posixPermissions: 0o500], ofItemAtPath: parent.path)
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: parent.path) }

        await #expect(throws: (any Error).self) { try await fixture.catalog.install(from: fixture.archive, trust: true) }

        #expect(try Data(contentsOf: fixture.stateURL) == before)
        #expect(try Data(contentsOf: entry) == damaged)
        #expect(try FileManager.default.contentsOfDirectory(atPath: fixture.installed.path).allSatisfy { !$0.hasPrefix("repair-") })
    }

    @Test func repairRejectsParentSymlinkWithoutWritingOutsideCatalog() async throws {
        let fixture = try ExactRepairFixture(); defer { fixture.clean() }
        let original = try await fixture.catalog.install(from: fixture.archive, trust: true)
        let before = try Data(contentsOf: fixture.stateURL)
        let parent = original.directory.deletingLastPathComponent()
        let outside = fixture.root.appendingPathComponent("outside")
        try FileManager.default.moveItem(at: parent, to: outside)
        let entry = outside.appendingPathComponent("1.0.0/plugin.js")
        let damaged = Data("// outside catalog".utf8)
        try damaged.write(to: entry)
        try FileManager.default.createSymbolicLink(at: parent, withDestinationURL: outside)

        await #expect(throws: (any Error).self) { try await fixture.catalog.install(from: fixture.archive, trust: true) }

        #expect(try Data(contentsOf: fixture.stateURL) == before)
        #expect(try Data(contentsOf: entry) == damaged)
    }
}

private struct ExactRepairFixture {
    let root: URL
    let installed: URL
    let catalog: PluginCatalog
    let archive: URL
    let key: String
    var stateURL: URL { installed.appendingPathComponent("catalog.json") }
    let context = PluginContext(config: [:], secrets: [:], file: UploadFileInfo(name: "a.png", size: 1,
        mimeType: "image/png", sha256: "hash", md5: "hash"), objectKey: "a.png")
    init() throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent("upic-exact-repair-\(UUID())")
        installed = root.appendingPathComponent("installed")
        catalog = try PluginCatalog(rootDirectory: installed)
        key = Curve25519.Signing.PrivateKey().publicKey.rawRepresentation.base64EncodedString()
        archive = root.appendingPathComponent("original.upicplugin")
        try archiveBytes(version: "1.0.0").write(to: archive)
    }
    func clean() { try? FileManager.default.removeItem(at: root) }
    func writeArchive(version: String, scriptSuffix: String = "") throws -> URL {
        let url = root.appendingPathComponent("candidate-\(UUID()).upicplugin")
        try archiveBytes(version: version, scriptSuffix: scriptSuffix).write(to: url)
        return url
    }
    func archiveBytes(version: String, scriptSuffix: String = "") throws -> Data {
        let manifest = PluginManifest(id: "example.repair", name: "Repair fixture", version: version,
            updateURL: "https://updates.example.invalid/update.json", updatePublicKey: key,
            allowedHosts: ["upload.example.invalid"])
        let script = """
        function prepareUpload(ctx) { return {method:'PUT',url:'https://upload.example.invalid/file',headers:{},body:{kind:'file'},idempotent:true}; }
        function finishUpload(ctx) { return {url:'https://cdn.example.invalid/a.png',remoteID:'original-version'}; }
        """
        return zip([ZipEntry(name: "manifest.json", data: try JSONEncoder().encode(manifest)),
            ZipEntry(name: "plugin.js", data: Data((script + scriptSuffix).utf8))])
    }
}

@Test func signedUpdatesAuthenticatePublisherArchiveIdentityAndRejectReplay() async throws {
    let fixture = try SignedUpdateFixture(); defer { fixture.clean() }
    let initial = try await fixture.initialInstall()
    let next = fixture.manifest("1.1.0")
    let (envelope, archive) = try fixture.signed(next)
    let wrongKey = try fixture.signed(next, signatureKey: Curve25519.Signing.PrivateKey()).0
    #expect(throws: PluginFailure.changedPackage) { try PluginCatalog.verifySignedOffer(wrongKey, source: fixture.source) }
    let wrongID = try fixture.signed(next, offerID: "example.other").0
    #expect(throws: (any Error).self) { try PluginCatalog.verifySignedOffer(wrongID, source: fixture.source) }
    var altered = try JSONDecoder().decode(SignedPluginUpdate.self, from: envelope)
    altered.payload.append(0x20)
    let tamperedEnvelope = try JSONEncoder().encode(altered)
    #expect(throws: PluginFailure.changedPackage) { try PluginCatalog.verifySignedOffer(tamperedEnvelope, source: fixture.source) }
    await #expect(throws: PluginFailure.changedPackage) {
        try await fixture.catalog.installVerifiedUpdate(envelope: envelope, packageArchive: archive + Data([0]), source: fixture.source)
    }
    let unsignedSource = PluginUpdateSource(pluginID: fixture.source.pluginID, indexURL: "https://other.example.com/index.json", publicKeyBase64: fixture.source.publicKeyBase64)
    await #expect(throws: PluginFailure.untrusted) {
        try await fixture.catalog.installVerifiedUpdate(envelope: envelope, packageArchive: archive, source: unsignedSource)
    }
    let installed = try #require(await fixture.catalog.installVerifiedUpdate(envelope: envelope, packageArchive: archive, source: fixture.source))
    #expect(try await fixture.catalog.isTrusted(installed))
    #expect(try await fixture.catalog.package(id: fixture.source.pluginID) == installed)
    #expect(try await fixture.catalog.package(id: fixture.source.pluginID, version: "1.0.0") == initial)
    #expect(try await fixture.catalog.sourceURL(for: fixture.source.pluginID)?.absoluteString == "https://downloads.example.com/1.1.0.upicplugin")
    #expect(try await fixture.catalog.installVerifiedUpdate(envelope: envelope, packageArchive: archive, source: fixture.source) == nil)
    let (rollbackEnvelope, rollbackArchive) = try fixture.signed(fixture.manifest("0.9.0"))
    #expect(try await fixture.catalog.installVerifiedUpdate(envelope: rollbackEnvelope, packageArchive: rollbackArchive, source: fixture.source) == nil)
}

@Test func signedPermissionExpansionStagesWithoutTrustUntilUserApproval() async throws {
    let fixture = try SignedUpdateFixture(); defer { fixture.clean() }
    let initial = try await fixture.initialInstall()
    var next = fixture.manifest("2.0.0")
    next.allowedHosts.append("new.example.com")
    let (envelope, archive) = try fixture.signed(next)
    await #expect(throws: (any Error).self) {
        try await fixture.catalog.installVerifiedUpdate(envelope: envelope, packageArchive: archive, source: fixture.source)
    }
    let staged = try #require(await fixture.catalog.stageVerifiedUpdate(envelope: envelope, packageArchive: archive, source: fixture.source))
    #expect(try await !fixture.catalog.isTrusted(staged))
    #expect(try await fixture.catalog.package(id: fixture.source.pluginID) == initial)
    let otherProcess = try PluginCatalog(rootDirectory: fixture.root)
    try await otherProcess.setTrusted(staged, trusted: true)
    #expect(try await fixture.catalog.package(id: fixture.source.pluginID) == staged)
    #expect(try await fixture.catalog.isTrusted(staged))
}

@Test func signedCapabilityRequirementsNeedReviewAndUnsupportedUpdateKeepsTheTrustedVersion() async throws {
    let fixture = try SignedUpdateFixture(); defer { fixture.clean() }
    let initial = try await fixture.initialInstall()
    var next = fixture.manifest("1.1.0")
    next.sdkVersion = 2; next.requiredCapabilities = ["crypto.sha512"]
    let (envelope, archive) = try fixture.signed(next)
    await #expect(throws: (any Error).self) {
        try await fixture.catalog.installVerifiedUpdate(envelope: envelope, packageArchive: archive, source: fixture.source)
    }
    #expect(try await fixture.catalog.package(id: fixture.source.pluginID) == initial)
    let staged = try #require(await fixture.catalog.stageVerifiedUpdate(envelope: envelope, packageArchive: archive, source: fixture.source))
    #expect(try await !fixture.catalog.isTrusted(staged))
    try await fixture.catalog.setTrusted(staged, trusted: true)
    #expect(try await fixture.catalog.package(id: fixture.source.pluginID) == staged)
    var unsupported = next
    unsupported.version = "1.2.0"; unsupported.requiredCapabilities = ["crypto.rsa"]
    let (unsupportedEnvelope, unsupportedArchive) = try fixture.signed(unsupported)
    await #expect(throws: PluginFailure.unsupportedCapabilities(["crypto.rsa"])) {
        try await fixture.catalog.stageVerifiedUpdate(envelope: unsupportedEnvelope, packageArchive: unsupportedArchive, source: fixture.source)
    }
    #expect(try await fixture.catalog.package(id: fixture.source.pluginID) == staged)
    #expect(try await fixture.catalog.list().count == 2)
}

@Test func revokedPublisherCannotBeReboundByPackageOrAnotherCatalogInstance() async throws {
    let fixture = try SignedUpdateFixture(); defer { fixture.clean() }
    let initial = try await fixture.initialInstall()
    let secondProcess = try PluginCatalog(rootDirectory: fixture.root)
    try await secondProcess.revokeUpdateSource(for: fixture.source.pluginID)
    #expect(try await fixture.catalog.updateSource(for: fixture.source.pluginID) == nil)
    let (envelope, archive) = try fixture.signed(fixture.manifest("1.1.0"))
    await #expect(throws: PluginFailure.untrusted) {
        try await fixture.catalog.installVerifiedUpdate(envelope: envelope, packageArchive: archive, source: fixture.source)
    }
    try await fixture.catalog.setTrusted(initial, trusted: true)
    #expect(try await fixture.catalog.updateSource(for: fixture.source.pluginID) == nil)
    try await secondProcess.trustUpdateSource(fixture.source)
    #expect(try await fixture.catalog.updateSource(for: fixture.source.pluginID) == fixture.source)
    _ = try await fixture.catalog.installVerifiedUpdate(envelope: envelope, packageArchive: archive, source: fixture.source)
}

@Test func automaticUpdateCannotOverridePreferenceChangedDuringDownload() async throws {
    let fixture = try SignedUpdateFixture(); defer { fixture.clean() }
    let original = try await fixture.initialInstall()
    try await fixture.catalog.setAutomaticUpdates(for: fixture.source.pluginID, enabled: true)
    let (envelope, archive) = try fixture.signed(fixture.manifest("1.1.0"))
    let otherProcess = try PluginCatalog(rootDirectory: fixture.root)
    try await otherProcess.setAutomaticUpdates(for: fixture.source.pluginID, enabled: false)
    await #expect(throws: PluginFailure.automaticUpdatesDisabled) {
        try await fixture.catalog.installVerifiedUpdate(envelope: envelope, packageArchive: archive, source: fixture.source, requiresAutomaticUpdates: true)
    }
    #expect(try await fixture.catalog.package(id: fixture.source.pluginID) == original)
    #expect(try await fixture.catalog.list().count == 1)
}

@Test func nodePublisherEnvelopeVerifiesWithHostCryptoKit() throws {
    struct Fixture: Decodable {
        let source: PluginUpdateSource
        let envelope: SignedPluginUpdate
        let offer: PluginUpdateOffer
    }
    var root = URL(fileURLWithPath: #filePath).resolvingSymlinksInPath()
    for _ in 0..<5 { root.deleteLastPathComponent() }
    let file = root.appendingPathComponent("PluginSDK/tests/fixtures/signed-update.json")
    let fixture = try JSONDecoder().decode(Fixture.self, from: Data(contentsOf: file))
    let actual = try PluginCatalog.verifySignedOffer(JSONEncoder().encode(fixture.envelope), source: fixture.source)
    #expect(actual == fixture.offer)
    var tampered = fixture.envelope
    tampered.payload.append(0x20)
    #expect(throws: PluginFailure.changedPackage) {
        try PluginCatalog.verifySignedOffer(JSONEncoder().encode(tampered), source: fixture.source)
    }
}

@Test func approvingChangedPublisherKeyPreventsOldSignerFromAuthorizingFutureCode() async throws {
    let fixture = try SignedUpdateFixture(); defer { fixture.clean() }
    _ = try await fixture.initialInstall()
    var changed = fixture.manifest("1.1.0")
    changed.updatePublicKey = Curve25519.Signing.PrivateKey().publicKey.rawRepresentation.base64EncodedString()
    let (envelope, archive) = try fixture.signed(changed)
    let staged = try #require(await fixture.catalog.stageVerifiedUpdate(envelope: envelope, packageArchive: archive, source: fixture.source))
    try await fixture.catalog.setTrusted(staged, trusted: true)
    #expect(try await fixture.catalog.updateSource(for: fixture.source.pluginID) == nil)
    changed.version = "1.2.0"
    let (laterEnvelope, laterArchive) = try fixture.signed(changed)
    await #expect(throws: PluginFailure.untrusted) {
        try await fixture.catalog.installVerifiedUpdate(envelope: laterEnvelope, packageArchive: laterArchive, source: fixture.source)
    }
    #expect(try await fixture.catalog.package(id: fixture.source.pluginID).manifest.version == "1.1.0")
}
