import CryptoKit
import Foundation
import Testing
import UPicDomain
import UPicPlugins
@testable import UPicUI

@MainActor @Suite struct AutomaticPluginUpdateTests {
    @Test(arguments: ["1.0.0", "1.1.0"])
    func recoveredCatalogCheckClearsItsPreviousFailure(version: String) async throws {
        let fixture = try AutomaticUpdateFixture(); defer { fixture.clean() }
        try await fixture.prepare()
        await fixture.failIntegrityCheck()
        #expect(fixture.model.pluginUpdateMessages[fixture.id] == PluginFailure.changedPackage.localizedDescription)
        #expect(try await fixture.model.catalog.package(id: fixture.id).manifest.version == "1.0.0")

        let update = try fixture.buildUpdate(version: version)
        await fixture.model.checkAutomaticPluginUpdates { id in
            #expect(id == fixture.id)
            return try await fixture.apply(update)
        }

        #expect(fixture.model.pluginUpdateMessages[fixture.id] == nil)
        let actual = try await fixture.model.catalog.package(id: fixture.id)
        #expect(actual.manifest.version == version)
        #expect(try await fixture.model.catalog.isTrusted(actual))
        #expect(fixture.model.plugins.first?.manifest.version == version)
    }

    @Test(arguments: [false, true])
    func pendingRecoveryPreservesNewerManualMessageIncludingSameText(returnToOldText: Bool) async throws {
        let fixture = try AutomaticUpdateFixture(); defer { fixture.clean() }
        try await fixture.prepare()
        await fixture.failIntegrityCheck()
        let oldError = try #require(fixture.model.pluginUpdateMessages[fixture.id])
        let update = try fixture.buildUpdate(version: "1.1.0")
        let gate = UpdateGate()
        let pending = Task {
            await fixture.model.checkAutomaticPluginUpdates { _ in
                await gate.wait()
                return try await fixture.apply(update)
            }
        }
        defer { gate.release() }
        try await gate.waitUntilEntered()
        let manualMessage = "已重新核对更新来源"
        fixture.model.pluginUpdateMessages[fixture.id] = manualMessage
        if returnToOldText { fixture.model.pluginUpdateMessages[fixture.id] = oldError }
        gate.release()
        await pending.value

        #expect(fixture.model.pluginUpdateMessages[fixture.id] == (returnToOldText ? oldError : manualMessage))
        #expect(try await fixture.model.catalog.package(id: fixture.id).manifest.version == "1.1.0")
        // A later check must also respect that the intervening manual mutation
        // relinquished ownership of the original automatic error text.
        await fixture.model.checkAutomaticPluginUpdates { _ in try await fixture.apply(update) }
        #expect(fixture.model.pluginUpdateMessages[fixture.id] == (returnToOldText ? oldError : manualMessage))
    }

    @Test func olderFailedCheckCannotOverwriteNewerSuccessfulCheck() async throws {
        let fixture = try AutomaticUpdateFixture(); defer { fixture.clean() }
        try await fixture.prepare()
        let oldResponse = try fixture.buildUpdate(version: "1.1.0", tamperedArchive: true)
        let currentResponse = try fixture.buildUpdate(version: "1.1.0")
        let gate = UpdateGate()
        let old = Task {
            await fixture.model.checkAutomaticPluginUpdates { _ in
                await gate.wait()
                return try await fixture.apply(oldResponse)
            }
        }
        defer { gate.release() }
        try await gate.waitUntilEntered()
        // This success leaves the message dictionary unchanged (empty). Only
        // the per-plugin check revision can reject the older late failure.
        await fixture.model.checkAutomaticPluginUpdates { _ in try await fixture.apply(currentResponse) }
        #expect(fixture.model.pluginUpdateMessages.isEmpty)
        gate.release()
        await old.value

        #expect(fixture.model.pluginUpdateMessages.isEmpty)
        #expect(try await fixture.model.catalog.package(id: fixture.id).manifest.version == "1.1.0")
    }

    @Test func successfulCheckPreservesExistingManualNotice() async throws {
        let fixture = try AutomaticUpdateFixture(); defer { fixture.clean() }
        try await fixture.prepare()
        fixture.model.pluginUpdateMessages[fixture.id] = "已信任此更新来源"
        let unchanged = try fixture.buildUpdate(version: "1.0.0")
        await fixture.model.checkAutomaticPluginUpdates { _ in try await fixture.apply(unchanged) }
        #expect(fixture.model.pluginUpdateMessages[fixture.id] == "已信任此更新来源")
        #expect(try await fixture.model.catalog.package(id: fixture.id).manifest.version == "1.0.0")
    }

    @Test func permissionExpandingUpdateStagesForApprovalAndUpdatesBadgeCount() async throws {
        let fixture = try AutomaticUpdateFixture(); defer { fixture.clean() }
        try await fixture.prepare()
        #expect(fixture.model.pluginUpdateAttentionCount == 0)

        let expanded = try fixture.buildUpdate(version: "1.1.0", extraAllowedHost: "cdn.example.invalid")
        await fixture.model.checkAutomaticPluginUpdates(check: { _ in
            try await fixture.applyAutomatic(expanded)
        })

        #expect(try await fixture.model.catalog.package(id: fixture.id).manifest.version == "1.0.0")
        #expect(fixture.model.pendingPlugins.map(\.manifest.version) == ["1.1.0"])
        #expect(fixture.model.availablePluginUpdates.isEmpty)
        #expect(fixture.model.pluginUpdateAttentionCount == 1)
        #expect(fixture.model.pluginUpdateMessages[fixture.id]?.contains("1.1.0") == true)

        let staged = try #require(fixture.model.pendingPlugins.first)
        try await fixture.model.catalog.setTrusted(staged, trusted: true)
        await fixture.model.refresh(includePlugins: true)
        #expect(fixture.model.pendingPlugins.isEmpty)
        #expect(fixture.model.plugins.first?.manifest.version == "1.1.0")
        #expect(fixture.model.pluginUpdateAttentionCount == 0)
    }

    @Test func disabledAutomaticUpdateSurfacesAvailableOfferAndPrunesAfterInstall() async throws {
        let fixture = try AutomaticUpdateFixture(); defer { fixture.clean() }
        try await fixture.prepare()
        try await fixture.model.catalog.setAutomaticUpdates(for: fixture.id, enabled: false)
        await fixture.model.refresh(includePlugins: true)

        let update = try fixture.buildUpdate(version: "1.1.0")
        await fixture.model.checkAutomaticPluginUpdates(check: { _ in
            try await fixture.applyAutomatic(update)
        })

        #expect(try await fixture.model.catalog.package(id: fixture.id).manifest.version == "1.0.0")
        #expect(fixture.model.pendingPlugins.isEmpty)
        #expect(fixture.model.availablePluginUpdates[fixture.id] == update.offer)
        #expect(fixture.model.pluginUpdateAttentionCount == 1)

        _ = try await fixture.model.catalog.installVerifiedUpdate(
            offer: update.offer,
            packageArchive: update.archive,
            source: fixture.source,
            requiresAutomaticUpdates: false
        )
        await fixture.model.refresh(includePlugins: true)
        #expect(fixture.model.availablePluginUpdates.isEmpty)
        #expect(fixture.model.pluginUpdateAttentionCount == 0)
    }

    @Test func thirdPartyOptionalFieldAdditionAutoUpdatesWhileSecretFieldRequiresApproval() async throws {
        let fixture = try AutomaticUpdateFixture(); defer { fixture.clean() }
        try await fixture.prepare()

        let optionalField = PluginField(
            id: "acl",
            label: "ACL",
            type: .choice,
            required: false,
            options: [PluginField.Option(value: "public-read", label: "Public Read")]
        )
        let optionalUpdate = try fixture.buildUpdate(version: "1.1.0", extraFields: [optionalField])
        await fixture.model.checkAutomaticPluginUpdates(check: { _ in
            try await fixture.applyAutomatic(optionalUpdate)
        })
        #expect(try await fixture.model.catalog.package(id: fixture.id).manifest.version == "1.1.0")
        #expect(fixture.model.pendingPlugins.isEmpty)
        #expect(fixture.model.pluginUpdateAttentionCount == 0)

        let secretField = PluginField(id: "extraToken", label: "Extra Token", type: .secret, required: false)
        let secretUpdate = try fixture.buildUpdate(version: "1.2.0", extraFields: [optionalField, secretField])
        await fixture.model.checkAutomaticPluginUpdates(check: { _ in
            try await fixture.applyAutomatic(secretUpdate)
        })
        #expect(try await fixture.model.catalog.package(id: fixture.id).manifest.version == "1.1.0")
        #expect(fixture.model.pendingPlugins.map(\.manifest.version) == ["1.2.0"])
        #expect(fixture.model.pluginUpdateAttentionCount == 1)
    }
}

@MainActor private struct AutomaticUpdateFixture {
    let directory: URL
    let model: AppModel
    let id = "test.upic.automatic-update"
    var source: PluginUpdateSource {
        PluginUpdateSource(pluginID: id, indexURL: "https://updates.example.invalid/update.json")
    }
    init() throws {
        directory = FileManager.default.temporaryDirectory.appendingPathComponent("uPic-AutomaticUpdate-\(UUID())", isDirectory: true)
        model = try AppModel(directory: directory)
    }
    func clean() { try? FileManager.default.removeItem(at: directory) }
    func manifest(version: String, extraAllowedHost: String? = nil, extraFields: [PluginField] = []) -> PluginManifest {
        PluginManifest(id: id, name: "Automatic update fixture", version: version,
                       updateURL: source.indexURL,
                       allowedHosts: extraAllowedHost.map { [$0] } ?? [],
                       fields: extraFields)
    }
    func prepare() async throws {
        let initial = directory.appendingPathComponent("initial.upicplugin", isDirectory: true)
        try FileManager.default.createDirectory(at: initial, withIntermediateDirectories: true)
        try JSONEncoder().encode(manifest(version: "1.0.0")).write(to: initial.appendingPathComponent("manifest.json"))
        try script.write(to: initial.appendingPathComponent("plugin.js"))
        _ = try await model.catalog.install(from: initial, trust: true)
        try await model.catalog.setAutomaticUpdates(for: id, enabled: true)
        #expect(try await model.catalog.updateSource(for: id) == source)
        await model.refresh()
        #expect(model.plugins.count == 1)
    }
    func buildUpdate(version: String, tamperedArchive: Bool = false, extraAllowedHost: String? = nil, extraFields: [PluginField] = []) throws -> UpdateArchive {
        let archive = storedZIP([
            ("manifest.json", try JSONEncoder().encode(manifest(version: version, extraAllowedHost: extraAllowedHost, extraFields: extraFields))),
            ("plugin.js", script)
        ])
        let offer = PluginUpdateOffer(id: id, version: version, packageURL: "https://updates.example.invalid/\(version).upicplugin",
            sha256: SHA256.hash(data: archive).map { String(format: "%02x", $0) }.joined())
        let payload = tamperedArchive ? archive + Data([0]) : archive
        return UpdateArchive(offer: offer, archive: payload)
    }
    func apply(_ value: UpdateArchive) async throws -> PluginPackage? {
        try await model.catalog.installVerifiedUpdate(offer: value.offer, packageArchive: value.archive,
            source: source, requiresAutomaticUpdates: true)
    }
    func applyAutomatic(_ value: UpdateArchive) async throws -> PluginAutomaticUpdateOutcome {
        try await model.catalog.applyAutomaticUpdate(
            offer: value.offer,
            packageArchive: value.archive,
            source: source
        )
    }
    func failIntegrityCheck() async {
        await model.checkAutomaticPluginUpdates { _ in
            try await apply(buildUpdate(version: "1.1.0", tamperedArchive: true))
        }
    }
    private var script: Data { Data("function prepareUpload(){throw new Error('TEST_ONLY');} function finishUpload(){return {}; }".utf8) }
}

private struct UpdateArchive: Sendable {
    let offer: PluginUpdateOffer
    let archive: Data
}

@MainActor private final class UpdateGate {
    private var continuation: CheckedContinuation<Void, Never>?
    private var entered = false
    private var released = false
    func wait() async {
        entered = true
        if !released { await withCheckedContinuation { continuation = $0 } }
    }
    func release() {
        released = true
        continuation?.resume(); continuation = nil
    }
    func waitUntilEntered() async throws {
        let deadline = ContinuousClock.now.advanced(by: .seconds(3))
        while !entered && ContinuousClock.now < deadline { try await Task.sleep(for: .milliseconds(5)) }
        try #require(entered, "The real Catalog operation must wait before changing the visible message")
    }
}

/// Minimal stored ZIP fixtures, including CRC and central directory, so the
/// actual Catalog validates and installs the same archive that was signed.
private func storedZIP(_ entries: [(String, Data)]) -> Data {
    func integer(_ value: UInt32, _ count: Int) -> Data { Data((0..<count).map { UInt8(truncatingIfNeeded: value >> ($0 * 8)) }) }
    func crc32(_ data: Data) -> UInt32 {
        var crc: UInt32 = 0xffffffff
        for byte in data {
            crc ^= UInt32(byte)
            for _ in 0..<8 { crc = (crc >> 1) ^ (crc & 1 == 1 ? 0xedb88320 : 0) }
        }
        return crc ^ 0xffffffff
    }
    var body = Data(), central = Data()
    for (filename, data) in entries {
        let name = Data(filename.utf8), offset = body.count, crc = crc32(data)
        body += integer(0x04034b50, 4)
        for value: UInt32 in [20, 0, 0, 0, 0] { body += integer(value, 2) }
        for value in [crc, UInt32(data.count), UInt32(data.count)] { body += integer(value, 4) }
        body += integer(UInt32(name.count), 2); body += integer(0, 2); body += name; body += data
        central += integer(0x02014b50, 4)
        for value: UInt32 in [0x0314, 20, 0, 0, 0, 0] { central += integer(value, 2) }
        for value in [crc, UInt32(data.count), UInt32(data.count)] { central += integer(value, 4) }
        for value in [UInt32(name.count), 0, 0, 0, 0] { central += integer(value, 2) }
        central += integer(0, 4); central += integer(UInt32(offset), 4); central += name
    }
    var end = integer(0x06054b50, 4)
    for value in [UInt32(0), 0, UInt32(entries.count), UInt32(entries.count)] { end += integer(value, 2) }
    end += integer(UInt32(central.count), 4); end += integer(UInt32(body.count), 4); end += integer(0, 2)
    return body + central + end
}
