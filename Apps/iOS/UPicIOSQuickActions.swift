#if os(iOS)
import Foundation
import UIKit
import UPicDomain
import UPicEngine
import UPicLocalization
import UPicUI

/// Handles sandbox-safe `upic://` automation routes on iOS (invoked by Control Center
/// widgets, Home Screen widgets, or external triggers). Never accepts local file paths.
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
        case "history", "open":
            Task { await model.prepareAutomaticSync() }
        default:
            break
        }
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
                defaultID: model.snapshot.preferences.defaultDestinationID,
                destinations: model.destinations
            )
        }
        let state = model.configurationState(for: destination)
        guard state == .ready else {
            throw UPicError.message(state.uploadIssue)
        }
        await model.entitlements.refresh()
        try Task.checkCancellation()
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
        let ids = await model.upload(urls, to: destination, expectedGeneration: generation)
        guard !ids.isEmpty else { return }

        let tracked = Set(ids)
        while !Task.isCancelled {
            await model.refresh()
            guard model.snapshotGeneration == generation else { return }
            let jobs = model.snapshot.jobs.filter { tracked.contains($0.id) }
            guard !jobs.isEmpty else { return }
            if jobs.allSatisfy(\.state.isTerminal) {
                let ordered = jobs.filter { $0.state == .succeeded && $0.resultURL != nil }
                    .sorted { $0.position < $1.position }
                if !ordered.isEmpty {
                    let preferences = model.snapshot.preferences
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
                    let copied = !formatted.isEmpty && model.copy(formatted)
                    if copied {
                        model.uploadNotice = L10n.tr("已复制 \(ordered.count) 个链接")
                    }
                    UPicUploadActivityManager.shared.observe(
                        jobs: model.snapshot.jobs,
                        generation: generation,
                        destinations: model.destinations,
                        copiedLinkAvailable: copied
                    )
                }
                UPicWidgetSnapshotPublisher.shared.publish(from: model, force: true)
                return
            }
            do { try await Task.sleep(for: .milliseconds(350)) } catch { return }
        }
    }
}
#endif
