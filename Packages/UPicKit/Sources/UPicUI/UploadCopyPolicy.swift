import Foundation
import UPicDomain
import UPicEngine

/// A share session can observe the library without copying another uploader's
/// results. Execution grants may already be retired when results are presented.
enum UploadCopyPolicy {
    static func successfulJobs(in jobs: [UploadJob], executionScope: UploadExecutionScope,
                               admittedJobIDs: Set<UUID>) -> [UploadJob] {
        jobs.filter {
            $0.state == .succeeded && (executionScope == .library || admittedJobIDs.contains($0.id))
        }.sorted { $0.position < $1.position }
    }
}
