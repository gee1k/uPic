#if os(macOS)
import AppKit
import Foundation
import StoreKit
import XCTest
import UPicDomain
import UPicPlugins
import UPicUI
@testable import uPic

/// Exercises the real Services delegate and pasteboard in an isolated signed
/// app host. The synthetic plugin rejects before creating any network request.
final class MacServicesHostedTests: XCTestCase {
    @MainActor func testServicesAdmissionStaysBackgroundUnlessInteractionIsRequired() async throws {
        #if !DEBUG
        throw ServiceFixtureFailure("Services acceptance requires the isolated DEBUG app host")
        #else
        let environment = ProcessInfo.processInfo.environment
        guard environment["UPIC_TEST_STORAGE_NAME"] == "uPic-Share-Host",
              environment["UPIC_TEST_DATA_DIR"] == nil,
              let model = AppEnvironment.model,
              model.store.directory.standardizedFileURL == FileManager.default.temporaryDirectory
                .appendingPathComponent("uPic-Share-Host", isDirectory: true).standardizedFileURL,
              model.vault.service.hasPrefix("com.svend.uPic.next.testing.") else {
            throw ServiceFixtureFailure("Refusing Services acceptance outside the isolated share host library")
        }
        model.stopMonitoring()
        await model.prepareAutomaticSync()
        let generation = try await model.store.accountGeneration()
        let baseline = try await model.store.snapshot(expectedGeneration: generation)
        guard baseline.destinations.isEmpty, baseline.jobs.isEmpty, baseline.records.isEmpty else {
            throw ServiceFixtureFailure("Services acceptance requires an empty fixture library; existing data was preserved")
        }
        let storeKit = try await LocalStoreKitFixture()
        // XCTest runs teardown blocks in reverse order. This block drains
        // the global host's StoreKit observer after fixture-job cleanup, even
        // when an assertion or cleanup step fails, then resets the test store.
        addTeardownBlock { @MainActor in
            await model.entitlements.stopObservingTransactions()
            storeKit.reset()
        }
        await model.entitlements.refresh()
        XCTAssertFalse(model.entitlements.canUpload)

        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("UPicServices-\(UUID())")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let input = directory.appendingPathComponent("服务, 100% & #.txt")
        let payload = Data("Public, synthetic Services fixture; never uploaded.\n".utf8)
        try payload.write(to: input)
        let pasteboard = NSPasteboard.withUniqueName()
        defer { pasteboard.releaseGlobally() }
        XCTAssertTrue(pasteboard.writeObjects([input as NSURL]))
        let targetID = UUID()
        let pluginID = "test.upic.services." + UUID().uuidString.lowercased()
        let marker = "SERVICES_ADMISSION_FIXTURE"

        addTeardownBlock { @MainActor in
            model.error = nil; model.showPro = false; model.selectedDestinationID = nil
            let snapshot = try await model.store.snapshot(expectedGeneration: generation)
            let ownedIDs = Set(snapshot.jobs.filter { $0.destination.id == targetID }.map(\.id))
            await model.uploader.stopForExpiration(ids: ownedIDs, expectedGeneration: generation)
            for id in ownedIDs { try await model.uploader.discard(id, expectedGeneration: generation) }
            try await model.store.deleteDestination(id: targetID, expectedGeneration: generation)
            if let package = try? await model.catalog.package(id: pluginID, version: "1.0.0"),
               !package.isBundled,
               package.directory.path.hasPrefix(model.store.directory.appendingPathComponent("Plugins").path + "/") {
                try await model.catalog.setTrusted(package, trusted: false)
                try FileManager.default.removeItem(at: package.directory)
            }
            await model.refresh(includePlugins: true)
            try FileManager.default.removeItem(at: directory)
        }

        // Missing target is actionable immediately and never reads the input.
        model.selectedDestinationID = nil; model.error = nil; model.showPro = false
        let missingWindow = ServiceWindowRequests()
        let missing = MacAppDelegate()
        missing.installMainWindowAction { missingWindow.count += 1 }
        var missingError: NSString = ""
        missing.uploadFiles(pasteboard, userData: nil, error: &missingError)
        XCTAssertTrue(missing.receivedBackgroundUpload)
        XCTAssertFalse((missingError as String).isEmpty)
        XCTAssertEqual(missingWindow.count, 1)
        let afterMissing = try await model.store.snapshot(expectedGeneration: generation)
        XCTAssertTrue(afterMissing.jobs.isEmpty)

        let source = directory.appendingPathComponent("fixture.upicplugin", isDirectory: true)
        try FileManager.default.createDirectory(at: source, withIntermediateDirectories: true)
        let manifest = PluginManifest(id: pluginID, name: "Synthetic Services admission", version: "1.0.0",
            publisher: "Local tests", description: "Rejects before any network request")
        XCTAssertTrue(manifest.allowedHosts.isEmpty)
        XCTAssertTrue(manifest.endpointFields.isEmpty)
        try JSONEncoder().encode(manifest).write(to: source.appendingPathComponent("manifest.json"))
        try Data("function prepareUpload(){throw new Error('\(marker)');} function finishUpload(){throw new Error('UNREACHABLE');}".utf8)
            .write(to: source.appendingPathComponent("plugin.js"))
        let package = try await model.catalog.install(from: source)
        try await model.catalog.setTrusted(package, trusted: true)
        let saved = try await model.store.saveDestination(Destination(id: targetID, name: "Services fixture", pluginID: pluginID),
            intent: .create, expectedGeneration: generation)
        // The fixture installs directly into the catalog, bypassing the plugin manager.
        await model.refresh(includePlugins: true)
        model.selectedDestinationID = saved.id

        // No verified Apple entitlement: show the Pro surface, admit no job.
        model.error = nil; model.showPro = false
        let accessWindow = ServiceWindowRequests()
        let access = MacAppDelegate()
        access.installMainWindowAction { accessWindow.count += 1 }
        var accessError: NSString = ""
        access.uploadFiles(pasteboard, userData: nil, error: &accessError)
        XCTAssertEqual(accessError as String, "")
        try await waitUntil { model.showPro && accessWindow.count == 1 }
        let afterBlocked = try await model.store.snapshot(expectedGeneration: generation)
        XCTAssertTrue(afterBlocked.jobs.isEmpty)

        // Exercise the production purchase path only after the strict local
        // fixture preflight. Apple's query cache may publish after purchase.
        await model.entitlements.startTrial()
        try await waitUntil {
            var verifiedLocalTrial = false
            for await result in Transaction.currentEntitlements {
                if case .verified(let transaction) = result,
                   transaction.productID == LocalStoreKitFixture.trialProductID,
                   transaction.environment == .xcode,
                   transaction.revocationDate == nil {
                    verifiedLocalTrial = true
                }
            }
            guard verifiedLocalTrial else { return false }
            await model.entitlements.refresh()
            return model.entitlements.canUpload
        }
        XCTAssertTrue(model.entitlements.canUpload)
        XCTAssertFalse(model.entitlements.isPro)
        model.error = nil; model.showPro = false

        // A real admission stages the original file and executes only the
        // pre-network rejection fixture. Normal admission never requests a window.
        let admittedWindow = ServiceWindowRequests()
        let admitted = MacAppDelegate()
        admitted.installMainWindowAction { admittedWindow.count += 1 }
        var admittedError: NSString = ""
        admitted.uploadFiles(pasteboard, userData: nil, error: &admittedError)
        XCTAssertEqual(admittedError as String, "")
        try await waitUntil {
            try await model.store.snapshot(expectedGeneration: generation).jobs.first { $0.destination.id == targetID }?.state == .failed
        }
        let final = try await model.store.snapshot(expectedGeneration: generation)
        let job = try XCTUnwrap(final.jobs.first { $0.destination.id == targetID })
        XCTAssertTrue(admitted.receivedBackgroundUpload)
        XCTAssertEqual(admittedWindow.count, 0)
        XCTAssertNil(model.error)
        XCTAssertFalse(model.showPro)
        XCTAssertEqual(job.filename, input.lastPathComponent)
        // prepareUpload throws deliberately; engine-facing errors must retain
        // the classified failure without leaking the plugin's raw exception.
        XCTAssertEqual(job.errorMessage, PluginFailure.executionFailed.localizedDescription)
        XCTAssertFalse(job.errorMessage?.contains(marker) == true)
        XCTAssertEqual(try Data(contentsOf: model.store.stagingDirectory.appendingPathComponent(job.stagedFileName)), payload)
        XCTAssertEqual(try Data(contentsOf: input), payload)
        XCTAssertTrue(final.records.isEmpty)
        #endif
    }

    @MainActor private func waitUntil(_ condition: @MainActor () async throws -> Bool) async throws {
        let deadline = ContinuousClock.now.advanced(by: .seconds(10))
        while !(try await condition()) {
            guard ContinuousClock.now < deadline else { throw ServiceFixtureFailure("Timed out waiting for Services admission") }
            try await Task.sleep(for: .milliseconds(20))
        }
    }
}

@MainActor private final class ServiceWindowRequests { var count = 0 }
private struct ServiceFixtureFailure: LocalizedError {
    let message: String
    init(_ message: String) { self.message = message }
    var errorDescription: String? { message }
}
#endif
