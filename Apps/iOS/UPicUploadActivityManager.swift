#if os(iOS)
import ActivityKit
import Foundation
import UIKit
import UPicDomain
import UPicUI

/// Admission can precede the first snapshot, and users can clear finished jobs
/// while their siblings are still uploading. Keep results (including copy URLs)
/// until every admitted ID has reached a terminal state.
struct TrackedUploadBatch {
    private(set) var jobIDs: Set<UUID> = []
    private var results: [UUID: UploadJob] = [:]

    var isComplete: Bool { !jobIDs.isEmpty && results.count == jobIDs.count }

    mutating func admit(_ ids: [UUID]) {
        jobIDs.formUnion(ids)
        // A retry reuses its job ID.
        for id in ids { results[id] = nil }
    }

    mutating func observe(_ jobs: [UploadJob]) -> [UploadJob] {
        var tracked = jobs.filter { jobIDs.contains($0.id) }
        for index in tracked.indices {
            let job = tracked[index]
            if !job.state.isTerminal, let result = results[job.id],
               result.executionAttemptID == job.executionAttemptID {
                // An older refresh cannot reopen the same completed attempt.
                tracked[index] = result
            } else {
                results[job.id] = job.state.isTerminal ? job : nil
            }
        }
        if !results.isEmpty {
            let visible = Set(tracked.map(\.id))
            tracked.append(contentsOf: results.values.filter { !visible.contains($0.id) })
        }
        return tracked
    }
}

/// Coordinates Dynamic Island & Lock Screen Live Activities for active iOS upload batches.
/// Works independently of `BGContinuedProcessingTask` so uploads always report live progress
/// and completion banners even when background continuation capacity is unavailable.
@MainActor final class UPicUploadActivityManager {
    static let shared = UPicUploadActivityManager()

    private static let lockScreenRetentionSeconds: TimeInterval = 180
    private static let successIslandHoldDuration: Duration = .seconds(4)
    private static let failureIslandHoldDuration: Duration = .seconds(6)

    private struct PendingCopyRegistration {
        let generation: UUID
        let jobIDs: Set<UUID>
        let handler: @MainActor ([UploadJob]) -> Bool
    }

    private struct PendingActivityLaunch {
        let attributes: UPicUploadActivityAttributes
        var state: UPicUploadActivityAttributes.ContentState
    }

    /// Tracks only the Sendable activity identifier on the MainActor; all async
    /// ActivityKit `update`/`end` operations look up specific captured IDs off-actor
    /// so non-Sendable `Activity` instances never cross isolation boundaries and
    /// older cleanup tasks can never terminate a newly started activity.
    private var activeActivityID: String?
    private var delayedEndActivityID: String?
    private var delayedEndTask: Task<Void, Never>?
    private var completionBackgroundTaskID: UIBackgroundTaskIdentifier = .invalid
    private var trackedGeneration: UUID?
    private var batch = TrackedUploadBatch()
    private var trackedJobIDs: Set<UUID> { batch.jobIDs }
    private var completedBatchSignatures: Set<Set<UUID>> = []
    private var lastState: UPicUploadActivityAttributes.ContentState?
    private var pendingActivityLaunch: PendingActivityLaunch?
    private var armedCopyRegistration: (generation: UUID, handler: @MainActor ([UploadJob]) -> Bool)?
    private var pendingCopyRegistrations: [PendingCopyRegistration] = []

    private var settings: IOSLiveActivitySettings { IOSLiveActivitySettings.shared }

    private init() {
        settings.onSystemEnablementResolved = { [weak self] enabled in
            guard let self else { return }
            if enabled {
                self.tryStartPendingActivityIfReady()
            } else {
                self.endVisualActivitiesOnly()
            }
        }
    }

    /// Refreshes cached Live Activity authorization state off the main thread.
    func refreshAuthorizationState() {
        settings.refreshSystemAuthorization()
    }

    /// Arms a copy hook right before a quick-action `model.upload(...)` call so even
    /// an upload that finishes during `upload()`'s own `refresh()` binds to its batch IDs.
    func armNextBatchCopyHandler(
        generation: UUID,
        handler: @escaping @MainActor ([UploadJob]) -> Bool
    ) {
        armedCopyRegistration = (generation, handler)
    }

    func disarmNextBatchCopyHandler() {
        armedCopyRegistration = nil
    }

    /// Ends only stale activities captured synchronously before any new request starts.
    func cleanupStaleActivities() {
        let keepIDs = Set([activeActivityID, delayedEndActivityID].compactMap { $0 })
        let staleIDs = Set(Activity<UPicUploadActivityAttributes>.activities.map(\.id))
            .subtracting(keepIDs)
        guard !staleIDs.isEmpty else { return }
        Task {
            await Self.endActivities(withIDs: staleIDs)
        }
    }

    /// Registers a synchronous MainActor copy hook to run right as the tracked batch
    /// reaches a terminal state — before ending the Live Activity — so the completion
    /// banner reliably reflects `copiedLinkAvailable = true`.
    func registerCompletionCopyHandler(
        for jobIDs: Set<UUID>,
        generation: UUID,
        handler: @escaping @MainActor ([UploadJob]) -> Bool
    ) {
        guard !jobIDs.isEmpty else { return }
        pendingCopyRegistrations.removeAll { $0.generation != generation || $0.jobIDs == jobIDs }
        pendingCopyRegistrations.append(
            PendingCopyRegistration(generation: generation, jobIDs: jobIDs, handler: handler)
        )
    }

    func beginTracking(
        ids: [UUID],
        generation: UUID,
        jobs: [UploadJob],
        destinations: [Destination],
        preferredDestination: Destination? = nil
    ) {
        guard !ids.isEmpty else { return }
        if let trackedGeneration, trackedGeneration != generation {
            endAllImmediately()
        }
        cancelDelayedEndAndDismissPreviousIfNeeded()

        trackedGeneration = generation
        batch.admit(ids)
        if let armed = armedCopyRegistration, armed.generation == generation {
            armedCopyRegistration = nil
            registerCompletionCopyHandler(for: Set(ids), generation: generation, handler: armed.handler)
        }

        let trackedJobs = batch.observe(jobs)
        let state = buildState(from: trackedJobs, copiedLinkAvailable: false)
        startOrUpdateActivity(jobs: trackedJobs, state: state, destinations: destinations,
                              preferredDestination: preferredDestination)
    }

    private func startOrUpdateActivity(
        jobs trackedJobs: [UploadJob],
        state: UPicUploadActivityAttributes.ContentState,
        destinations: [Destination],
        preferredDestination: Destination?
    ) {
        let destination = trackedJobs.first?.destination
            ?? preferredDestination
            ?? destinations.first
        let rawName = destination?.name.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let destinationName = rawName.isEmpty ? "uPic" : rawName
        let destinationPluginID = destination?.pluginID ?? ""

        if let activityID = activeActivityID {
            pushUpdate(state, activityID: activityID, force: true)
            return
        }

        let batchID = trackedJobs.first?.batchID ?? UUID()
        let attributes = UPicUploadActivityAttributes(
            batchID: batchID,
            destinationName: destinationName,
            destinationPluginID: destinationPluginID,
            startedAt: .now
        )

        if settings.systemActivitiesEnabled == nil {
            pendingActivityLaunch = PendingActivityLaunch(attributes: attributes, state: state)
            settings.refreshSystemAuthorization()
            return
        }

        guard settings.areActivitiesEnabled,
              UIApplication.shared.applicationState == .active else {
            return
        }

        startActivity(attributes: attributes, state: state)
    }

    func observe(
        jobs: [UploadJob],
        generation: UUID?,
        destinations: [Destination] = [],
        preferredDestination: Destination? = nil,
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
            beginTracking(
                ids: activeJobs.map(\.id),
                generation: generation,
                jobs: jobs,
                destinations: destinations,
                preferredDestination: preferredDestination
            )
            return
        }

        let trackedJobs = batch.observe(jobs)
        guard !trackedJobs.isEmpty else { return }

        var effectiveCopied = copiedLinkAvailable
        if batch.isComplete, let generation {
            let matchingIndices = pendingCopyRegistrations.indices.filter { index in
                let registration = pendingCopyRegistrations[index]
                return registration.generation == generation
                    && !registration.jobIDs.isDisjoint(with: trackedJobIDs)
            }
            if !matchingIndices.isEmpty {
                let matched = matchingIndices.map { pendingCopyRegistrations[$0] }
                for index in matchingIndices.reversed() {
                    pendingCopyRegistrations.remove(at: index)
                }
                for registration in matched {
                    let batchJobs = trackedJobs.filter { registration.jobIDs.contains($0.id) }
                    if registration.handler(batchJobs) {
                        effectiveCopied = true
                    }
                }
            }
        }

        let state = buildState(
            from: trackedJobs,
            copiedLinkAvailable: effectiveCopied
        )

        if activeActivityID == nil, !state.phase.isTerminal {
            if pendingActivityLaunch != nil {
                pendingActivityLaunch?.state = state
            }
            if settings.areActivitiesEnabled, UIApplication.shared.applicationState == .active {
                startOrUpdateActivity(jobs: trackedJobs, state: state, destinations: destinations,
                                      preferredDestination: preferredDestination)
                return
            }
        }

        guard let activityID = activeActivityID else {
            if state.phase.isTerminal {
                pendingActivityLaunch = nil
                completedBatchSignatures.insert(trackedJobIDs)
                batch = TrackedUploadBatch()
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
            pendingActivityLaunch = nil
            batch = TrackedUploadBatch()
            trackedGeneration = nil
            lastState = nil

            if dismissImmediately {
                Task {
                    await Self.endActivity(
                        id: activityID,
                        finalState: state,
                        dismissImmediately: true,
                        lockScreenRetentionSeconds: Self.lockScreenRetentionSeconds
                    )
                }
            } else {
                scheduleCompletionFinish(for: activityID, finalState: state)
            }
        } else {
            pushUpdate(state, activityID: activityID, force: false)
        }
    }

    func endAllImmediately() {
        // Capture exact IDs synchronously so any new Activity started right after
        // this call is never terminated by this cleanup Task.
        var idsToEnd = Set(Activity<UPicUploadActivityAttributes>.activities.map(\.id))
        if let currentID = activeActivityID {
            idsToEnd.insert(currentID)
        }
        if let delayedID = delayedEndActivityID {
            idsToEnd.insert(delayedID)
        }
        delayedEndTask?.cancel()
        delayedEndTask = nil
        delayedEndActivityID = nil
        endCompletionBackgroundTask()
        activeActivityID = nil
        pendingActivityLaunch = nil
        batch = TrackedUploadBatch()
        trackedGeneration = nil
        lastState = nil
        armedCopyRegistration = nil
        pendingCopyRegistrations.removeAll()
        guard !idsToEnd.isEmpty else { return }
        Task {
            await Self.endActivities(withIDs: idsToEnd)
        }
    }

    /// Terminates visual Live Activities without dropping tracked completion copy hooks.
    private func endVisualActivitiesOnly() {
        var idsToEnd = Set(Activity<UPicUploadActivityAttributes>.activities.map(\.id))
        if let currentID = activeActivityID {
            idsToEnd.insert(currentID)
        }
        if let delayedID = delayedEndActivityID {
            idsToEnd.insert(delayedID)
        }
        delayedEndTask?.cancel()
        delayedEndTask = nil
        delayedEndActivityID = nil
        endCompletionBackgroundTask()
        activeActivityID = nil
        pendingActivityLaunch = nil
        lastState = nil
        guard !idsToEnd.isEmpty else { return }
        Task {
            await Self.endActivities(withIDs: idsToEnd)
        }
    }

    private func startActivity(
        attributes: UPicUploadActivityAttributes,
        state: UPicUploadActivityAttributes.ContentState
    ) {
        pendingActivityLaunch = nil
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

    private func tryStartPendingActivityIfReady() {
        guard activeActivityID == nil,
              !trackedJobIDs.isEmpty,
              let pending = pendingActivityLaunch,
              !pending.state.phase.isTerminal,
              settings.areActivitiesEnabled,
              UIApplication.shared.applicationState == .active else {
            return
        }
        startActivity(attributes: pending.attributes, state: pending.state)
    }

    private func cancelDelayedEndAndDismissPreviousIfNeeded() {
        delayedEndTask?.cancel()
        delayedEndTask = nil
        endCompletionBackgroundTask()
        if let previousID = delayedEndActivityID {
            delayedEndActivityID = nil
            Task {
                await Self.endActivities(withIDs: [previousID])
            }
        }
    }

    private func scheduleCompletionFinish(
        for activityID: String,
        finalState: UPicUploadActivityAttributes.ContentState
    ) {
        cancelDelayedEndAndDismissPreviousIfNeeded()
        delayedEndActivityID = activityID

        let notifyWithAlert = UIApplication.shared.applicationState == .background
        let holdDuration = finalState.phase == .succeeded
            ? Self.successIslandHoldDuration
            : Self.failureIslandHoldDuration
        let retention = Self.lockScreenRetentionSeconds

        let bgTaskID = UIApplication.shared.beginBackgroundTask(withName: "uPic Live Activity Completion") { [weak self] in
            Task { @MainActor [weak self] in
                guard let self, self.delayedEndActivityID == activityID else { return }
                let expiredTaskID = self.completionBackgroundTaskID
                self.delayedEndTask?.cancel()
                self.delayedEndTask = nil
                self.delayedEndActivityID = nil
                await Self.endActivity(
                    id: activityID,
                    finalState: finalState,
                    dismissImmediately: false,
                    lockScreenRetentionSeconds: retention
                )
                self.finishCompletionBackgroundTask(expiredTaskID)
            }
        }
        completionBackgroundTaskID = bgTaskID

        delayedEndTask = Task { @MainActor [weak self] in
            defer {
                self?.finishCompletionBackgroundTask(bgTaskID)
            }
            let alertTitle = notifyWithAlert ? "uPic" : nil
            let alertBody = notifyWithAlert ? finalState.summaryText : nil
            await Self.updateActivity(
                id: activityID,
                state: finalState,
                staleDate: Date.now.addingTimeInterval(20),
                alertTitle: alertTitle,
                alertBody: alertBody
            )
            do {
                try await Task.sleep(for: holdDuration)
            } catch {
                return
            }
            guard let self, !Task.isCancelled, self.delayedEndActivityID == activityID else { return }
            self.delayedEndActivityID = nil
            self.delayedEndTask = nil
            await Self.endActivity(
                id: activityID,
                finalState: finalState,
                dismissImmediately: false,
                lockScreenRetentionSeconds: retention
            )
        }
    }

    private func finishCompletionBackgroundTask(_ id: UIBackgroundTaskIdentifier) {
        guard id != .invalid else { return }
        if completionBackgroundTaskID == id {
            completionBackgroundTaskID = .invalid
            UIApplication.shared.endBackgroundTask(id)
        }
    }

    private func endCompletionBackgroundTask() {
        finishCompletionBackgroundTask(completionBackgroundTaskID)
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
            await Self.updateActivity(
                id: activityID,
                state: state,
                staleDate: staleDate,
                alertTitle: nil,
                alertBody: nil
            )
        }
    }

    @concurrent private static func updateActivity(
        id: String,
        state: UPicUploadActivityAttributes.ContentState,
        staleDate: Date,
        alertTitle: String?,
        alertBody: String?
    ) async {
        guard let activity = Activity<UPicUploadActivityAttributes>.activities.first(where: { $0.id == id }) else {
            return
        }
        let content = ActivityContent(state: state, staleDate: staleDate)
        if let alertTitle, let alertBody {
            let alert = AlertConfiguration(
                title: LocalizedStringResource(stringLiteral: alertTitle),
                body: LocalizedStringResource(stringLiteral: alertBody),
                sound: .default
            )
            await activity.update(content, alertConfiguration: alert)
        } else {
            await activity.update(content)
        }
    }

    @concurrent private static func endActivity(
        id: String,
        finalState: UPicUploadActivityAttributes.ContentState?,
        dismissImmediately: Bool,
        lockScreenRetentionSeconds: TimeInterval
    ) async {
        guard let activity = Activity<UPicUploadActivityAttributes>.activities.first(where: { $0.id == id }) else {
            return
        }
        let content = finalState.map { ActivityContent(state: $0, staleDate: nil) }
        let policy: ActivityUIDismissalPolicy = dismissImmediately
            ? .immediate
            : .after(.now.addingTimeInterval(lockScreenRetentionSeconds))
        await activity.end(content, dismissalPolicy: policy)
    }

    @concurrent private static func endActivities(withIDs ids: Set<String>) async {
        for activity in Activity<UPicUploadActivityAttributes>.activities where ids.contains(activity.id) {
            await activity.end(nil, dismissalPolicy: .immediate)
        }
    }

    private func buildState(
        from jobs: [UploadJob],
        copiedLinkAvailable: Bool
    ) -> UPicUploadActivityAttributes.ContentState {
        let total = max(1, trackedJobIDs.count)
        let succeeded = jobs.filter { $0.state == .succeeded }.count
        let failed = jobs.filter { $0.state == .failed || $0.state == .uncertain }.count
        let active = jobs.filter { !$0.state.isTerminal }
        let allTerminal = batch.isComplete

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
            } else if succeeded > 0 {
                phase = .partialFailure
                if failed > 0 {
                    summaryText = String.localizedStringWithFormat(
                        String(localized: "%lld uploaded, %lld failed"),
                        Int64(succeeded),
                        Int64(failed)
                    )
                } else {
                    let cancelledCount = jobs.filter { $0.state == .cancelled }.count
                    summaryText = String.localizedStringWithFormat(
                        String(localized: "%lld uploaded, %lld cancelled"),
                        Int64(succeeded),
                        Int64(cancelledCount)
                    )
                }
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
