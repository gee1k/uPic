import Testing
@testable import UPicUI

struct ShareCopyFeedbackTests {
    @Test func failedCopyDoesNotClaimSuccessOrRetainAnEarlierSuccess() {
        var feedback = ShareCopyFeedback()
        feedback.record(success: false)
        #expect(!feedback.isCopied)

        feedback.record(success: true)
        #expect(feedback.isCopied)
        let earlier = feedback.revision
        feedback.record(success: false)
        #expect(!feedback.isCopied)
        #expect(feedback.revision != earlier)
        feedback.clear(revision: earlier)
        #expect(!feedback.isCopied)
    }

    @Test func repeatedCopyKeepsNewAcknowledgementUntilItsOwnReset() {
        var feedback = ShareCopyFeedback()
        feedback.record(success: true)
        let earlier = feedback.revision
        feedback.record(success: true)
        let latest = feedback.revision
        #expect(latest != earlier)

        feedback.clear(revision: earlier)
        #expect(feedback.isCopied)
        feedback.clear(revision: latest)
        #expect(!feedback.isCopied)
    }

    @Test func separateButtonsDoNotShareAcknowledgements() {
        var single = ShareCopyFeedback()
        var batch = ShareCopyFeedback()
        single.record(success: true)
        #expect(single.isCopied)
        #expect(!batch.isCopied)
        batch.record(success: true)
        single.clear(revision: single.revision)
        #expect(!single.isCopied)
        #expect(batch.isCopied)
    }

    @Test func copyAsLabelIsRecordedOnSuccessAndClearedOnFailureOrReset() {
        var feedback = ShareCopyFeedback()
        feedback.record(success: false, label: "Markdown")
        #expect(!feedback.isCopied)
        #expect(feedback.copiedLabel == nil)

        feedback.record(success: true, label: "Markdown")
        #expect(feedback.isCopied)
        #expect(feedback.copiedLabel == "Markdown")
        let first = feedback.revision

        feedback.record(success: true, label: "HTML")
        #expect(feedback.isCopied)
        #expect(feedback.copiedLabel == "HTML")
        let second = feedback.revision

        feedback.clear(revision: first)
        #expect(feedback.isCopied)
        #expect(feedback.copiedLabel == "HTML")

        feedback.clear(revision: second)
        #expect(!feedback.isCopied)
        #expect(feedback.copiedLabel == nil)
    }
}
