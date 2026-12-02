import Foundation
import XCTest
import UPicDomain
import UPicEngine
@testable import UPicUI

final class UploadTaskActionsTests: XCTestCase {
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
