#if os(iOS)
import ActivityKit
import Foundation

/// ActivityKit payload shared between the containing iOS app and the
/// `uPic-iOS-Widgets` extension. Keeps strictly non-sensitive display metadata
/// (no credentials, secrets, or local file paths) well within ActivityKit's 4 KB cap.
struct UPicUploadActivityAttributes: ActivityAttributes, Sendable {
    enum Phase: String, Codable, Hashable, Sendable {
        case preparing
        case uploading
        case succeeded
        case partialFailure
        case failed
        case cancelled

        var isTerminal: Bool {
            switch self {
            case .preparing, .uploading: false
            case .succeeded, .partialFailure, .failed, .cancelled: true
            }
        }
    }

    struct ContentState: Codable, Hashable, Sendable {
        var phase: Phase
        var totalCount: Int
        var completedCount: Int
        var failedCount: Int
        var progress: Double
        var currentFilename: String
        var summaryText: String
        var copiedLinkAvailable: Bool

        var clampedProgress: Double {
            guard progress.isFinite else { return 0 }
            return min(max(0, progress), 1)
        }

        var progressPercentage: Int {
            Int((clampedProgress * 100).rounded())
        }
    }

    let batchID: UUID
    let destinationName: String
    let destinationPluginID: String
    let startedAt: Date
}
#endif
