#if os(iOS)
import Foundation
import UIKit
import UPicDomain
import UPicEngine
import UPicLocalization
import UPicUI

/// Handles sandbox-safe iOS quick upload actions invoked by Control Center widgets
/// (via shared `AppIntent`s) and `upic://` automation routes. Never accepts local file paths.
@MainActor enum UPicIOSQuickActions {
    private static var activeActionTask: Task<Void, Never>?

    static func handle(url: URL, model: AppModel) {
        guard url.scheme?.lowercased() == "upic",
              url.user == nil, url.password == nil, url.port == nil,
              let host = url.host?.lowercased() else { return }

        switch host {
        case "upload-clipboard":
            runExclusive {
                await uploadClipboard(model: model)
            }
        case "upload-latest-screenshot":
            runExclusive {
                await uploadLatestScreenshot(model: model)
            }
        case "history":
            model.showHistory = true
            Task { await model.prepareAutomaticSync() }
        case "open":
            Task { await model.prepareAutomaticSync() }
        default:
            break
        }
    }

    static func performClipboardUpload(model: AppModel) async {
        activeActionTask?.cancel()
        let task = Task { @MainActor in
            await uploadClipboard(model: model)
        }
        activeActionTask = task
        await task.value
    }

    static func performLatestScreenshotUpload(model: AppModel) async {
        activeActionTask?.cancel()
        let task = Task { @MainActor in
            await uploadLatestScreenshot(model: model)
        }
        activeActionTask = task
        await task.value
    }

    private static func runExclusive(_ work: @escaping @MainActor () async -> Void) {
        activeActionTask?.cancel()
        activeActionTask = Task { @MainActor in
            await work()
        }
    }

    private static func uploadClipboard(model: AppModel) async {
        do {
            let prepared = try await prepareDestination(model: model)
            let urls = try await UPicIntentContentLoader.loadClipboardFiles()
            defer { TemporaryUploadFiles.cleanUp(urls) }
            try Task.checkCancellation()
            await executeTrackedUpload(
                urls: urls,
                destination: prepared.destination,
                generation: prepared.generation,
                model: model
            )
        } catch is CancellationError {
            return
        } catch {
            model.error = error.localizedDescription
        }
    }

    private static func uploadLatestScreenshot(model: AppModel) async {
        do {
            let prepared = try await prepareDestination(model: model)
            let url = try await UPicIntentContentLoader.loadLatestScreenshotFile()
            defer { TemporaryUploadFiles.cleanUp([url]) }
            try Task.checkCancellation()
            await executeTrackedUpload(
                urls: [url],
                destination: prepared.destination,
                generation: prepared.generation,
                model: model
            )
        } catch is CancellationError {
            return
        } catch {
            model.error = error.localizedDescription
        }
    }

    private static func prepareDestination(model: AppModel) async throws -> (destination: Destination, generation: UUID) {
        await model.prepareAutomaticSync()
        try Task.checkCancellation()
        guard let generation = model.snapshotGeneration else {
            throw UPicError.message(L10n.tr("资料库正在切换，请稍后重试。"))
        }
        let destination: Destination
        if let selected = model.selectedDestination {
            destination = selected
        } else {
            destination = try DestinationSelection.resolve(
                targetID: nil,
                name: nil,
                defaultID: model.preferences.defaultDestinationID,
                destinations: model.destinations
            )
        }
        let state = model.configurationState(for: destination)
        guard state == .ready else {
            throw UPicError.message(state.uploadIssue)
        }
        if !model.entitlements.canUpload {
            await model.entitlements.refresh()
            try Task.checkCancellation()
        }
        guard model.entitlements.canUpload else {
            model.showPro = true
            throw UPicError.message(L10n.tr("请在 uPic 中开启免费体验或恢复 Pro。"))
        }
        return (destination, generation)
    }

    private static func executeTrackedUpload(
        urls: [URL],
        destination: Destination,
        generation: UUID,
        model: AppModel
    ) async {
        var didCopy = false
        let performCopy: @MainActor ([UploadJob]) -> Bool = { jobs in
            guard !didCopy else { return true }
            let ordered = jobs.filter { $0.state == .succeeded && $0.resultURL != nil }
                .sorted { $0.position < $1.position }
            guard !ordered.isEmpty else { return false }
            let preferences = model.preferences
            let formatted = ordered.compactMap { job -> String? in
                guard let rawURL = job.resultURL else { return nil }
                return UPicIntentLinkFormatter.format(
                    url: rawURL,
                    filename: job.filename,
                    option: .appDefault,
                    preferences: preferences,
                    destination: destination
                )
            }.joined(separator: "\n")
            guard !formatted.isEmpty, model.copy(formatted) else { return false }
            didCopy = true
            model.uploadNotice = L10n.tr("已复制 \(ordered.count) 个链接")
            if UIApplication.shared.applicationState != .background {
                UPicImperativeHaptics.play(.success)
            }
            return true
        }

        // Subscribe before `model.upload` so rapid job completions are never missed.
        let changeStream = await model.store.changeEvents()

        // Arm before `model.upload` so even a sub-millisecond completion during
        // `upload`'s initial `refresh()` binds to this batch and copies before
        // Live Activity termination.
        UPicUploadActivityManager.shared.armNextBatchCopyHandler(
            generation: generation,
            handler: performCopy
        )
        defer { UPicUploadActivityManager.shared.disarmNextBatchCopyHandler() }

        let ids = await model.upload(urls, to: destination, expectedGeneration: generation)
        guard !ids.isEmpty else { return }

        let tracked = Set(ids)
        if !didCopy {
            UPicUploadActivityManager.shared.registerCompletionCopyHandler(
                for: tracked,
                generation: generation,
                handler: performCopy
            )
        }

        let checkTrackedCompletion: @MainActor () -> Bool = {
            guard model.snapshotGeneration == generation else { return true }
            let jobs = model.jobs.filter { tracked.contains($0.id) }
            guard !jobs.isEmpty else { return true }
            if jobs.allSatisfy(\.state.isTerminal) {
                if !didCopy {
                    let copied = performCopy(jobs)
                    UPicUploadActivityManager.shared.observe(
                        jobs: model.jobs,
                        generation: generation,
                        destinations: model.destinations,
                        preferredDestination: destination,
                        copiedLinkAvailable: copied
                    )
                }
                UPicWidgetSnapshotPublisher.shared.publish(from: model)
                return true
            }
            return false
        }

        if checkTrackedCompletion() { return }

        let deadline = ContinuousClock.now.advanced(by: .seconds(15 * 60))
        let wakeStream = AsyncStream<Void>(bufferingPolicy: .bufferingNewest(1)) { continuation in
            let eventTask = Task {
                for await kind in changeStream {
                    if kind == .jobs || kind == .account || kind == .library {
                        continuation.yield(())
                    }
                }
                continuation.finish()
            }
            let safetyTask = Task {
                while !Task.isCancelled {
                    do { try await Task.sleep(for: .seconds(5)) } catch { break }
                    continuation.yield(())
                }
            }
            continuation.onTermination = { _ in
                eventTask.cancel()
                safetyTask.cancel()
            }
        }

        for await _ in wakeStream {
            if Task.isCancelled || ContinuousClock.now >= deadline { break }
            await model.refresh(includePlugins: false)
            if checkTrackedCompletion() { break }
        }
    }
}
#endif
