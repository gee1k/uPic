import Foundation
import Testing
import UPicDomain
import UPicPlugins
@testable import UPicUI

@Suite struct PluginReviewAuthorizationTests {
    @Test func currentVersionCanConfirmItsPreviouslyRevokedSource() async throws {
        let fixture = try ReviewFixture(); defer { fixture.clean() }
        let current = try await fixture.install("1.0.0", source: "current", trusted: true)
        try await fixture.catalog.revokeUpdateSource(for: current.manifest.id)

        let outcome = try await PluginReviewAuthorization.authorizeVersion(current, catalog: fixture.catalog)

        #expect(outcome == .complete)
        #expect(try await fixture.catalog.isTrusted(current))
        #expect(try await fixture.catalog.updateSource(for: current.manifest.id) == PluginReviewAuthorization.declaredUpdateSource(current))
        #expect(try await fixture.catalog.selectedVersion(for: current.manifest.id) == nil)
        #expect(try await !fixture.catalog.automaticUpdatesEnabled(for: current.manifest.id))
    }

    @Test func historicalVersionIsTrustedWithoutReplacingCurrentVersionOrSource() async throws {
        let fixture = try ReviewFixture(); defer { fixture.clean() }
        let current = try await fixture.install("2.0.0", source: "current", trusted: true)
        let historical = try await fixture.install("1.0.0", source: "historical")

        let outcome = try await PluginReviewAuthorization.authorizeVersion(historical, catalog: fixture.catalog)

        #expect(outcome == .updateSourceDeferred)
        #expect(try await fixture.catalog.isTrusted(historical))
        #expect(try await fixture.catalog.package(id: current.manifest.id) == current)
        #expect(try await fixture.catalog.updateSource(for: current.manifest.id) == PluginReviewAuthorization.declaredUpdateSource(current))
        #expect(try await fixture.catalog.selectedVersion(for: current.manifest.id) == nil)
    }

    @Test func approvingNewVersionKeepsManualPinAndDoesNotBindInactiveSource() async throws {
        let fixture = try ReviewFixture(); defer { fixture.clean() }
        let current = try await fixture.install("1.0.0", source: "current", trusted: true)
        _ = try await fixture.catalog.setSelectedVersion(for: current.manifest.id, version: current.manifest.version)
        let candidate = try await fixture.install("2.0.0", source: "new")

        let outcome = try await PluginReviewAuthorization.authorizeVersion(candidate, catalog: fixture.catalog)

        #expect(outcome == .updateSourceDeferred)
        #expect(try await fixture.catalog.isTrusted(candidate))
        #expect(try await fixture.catalog.package(id: current.manifest.id) == current)
        #expect(try await fixture.catalog.selectedVersion(for: current.manifest.id) == "1.0.0")
        // Catalog's existing signer-change rule revokes the old source. The UI
        // must not fill that gap by authorizing a version the user did not select.
        #expect(try await fixture.catalog.updateSource(for: current.manifest.id) == nil)
        #expect(try await !fixture.catalog.automaticUpdatesEnabled(for: current.manifest.id))
    }

    @Test func approvingDisabledVersionDoesNotEnablePluginOrRestoreItsSource() async throws {
        let fixture = try ReviewFixture(); defer { fixture.clean() }
        let plugin = try await fixture.install("1.0.0", source: "current", trusted: true)
        try await fixture.catalog.setEnabled(false, for: plugin.manifest.id)
        try await fixture.catalog.revokeUpdateSource(for: plugin.manifest.id)
        try await fixture.catalog.setTrusted(plugin, trusted: false)

        let outcome = try await PluginReviewAuthorization.authorizeVersion(plugin, catalog: fixture.catalog)

        #expect(outcome == .updateSourceDeferred)
        #expect(try await fixture.catalog.isTrusted(plugin))
        #expect(try await !fixture.catalog.isEnabled(for: plugin.manifest.id))
        #expect(try await fixture.catalog.updateSource(for: plugin.manifest.id) == nil)
        #expect(try await !fixture.catalog.automaticUpdatesEnabled(for: plugin.manifest.id))
    }

    @Test func separateSourceConsentStillRejectsTheWrongActiveVersion() async throws {
        let fixture = try ReviewFixture(); defer { fixture.clean() }
        let current = try await fixture.install("2.0.0", source: "current", trusted: true)
        let historical = try await fixture.install("1.0.0", source: "historical", trusted: true)

        await #expect(throws: (any Error).self) {
            try await PluginReviewAuthorization.authorizeUpdateSource(historical, catalog: fixture.catalog)
        }

        #expect(try await fixture.catalog.package(id: current.manifest.id) == current)
        #expect(try await fixture.catalog.updateSource(for: current.manifest.id) == PluginReviewAuthorization.declaredUpdateSource(current))
    }

    @Test func changedPackageCannotBeReportedAsSuccessfulReview() async throws {
        let fixture = try ReviewFixture(); defer { fixture.clean() }
        let plugin = try await fixture.install("1.0.0", source: "current")
        try Data("// tampered after the review opened".utf8).write(to: plugin.directory.appendingPathComponent("plugin.js"))

        await #expect(throws: PluginFailure.changedPackage) {
            try await PluginReviewAuthorization.authorizeVersion(plugin, catalog: fixture.catalog)
        }

        #expect(try await fixture.catalog.updateSource(for: plugin.manifest.id) == nil)
    }

    @Test func explicitSelectionCanAuthorizeHealthyOlderVersionWhenNewestIsDamaged() async throws {
        let fixture = try ReviewFixture(); defer { fixture.clean() }
        let newest = try await fixture.install("2.0.0", source: "newest", trusted: true)
        _ = try await fixture.catalog.setSelectedVersion(for: newest.manifest.id, version: "2.0.0")
        let older = try await fixture.install("1.0.0", source: "older")
        try Data("// damaged newer package".utf8).write(to: newest.directory.appendingPathComponent("plugin.js"))

        let outcome = try await PluginReviewAuthorization.authorizeAndSelectVersion(older, catalog: fixture.catalog)

        #expect(outcome == .complete)
        #expect(try await fixture.catalog.package(id: older.manifest.id) == older)
        #expect(try await fixture.catalog.selectedVersion(for: older.manifest.id) == "1.0.0")
        #expect(try await !fixture.catalog.automaticUpdatesEnabled(for: older.manifest.id))
        #expect(try await fixture.catalog.updateSource(for: older.manifest.id) == PluginReviewAuthorization.declaredUpdateSource(older))
        // Switching new uploads never pretends to repair the version pinned by
        // old jobs, nor bypasses its execution-integrity check.
        await #expect(throws: PluginFailure.changedPackage) {
            try await fixture.catalog.requireExecutionAuthorization(for: newest)
        }
    }

    @Test func selectingDisabledVersionKeepsItDisabledAndSourceUnapproved() async throws {
        let fixture = try ReviewFixture(); defer { fixture.clean() }
        let newest = try await fixture.install("2.0.0", source: "newest", trusted: true)
        let older = try await fixture.install("1.0.0", source: "older")
        try await fixture.catalog.setEnabled(false, for: newest.manifest.id)
        try await fixture.catalog.revokeUpdateSource(for: newest.manifest.id)

        let outcome = try await PluginReviewAuthorization.authorizeAndSelectVersion(older, catalog: fixture.catalog)

        #expect(outcome == .updateSourceDeferred)
        #expect(try await fixture.catalog.isTrusted(older))
        #expect(try await fixture.catalog.selectedVersion(for: older.manifest.id) == "1.0.0")
        #expect(try await !fixture.catalog.isEnabled(for: older.manifest.id))
        #expect(try await !fixture.catalog.automaticUpdatesEnabled(for: older.manifest.id))
        #expect(try await fixture.catalog.updateSource(for: older.manifest.id) == nil)
    }

    @Test func changedCandidateCannotReplaceManualSelection() async throws {
        let fixture = try ReviewFixture(); defer { fixture.clean() }
        let current = try await fixture.install("2.0.0", source: "current", trusted: true)
        _ = try await fixture.catalog.setSelectedVersion(for: current.manifest.id, version: "2.0.0")
        let candidate = try await fixture.install("1.0.0", source: "candidate")
        try Data("// changed after review opened".utf8).write(to: candidate.directory.appendingPathComponent("plugin.js"))

        await #expect(throws: PluginFailure.changedPackage) {
            try await PluginReviewAuthorization.authorizeAndSelectVersion(candidate, catalog: fixture.catalog)
        }

        #expect(try await fixture.catalog.package(id: current.manifest.id) == current)
        #expect(try await fixture.catalog.selectedVersion(for: current.manifest.id) == "2.0.0")
        #expect(try await fixture.catalog.updateSource(for: current.manifest.id) == PluginReviewAuthorization.declaredUpdateSource(current))
    }

    @Test func selectedVersionSourceConsentRejectsOtherURLOrKey() async throws {
        let fixture = try ReviewFixture(); defer { fixture.clean() }
        let current = try await fixture.install("1.0.0", source: "current", trusted: true)
        _ = try await fixture.catalog.setSelectedVersion(for: current.manifest.id, version: "1.0.0")
        let expected = try #require(PluginReviewAuthorization.declaredUpdateSource(current))
        var wrongURL = expected; wrongURL.indexURL = "https://other.example.invalid/update.json"
        var wrongKey = expected; wrongKey.publicKeyBase64 = Data(repeating: 2, count: 32).base64EncodedString()

        for unexpected in [wrongURL, wrongKey] {
            await #expect(throws: (any Error).self) { try await fixture.catalog.trustUpdateSource(unexpected) }
            #expect(try await fixture.catalog.updateSource(for: current.manifest.id) == expected)
        }
    }
}

private struct ReviewFixture {
    let root: URL
    let catalog: PluginCatalog

    init() throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent("UPicReview-\(UUID())", isDirectory: true)
        catalog = try PluginCatalog(rootDirectory: root.appendingPathComponent("installed", isDirectory: true))
    }

    func install(_ version: String, source: String, trusted: Bool = false) async throws -> PluginPackage {
        let directory = root.appendingPathComponent("source-\(version)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let manifest = PluginManifest(id: "test.review.plugin", name: "Review fixture", version: version,
                                      publisher: "Fixture", updateURL: "https://updates.example.invalid/\(source).json",
                                      updatePublicKey: Data(repeating: 1, count: 32).base64EncodedString())
        try JSONEncoder().encode(manifest).write(to: directory.appendingPathComponent("manifest.json"))
        try Data("function prepareUpload(ctx) { return {}; } function finishUpload(ctx) { return {}; }".utf8)
            .write(to: directory.appendingPathComponent("plugin.js"))
        return try await catalog.install(from: directory, trust: trusted)
    }

    func clean() { try? FileManager.default.removeItem(at: root) }
}
