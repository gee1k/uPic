import UPicLocalization
import Foundation
import Testing
import UPicDomain
@testable import UPicEngine

struct UploadInvocationResultsTests {
    @Test func observedFailureSurvivesRetryAndDoesNotAdoptItsSuccess() throws {
        let first = job(position: 0), second = job(position: 1)
        var results = try UploadInvocationResults(ids: [first.id, second.id],
            attempts: [first.id: first.executionAttemptID, second.id: second.executionAttemptID])
        var failed = first; failed.state = .failed; failed.errorMessage = "原上传失败"
        var pending = second; pending.state = .uploading
        #expect(try results.observe([pending, failed]) == [failed, pending])
        var retried = failed; retried.attemptID = UUID(); retried.state = .succeeded
        retried.resultURL = "https://example.invalid/other-attempt"
        pending.state = .succeeded; pending.resultURL = "https://example.invalid/own-attempt"
        #expect(try results.observe([retried, pending]) == [failed, pending])
        // Removing an already observed terminal job must not erase its result.
        #expect(try results.observe([]) == [failed, pending])
    }

    @Test func unseenReplacementOrRemovalFailsInsteadOfReturningAnotherAttempt() throws {
        let original = job(position: 0)
        for removed in [false, true] {
            var results = try UploadInvocationResults(ids: [original.id], attempts: [original.id: original.executionAttemptID])
            var replacement = original; replacement.attemptID = UUID(); replacement.state = .succeeded
            replacement.resultURL = "https://example.invalid/other-attempt"
            #expect(throws: UPicError.self) { try results.observe(removed ? [] : [replacement]) }
        }
    }

    @Test func ownResultsKeepAdmissionOrderAndRequireCompleteAttemptIdentity() throws {
        let first = job(position: 0), second = job(position: 1)
        var results = try UploadInvocationResults(ids: [second.id, first.id],
            attempts: [first.id: first.executionAttemptID, second.id: second.executionAttemptID])
        #expect(try results.observe([first, second]).map(\.id) == [second.id, first.id])
        #expect(throws: UPicError.self) { try UploadInvocationResults(ids: [first.id, second.id], attempts: [first.id: first.executionAttemptID]) }
    }

    @Test func aSucceededJobWithMissingOrInvalidLinkFailsTheWholeOutput() {
        let invalid: [String?] = [nil, "", "   ", "relative-file.png", "file:///fixture.png",
                                  "https://user:synthetic@example.invalid/file", "https://example.invalid:999999999999/file"]
        var valid = job(position: 0); valid.state = .succeeded
        valid.resultURL = "https://example.invalid/valid-file"
        for link in invalid {
            var broken = job(position: 1); broken.state = .succeeded; broken.resultURL = link
            do {
                _ = try UploadInvocationResults.successfulLinks(from: [valid, broken])
                Issue.record("A malformed success must never silently omit its link.")
            } catch {
                #expect(error.localizedDescription == L10n.tr("上传结果中有文件缺少有效链接，请在 uPic 中检查任务和历史。"))
            }
        }
    }

    @Test func validSuccessLinksReturnOnePerFileInOriginalOrderWithoutRewritingBytes() throws {
        var first = job(position: 0), second = job(position: 1)
        first.state = .succeeded; first.resultURL = "https://example.invalid/first%252Fname?value=A%2FB"
        second.state = .succeeded; second.resultURL = "http://example.invalid/second.png"
        let links = try UploadInvocationResults.successfulLinks(from: [first, second])
        #expect(links == [first.resultURL!, second.resultURL!])
        #expect(links.count == 2)
    }

    private func job(position: Int) -> UploadJob {
        UploadJob(position: position, destination: Destination(name: "Synthetic", pluginID: "test.invocation"),
                  pluginVersion: "1.0.0", filename: "\(position).bin", stagedFileName: "\(position).bin", objectKey: "\(position)")
    }
}
