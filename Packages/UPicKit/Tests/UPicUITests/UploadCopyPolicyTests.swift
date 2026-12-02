import Foundation
import Testing
import UPicDomain
import UPicEngine
@testable import UPicUI

struct UploadCopyPolicyTests {
    @Test func shareCopiesOnlyItsOwnSuccessfulResultsInSelectionOrder() {
        let first = job(position: 0, state: .succeeded)
        let second = job(position: 1, state: .succeeded)
        let failed = job(position: 2, state: .cancelled)
        let unrelated = job(position: 0, state: .succeeded)
        let result = UploadCopyPolicy.successfulJobs(in: [unrelated, second, failed, first], executionScope: .newJobsOnly,
                                                     admittedJobIDs: [first.id, second.id, failed.id])
        #expect(result.map(\.id) == [first.id, second.id])
        #expect(UploadCopyPolicy.successfulJobs(in: [unrelated], executionScope: .newJobsOnly, admittedJobIDs: []).isEmpty)
    }

    @Test func mainAppStillCopiesAllSuccessfulResultsAndSkipsFailures() {
        let first = job(position: 0, state: .succeeded)
        let second = job(position: 1, state: .succeeded)
        let failed = job(position: 2, state: .failed)
        #expect(UploadCopyPolicy.successfulJobs(in: [second, failed, first], executionScope: .library,
                                               admittedJobIDs: []).map(\.id) == [first.id, second.id])
    }

    private func job(position: Int, state: UploadState) -> UploadJob {
        UploadJob(position: position, destination: Destination(name: "Fixture", pluginID: "test.copy"),
                  pluginVersion: "1.0.0", filename: "fixture.bin", stagedFileName: "fixture.bin",
                  objectKey: "fixture.bin", state: state, resultURL: state == .succeeded ? "https://example.invalid/fixture" : nil)
    }
}
