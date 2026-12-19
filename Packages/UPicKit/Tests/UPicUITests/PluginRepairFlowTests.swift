import UPicLocalization
import Foundation
import Testing
import UPicDomain
import UPicPlugins
@testable import UPicUI

@Suite struct PluginRepairFlowTests {
    @Test func reinstallingTheOriginalPackageCannotResolveHostIncompatibility() {
        #expect(!PluginRepairTarget.canReinstall(for: .requiresHostVersion("3.0.0")))
        #expect(!PluginRepairTarget.canReinstall(for: .unsupportedCapabilities(["crypto.future"])))
        #expect(PluginRepairTarget.canReinstall(for: .changedPackage))
        #expect(PluginRepairTarget.canReinstall(for: .notInstalled))
    }

    @Test func wrongIdentityAndVersionAreRejectedBeforeAnyInstallationMutation() async throws {
        let fixture = try RepairFlowFixture(); defer { fixture.clean() }
        let original = try fixture.source()
        let installed = try await fixture.catalog.install(from: original, trust: true)
        try Data("// damaged".utf8).write(to: installed.directory.appendingPathComponent("plugin.js"))
        let before = try fixture.installedFiles()

        for (id, version, expected) in [
            ("test.other.plugin", "1.0.0", PluginFailure.unexpectedPlugin),
            (fixture.target.id, "2.0.0", PluginFailure.unexpectedVersion)
        ] {
            let wrong = try fixture.source(id: id, version: version)
            await #expect(throws: expected) { try await fixture.target.install(from: wrong, catalog: fixture.catalog) }
            #expect(try fixture.installedFiles() == before)
        }
        #expect(try await fixture.catalog.inventory().issues.count == 1)
    }

    @Test func originalPackageRestoresTrustedDisabledVersionWithoutChangingCatalogState() async throws {
        let fixture = try RepairFlowFixture(); defer { fixture.clean() }
        let original = try fixture.source()
        let installed = try await fixture.catalog.install(from: original, trust: true)
        _ = try await fixture.catalog.setSelectedVersion(for: fixture.target.id, version: fixture.target.version)
        try await fixture.catalog.setEnabled(false, for: fixture.target.id)
        let indexBefore = try Data(contentsOf: fixture.installed.appendingPathComponent("catalog.json"))
        try FileManager.default.removeItem(at: installed.directory.appendingPathComponent("plugin.js"))

        let repaired = try await fixture.target.install(from: original, catalog: fixture.catalog)

        #expect(repaired == installed)
        #expect(try await fixture.catalog.isTrusted(repaired))
        try await fixture.catalog.requireExecutionAuthorization(for: installed)
        #expect(try await !fixture.catalog.isEnabled(for: fixture.target.id))
        #expect(try await fixture.catalog.selectedVersion(for: fixture.target.id) == fixture.target.version)
        #expect(try Data(contentsOf: fixture.installed.appendingPathComponent("catalog.json")) == indexBefore)
        #expect(try await fixture.catalog.inventory().issues.isEmpty)
    }

    @Test func repairOfUntrustedVersionStillNeedsReviewAndReviewDoesNotSwitchCurrentVersion() async throws {
        let fixture = try RepairFlowFixture(); defer { fixture.clean() }
        let original = try fixture.source()
        let old = try await fixture.catalog.install(from: original)
        let newestSource = try fixture.source(version: "2.0.0")
        let current = try await fixture.catalog.install(from: newestSource, trust: true)
        _ = try await fixture.catalog.setSelectedVersion(for: current.manifest.id, version: "2.0.0")
        try Data("// damaged".utf8).write(to: old.directory.appendingPathComponent("plugin.js"))

        let repaired = try await fixture.target.install(from: original, catalog: fixture.catalog)

        #expect(try await !fixture.catalog.isTrusted(repaired))
        await #expect(throws: PluginFailure.untrusted) { try await fixture.catalog.requireExecutionAuthorization(for: repaired) }
        _ = try await PluginReviewAuthorization.authorizeVersion(repaired, catalog: fixture.catalog)
        try await fixture.catalog.requireExecutionAuthorization(for: repaired)
        #expect(try await fixture.catalog.package(id: current.manifest.id) == current)
        #expect(try await fixture.catalog.selectedVersion(for: current.manifest.id) == "2.0.0")
    }

    @Test func sameVersionDifferentContentCannotMasqueradeAsRepair() async throws {
        let fixture = try RepairFlowFixture(); defer { fixture.clean() }
        let original = try fixture.source()
        let installed = try await fixture.catalog.install(from: original, trust: true)
        try Data("// broken installed copy".utf8).write(to: installed.directory.appendingPathComponent("plugin.js"))
        let replacement = try fixture.source(script: "function prepareUpload(ctx) { return { replaced: true }; }")
        let before = try fixture.installedFiles()

        await #expect(throws: PluginFailure.alreadyInstalled) {
            try await fixture.target.install(from: replacement, catalog: fixture.catalog)
        }

        #expect(try fixture.installedFiles() == before)
        #expect(fixture.target.failureMessage(PluginFailure.alreadyInstalled) == L10n.tr("此文件不是版本 \(fixture.target.version) 的原始安装包，无法用于修复。请重新下载原包，或联系发布者获取新版。"))
    }

    @Test func cancelledRepairDoesNotInstallAValidPackage() async throws {
        let fixture = try RepairFlowFixture(); defer { fixture.clean() }
        let original = try fixture.source()
        // The continuation keeps cancellation deterministic, without sleeping
        // or relying on which task wins an installation race.
        let gate = RepairStartGate()
        let operation = Task {
            await gate.wait()
            return try await fixture.target.install(from: original, catalog: fixture.catalog)
        }
        operation.cancel()
        await gate.open()
        await #expect(throws: CancellationError.self) { try await operation.value }
        #expect(try await fixture.catalog.inventory().packages.isEmpty)
        #expect(!FileManager.default.fileExists(atPath: fixture.installed.appendingPathComponent(fixture.target.id).path))
    }

    @Test func repairGuidanceContainsTargetAndDoesNotExposeRawFailureDetails() throws {
        let fixture = try RepairFlowFixture(); defer { fixture.clean() }
        #expect(fixture.target.failureMessage(PluginFailure.unexpectedVersion).contains("1.0.0"))
        #expect(fixture.target.failureMessage(PluginFailure.unexpectedPlugin).contains("修复测试插件"))
        let message = fixture.target.failureMessage(PluginFailure.invalidPackage("/private/example/token=not-for-display"))
        #expect(!message.contains("token="))
        #expect(!message.contains("/private/"))
        #expect(message == L10n.tr("未能读取完整的插件包。请从原发布者重新下载“\(fixture.target.name)”版本 \(fixture.target.version) 的原始 .upicplugin 插件包。"))
        #expect(fixture.target.completionMessage(trusted: true, enabled: false) == L10n.tr("已恢复“\(fixture.target.name)”版本 \(fixture.target.version)。插件仍处于停用状态，已有任务的原有授权保持不变。"))
        #expect(fixture.target.completionMessage(trusted: false, enabled: true) == L10n.tr("已恢复“\(fixture.target.name)”版本 \(fixture.target.version)。请核对权限后信任此版本。"))
        #expect(fixture.target.completionMessage(trusted: false, enabled: false) == L10n.tr("已恢复“\(fixture.target.name)”版本 \(fixture.target.version)。请核对权限后信任此版本。插件仍处于停用状态。"))
        #expect(fixture.target.completionMessage(trusted: true, enabled: true) == L10n.tr("已恢复“\(fixture.target.name)”版本 \(fixture.target.version)。原有授权保持不变，请返回上传页查看原任务状态。"))
    }
}

private struct RepairFlowFixture: Sendable {
    let root: URL
    let installed: URL
    let catalog: PluginCatalog
    let target = PluginRepairTarget(id: "test.repair.flow", version: "1.0.0", name: "修复测试插件")

    init() throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent("UPicRepairFlow-\(UUID())", isDirectory: true)
        installed = root.appendingPathComponent("installed", isDirectory: true)
        catalog = try PluginCatalog(rootDirectory: installed)
    }

    func source(id: String = "test.repair.flow", version: String = "1.0.0",
                script: String = "function prepareUpload(ctx) { return {}; } function finishUpload(ctx) { return {}; }") throws -> URL {
        let directory = root.appendingPathComponent("source-\(UUID())", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let manifest = PluginManifest(id: id, name: "修复测试插件", version: version, publisher: "Fixture")
        let encoder = JSONEncoder(); encoder.outputFormatting = [.sortedKeys]
        try encoder.encode(manifest).write(to: directory.appendingPathComponent("manifest.json"))
        try Data(script.utf8).write(to: directory.appendingPathComponent("plugin.js"))
        return directory
    }

    func installedFiles() throws -> [String: Data] {
        let enumerator = try #require(FileManager.default.enumerator(at: installed, includingPropertiesForKeys: [.isRegularFileKey]))
        var files: [String: Data] = [:]
        for case let file as URL in enumerator where try file.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile == true {
            files[file.path] = try Data(contentsOf: file)
        }
        return files
    }

    func clean() { try? FileManager.default.removeItem(at: root) }
}

private actor RepairStartGate {
    private var opened = false
    private var continuation: CheckedContinuation<Void, Never>?
    func wait() async {
        guard !opened else { return }
        await withCheckedContinuation { continuation = $0 }
    }
    func open() {
        opened = true
        continuation?.resume(); continuation = nil
    }
}
