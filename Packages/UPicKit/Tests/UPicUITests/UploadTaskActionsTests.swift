import Foundation
import XCTest
import UPicDomain
import UPicEngine
import UPicData
import UPicLocalization
import UniformTypeIdentifiers
@testable import UPicUI

final class UploadTaskActionsTests: XCTestCase {
    func testWelcomeSubtitleUsesExplicitSingularAndPluralForms() {
        func subtitle(_ targets: Int, _ history: Int) -> String {
            UploadView.welcomeLegacySubtitle(for: LegacyOnDeviceSummary(
                importableDestinationCount: targets, unsupportedHostCount: 0, historyCount: history))
        }
        for (targets, history, english) in [
            (1, 0, "Found 1 importable destination"), (2, 0, "Found 2 importable destinations"),
            (0, 1, "Found 1 legacy history item"), (0, 3, "Found 3 legacy history items"),
            (1, 1, "Found 1 upload destination and 1 history record"),
            (1, 2, "Found 1 upload destination and 2 history records"),
            (2, 1, "Found 2 upload destinations and 1 history record"),
            (2, 3, "Found 2 upload destinations and 3 history records")
        ] {
            let text = subtitle(targets, history)
            if L10n.language == "en" { XCTAssertEqual(text, english) }
            if targets > 0 { XCTAssertTrue(text.contains(String(targets))) }
            if history > 0 { XCTAssertTrue(text.contains(String(history))) }
            XCTAssertFalse(text.contains("(s)"))
        }
    }

    func testFooterCountsAllTerminalStatesAndDoesNotReportZeroSuccesses() {
        let destination = Destination(name: "Target", pluginID: "synthetic.plugin")
        func summary(_ states: [UploadState]) -> UploadQueueSummary {
            UploadQueueSummary(jobs: states.map {
                UploadJob(destination: destination, pluginVersion: "1", filename: "a", stagedFileName: "a", objectKey: "a", state: $0)
            })
        }
        let mixed = summary([.succeeded, .failed, .failed, .cancelled, .uncertain])
        XCTAssertTrue(mixed.needsAttention)
        XCTAssertTrue(mixed.text.contains(UploadState.failed.label + " 2"))
        XCTAssertTrue(mixed.text.contains(UploadState.succeeded.label + " 1"))
        for state in [UploadState.cancelled, .uncertain, .failed] {
            let single = summary([state])
            XCTAssertTrue(single.needsAttention)
            XCTAssertEqual(single.text, state.label + " 1")
        }
        XCTAssertFalse(summary([.succeeded]).needsAttention)
    }

    #if os(macOS)
    @MainActor func testFinderDropResolvesOnlyLocalURLs() async throws {
        let file = URL(fileURLWithPath: "/tmp/upload-test.upicplugin")
        let source = NSItemProvider(item: file as NSURL, typeIdentifier: UTType.fileURL.identifier)
        let dropped = try await UploadView.droppedFileURL(source)
        XCTAssertEqual(file, dropped)
        XCTAssertTrue(AppModel.isPluginPackageFileURL(dropped))
        let invalid = NSItemProvider(item: URL(string: "https://example.invalid")! as NSURL, typeIdentifier: UTType.fileURL.identifier)
        do {
            _ = try await UploadView.droppedFileURL(invalid)
            XCTFail("Remote URLs cannot be Finder files")
        } catch { XCTAssertTrue(error is CocoaError) }
    }
    #endif

    @MainActor func testUnfinishedCleanupPreservesRunningAndSuccessfulJobsIncludingNewAttempts() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("UPicTaskActions-\(UUID())")
        defer { try? FileManager.default.removeItem(at: directory) }
        let model = try AppModel(directory: directory, checkpoints: MemoryUploadCheckpointStore())
        let generation = try await model.store.accountGeneration()
        let destination = Destination(name: "Synthetic target", pluginID: "synthetic.plugin")
        let jobs = [UploadState.succeeded, .failed, .uncertain, .cancelled, .queued, .failed].map { state in
            UploadJob(destination: destination, pluginVersion: "1.0.0", filename: "fixture.txt",
                stagedFileName: UUID().uuidString, objectKey: UUID().uuidString, state: state)
        }
        try await model.store.saveJobs(jobs, expectedGeneration: generation)
        await model.refresh()
        var retry = try XCTUnwrap(jobs.last)
        retry.attemptID = UUID()
        retry.state = .succeeded
        try await model.store.saveJob(retry, expectedGeneration: generation)
        await model.clearUnfinishedUploads()
        let after = try await model.store.snapshot()
        XCTAssertEqual(Set(after.jobs.map(\.id)), Set([jobs[0].id, jobs[4].id, retry.id]))
        XCTAssertNotNil(model.error)
    }

    @MainActor func testCompletedCleanupKeepsFailuresUncertainTasksAndHistory() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("UPicTaskActions-\(UUID())")
        defer { try? FileManager.default.removeItem(at: directory) }
        let model = try AppModel(directory: directory, checkpoints: MemoryUploadCheckpointStore())
        let generation = try await model.store.accountGeneration()
        let destination = Destination(name: "Synthetic target", pluginID: "synthetic.plugin")
        let record = UploadRecord(destinationID: destination.id, destinationName: destination.name,
            pluginID: destination.pluginID, filename: "fixture.txt", mimeType: "text/plain", byteCount: 4,
            url: "https://example.invalid/fixture.txt")
        try await model.store.saveRecord(record, expectedGeneration: generation)
        let jobs = [UploadState.succeeded, .failed, .uncertain, .cancelled, .queued].map { state in
            UploadJob(destination: destination, pluginVersion: "1.0.0", filename: "fixture.txt",
                stagedFileName: UUID().uuidString, objectKey: UUID().uuidString, state: state)
        }
        try await model.store.saveJobs(jobs, expectedGeneration: generation)
        await model.refresh()
        let before = try await model.store.snapshot()
        await model.clearCompletedUploads()
        let after = try await model.store.snapshot()
        XCTAssertEqual(Set(after.jobs.map(\.id)), Set(jobs.filter { $0.state != .succeeded }.map(\.id)))
        XCTAssertEqual(after.records, before.records)
        XCTAssertNil(model.error)
    }

    @MainActor func testCancelAllOnlyCancelsCapturedActiveTasks() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("UPicTaskActions-\(UUID())")
        defer { try? FileManager.default.removeItem(at: directory) }
        let model = try AppModel(directory: directory, checkpoints: MemoryUploadCheckpointStore())
        let generation = try await model.store.accountGeneration()
        let destination = Destination(name: "Synthetic target", pluginID: "synthetic.plugin")
        let jobs = [UploadState.queued, .uploading, .succeeded, .failed, .uncertain].map { state in
            UploadJob(destination: destination, pluginVersion: "1.0.0", filename: "fixture.txt",
                stagedFileName: UUID().uuidString, objectKey: UUID().uuidString, state: state)
        }
        try await model.store.saveJobs(jobs, expectedGeneration: generation)
        await model.refresh()
        await model.cancelActiveUploads()
        let after = try await model.store.snapshot()
        for original in jobs {
            XCTAssertEqual(after.jobs.first(where: { $0.id == original.id })?.state,
                original.state.isTerminal ? original.state : .cancelled)
        }
        XCTAssertEqual(after.jobs.count, jobs.count)
        XCTAssertNil(model.error)
    }
}
