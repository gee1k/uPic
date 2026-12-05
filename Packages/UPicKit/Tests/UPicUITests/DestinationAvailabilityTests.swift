import UPicLocalization
import Foundation
import XCTest
import UPicDomain
import UPicEngine
@testable import UPicUI

final class DestinationAvailabilityTests: XCTestCase {
    @MainActor func testInvalidNamingRuleBlocksPreparationAndSaveWithoutLosingPersistedTarget() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("UPicNamingAdmission-\(UUID())")
        defer { try? FileManager.default.removeItem(at: root) }
        var accessChecks = 0
        let model = try AppModel(directory: root.appendingPathComponent("library"), preparationAccessCheck: {
            accessChecks += 1
            return true
        })
        let generation = try await model.store.accountGeneration()
        let source = root.appendingPathComponent("source")
        try FileManager.default.createDirectory(at: source, withIntermediateDirectories: true)
        let manifest = PluginManifest(id: "test.naming-admission", name: "Synthetic naming plugin", sdkVersion: 2,
            allowedHosts: ["uploads.example.invalid"], requiredCapabilities: ["upload.naming"], fileSaveCapability: .objectKey)
        try JSONEncoder().encode(manifest).write(to: source.appendingPathComponent("manifest.json"))
        try Data("function prepareUpload() { throw new Error('Never executed'); }\nfunction finishUpload() { throw new Error('Never executed'); }".utf8)
            .write(to: source.appendingPathComponent("plugin.js"))
        let package = try await model.catalog.install(from: source)
        try await model.catalog.setTrusted(package, trusted: true)
        var candidate = Destination(name: "Photos", pluginID: manifest.id)
        let saved = try await model.saveDestination(candidate, intent: .create, expectedGeneration: generation)
        candidate = saved
        candidate.fileSaveOptions.directoryMode = .custom
        candidate.fileSaveOptions.directoryTemplate = "../outside"
        XCTAssertEqual(model.configurationState(for: candidate), .invalidFileSaveRule)
        do {
            _ = try await model.saveDestination(candidate, intent: .update(expectedRevision: saved.revision), expectedGeneration: generation)
            XCTFail("An invalid rule must never overwrite the saved destination")
        } catch let error as FileSaveRuleError { XCTAssertEqual(error.field, .directory) }
        let persisted = try await model.store.snapshot()
        XCTAssertEqual(persisted.destinations.first?.fileSaveOptions, saved.fileSaveOptions)

        // A malformed configuration received from storage/sync is checked again
        // before invoking StoreKit or a photo provider's expensive preparation.
        let invalid = try await model.store.saveDestination(candidate, intent: .update(expectedRevision: saved.revision), expectedGeneration: generation)
        await model.refresh()
        let allowed = await model.authorizeFilePreparation(.init(destination: invalid, generation: generation))
        XCTAssertFalse(allowed)
        XCTAssertEqual(accessChecks, 0)
        XCTAssertEqual(model.error, L10n.tr("请先在上传目标中调整文件保存规则。"))
    }

    @MainActor func testMissingUntrustedIncompleteReadyAndDisabledAreDistinct() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("UPicAvailability-\(UUID())")
        defer { try? FileManager.default.removeItem(at: root) }
        let model = try AppModel(directory: root.appendingPathComponent("library"), checkpoints: MemoryUploadCheckpointStore())
        let generation = try await model.store.accountGeneration()
        let destination = try await model.store.saveDestination(
            Destination(name: "Synthetic destination", pluginID: "test.availability"), intent: .create, expectedGeneration: generation)
        await model.refresh()
        XCTAssertEqual(model.configurationState(for: destination), .pluginMissing)
        let source = root.appendingPathComponent("source")
        try FileManager.default.createDirectory(at: source, withIntermediateDirectories: true)
        let manifest = PluginManifest(id: destination.pluginID, name: "Synthetic plugin",
            allowedHosts: ["uploads.example.invalid"], fields: [PluginField(id: "token", label: "Token", type: .secret, required: true)])
        try JSONEncoder().encode(manifest).write(to: source.appendingPathComponent("manifest.json"))
        try Data("function prepareUpload() { throw new Error('Never executed'); }\nfunction finishUpload() { throw new Error('Never executed'); }".utf8)
            .write(to: source.appendingPathComponent("plugin.js"))
        let package = try await model.catalog.install(from: source)
        await model.refresh(includePlugins: true)
        XCTAssertEqual(model.configurationState(for: destination), .permissionNeeded)
        try await model.catalog.setTrusted(package, trusted: true)
        await model.refresh(includePlugins: true)
        XCTAssertEqual(model.configurationState(for: destination), .missing)
        var complete = destination
        complete.configuration["token"] = "synthetic-fixture"
        XCTAssertEqual(model.configurationState(for: complete), .ready)
        try await model.catalog.setEnabled(false, for: manifest.id)
        await model.refresh(includePlugins: true)
        XCTAssertEqual(model.configurationState(for: complete), .pluginDisabled)
        try await model.catalog.setEnabled(true, for: manifest.id)
        await model.refresh(includePlugins: true)
        XCTAssertEqual(model.configurationState(for: complete), .ready)
    }
}
