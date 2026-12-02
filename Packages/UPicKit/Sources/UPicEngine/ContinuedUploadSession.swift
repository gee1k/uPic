import UPicLocalization
#if os(iOS) && !targetEnvironment(macCatalyst)
import BackgroundTasks
import Foundation
import UIKit

/// Runtime for one user-started upload batch in the containing app. Transfers
/// remain in a default/ephemeral URLSession so their redirect delegate is honored.
/// The system can expire this runtime or terminate the app; it is not a transfer
/// daemon and cannot promise completion after process termination.
@available(iOS 26.0, *)
@available(iOSApplicationExtension, unavailable, message: "Only the containing app manages continued upload runtime.")
@MainActor
public final class ContinuedUploadSession {
    public static let shared = ContinuedUploadSession()

    public enum Failure: LocalizedError, Sendable {
        case notRegistered, invalidConfiguration, alreadyRunning, foregroundRequired
        case capacityUnavailable, unavailable, permissionDenied, submissionFailed

        public var errorDescription: String? {
            switch self {
            case .notRegistered: L10n.tr("尚未注册后台上传任务；保持 uPic 在前台可继续上传。")
            case .invalidConfiguration: L10n.tr("后台上传配置无效；保持 uPic 在前台可继续上传。")
            case .alreadyRunning: L10n.tr("已有一批上传正在使用后台运行时间。")
            case .foregroundRequired: L10n.tr("请在 uPic 前台发起上传，才能申请继续在后台运行。")
            case .capacityUnavailable: L10n.tr("系统暂未提供后台运行时间；请保持 uPic 在前台继续上传。")
            case .unavailable: L10n.tr("当前设备或系统设置不支持后台继续上传；请保持 uPic 在前台。")
            case .permissionDenied: L10n.tr("系统未允许此次后台上传；请保持 uPic 在前台继续上传。")
            case .submissionFailed: L10n.tr("未能申请后台运行时间；请保持 uPic 在前台继续上传。")
            }
        }
    }

    private struct Work {
        let token: UUID
        let title: String
        var completed: Double
        var total: Double
        var onExpiration: (@MainActor @Sendable () async -> Void)?
        var finishedBeforeDelivery: Bool?
        var expiring = false
    }

    private var identifier: String?
    private var task: BGContinuedProcessingTask?
    private var work: Work?

    public var isActive: Bool { work != nil && work?.finishedBeforeDelivery == nil && work?.expiring == false }
    private init() {}

    /// Register once with a static identifier also listed in the main app's
    /// BGTaskSchedulerPermittedIdentifiers. Repeated calls for that ID are safe.
    /// WWDC25 session 227 explicitly supports static identifiers for these tasks.
    public func register(for identifier: String) throws {
        if let registered = self.identifier {
            guard registered == identifier else { throw Failure.invalidConfiguration }
            return
        }
        guard let bundleID = Bundle.main.bundleIdentifier,
              identifier.hasPrefix(bundleID + "."), !identifier.contains("*"),
              let permitted = Bundle.main.object(forInfoDictionaryKey: "BGTaskSchedulerPermittedIdentifiers") as? [String],
              permitted.contains(identifier) else { throw Failure.invalidConfiguration }

        let registered = BGTaskScheduler.shared.register(forTaskWithIdentifier: identifier, using: .main) { [weak self] task in
            // The scheduler uses the explicitly supplied main operation queue.
            MainActor.assumeIsolated {
                guard let self, let continued = task as? BGContinuedProcessingTask else {
                    task.setTaskCompleted(success: false)
                    return
                }
                self.receive(continued)
            }
        }
        guard registered else { throw Failure.invalidConfiguration }
        self.identifier = identifier
    }

    /// Call only for an explicit foreground upload action. Submission uses .fail
    /// so lack of capacity is reported immediately rather than silently queueing.
    /// A thrown error does not cancel uploads; the caller can continue in front.
    public func begin(title: String, count: Int,
                      onExpiration: @escaping @MainActor @Sendable () async -> Void) throws {
        guard let identifier else { throw Failure.notRegistered }
        guard work == nil else { throw Failure.alreadyRunning }
        guard UIApplication.shared.applicationState == .active else { throw Failure.foregroundRequired }
        guard count > 0, !title.isEmpty else { throw Failure.invalidConfiguration }

        work = Work(token: UUID(), title: title, completed: 0, total: min(Double(count), 1_000_000_000), onExpiration: onExpiration)
        let request = BGContinuedProcessingTaskRequest(identifier: identifier, title: title, subtitle: L10n.tr("准备上传 \(count) 个文件"))
        request.strategy = .fail
        // Default resources allow CPU and network. No GPU entitlement is needed.
        do { try BGTaskScheduler.shared.submit(request) }
        catch {
            work = nil
            let error = error as NSError
            guard error.domain == BGTaskScheduler.errorDomain else { throw Failure.submissionFailed }
            switch error.code {
            case BGTaskScheduler.Error.Code.immediateRunIneligible.rawValue,
                 BGTaskScheduler.Error.Code.tooManyPendingTaskRequests.rawValue: throw Failure.capacityUnavailable
            case BGTaskScheduler.Error.Code.unavailable.rawValue: throw Failure.unavailable
            case BGTaskScheduler.Error.Code.notPermitted.rawValue: throw Failure.permissionDenied
            default: throw Failure.submissionFailed
            }
        }
    }

    /// Fractional file counts are supported: include each active file's transfer
    /// progress so a large single upload does not appear stalled to the system.
    public func update(completed: Double, total: Double) {
        guard completed.isFinite, total.isFinite, total > 0, var work,
              work.finishedBeforeDelivery == nil, !work.expiring else { return }
        work.total = min(total, 1_000_000_000)
        work.completed = min(max(0, completed), work.total)
        self.work = work
        publishProgress()
    }

    public func finish(success: Bool) {
        guard var work else { return }
        work.onExpiration = nil
        if let task {
            self.task = nil
            self.work = nil
            if success { task.progress.completedUnitCount = task.progress.totalUnitCount }
            task.setTaskCompleted(success: success)
        } else {
            // A small upload may finish before the main-queue launch callback.
            // Keep the outcome until that callback, then complete exactly once.
            work.finishedBeforeDelivery = success
            self.work = work
        }
    }

    private func receive(_ task: BGContinuedProcessingTask) {
        guard task.identifier == identifier, let work, self.task == nil else {
            task.setTaskCompleted(success: false)
            return
        }
        if let result = work.finishedBeforeDelivery {
            self.work = nil
            task.setTaskCompleted(success: result)
            return
        }
        self.task = task
        let token = work.token
        task.expirationHandler = { [weak self] in
            Task { @MainActor in await self?.expire(token: token) }
        }
        publishProgress()
    }

    private func publishProgress() {
        guard let task, let work else { return }
        task.progress.totalUnitCount = max(1, Int64(work.total * 1000))
        task.progress.completedUnitCount = Int64(work.completed * 1000)
        task.updateTitle(work.title, subtitle: L10n.tr("已完成 \(Int(work.completed)) / \(Int(work.total)) 个文件"))
    }

    private func expire(token: UUID) async {
        guard work?.token == token, work?.expiring == false else { return }
        work?.expiring = true
        let cleanup = work?.onExpiration
        work?.onExpiration = nil
        // The caller cancels its native transfers and records unresolved results
        // before we tell the system that runtime can be reclaimed.
        await cleanup?()
        guard work?.token == token else { return }
        finish(success: false)
    }
}
#endif
