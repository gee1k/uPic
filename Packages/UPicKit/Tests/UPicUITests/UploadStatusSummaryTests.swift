import UPicLocalization
import Foundation
import Testing
import UPicDomain
@testable import UPicUI

struct UploadStatusSummaryTests {
    private let generation = UUID()
    private let time = Date(timeIntervalSince1970: 100)

    @Test func openingLibraryDoesNotReplayOldFeedback() {
        var tracker = UploadStatusTracker()
        let result = tracker.observe(jobs: [job(.failed), job(.succeeded)], generation: generation, now: time)
        #expect(result.phase == .idle)
    }

    @Test func progressIncludesCompletedSiblingsButNotUnrelatedHistory() {
        var tracker = UploadStatusTracker()
        let batch = UUID()
        let result = tracker.observe(jobs: [job(.succeeded, batch: batch), job(.uploading, progress: 0.5, batch: batch),
                                           job(.failed)], generation: generation, now: time)
        #expect(result.total == 2)
        #expect(result.active == 1)
        #expect(result.percentage == 75)
        #expect(result.title == L10n.tr("正在上传 \(1) 个文件") + " · 75%")
    }

    @Test func preparationAndFinalizationDoNotInventCompletedTransfers() {
        var tracker = UploadStatusTracker()
        var upload = job(.preparing)
        let preparing = tracker.observe(jobs: [upload], generation: generation, now: time)
        #expect(preparing.phase == .preparing)
        #expect(preparing.progress == nil)
        upload.state = .finishing; upload.progress = 1
        let finishing = tracker.observe(jobs: [upload], generation: generation, now: time)
        #expect(finishing.phase == .finishing)
        #expect(finishing.percentage == 99)
        #expect(finishing.isActive)
    }

    @Test func completionExpiresWithoutErasingJobs() {
        var tracker = UploadStatusTracker()
        var upload = job(.uploading)
        _ = tracker.observe(jobs: [upload], generation: generation, now: time)
        upload.state = .succeeded
        let complete = tracker.observe(jobs: [upload], generation: generation, now: time.addingTimeInterval(1))
        #expect(complete.phase == .succeeded)
        #expect(complete.title == L10n.tr("已上传 \(1) 个文件"))
        #expect(tracker.observe(jobs: [upload], generation: generation, now: time.addingTimeInterval(6)).phase == .succeeded)
        #expect(tracker.observe(jobs: [upload], generation: generation, now: time.addingTimeInterval(7)).phase == .idle)
        #expect(tracker.observe(jobs: [upload], generation: generation, now: time.addingTimeInterval(8)).phase == .idle)
    }

    @Test func fastFailureBetweenSnapshotsStillProducesFeedback() {
        var tracker = UploadStatusTracker()
        _ = tracker.observe(jobs: [], generation: generation, now: time)
        #expect(tracker.observe(jobs: [job(.failed)], generation: generation, now: time).phase == .failed)
    }

    @Test func retryAndNewBatchReplaceOldOutcome() {
        var tracker = UploadStatusTracker()
        _ = tracker.observe(jobs: [], generation: generation, now: time)
        var failed = job(.failed)
        _ = tracker.observe(jobs: [failed], generation: generation, now: time)
        failed.attemptID = UUID(); failed.state = .uploading; failed.progress = 0.2
        #expect(tracker.observe(jobs: [failed], generation: generation, now: time).percentage == 20)
        failed.state = .succeeded
        _ = tracker.observe(jobs: [failed], generation: generation, now: time)
        let fresh = tracker.observe(jobs: [failed, job(.uploading, progress: 0.1)], generation: generation, now: time)
        #expect(fresh.total == 1)
        #expect(fresh.percentage == 10)
    }

    @Test func accountSwitchClearsPreviousActiveAndTerminalFeedback() {
        var tracker = UploadStatusTracker()
        _ = tracker.observe(jobs: [job(.uploading)], generation: generation, now: time)
        #expect(tracker.observe(jobs: [job(.failed)], generation: UUID(), now: time).phase == .idle)
        #expect(tracker.observe(jobs: [], generation: nil, now: time).phase == .idle)
    }

    @Test func invalidTransferFractionsAreBoundedAndNeverShowPremature100Percent() {
        for progress in [Double.nan, .infinity, -1, 1, 2] {
            var tracker = UploadStatusTracker()
            let result = tracker.observe(jobs: [job(.uploading, progress: progress)], generation: generation, now: time)
            #expect(result.progress?.isFinite == true)
            #expect((result.percentage ?? -1) >= 0)
            #expect((result.percentage ?? 100) < 100)
        }
    }

    @Test func mixedAndUncertainResultsAreNotReportedAsSuccess() {
        var tracker = UploadStatusTracker()
        _ = tracker.observe(jobs: [], generation: generation, now: time)
        let batch = UUID()
        let result = tracker.observe(jobs: [job(.succeeded, batch: batch), job(.failed, batch: batch)], generation: generation, now: time)
        #expect(result.phase == .failed)
        #expect(result.title == L10n.tr("\(1) 个已上传，\(1) 个失败"))
        var uncertainTracker = UploadStatusTracker()
        _ = uncertainTracker.observe(jobs: [], generation: generation, now: time)
        #expect(uncertainTracker.observe(jobs: [job(.uncertain)], generation: generation, now: time).phase == .uncertain)
    }

    private func job(_ state: UploadState, progress: Double = 0, batch: UUID = UUID()) -> UploadJob {
        UploadJob(batchID: batch, destination: Destination(name: "Status fixture", pluginID: "test.status"),
                  pluginVersion: "1.0.0", filename: "fixture.txt", stagedFileName: "unused.txt",
                  objectKey: "unused.txt", state: state, progress: progress)
    }
}
