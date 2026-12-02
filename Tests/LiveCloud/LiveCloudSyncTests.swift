import XCTest
import UPicUI
import UPicData
import UPicDomain
import UPicEngine
import UPicPlugins

/// Opt-in tests use normal SwiftData saves and Apple's automatic mirroring only.
/// Secrets are compared as booleans, never included in assertion values or logs.
final class LiveCloudSyncTests: XCTestCase {
    // Supply one new shared ID for every complete cycle: deletion is permanent.
    private var probeID: UUID {
        UUID(uuidString: ProcessInfo.processInfo.environment["UPIC_LIVE_PROBE_ID"] ?? "663B7C37-3548-4E88-B9D9-0C938CE18E34")!
    }
    private let probeConfiguration = ["endpoint": "https://native-sync.invalid/bucket", "region": "auto",
        "publicBaseURL": "https://native-sync.invalid", "accessKey": "synthetic-native-access", "secretKey": "synthetic-native-secret"]
    private var editedConfiguration: [String: String] {
        var value = probeConfiguration
        value["accessKey"] = "synthetic-edited-access"
        value["secretKey"] = "synthetic-edited-secret"
        return value
    }
    private let thumbnail = Data(base64Encoded: "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mP8/x8AAwMCAO+jRZkAAAAASUVORK5CYII=")!
    private var receiverDirectory: URL {
        FileManager.default.temporaryDirectory.appendingPathComponent("uPic-Native-Receive-\(probeID)")
    }
    private func receiver() throws -> LibraryStore {
        try LibraryStore(directory: receiverDirectory, cloudContainerIdentifier: "iCloud.com.svend.uPic.ios")
    }
    private func requireOptIn() throws {
        guard ProcessInfo.processInfo.environment["UPIC_LIVE_ICLOUD_TEST"] == "1" else { throw XCTSkip("Explicit live-account verification only.") }
    }
    @MainActor private func waitUntil(_ message: String, _ condition: () async throws -> Bool) async throws {
        for _ in 0..<180 {
            if try await condition() { return }
            try await Task.sleep(for: .seconds(1))
        }
        XCTFail(message)
    }
    @MainActor private func awaitExport(_ store: LibraryStore, after started: Date) async throws {
        try await waitUntil("The system must complete an export of the saved native library.") {
            (await store.syncStatus().lastExport ?? .distantPast) >= started
        }
    }

    @MainActor func testSourceMigrationAndAutomaticExport() async throws {
        try requireOptIn()
        let model = try AppModel()
        let vault = CredentialVault(accessGroup: Bundle.main.object(forInfoDictionaryKey: "UPicKeychainGroup") as? String)
        let legacy = try XCTUnwrap(LegacyLibraryReader.read(directory: model.store.directory, vault: vault))
        XCTAssertTrue(legacy.missingCredentialDestinationIDs.isEmpty)
        let saved = try await model.store.snapshot()
        for old in legacy.snapshot.destinations where old.deletedAt == nil {
            let current = try XCTUnwrap(saved.destinations.first { $0.id == old.id })
            XCTAssertTrue(current.configuration == old.configuration, "Migration must preserve every field, including credentials.")
            XCTAssertTrue(current.name == old.name)
        }
        XCTAssertTrue(Set(legacy.snapshot.records.filter { $0.deletedAt == nil }.map(\.id)).isSubset(of: Set(saved.records.map(\.id))))
        let probe = Destination(id: probeID, name: "uPic 自动同步验证", pluginID: "app.upic.s3", configuration: probeConfiguration)
        try await model.store.saveDestination(probe)
        let thumbnailName = try await model.store.writeThumbnail(thumbnail, for: probeID)
        try await model.store.saveRecord(UploadRecord(id: probeID, destinationID: probeID,
            destinationName: probe.name, pluginID: probe.pluginID, filename: "native-sync-probe.png",
            mimeType: "image/png", byteCount: Int64(thumbnail.count), url: "https://native-sync.invalid/probe.png",
            thumbnailName: thumbnailName))
        let started = Date()
        try await model.store.prepareAutomaticSync()
        try await awaitExport(model.store, after: started)
        print("Native source migration preserved complete configurations and history; system export observed.")
    }

    @MainActor func testFreshReceiverAutomaticallyImportsCompleteConfiguration() async throws {
        try requireOptIn()
        // No legacy database, credential vault or received state is available here.
        XCTAssertFalse(FileManager.default.fileExists(atPath: receiverDirectory.path), "Use a new probe ID for a new verification cycle.")
        let store = try receiver()
        let initial = try await store.snapshot()
        XCTAssertTrue(initial.destinations.isEmpty)
        try await store.prepareAutomaticSync()
        try await waitUntil("A fresh store must automatically receive the complete test configuration.") {
            let destinations = try await store.snapshot().destinations
            return destinations.contains { $0.id == self.probeID && $0.configuration == self.probeConfiguration }
                && destinations.contains { $0.id != self.probeID && !($0.configuration["secretKey"] ?? "").isEmpty }
        }
        try await waitUntil("History and thumbnail bytes must arrive through the framework mirror.") {
            guard let record = try await store.snapshot().records.first(where: { $0.id == self.probeID }) else { return false }
            let generation = try await store.accountGeneration()
            return try await store.thumbnailData(for: record, expectedGeneration: generation) == self.thumbnail
        }
        let snapshot = try await store.snapshot()
        XCTAssertGreaterThan(snapshot.records.count, 1, "Both migrated and new history must arrive.")
        XCTAssertTrue(snapshot.jobs.isEmpty, "Upload jobs are local and must not arrive from another device.")
        print("Fresh native receiver imported complete configurations, credentials, history and thumbnail bytes; no legacy source or Keychain used.")
        // Preserve this sandbox-local store for diagnosis. Never erase its CloudKit zone.
    }

    @MainActor func testEditReceivedConfigurationAfterRestart() async throws {
        try requireOptIn()
        let store = try receiver()
        let saved = try await store.snapshot()
        var probe = try XCTUnwrap(saved.destinations.first { $0.id == probeID })
        XCTAssertTrue(probe.configuration == probeConfiguration, "The complete received value must survive process restart.")
        try await store.prepareAutomaticSync()
        probe.name = "uPic 手机编辑验证"
        probe.configuration = editedConfiguration
        let started = Date()
        try await store.saveDestination(probe)
        try await awaitExport(store, after: started)
    }

    @MainActor func testUploadWithReceivedR2Credentials() async throws {
        try requireOptIn()
        let store = try receiver()
        let snapshot = try await store.snapshot()
        let destination = try XCTUnwrap(snapshot.destinations.first {
            $0.id != probeID && $0.pluginID == "app.upic.s3" && ($0.configuration["endpoint"] ?? "").contains("r2.cloudflarestorage.com")
        })
        // Plugin resources come from the app. The uploader uses only the fresh
        // received store and its complete configuration, without a credential vault.
        let catalog = try AppModel().catalog
        let transfer = try NativeTransfer(directory: receiverDirectory.appendingPathComponent("UploadVerification"))
        let uploader = UploadCoordinator(store: store, catalog: catalog,
            runtime: QuickJSPluginRuntime(catalog: catalog), transfer: transfer)
        let file = receiverDirectory.appendingPathComponent("upic-native-sync-verification.png")
        try thumbnail.write(to: file)
        let ids = try await uploader.enqueue(files: [file], destination: destination)
        let id = try XCTUnwrap(ids.first)
        try await waitUntil("The received R2 credentials must complete a real upload.") {
            try await store.snapshot().jobs.contains { $0.id == id && $0.state.isTerminal }
        }
        let result = try await store.snapshot()
        XCTAssertTrue(result.jobs.contains { $0.id == id && $0.state == .succeeded }, "R2 must accept the request signed with received credentials.")
        XCTAssertTrue(result.records.contains { $0.id == id })
        print("A fresh receiver successfully used cloud-delivered credentials for one small R2 PNG upload.")
    }

    @MainActor func testSourceAutomaticallyReceivesPhoneEdit() async throws {
        try requireOptIn()
        let store = try AppModel().store
        try await store.prepareAutomaticSync()
        try await awaitEditedProbe(store)
    }

    @MainActor func testOtherReceiverAutomaticallyReceivesPhoneEdit() async throws {
        try requireOptIn()
        let store = try receiver()
        try await store.prepareAutomaticSync()
        try await awaitEditedProbe(store)
    }

    @MainActor private func awaitEditedProbe(_ store: LibraryStore) async throws {
        try await waitUntil("This device must receive the phone's complete edit automatically.") {
            try await store.snapshot().destinations.contains {
                $0.id == self.probeID && $0.configuration == self.editedConfiguration && $0.name == "uPic 手机编辑验证"
            }
        }
    }

    @MainActor func testRemoveVerificationTarget() async throws {
        try requireOptIn()
        let model = try AppModel()
        try await model.store.prepareAutomaticSync()
        let started = Date()
        try await model.store.deleteDestination(id: probeID)
        try await model.store.deleteRecord(id: probeID)
        try await awaitExport(model.store, after: started)
        let final = try await model.store.snapshot()
        XCTAssertFalse(final.destinations.contains { $0.id == self.probeID })
        XCTAssertFalse(final.records.contains { $0.id == self.probeID })
    }

    @MainActor func testReceiverRetainsEditAndAutomaticallyReceivesDeletion() async throws {
        try requireOptIn()
        let store = try receiver()
        let initial = try await store.snapshot()
        XCTAssertTrue(initial.destinations.contains { $0.id == probeID && $0.configuration == editedConfiguration },
                      "The full edited configuration must remain after another process restart.")
        try await store.prepareAutomaticSync()
        try await waitUntil("Deletion must reach this phone and remove the probe history.") {
            let value = try await store.snapshot()
            return !value.destinations.contains { $0.id == self.probeID } && !value.records.contains { $0.id == self.probeID }
        }
    }

    @MainActor func testNormalLibraryReceivesCompleteR2AndVerifiedUploadHistory() async throws {
        try requireOptIn()
        let store = try AppModel().store
        try await store.prepareAutomaticSync()
        try await waitUntil("The normal app library must contain usable R2 configuration and the phone's verified upload.") {
            let value = try await store.snapshot()
            return value.destinations.contains {
                $0.pluginID == "app.upic.s3" && !($0.configuration["accessKey"] ?? "").isEmpty
                    && !($0.configuration["secretKey"] ?? "").isEmpty
            } && value.records.contains { $0.filename == "upic-native-sync-verification.png" }
                && !value.destinations.contains { $0.id == self.probeID }
                && !value.records.contains { $0.id == self.probeID }
        }
        print("The normal library contains complete R2 credentials and real phone upload history; synthetic probes are gone.")
    }
}
