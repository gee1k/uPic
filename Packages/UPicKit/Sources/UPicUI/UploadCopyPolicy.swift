import Foundation
import UPicDomain
import UPicEngine

/// A share session can observe the library without copying another uploader's
/// results. Execution grants may already be retired when results are presented.
enum UploadCopyPolicy {
    static func successfulJobs(in jobs: [UploadJob], executionScope: UploadExecutionScope,
                               admittedJobIDs: Set<UUID>, processedAttempts: Set<UUID> = []) -> [UploadJob] {
        jobs.filter {
            $0.state == .succeeded && $0.resultURL != nil && $0.suppressAutoCopy != true
                && !processedAttempts.contains($0.executionAttemptID)
                && (executionScope == .library || admittedJobIDs.contains($0.id))
        }.sorted { $0.position < $1.position }
    }
}
