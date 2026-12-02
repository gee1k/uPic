import Foundation
import Testing
import UPicDomain
@testable import UPicUI

struct UploadCompletionTrackerTests {
    @Test func openingHistoryDoesNotReplayOldSuccessOrFailure() {
        var tracker = UploadCompletionTracker()
        let generation = UUID()
        let history = [job(state: .succeeded), job(state: .failed)]
        #expect(tracker.observe(jobs: history, generation: generation).isEmpty)
        #expect(tracker.observe(jobs: history + [job(state: .succeeded)], generation: generation).isEmpty)
    }

    @Test func batchWaitsForEveryFileThenDeliversOnce() {
        var tracker = UploadCompletionTracker()
        let generation = UUID(), batch = UUID()
        var first = job(batch: batch, state: .uploading)
        var second = job(batch: batch, state: .queued)
        #expect(tracker.observe(jobs: [second, first], generation: generation).isEmpty)
        first.state = .succeeded
        #expect(tracker.observe(jobs: [second, first], generation: generation).isEmpty)
        second.state = .failed
        let result = tracker.observe(jobs: [second, first], generation: generation)
        #expect(result.count == 1)
        #expect(result.first?.succeeded == 1)
        #expect(result.first?.failed == 1)
        #expect(tracker.observe(jobs: [first, second], generation: generation).isEmpty)
    }

    @Test func admissionIncludesUploadThatFinishesBeforeFirstSnapshot() {
        var tracker = UploadCompletionTracker()
        let generation = UUID()
        let uploaded = job(state: .succeeded)
        tracker.admit([uploaded.id], generation: generation)
        #expect(tracker.observe(jobs: [uploaded], generation: generation).first?.jobs.map(\.id) == [uploaded.id])
        #expect(tracker.observe(jobs: [uploaded], generation: generation).isEmpty)
    }

    @Test func cancelledBatchIsSilentAndUncertainResultIsNotSuccess() {
        var tracker = UploadCompletionTracker()
        let generation = UUID()
        var cancelled = job(state: .queued)
        var uncertain = job(state: .uploading)
        _ = tracker.observe(jobs: [cancelled, uncertain], generation: generation)
        cancelled.state = .cancelled; uncertain.state = .uncertain
        let result = tracker.observe(jobs: [cancelled, uncertain], generation: generation)
        #expect(result.count == 1)
        #expect(result.first?.uncertain == 1)
        #expect(result.first?.succeeded == 0)
    }

    @Test func retryStartsNewAttemptWithoutRepeatingAlreadyCompletedSiblings() {
        var tracker = UploadCompletionTracker()
        let generation = UUID(), batch = UUID()
        var retried = job(batch: batch, state: .queued)
        var sibling = job(batch: batch, state: .queued)
        _ = tracker.observe(jobs: [retried, sibling], generation: generation)
        retried.state = .failed; sibling.state = .succeeded
        #expect(tracker.observe(jobs: [retried, sibling], generation: generation).count == 1)
        retried.attemptID = UUID(); retried.state = .succeeded
        tracker.admit([retried.id], generation: generation)
        let result = tracker.observe(jobs: [retried, sibling], generation: generation)
        #expect(result.count == 1)
        #expect(result.first?.jobs.map(\.id) == [retried.id])
        #expect(result.first?.succeeded == 1)
    }

    @Test func accountChangeDiscardsOldPendingCompletionAndAdmissions() {
        var tracker = UploadCompletionTracker()
        let generation = UUID()
        var pending = job(state: .uploading)
        _ = tracker.observe(jobs: [pending], generation: generation)
        tracker.admit([pending.id], generation: generation)
        pending.state = .succeeded
        #expect(tracker.observe(jobs: [pending], generation: UUID()).isEmpty)
        #expect(tracker.observe(jobs: [pending], generation: nil).isEmpty)
    }

    private func job(batch: UUID = UUID(), state: UploadState) -> UploadJob {
        UploadJob(batchID: batch, destination: Destination(name: "Fixture", pluginID: "test.notification"),
                  pluginVersion: "1.0.0", filename: "fixture.txt", stagedFileName: "fixture.txt",
                  objectKey: "fixture.txt", state: state)
    }
}
