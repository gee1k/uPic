import Foundation
import Testing
import UPicDomain
@testable import UPicPlugins

/// Separate actors share the same on-disk catalog and flock, as the app and
/// extension do. These tests use real files without running scripts or networking.
@Suite struct PluginCatalogConcurrencyTests {
    @Test(arguments: [false, true])
    func cancellationDoesNotBecomePackageDamage(versionsOnly: Bool) async throws {
        let fixture = try ConcurrentCatalogFixture(); defer { fixture.clean() }
        let source = try fixture.source(id: "test.concurrent.cancel")
        let catalog = try PluginCatalog(rootDirectory: fixture.installed, bundledDirectories: [source])
        let before = try Data(contentsOf: fixture.installed.appendingPathComponent("catalog.json"))
        let operation = Task {
            withUnsafeCurrentTask { $0?.cancel() }
            if versionsOnly { _ = try await catalog.listInstalledVersions(for: "test.concurrent.cancel") }
            else { _ = try await catalog.inventory() }
        }
        await #expect(throws: CancellationError.self) { try await operation.value }
        #expect(try Data(contentsOf: fixture.installed.appendingPathComponent("catalog.json")) == before)
        #expect(try await catalog.inventory().issues.isEmpty)
    }

    @Test func cancelledBootstrapDoesNotCommitPartialInventory() async throws {
        let fixture = try ConcurrentCatalogFixture(); defer { fixture.clean() }
        let source = try fixture.source(id: "test.concurrent.cancel-bootstrap")
        let operation = Task {
            withUnsafeCurrentTask { $0?.cancel() }
            _ = try PluginCatalog(rootDirectory: fixture.installed, bundledDirectories: [source])
        }
        await #expect(throws: CancellationError.self) { try await operation.value }
        #expect(!FileManager.default.fileExists(atPath: fixture.installed.appendingPathComponent("catalog.json").path))
        #expect(try fixture.temporaryDirectories().isEmpty)
        let reopened = try PluginCatalog(rootDirectory: fixture.installed)
        #expect(try await reopened.inventory().packages.isEmpty)
    }

    @Test func concurrentBootstrapAndManualInstallPreserveEveryPackage() async throws {
        let fixture = try ConcurrentCatalogFixture(); defer { fixture.clean() }
        let manualSources = try (0..<8).map { try fixture.source(id: "test.concurrent.manual\($0)") }
        let bundledSources = try (0..<8).map { try fixture.source(id: "test.concurrent.bundled\($0)") }
        let first = try PluginCatalog(rootDirectory: fixture.installed)
        let second = try PluginCatalog(rootDirectory: fixture.installed)

        try await withThrowingTaskGroup(of: Void.self) { group in
            for source in manualSources {
                for catalog in [first, second] {
                    group.addTask {
                        let package = try await catalog.install(from: source, trust: true)
                        try await catalog.requireExecutionAuthorization(for: package)
                    }
                }
            }
            for _ in 0..<4 {
                group.addTask {
                    let reopened = try PluginCatalog(rootDirectory: fixture.installed, bundledDirectories: bundledSources)
                    let inventory = try await reopened.inventory()
                    #expect(inventory.issues.isEmpty)
                    for package in inventory.packages {
                        try await reopened.requireExecutionAuthorization(for: package)
                    }
                }
            }
            try await group.waitForAll()
        }

        let reopened = try PluginCatalog(rootDirectory: fixture.installed)
        let inventory = try await reopened.inventory()
        let expectedIDs = Set((0..<8).flatMap { ["test.concurrent.manual\($0)", "test.concurrent.bundled\($0)"] })
        #expect(inventory.issues.isEmpty)
        #expect(Set(inventory.packages.map(\.manifest.id)) == expectedIDs)
        #expect(inventory.packages.count == expectedIDs.count)
        #expect(try await first.list() == inventory.packages)
        #expect(try await second.list() == inventory.packages)
        for package in inventory.packages {
            #expect(package.isBundled == package.manifest.id.contains(".bundled"))
            try await reopened.requireExecutionAuthorization(for: package)
        }
        #expect(try fixture.temporaryDirectories().isEmpty)
    }

    @Test(arguments: [false, true])
    func concurrentExactRepairPreservesSelectionTrustAndCatalogBytes(removeDirectory: Bool) async throws {
        let fixture = try ConcurrentCatalogFixture(); defer { fixture.clean() }
        let source = try fixture.source(id: "test.concurrent.repair")
        let first = try PluginCatalog(rootDirectory: fixture.installed)
        let second = try PluginCatalog(rootDirectory: fixture.installed)
        let selected = try await first.install(from: source, trust: true)
        _ = try await first.setSelectedVersion(for: selected.manifest.id, version: selected.manifest.version)
        let originalState = try Data(contentsOf: fixture.installed.appendingPathComponent("catalog.json"))
        if removeDirectory {
            try FileManager.default.removeItem(at: selected.directory)
        } else {
            try Data("// damaged synthetic entry".utf8).write(to: selected.directory.appendingPathComponent("plugin.js"))
        }

        try await withThrowingTaskGroup(of: Void.self) { group in
            for _ in 0..<4 {
                for catalog in [first, second] {
                    group.addTask {
                        let repaired = try await catalog.install(from: source)
                        try await catalog.requireExecutionAuthorization(for: repaired)
                    }
                }
            }
            try await group.waitForAll()
        }

        #expect(try Data(contentsOf: fixture.installed.appendingPathComponent("catalog.json")) == originalState)
        #expect(try await second.package(id: selected.manifest.id) == selected)
        #expect(try await second.selectedVersion(for: selected.manifest.id) == selected.manifest.version)
        #expect(try await !second.automaticUpdatesEnabled(for: selected.manifest.id))
        #expect(try await second.inventory().issues.isEmpty)
        #expect(try await second.list() == [selected])
        try await second.requireExecutionAuthorization(for: selected)
        #expect(try fixture.temporaryDirectories().isEmpty)
    }
}

private struct ConcurrentCatalogFixture: Sendable {
    let root: URL
    let installed: URL
    init() throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent("upic-concurrent-catalog-\(UUID())")
        installed = root.appendingPathComponent("installed")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    }
    func clean() { try? FileManager.default.removeItem(at: root) }
    func source(id: String, version: String = "1.0.0") throws -> URL {
        let source = root.appendingPathComponent("source-\(id)-\(version)")
        try FileManager.default.createDirectory(at: source, withIntermediateDirectories: true)
        try JSONEncoder().encode(PluginManifest(id: id, name: id, version: version))
            .write(to: source.appendingPathComponent("manifest.json"))
        try Data("function prepareUpload(){throw new Error('synthetic only');} function finishUpload(){throw new Error('synthetic only');}".utf8)
            .write(to: source.appendingPathComponent("plugin.js"))
        return source
    }
    func temporaryDirectories() throws -> [String] {
        try FileManager.default.contentsOfDirectory(atPath: installed.path)
            .filter { $0.hasPrefix("staging-") || $0.hasPrefix("repair-") }
    }
}
