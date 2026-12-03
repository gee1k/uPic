#if os(iOS)
import ActivityKit
import Foundation
import UIKit
import UPicDomain

/// Coordinates Dynamic Island & Lock Screen Live Activities for active iOS upload batches.
/// Works independently of `BGContinuedProcessingTask` so uploads always report live progress
/// and completion banners even when background continuation capacity is unavailable.
@MainActor final class UPicUploadActivityManager {
    static let shared = UPicUploadActivityManager()

    /// Tracks only the Sendable activity identifier on the MainActor; all async
    /// ActivityKit `update`/`end` operations look up the activity off-actor so
    /// non-Sendable `Activity` instances never cross isolation boundaries.
    private var activeActivityID: String?
    private var trackedGeneration: UUID?
    private var trackedJobIDs: Set<UUID> = []
    private var completedBatchSignatures: Set<Set<UUID>> = []
    private var lastState: UPicUploadActivityAttributes.ContentState?

    private init() {}

    func cleanupStaleActivities() {
        let keepID = activeActivityID
        Task {
            await Self.endAllActivities(excluding: keepID)
        }
    }

    func beginTracking(
        ids: [UUID],
        generation: UUID,
        jobs: [UploadJob],
        destinations: [Destination]
    ) {
        guard !ids.isEmpty else { return }
        if trackedGeneration != generation {
            endAllImmediately()
        }
        trackedGeneration = generation
        trackedJobIDs.formUnion(ids)

        let trackedJobs = jobs.filter { trackedJobIDs.contains($0.id) }
        let destination = trackedJobs.first?.destination
            ?? destinations.first
        let destinationName = destination?.name ?? "uPic"
        let destinationPluginID = destination?.pluginID ?? ""
        let state = buildState(from: trackedJobs, totalExpected: trackedJobIDs.count, copiedLinkAvailable: false)

        if let activityID = activeActivityID {
            pushUpdate(state, activityID: activityID, force: true)
            return
        }

        guard ActivityAuthorizationInfo().areActivitiesEnabled,
              UIApplication.shared.applicationState == .active else {
            return
        }

        let batchID = trackedJobs.first?.batchID ?? UUID()
        let attributes = UPicUploadActivityAttributes(
            batchID: batchID,
            destinationName: destinationName,
            destinationPluginID: destinationPluginID,
            startedAt: .now
        )
        do {
            let content = ActivityContent(state: state, staleDate: Date.now.addingTimeInterval(300))
            let activity = try Activity.request(attributes: attributes, content: content, pushType: nil)
            activeActivityID = activity.id
            lastState = state
        } catch {
            // Live Activities may be denied or unavailable in background/simulator contexts.
            activeActivityID = nil
        }
    }

    func observe(
        jobs: [UploadJob],
        generation: UUID?,
        destinations: [Destination] = [],
        copiedLinkAvailable: Bool = false
    ) {
        if let trackedGeneration, generation != trackedGeneration {
            endAllImmediately()
            return
        }

        if trackedJobIDs.isEmpty {
            let activeJobs = jobs.filter { !$0.state.isTerminal }
            guard let generation, !activeJobs.isEmpty else { return }
            let signature = Set(activeJobs.map(\.id))
            guard !completedBatchSignatures.contains(signature) else { return }
            beginTracking(ids: activeJobs.map(\.id), generation: generation, jobs: jobs, destinations: destinations)
            return
        }

        let trackedJobs = jobs.filter { trackedJobIDs.contains($0.id) }
        if trackedJobs.isEmpty {
            endAllImmediately()
            return
        }

        let state = buildState(
            from: trackedJobs,
            totalExpected: max(trackedJobIDs.count, trackedJobs.count),
            copiedLinkAvailable: copiedLinkAvailable
        )

        if activeActivityID == nil,
           !state.phase.isTerminal,
           let generation,
           ActivityAuthorizationInfo().areActivitiesEnabled,
           UIApplication.shared.applicationState == .active {
            beginTracking(ids: Array(trackedJobIDs), generation: generation, jobs: jobs, destinations: destinations)
            return
        }

        guard let activityID = activeActivityID else {
            if state.phase.isTerminal {
                completedBatchSignatures.insert(trackedJobIDs)
                trackedJobIDs.removeAll()
                trackedGeneration = nil
                lastState = nil
            }
            return
        }

        if state.phase.isTerminal {
            let dismissImmediately = state.phase == .cancelled
            completedBatchSignatures.insert(trackedJobIDs)
            if completedBatchSignatures.count > 16 {
                completedBatchSignatures.removeAll()
            }
            activeActivityID = nil
            trackedJobIDs.removeAll()
            trackedGeneration = nil
            lastState = nil
            Task {
                await Self.endActivity(id: activityID, finalState: state, dismissImmediately: dismissImmediately)
            }
        } else {
            pushUpdate(state, activityID: activityID, force: false)
        }
    }

    func endAllImmediately() {
        let currentID = activeActivityID
        activeActivityID = nil
        trackedJobIDs.removeAll()
        trackedGeneration = nil
        lastState = nil
        Task {
            if let currentID {
                await Self.endActivity(id: currentID, finalState: nil, dismissImmediately: true)
            }
            await Self.endAllActivities(excluding: nil)
        }
    }

    private func pushUpdate(
        _ state: UPicUploadActivityAttributes.ContentState,
        activityID: String,
        force: Bool
    ) {
        if !force, let previous = lastState {
            let sameMeta = previous.phase == state.phase
                && previous.totalCount == state.totalCount
                && previous.completedCount == state.completedCount
                && previous.failedCount == state.failedCount
                && previous.currentFilename == state.currentFilename
                && previous.copiedLinkAvailable == state.copiedLinkAvailable
            if sameMeta && abs(previous.clampedProgress - state.clampedProgress) < 0.02 {
                return
            }
        }
        lastState = state
        let staleDate = Date.now.addingTimeInterval(300)
        Task {
            await Self.updateActivity(id: activityID, state: state, staleDate: staleDate)
        }
    }

    @concurrent private static func updateActivity(
        id: String,
        state: UPicUploadActivityAttributes.ContentState,
        staleDate: Date
    ) async {
        guard let activity = Activity<UPicUploadActivityAttributes>.activities.first(where: { $0.id == id }) else {
            return
        }
        let content = ActivityContent(state: state, staleDate: staleDate)
        await activity.update(content)
    }

    @concurrent private static func endActivity(
        id: String,
        finalState: UPicUploadActivityAttributes.ContentState?,
        dismissImmediately: Bool
    ) async {
        guard let activity = Activity<UPicUploadActivityAttributes>.activities.first(where: { $0.id == id }) else {
            return
        }
        let content = finalState.map { ActivityContent(state: $0, staleDate: nil) }
        let policy: ActivityUIDismissalPolicy = dismissImmediately ? .immediate : .after(.now.addingTimeInterval(15))
        await activity.end(content, dismissalPolicy: policy)
    }

    @concurrent private static func endAllActivities(excluding keepID: String?) async {
        for activity in Activity<UPicUploadActivityAttributes>.activities where activity.id != keepID {
            await activity.end(nil, dismissalPolicy: .immediate)
        }
    }

    private func buildState(
        from jobs: [UploadJob],
        totalExpected: Int,
        copiedLinkAvailable: Bool
    ) -> UPicUploadActivityAttributes.ContentState {
        let total = max(1, totalExpected)
        let succeeded = jobs.filter { $0.state == .succeeded }.count
        let failed = jobs.filter { $0.state == .failed || $0.state == .uncertain }.count
        let active = jobs.filter { !$0.state.isTerminal }
        let allTerminal = !jobs.isEmpty && active.isEmpty

        let fractionalCompleted = jobs.reduce(0.0) { partial, job in
            if job.state.isTerminal { return partial + 1.0 }
            let p = job.progress.isFinite ? min(max(0, job.progress), 1) : 0
            return partial + p
        }
        let progress = allTerminal ? 1.0 : min(max(0, fractionalCompleted / Double(total)), 0.99)

        let currentFilename = active.first?.filename
            ?? jobs.last(where: { $0.state == .succeeded })?.filename
            ?? jobs.first?.filename
            ?? ""

        let phase: UPicUploadActivityAttributes.Phase
        let summaryText: String
        if allTerminal {
            if succeeded == total {
                phase = .succeeded
                summaryText = total == 1
                    ? String(localized: "Upload Complete")
                    : String.localizedStringWithFormat(String(localized: "%lld files uploaded"), Int64(succeeded))
            } else if succeeded > 0 && failed > 0 {
                phase = .partialFailure
                summaryText = String.localizedStringWithFormat(
                    String(localized: "%lld uploaded, %lld failed"),
                    Int64(succeeded),
                    Int64(failed)
                )
            } else if failed > 0 {
                phase = .failed
                summaryText = String(localized: "Upload Failed")
            } else {
                phase = .cancelled
                summaryText = String(localized: "Upload Cancelled")
            }
        } else if active.allSatisfy({ $0.state == .queued || $0.state == .preparing }) {
            phase = .preparing
            summaryText = total == 1
                ? String(localized: "Preparing upload…")
                : String.localizedStringWithFormat(String(localized: "Preparing %lld files…"), Int64(total))
        } else {
            phase = .uploading
            summaryText = total == 1
                ? String(localized: "Uploading 1 file…")
                : String.localizedStringWithFormat(String(localized: "Uploading %lld files…"), Int64(total))
        }

        return UPicUploadActivityAttributes.ContentState(
            phase: phase,
            totalCount: total,
            completedCount: succeeded,
            failedCount: failed,
            progress: progress,
            currentFilename: currentFilename,
            summaryText: summaryText,
            copiedLinkAvailable: copiedLinkAvailable && succeeded > 0
        )
    }
}
#endif
