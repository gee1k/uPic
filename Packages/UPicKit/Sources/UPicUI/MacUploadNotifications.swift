#if os(macOS)
import AppKit
import Observation
import SwiftUI
import UserNotifications
import UPicDomain
import UPicLocalization

/// The main app owns notification consent and completion presentation. Merely
/// opening a library never asks for permission or replays historical uploads.
@MainActor @Observable public final class MacUploadNotifications: NSObject, UNUserNotificationCenterDelegate {
    public static let shared = MacUploadNotifications()
    public private(set) var authorizationStatus: UNAuthorizationStatus = .notDetermined
    public private(set) var bannersEnabled = false
    public private(set) var requestingAuthorization = false
    public private(set) var errorMessage: String?
    @ObservationIgnored private weak var model: AppModel?
    @ObservationIgnored private var revealUploads: (() -> Void)?
    @ObservationIgnored private var authorizationTask: Task<Bool, Never>?
    @ObservationIgnored private var tracker = UploadCompletionTracker()
    @ObservationIgnored private var observing = false
    @ObservationIgnored private var shareReceipts: [ShareNotificationReceipt] = []
    @ObservationIgnored private var deliveringAttempts: Set<UUID> = []
    private let center = UNUserNotificationCenter.current()
    private let inbox = FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: "group.svend.uPic")
        .map { ShareNotificationInbox(directory: $0.appendingPathComponent("UploadNotifications", isDirectory: true)) }

    public func start(model: AppModel, revealUploads: @escaping () -> Void) {
        guard !observing else { return }
        self.model = model
        self.revealUploads = revealUploads
        center.delegate = self
        observing = true
        // Main-app admission is shared by file selection, Finder, screenshots,
        // paste and retry. Record it before refresh, including very fast uploads.
        let previous = model.prepareContinuedUpload
        model.prepareContinuedUpload = { [weak self] ids, generation in
            previous?(ids, generation)
            guard let self, self.observing, !ids.isEmpty else { return }
            self.tracker.admit(ids, generation: generation)
            Task { _ = await self.requestAuthorizationIfNeeded() }
        }
        observeModel()
        Task { await refreshSettings() }
    }

    public func refreshSettings() async {
        let settings = await center.notificationSettings()
        authorizationStatus = settings.authorizationStatus
        bannersEnabled = settings.alertSetting == .enabled
    }

    /// Reuses one in-flight request, so a quick upload cannot finish before the
    /// user's first consent response and silently lose its completion banner.
    @discardableResult public func requestAuthorizationIfNeeded() async -> Bool {
        if let authorizationTask { return await authorizationTask.value }
        let task = Task { @MainActor in
            requestingAuthorization = true
            defer { requestingAuthorization = false; authorizationTask = nil }
            await refreshSettings()
            if authorizationStatus == .notDetermined {
                do {
                    _ = try await center.requestAuthorization(options: [.alert, .sound])
                    errorMessage = nil
                } catch {
                    errorMessage = L10n.tr("无法开启上传通知，请稍后重试。")
                }
                await refreshSettings()
            }
            return authorizationStatus == .authorized || authorizationStatus == .provisional
        }
        authorizationTask = task
        return await task.value
    }

    public func openSystemSettings() {
        guard let url = URL(string: "x-apple.systempreferences:com.apple.Notifications-Settings.extension") else { return }
        NSWorkspace.shared.open(url)
    }

    /// A wake URL grants no file access or upload authority. It only asks the
    /// existing queue observer to load durable share admission metadata.
    public func receive(_ urls: [URL]) {
        guard urls.contains(where: { ShareNotificationInbox.receiptID(from: $0) != nil }) else { return }
        processSnapshot()
        Task { await model?.refresh() }
    }

    /// Exactly one observation chain is registered at start. Wake requests only
    /// process existing state; registering here again would multiply observers.
    private func observeModel() {
        guard observing, let model else { return }
        withObservationTracking {
            _ = model.snapshot
            _ = model.snapshotGeneration
        } onChange: { [weak self] in
            Task { @MainActor in self?.observeModel() }
        }
        processSnapshot()
    }

    private func processSnapshot() {
        guard observing, let model else { return }
        if let generation = model.snapshotGeneration, let inbox, let pending = try? inbox.pending() {
            shareReceipts = pending.filter { $0.generation == generation }
            for receipt in shareReceipts { tracker.admit(receipt.jobIDs, generation: generation) }
        }
        let completions = tracker.observe(jobs: model.snapshot.jobs, generation: model.snapshotGeneration)
        consumeCancelledReceipts(jobs: model.snapshot.jobs)
        if model.snapshot.jobs.contains(where: { !$0.state.isTerminal }) {
            Task { _ = await requestAuthorizationIfNeeded() }
        }
        for completion in completions {
            let generation = model.snapshotGeneration
            Task { await deliver(completion, generation: generation) }
        }
    }

    private func deliver(_ completion: UploadCompletion, generation: UUID?) async {
        let attempts = Set(completion.jobs.map(\.executionAttemptID))
        guard deliveringAttempts.isDisjoint(with: attempts) else { return }
        deliveringAttempts.formUnion(attempts)
        defer { deliveringAttempts.subtract(attempts) }
        let allowed = await requestAuthorizationIfNeeded()
        guard model?.snapshotGeneration == generation else { return }
        guard allowed else { consumeShareReceipts(for: completion); return }
        let content = UNMutableNotificationContent()
        if completion.uncertain > 0 {
            content.title = L10n.tr("上传结果待确认")
            content.body = L10n.tr("请在 uPic 中检查上传结果，避免重复上传。")
        } else if completion.failed > 0 {
            content.title = completion.succeeded > 0 ? L10n.tr("部分文件上传失败") : L10n.tr("上传失败")
            content.body = L10n.tr("\(completion.succeeded) 个已上传，\(completion.failed) 个失败")
        } else {
            content.title = L10n.tr("上传完成")
            if completion.jobs.count == 1, let job = completion.jobs.first {
                if let savings = CompressionSavingsFormatter.format(for: job) {
                    content.body = L10n.tr("“\(job.filename)”已上传到“\(job.destination.name)”（\(savings)）。")
                } else {
                    content.body = L10n.tr("“\(job.filename)”已上传到“\(job.destination.name)”。")
                }
            } else if completion.cancelled > 0 {
                content.body = L10n.tr("\(completion.succeeded) 个已上传，其余已取消")
            } else if let aggregateSavings = CompressionSavingsFormatter.formatAggregate(for: completion.jobs) {
                content.body = L10n.tr("已上传 \(completion.succeeded) 个文件（\(aggregateSavings)）")
            } else {
                content.body = L10n.tr("已上传 \(completion.succeeded) 个文件")
            }
        }
        content.sound = .default
        // Do not include credentials, public URLs or raw provider responses in
        // a notification visible on the lock screen.
        // The same durable attempt reuses its system identifier after a crash
        // between submission and receipt removal, instead of creating duplicates.
        let id = completion.notificationIdentifier
        do {
            let delivered = await center.deliveredNotifications()
            let pending = await center.pendingNotificationRequests()
            guard model?.snapshotGeneration == generation else { return }
            if !delivered.contains(where: { $0.request.identifier == id }) && !pending.contains(where: { $0.identifier == id }) {
                try await center.add(UNNotificationRequest(identifier: id, content: content, trigger: nil))
            }
            consumeShareReceipts(for: completion)
        }
        catch {
            // Keep durable receipts until the system accepts delivery. A later
            // queue refresh retries a transient center error with the same ID.
            if model?.snapshotGeneration == generation { tracker.retryDelivery(of: completion) }
            errorMessage = L10n.tr("无法显示上传通知，请检查系统通知设置。")
        }
    }

    private func consumeShareReceipts(for completion: UploadCompletion) {
        let ids = Set(completion.jobs.map(\.id))
        for receipt in shareReceipts where Set(receipt.jobIDs).isSubset(of: ids) {
            try? inbox?.remove(receipt.id)
        }
    }

    private func consumeCancelledReceipts(jobs: [UPicDomain.UploadJob]) {
        let states = Dictionary(uniqueKeysWithValues: jobs.map { ($0.id, $0.state) })
        for receipt in shareReceipts where receipt.jobIDs.allSatisfy({ states[$0] == .cancelled }) {
            try? inbox?.remove(receipt.id)
        }
    }

    public nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter,
        willPresent notification: UNNotification) async -> UNNotificationPresentationOptions {
        [.banner, .list, .sound]
    }

    public nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter,
        didReceive response: UNNotificationResponse) async {
        await MainActor.run { self.revealUploads?() }
    }
}

/// Reads system consent rather than storing a switch that could falsely claim
/// notifications are enabled. Denied users can recover without reinstalling.
struct MacUploadNotificationControl: View {
    @State private var notifications = MacUploadNotifications.shared
    var body: some View {
        HStack(spacing: 12) {
            HStack(spacing: 6) {
                Circle()
                    .fill(statusColor)
                    .frame(width: 7, height: 7)
                    .accessibilityHidden(true)
                Text(status)
                    .foregroundStyle(isFullyEnabled ? .primary : .secondary)
                    .accessibilityIdentifier("settings.uploadNotificationStatus")
            }
            Button(notifications.authorizationStatus == .notDetermined ? L10n.tr("开启通知…") : L10n.tr("通知设置…")) {
                if notifications.authorizationStatus == .notDetermined {
                    Task { await notifications.requestAuthorizationIfNeeded() }
                } else { notifications.openSystemSettings() }
            }.controlSize(.small).disabled(notifications.requestingAuthorization)
                .accessibilityIdentifier("settings.manageUploadNotifications")
        }
        .task { await notifications.refreshSettings() }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            Task { await notifications.refreshSettings() }
        }
    }
    private var isFullyEnabled: Bool {
        switch notifications.authorizationStatus {
        case .authorized, .provisional, .ephemeral: notifications.bannersEnabled
        default: false
        }
    }
    private var statusColor: Color {
        switch notifications.authorizationStatus {
        case .authorized, .provisional, .ephemeral:
            notifications.bannersEnabled ? .green : .orange
        case .denied: .orange
        default: Color.secondary.opacity(0.45)
        }
    }
    private var status: String {
        switch notifications.authorizationStatus {
        case .notDetermined: L10n.tr("尚未开启")
        case .denied: L10n.tr("未允许通知")
        case .authorized, .provisional, .ephemeral:
            notifications.bannersEnabled ? L10n.tr("已启用") : L10n.tr("横幅未开启")
        @unknown default: L10n.tr("请检查系统设置")
        }
    }
}
#endif
