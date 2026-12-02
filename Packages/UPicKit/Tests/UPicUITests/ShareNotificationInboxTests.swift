import Foundation
import Testing
import UPicDomain
@testable import UPicUI

struct ShareNotificationInboxTests {
    @Test func persistedAdmissionSurvivesColdLaunchAndDoesNotReplayHistory() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let inbox = ShareNotificationInbox(directory: directory)
        let generation = UUID()
        let uploaded = job(), oldHistory = job()
        let receipt = ShareNotificationReceipt(generation: generation, jobIDs: [uploaded.id])
        // The extension writes before refresh; by host launch both jobs are done.
        try inbox.write(receipt)
        var tracker = UploadCompletionTracker()
        for pending in try inbox.pending() where pending.generation == generation {
            tracker.admit(pending.jobIDs, generation: generation)
        }
        let completion = try #require(tracker.observe(jobs: [oldHistory, uploaded], generation: generation).first)
        #expect(completion.jobs.map(\.id) == [uploaded.id])
        #expect(tracker.observe(jobs: [oldHistory, uploaded], generation: generation).isEmpty)

        // A crash before receipt removal repeats the same system identifier.
        var relaunched = UploadCompletionTracker()
        relaunched.admit(receipt.jobIDs, generation: generation)
        let replay = try #require(relaunched.observe(jobs: [uploaded], generation: generation).first)
        #expect(replay.notificationIdentifier == completion.notificationIdentifier)
        try inbox.remove(receipt.id)
        var afterSubmission = UploadCompletionTracker()
        #expect(try inbox.pending().isEmpty)
        #expect(afterSubmission.observe(jobs: [uploaded], generation: generation).isEmpty)
    }

    @Test func admissionBeforeSnapshotWaitsForCompleteBatchAndGenerationMatches() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let inbox = ShareNotificationInbox(directory: directory)
        let generation = UUID(), batch = UUID()
        var first = job(batch: batch), second = job(batch: batch)
        first.state = .uploading
        second.state = .queued
        let receipt = ShareNotificationReceipt(generation: generation, jobIDs: [first.id, second.id])
        try inbox.write(receipt)
        try inbox.write(.init(generation: UUID(), jobIDs: [UUID()]))
        var tracker = UploadCompletionTracker()
        for pending in try inbox.pending() where pending.generation == generation {
            tracker.admit(pending.jobIDs, generation: generation)
        }
        #expect(tracker.observe(jobs: [], generation: generation).isEmpty)
        first.state = .succeeded
        #expect(tracker.observe(jobs: [first, second], generation: generation).isEmpty)
        second.state = .failed
        let completion = try #require(tracker.observe(jobs: [first, second], generation: generation).first)
        #expect(completion.succeeded == 1)
        #expect(completion.failed == 1)
        tracker.retryDelivery(of: completion)
        #expect(tracker.observe(jobs: [first, second], generation: generation).first?.notificationIdentifier == completion.notificationIdentifier)
        second.attemptID = UUID()
        tracker.admit([second.id], generation: generation)
        let retry = try #require(tracker.observe(jobs: [first, second], generation: generation).first)
        #expect(retry.notificationIdentifier != completion.notificationIdentifier)
    }

    @Test func independentReceiptsCannotOverwriteEachOtherAndInvalidInputsAreIgnored() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let inbox = ShareNotificationInbox(directory: directory)
        let a = ShareNotificationReceipt(generation: UUID(), jobIDs: [UUID()])
        let b = ShareNotificationReceipt(generation: UUID(), jobIDs: [UUID()])
        try inbox.write(a); try inbox.write(b)
        try Data("not JSON".utf8).write(to: directory.appendingPathComponent(UUID().uuidString + ".json"))
        try FileManager.default.createSymbolicLink(at: directory.appendingPathComponent(UUID().uuidString + ".json"),
                                                  withDestinationURL: directory.appendingPathComponent(a.id.uuidString + ".json"))
        #expect(Set(try inbox.pending().map(\.id)) == [a.id, b.id])
        try inbox.remove(a.id)
        #expect(try inbox.pending().map(\.id) == [b.id])
        #expect(throws: (any Error).self) { try inbox.write(.init(generation: UUID(), jobIDs: [])) }
    }

    @Test func wakeURLContainsOnlyBoundedReceiptIdentity() throws {
        let id = UUID()
        #expect(ShareNotificationInbox.receiptID(from: ShareNotificationInbox.wakeURL(for: id)) == id)
        for raw in ["upic://upload-notification?receipt=bad", "upic://upload-notification?receipt=\(id)&path=/tmp/file",
                    "upic://user@upload-notification?receipt=\(id)", "upic://upload-notification:12?receipt=\(id)",
                    "upic://upload-notification?receipt=\(id)#fragment"] {
            #expect(ShareNotificationInbox.receiptID(from: try #require(URL(string: raw))) == nil)
        }
    }

    private func job(batch: UUID = UUID()) -> UploadJob {
        UploadJob(batchID: batch, destination: Destination(name: "Fixture", pluginID: "test.notification"),
                  pluginVersion: "1.0.0", filename: "fixture.txt", stagedFileName: "fixture.txt",
                  objectKey: "fixture.txt", state: .succeeded)
    }
}
