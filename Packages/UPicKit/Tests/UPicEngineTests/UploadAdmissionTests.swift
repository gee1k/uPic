import UPicLocalization
import Foundation
import Testing
import UPicData
import UPicDomain
import UPicEngine
import UPicPlugins

private actor AdmissionRuntime: PluginExecuting {
    private(set) var calls = 0

    func prepare(plugin: PluginPackage, context: PluginContext) async throws -> PreparedUpload {
        calls += 1
        throw UPicError.message("Admission fixture must never execute an upload.")
    }

    func finish(plugin: PluginPackage, context: PluginContext, prepared: PreparedUpload,
                response: PluginResponse) async throws -> UploadResult {
        calls += 1
        throw UPicError.message("Admission fixture must never finish an upload.")
    }
}

private struct AdmissionFixture: Sendable {
    let root: URL
    let store: LibraryStore
    let writer: LibraryStore
    let coordinator: UploadCoordinator
    let runtime: AdmissionRuntime
    let files: [URL]
    let destination: Destination
    let generation: UUID

    static func make() async throws -> AdmissionFixture {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("UPicAdmissionTests-\(UUID())")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        do {
            let store = try LibraryStore(directory: root.appendingPathComponent("library"))
            _ = try await store.activateCloudAccount("synthetic-account-a")
            let generation = try await store.accountGeneration()
            let writer = try LibraryStore(directory: store.directory, allowsCloudSync: false)
            let catalog = try PluginCatalog(rootDirectory: root.appendingPathComponent("plugins"))
            let source = root.appendingPathComponent("plugin-source")
            try FileManager.default.createDirectory(at: source, withIntermediateDirectories: true)
            let manifest = PluginManifest(id: "test.admission", name: "Admission fixture",
                publisher: "Local tests", description: "Synthetic plugin with no network execution")
            try JSONEncoder().encode(manifest).write(to: source.appendingPathComponent("manifest.json"))
            try Data("function prepareUpload() { throw new Error('Not executed'); }\nfunction finishUpload() { throw new Error('Not executed'); }".utf8)
                .write(to: source.appendingPathComponent("plugin.js"))
            let package = try await catalog.install(from: source)
            try await catalog.setTrusted(package, trusted: true)
            let destination = try await store.saveDestination(
                Destination(name: "Captured target", pluginID: manifest.id, configuration: ["marker": "captured"]),
                intent: .create, expectedGeneration: generation)
            let files = [root.appendingPathComponent("first.bin"), root.appendingPathComponent("second.bin")]
            for file in files { try Data([0, 1, 2, 255]).write(to: file) }
            let runtime = AdmissionRuntime()
            let transfer = try NativeTransfer(directory: root.appendingPathComponent("receipts"))
            let coordinator = UploadCoordinator(store: store, catalog: catalog, runtime: runtime, transfer: transfer)
            return Self(root: root, store: store, writer: writer, coordinator: coordinator,
                        runtime: runtime, files: files, destination: destination, generation: generation)
        } catch {
            try? FileManager.default.removeItem(at: root)
            throw error
        }
    }

    func assertNoAdmissionSideEffects() async throws {
        let snapshot = try await store.snapshot()
        #expect(snapshot.jobs.isEmpty && snapshot.records.isEmpty)
        #expect(try FileManager.default.contentsOfDirectory(atPath: store.stagingDirectory.path).isEmpty)
        #expect(await runtime.calls == 0)
        #expect(await coordinator.transfer.activeIDs().isEmpty)
        for file in files { #expect(try Data(contentsOf: file) == Data([0, 1, 2, 255])) }
    }

    func assertCapturedTargetRejected() async throws {
        do {
            _ = try await coordinator.enqueue(files: files, destination: destination, expectedGeneration: generation)
            Issue.record("A changed or deleted target must reject the selection captured before file preparation.")
        } catch let error as UPicError {
            #expect(error.errorDescription == L10n.tr("上传目标已更改，请重新选择后上传。"))
        }
        try await assertNoAdmissionSideEffects()
    }
}

@Suite(.serialized) struct UploadAdmissionTests {
    @Test(arguments: [false, true])
    func targetChangedDuringActualStagingRejectsTheEntireBatch(deleting: Bool) async throws {
        let fixture = try await AdmissionFixture.make()
        defer { try? FileManager.default.removeItem(at: fixture.root) }
        let large = fixture.root.appendingPathComponent("large.bin")
        let size: UInt64 = 512 * 1024 * 1024
        FileManager.default.createFile(atPath: large.path, contents: nil)
        let writer = try FileHandle(forWritingTo: large)
        try writer.truncate(atOffset: size)
        try writer.close()
        let admission = Task {
            try await fixture.coordinator.enqueue(files: [fixture.files[0], large, fixture.files[1]],
                destination: fixture.destination, expectedGeneration: fixture.generation)
        }
        // Observe real output bytes, not an artificial delay or production hook.
        // The small first file has already staged; failure must clean that too.
        var sawPartialCopy = false
        let deadline = ContinuousClock.now.advanced(by: .seconds(8))
        while ContinuousClock.now < deadline {
            let outputs = (try? FileManager.default.contentsOfDirectory(at: fixture.store.stagingDirectory,
                includingPropertiesForKeys: [.fileSizeKey])) ?? []
            sawPartialCopy = outputs.contains { output in
                guard let count = try? output.resourceValues(forKeys: [.fileSizeKey]).fileSize else { return false }
                return count >= 1024 * 1024 && UInt64(count) < size
            }
            if sawPartialCopy { break }
            try await Task.sleep(for: .milliseconds(1))
        }
        guard sawPartialCopy else {
            admission.cancel(); _ = try? await admission.value
            Issue.record("The target must change during an observed partial file copy.")
            return
        }
        if deleting {
            try await fixture.writer.deleteDestination(id: fixture.destination.id, expectedGeneration: fixture.generation)
        } else {
            var edit = fixture.destination
            edit.configuration["marker"] = "updated during staging"
            _ = try await fixture.writer.saveDestination(edit, intent: .update(expectedRevision: edit.revision),
                                                         expectedGeneration: fixture.generation)
        }
        do {
            _ = try await admission.value
            Issue.record("A changed target must reject admission after file staging.")
        } catch let error as UPicError {
            #expect(error.errorDescription == L10n.tr("上传目标已更改，请重新选择后上传。"))
        }
        try await fixture.assertNoAdmissionSideEffects()
        #expect(try large.resourceValues(forKeys: [.fileSizeKey]).fileSize == Int(size))
    }

    @Test func staleExpirationDoesNotCancelOrPoisonANewAccountWithTheSameJobID() async throws {
        let fixture = try await AdmissionFixture.make()
        defer { try? FileManager.default.removeItem(at: fixture.root) }
        let id = UUID()
        let staged = try UploadFiles.stage(fixture.files[0], directory: fixture.store.stagingDirectory,
                                          id: id, options: .init())
        let old = UploadJob(id: id, destination: fixture.destination, pluginVersion: "1.0.0",
                            filename: "old.bin", stagedFileName: staged.lastPathComponent, objectKey: "old")
        try await fixture.store.saveJob(old, expectedGeneration: fixture.generation)
        _ = try await fixture.writer.activateCloudAccount("synthetic-account-b")
        let generation = try await fixture.store.accountGeneration()
        var current = old
        current.filename = "new.bin"; current.objectKey = "new"
        try await fixture.store.saveJob(current, expectedGeneration: generation)

        await fixture.coordinator.stopForExpiration(ids: [id], expectedGeneration: fixture.generation)
        #expect(try await fixture.store.snapshot(expectedGeneration: generation).jobs == [current])
        await fixture.coordinator.runPending()
        // The no-network runtime throws by design. Reaching it proves the old
        // cancellation did not leave an in-memory veto on the repeated UUID.
        #expect(await fixture.runtime.calls == 1)
        #expect(try await fixture.store.snapshot(expectedGeneration: generation).jobs.first?.state == .failed)
        _ = try await fixture.writer.activateCloudAccount("synthetic-account-a")
        #expect(try await fixture.store.snapshot().jobs == [old])
    }

    @Test func targetEditedWhileFilesArePreparedRejectsTheCapturedRevisionWithoutStaging() async throws {
        let fixture = try await AdmissionFixture.make()
        defer { try? FileManager.default.removeItem(at: fixture.root) }
        // The picker captured destination/generation before preparing its files.
        // Another store saves before the prepared files reach enqueue.
        var edit = fixture.destination
        edit.name = "Updated target"
        edit.configuration["marker"] = "updated"
        let updated = try await fixture.writer.saveDestination(edit,
            intent: .update(expectedRevision: fixture.destination.revision), expectedGeneration: fixture.generation)
        #expect(updated.revision != fixture.destination.revision)
        try await fixture.assertCapturedTargetRejected()
        #expect(try await fixture.store.snapshot().destinations == [updated])
    }

    @Test func targetDeletedWhileFilesArePreparedRejectsTheCapturedSelectionWithoutStaging() async throws {
        let fixture = try await AdmissionFixture.make()
        defer { try? FileManager.default.removeItem(at: fixture.root) }
        try await fixture.writer.deleteDestination(id: fixture.destination.id, expectedGeneration: fixture.generation)
        try await fixture.assertCapturedTargetRejected()
        #expect(try await fixture.store.snapshot().destinations.isEmpty)
    }

    @Test func accountChangedWhileFilesArePreparedRejectsTheCapturedGenerationWithoutStaging() async throws {
        let fixture = try await AdmissionFixture.make()
        defer { try? FileManager.default.removeItem(at: fixture.root) }
        _ = try await fixture.writer.activateCloudAccount("synthetic-account-b")
        #expect(try await fixture.store.accountGeneration() != fixture.generation)
        await #expect(throws: LibraryError.accountChanged) {
            try await fixture.coordinator.enqueue(files: fixture.files, destination: fixture.destination,
                                                  expectedGeneration: fixture.generation)
        }
        try await fixture.assertNoAdmissionSideEffects()
        _ = try await fixture.writer.activateCloudAccount("synthetic-account-a")
        #expect(try await fixture.store.snapshot().destinations == [fixture.destination])
        try await fixture.assertNoAdmissionSideEffects()
    }
}
