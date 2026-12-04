#if os(macOS)
import AppKit
import Observation
import SwiftUI
import UniformTypeIdentifiers
import UserNotifications
import UPicDomain
import UPicLocalization

enum MacUploadNotificationCategory {
    static let singleCopyURL = "upload.single.copyURL"
    static let singleCopyMarkdown = "upload.single.copyMarkdown"
    static let batchCopyURL = "upload.batch.copyURL"
    static let batchCopyMarkdown = "upload.batch.copyMarkdown"
    static let recordIDsUserInfoKey = "recordIDs"

    enum Action {
        static let copyURL = "upload.action.copyURL"
        static let copyMarkdown = "upload.action.copyMarkdown"
        static let copyAllURL = "upload.action.copyAllURL"
        static let copyAllMarkdown = "upload.action.copyAllMarkdown"
        static let openBrowser = "upload.action.openBrowser"
    }

    static func makeCategories() -> Set<UNNotificationCategory> {
        let copyURL = UNNotificationAction(
            identifier: Action.copyURL,
            title: L10n.tr("复制链接"),
            options: []
        )
        let copyMarkdown = UNNotificationAction(
            identifier: Action.copyMarkdown,
            title: L10n.tr("复制 \(OutputFormat.markdown.label)"),
            options: []
        )
        let copyAllURL = UNNotificationAction(
            identifier: Action.copyAllURL,
            title: L10n.tr("复制全部链接"),
            options: []
        )
        let copyAllMarkdown = UNNotificationAction(
            identifier: Action.copyAllMarkdown,
            title: L10n.tr("复制全部 Markdown"),
            options: []
        )
        let openBrowser = UNNotificationAction(
            identifier: Action.openBrowser,
            title: L10n.tr("在浏览器中打开"),
            options: []
        )
        return [
            UNNotificationCategory(identifier: singleCopyURL, actions: [copyURL, openBrowser], intentIdentifiers: []),
            UNNotificationCategory(identifier: singleCopyMarkdown, actions: [copyMarkdown, openBrowser], intentIdentifiers: []),
            UNNotificationCategory(identifier: batchCopyURL, actions: [copyAllURL], intentIdentifiers: []),
            UNNotificationCategory(identifier: batchCopyMarkdown, actions: [copyAllMarkdown], intentIdentifiers: [])
        ]
    }
}

struct MacUploadNotificationPayload: Equatable, Sendable {
    let title: String
    let subtitle: String
    let body: String
    let categoryIdentifier: String?
    let succeededRecordIDs: [UUID]
}

enum MacUploadNotificationFormatter {
    static let maxFilenameLength = 28

    private static let imageExtensions: Set<String> = [
        "png", "jpg", "jpeg", "gif", "webp", "heic", "heif", "avif",
        "bmp", "tif", "tiff", "svg", "ico"
    ]

    static func isOpaqueGeneratedFilename(_ filename: String) -> Bool {
        let stem = (filename as NSString).deletingPathExtension
        guard !stem.isEmpty else { return false }
        if UUID(uuidString: stem) != nil { return true }
        return stem.count == 32 && stem.unicodeScalars.allSatisfy(isASCIIHex)
    }

    static func displayFilename(_ filename: String, maxLength: Int = maxFilenameLength) -> String {
        guard filename.count > maxLength, maxLength >= 12 else { return filename }
        let suffixCount = min(12, maxLength / 2 - 1)
        let prefixCount = maxLength - suffixCount - 1
        return "\(filename.prefix(prefixCount))…\(filename.suffix(suffixCount))"
    }

    static func format(
        _ completion: UploadCompletion,
        recordsByID: [UUID: UploadRecord],
        copiedToClipboard: Bool,
        outputFormat: OutputFormat
    ) -> MacUploadNotificationPayload {
        let subtitle = destinationSubtitle(for: completion.jobs)

        if completion.uncertain > 0 {
            return MacUploadNotificationPayload(
                title: L10n.tr("上传结果待确认"),
                subtitle: subtitle,
                body: L10n.tr("请在 uPic 中检查上传结果，避免重复上传。"),
                categoryIdentifier: nil,
                succeededRecordIDs: []
            )
        }

        if completion.failed > 0 {
            if completion.succeeded > 0 {
                return MacUploadNotificationPayload(
                    title: L10n.tr("部分文件上传失败"),
                    subtitle: subtitle,
                    body: L10n.tr("\(completion.succeeded) 个已上传，\(completion.failed) 个失败"),
                    categoryIdentifier: nil,
                    succeededRecordIDs: []
                )
            }
            if completion.jobs.count == 1, let job = completion.jobs.first {
                let label = itemLabel(for: job, record: recordsByID[job.id]).text
                return MacUploadNotificationPayload(
                    title: L10n.tr("上传失败"),
                    subtitle: subtitle,
                    body: L10n.tr("\(label) · 点击查看详情"),
                    categoryIdentifier: nil,
                    succeededRecordIDs: []
                )
            }
            return MacUploadNotificationPayload(
                title: L10n.tr("上传失败"),
                subtitle: subtitle,
                body: completion.failed == 1
                    ? L10n.tr("1 个文件上传失败 · 点击查看详情")
                    : L10n.tr("\(completion.failed) 个文件上传失败 · 点击查看详情"),
                categoryIdentifier: nil,
                succeededRecordIDs: []
            )
        }

        let succeededJobs = completion.jobs.filter { $0.state == .succeeded }
        let succeededIDs = succeededJobs.map(\.id)

        if succeededJobs.count == 1, let job = succeededJobs.first {
            let record = recordsByID[job.id]
            let title = copiedToClipboard ? singleCopiedTitle(for: outputFormat) : L10n.tr("上传完成")
            let item = itemLabel(for: job, record: record)
            let savings = CompressionSavingsFormatter.format(for: job)
            let sizeText = byteCountText(job.uploadedByteCount ?? record?.byteCount ?? job.originalByteCount)

            let body: String
            if completion.cancelled > 0 {
                let cancelledLine = L10n.tr("其余 \(completion.cancelled) 个已取消")
                let primary: String
                if let savings {
                    primary = savings
                } else if item.isOpaque, let sizeText {
                    primary = "\(item.text) · \(sizeText)"
                } else {
                    primary = item.text
                }
                body = "\(primary)\n\(cancelledLine)"
            } else if let savings {
                body = "\(item.text)\n\(savings)"
            } else if item.isOpaque, let sizeText {
                body = "\(item.text) · \(sizeText)"
            } else {
                body = item.text
            }

            let category = (copiedToClipboard && outputFormat == .url)
                ? MacUploadNotificationCategory.singleCopyMarkdown
                : MacUploadNotificationCategory.singleCopyURL
            return MacUploadNotificationPayload(
                title: title,
                subtitle: subtitle,
                body: body,
                categoryIdentifier: category,
                succeededRecordIDs: succeededIDs
            )
        }

        let title = copiedToClipboard
            ? L10n.tr("已上传 \(succeededJobs.count) 个文件 · 已复制")
            : L10n.tr("已上传 \(succeededJobs.count) 个文件")
        let savings = CompressionSavingsFormatter.formatAggregate(for: succeededJobs)

        let body: String
        if completion.cancelled > 0 {
            let cancelledLine = L10n.tr("其余 \(completion.cancelled) 个已取消")
            body = savings.map { "\($0)\n\(cancelledLine)" } ?? cancelledLine
        } else if let savings {
            body = savings
        } else if let firstJob = succeededJobs.first {
            let firstItem = itemLabel(for: firstJob, record: recordsByID[firstJob.id])
            if !firstItem.isOpaque {
                body = L10n.tr("\(firstItem.text) 等 \(succeededJobs.count) 个文件")
            } else {
                let allImages = succeededJobs.allSatisfy { isImageJob($0, record: recordsByID[$0.id]) }
                let countText = allImages
                    ? L10n.tr("共 \(succeededJobs.count) 张图片")
                    : L10n.tr("共 \(succeededJobs.count) 个文件")
                let totalBytes = succeededJobs.compactMap {
                    $0.uploadedByteCount ?? recordsByID[$0.id]?.byteCount ?? $0.originalByteCount
                }.reduce(0, +)
                if let totalSize = byteCountText(totalBytes) {
                    body = "\(countText) · \(totalSize)"
                } else {
                    body = countText
                }
            }
        } else {
            body = ""
        }

        let category = (copiedToClipboard && outputFormat == .url)
            ? MacUploadNotificationCategory.batchCopyMarkdown
            : MacUploadNotificationCategory.batchCopyURL
        return MacUploadNotificationPayload(
            title: title,
            subtitle: subtitle,
            body: body,
            categoryIdentifier: category,
            succeededRecordIDs: succeededIDs
        )
    }

    private static func singleCopiedTitle(for format: OutputFormat) -> String {
        switch format {
        case .markdown: L10n.tr("已上传并复制 Markdown")
        case .html: L10n.tr("已上传并复制 HTML")
        case .url, .custom: L10n.tr("已上传并复制链接")
        }
    }

    private static func itemLabel(for job: UploadJob, record: UploadRecord?) -> (text: String, isOpaque: Bool) {
        guard isOpaqueGeneratedFilename(job.filename) else {
            return (displayFilename(job.filename), false)
        }
        let isImage = isImageJob(job, record: record)
        if let ext = formattedExtensionLabel(for: job, record: record) {
            return (isImage ? L10n.tr("\(ext) 图片") : L10n.tr("\(ext) 文件"), true)
        }
        return (isImage ? L10n.tr("图片文件") : L10n.tr("文件"), true)
    }

    private static func isImageJob(_ job: UploadJob, record: UploadRecord?) -> Bool {
        if let mime = record?.mimeType.lowercased(), mime.hasPrefix("image/") {
            return true
        }
        let uploadExt = (job.effectiveUploadFilename as NSString).pathExtension.lowercased()
        if imageExtensions.contains(uploadExt) { return true }
        let originalExt = (job.filename as NSString).pathExtension.lowercased()
        return imageExtensions.contains(originalExt)
    }

    private static func formattedExtensionLabel(for job: UploadJob, record: UploadRecord?) -> String? {
        let rawExt: String
        let uploadExt = (job.effectiveUploadFilename as NSString).pathExtension.trimmingCharacters(in: .whitespacesAndNewlines)
        if !uploadExt.isEmpty {
            rawExt = uploadExt
        } else {
            let originalExt = (job.filename as NSString).pathExtension.trimmingCharacters(in: .whitespacesAndNewlines)
            if !originalExt.isEmpty {
                rawExt = originalExt
            } else if let mime = record?.mimeType, let inferred = UTType(mimeType: mime)?.preferredFilenameExtension {
                rawExt = inferred
            } else {
                return nil
            }
        }
        switch rawExt.lowercased() {
        case "jpg", "jpeg": return "JPG"
        case "png": return "PNG"
        case "webp": return "WebP"
        case "heic": return "HEIC"
        case "heif": return "HEIF"
        case "gif": return "GIF"
        case "avif": return "AVIF"
        case "svg": return "SVG"
        case "pdf": return "PDF"
        case "tif", "tiff": return "TIFF"
        default: return rawExt.uppercased()
        }
    }

    private static func destinationSubtitle(for jobs: [UploadJob]) -> String {
        var seen: Set<String> = []
        var names: [String] = []
        for job in jobs {
            let name = job.destination.name.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !name.isEmpty, seen.insert(name).inserted else { continue }
            names.append(name)
        }
        return names.joined(separator: " · ")
    }

    private static func byteCountText(_ byteCount: Int64?) -> String? {
        guard let byteCount, byteCount > 0 else { return nil }
        return ByteCountFormatter.string(fromByteCount: byteCount, countStyle: .file)
    }

    private static func isASCIIHex(_ scalar: UnicodeScalar) -> Bool {
        switch scalar.value {
        case 48...57, 65...70, 97...102: true
        default: false
        }
    }
}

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
        center.setNotificationCategories(MacUploadNotificationCategory.makeCategories())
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
        guard let model, model.snapshotGeneration == generation else { return }
        guard allowed else { consumeShareReceipts(for: completion); return }

        let recordsByID = Dictionary(uniqueKeysWithValues: model.snapshot.records.map { ($0.id, $0) })
        let copied = model.autoCopiedBatchIDs.contains(completion.batchID)
        let payload = MacUploadNotificationFormatter.format(
            completion,
            recordsByID: recordsByID,
            copiedToClipboard: copied,
            outputFormat: model.snapshot.preferences.outputFormat
        )

        let content = UNMutableNotificationContent()
        content.title = payload.title
        content.subtitle = payload.subtitle
        content.body = payload.body
        content.sound = .default
        // Do not include credentials, public URLs or raw provider responses in
        // a notification visible on the lock screen. Actions resolve local
        // records by opaque UUID at interaction time.
        if let categoryIdentifier = payload.categoryIdentifier, !payload.succeededRecordIDs.isEmpty {
            content.categoryIdentifier = categoryIdentifier
            content.userInfo = [
                MacUploadNotificationCategory.recordIDsUserInfoKey: payload.succeededRecordIDs.map(\.uuidString)
            ]
        }

        let succeededRecords = payload.succeededRecordIDs.compactMap { recordsByID[$0] }

        // The same durable attempt reuses its system identifier after a crash
        // between submission and receipt removal, instead of creating duplicates.
        let id = completion.notificationIdentifier
        var tempAttachmentURL: URL?
        do {
            let delivered = await center.deliveredNotifications()
            let pending = await center.pendingNotificationRequests()
            guard model.snapshotGeneration == generation else { return }
            if !delivered.contains(where: { $0.request.identifier == id }) && !pending.contains(where: { $0.identifier == id }) {
                if let built = await makeThumbnailAttachment(for: succeededRecords, generation: generation, model: model) {
                    tempAttachmentURL = built.tempURL
                    content.attachments = [built.attachment]
                }
                guard model.snapshotGeneration == generation else {
                    if let tempAttachmentURL { try? FileManager.default.removeItem(at: tempAttachmentURL) }
                    return
                }
                try await center.add(UNNotificationRequest(identifier: id, content: content, trigger: nil))
            }
            consumeShareReceipts(for: completion)
        }
        catch {
            if let tempAttachmentURL { try? FileManager.default.removeItem(at: tempAttachmentURL) }
            // Keep durable receipts until the system accepts delivery. A later
            // queue refresh retries a transient center error with the same ID.
            if model.snapshotGeneration == generation { tracker.retryDelivery(of: completion) }
            errorMessage = L10n.tr("无法显示上传通知，请检查系统通知设置。")
        }
    }

    private func makeThumbnailAttachment(
        for records: [UploadRecord],
        generation: UUID?,
        model: AppModel
    ) async -> (attachment: UNNotificationAttachment, tempURL: URL)? {
        guard let generation,
              let record = records.first(where: { $0.thumbnailPurgedAt == nil && $0.thumbnailName != nil }),
              let data = try? await model.store.thumbnailData(for: record, expectedGeneration: generation),
              !data.isEmpty else {
            return nil
        }
        let tempURL = FileManager.default.temporaryDirectory
            .appendingPathComponent("upic-notif-\(UUID().uuidString).jpg")
        do {
            try data.write(to: tempURL, options: .atomic)
            let options: [AnyHashable: Any] = [
                UNNotificationAttachmentOptionsTypeHintKey: UTType.jpeg.identifier
            ]
            let attachment = try UNNotificationAttachment(
                identifier: "thumbnail.\(record.id.uuidString)",
                url: tempURL,
                options: options
            )
            return (attachment, tempURL)
        } catch {
            try? FileManager.default.removeItem(at: tempURL)
            return nil
        }
    }

    private func handleResponse(actionIdentifier: String, rawRecordIDs: [String]) async {
        if actionIdentifier == UNNotificationDismissActionIdentifier { return }
        if actionIdentifier == UNNotificationDefaultActionIdentifier {
            revealUploads?()
            return
        }
        guard let model else {
            revealUploads?()
            return
        }
        let ids = rawRecordIDs.compactMap(UUID.init(uuidString:))
        var records = resolveRecords(ids: ids, in: model.snapshot.records)
        if records.isEmpty, !ids.isEmpty {
            await model.refresh()
            records = resolveRecords(ids: ids, in: model.snapshot.records)
        }
        guard !records.isEmpty else {
            revealUploads?()
            return
        }

        switch actionIdentifier {
        case MacUploadNotificationCategory.Action.copyURL,
             MacUploadNotificationCategory.Action.copyAllURL:
            let text = records.map { model.output(for: $0, format: .url) }.joined(separator: "\n")
            if !text.isEmpty, model.copy(text) {
                model.uploadNotice = L10n.tr("已复制 \(records.count) 个链接")
            }
        case MacUploadNotificationCategory.Action.copyMarkdown,
             MacUploadNotificationCategory.Action.copyAllMarkdown:
            let text = records.map { model.output(for: $0, format: .markdown) }.joined(separator: "\n")
            if !text.isEmpty, model.copy(text) {
                model.uploadNotice = L10n.tr("已复制 \(records.count) 个链接")
            }
        case MacUploadNotificationCategory.Action.openBrowser:
            if let first = records.first {
                let formatted = model.output(for: first, format: .url)
                let candidate = URL(string: formatted) ?? URL(string: first.url)
                if let url = candidate, HistoryPreviewRequest.isPublicLink(url) {
                    NSWorkspace.shared.open(url)
                }
            }
        default:
            revealUploads?()
        }
    }

    private func resolveRecords(ids: [UUID], in records: [UploadRecord]) -> [UploadRecord] {
        let byID = Dictionary(uniqueKeysWithValues: records.map { ($0.id, $0) })
        return ids.compactMap { byID[$0] }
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
        let actionID = response.actionIdentifier
        let rawIDs = response.notification.request.content.userInfo[MacUploadNotificationCategory.recordIDsUserInfoKey] as? [String] ?? []
        await handleResponse(actionIdentifier: actionID, rawRecordIDs: rawIDs)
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
                    .fixedSize()
                    .accessibilityIdentifier("settings.uploadNotificationStatus")
            }
            Button(notifications.authorizationStatus == .notDetermined ? L10n.tr("开启通知…") : L10n.tr("通知设置…")) {
                if notifications.authorizationStatus == .notDetermined {
                    Task { await notifications.requestAuthorizationIfNeeded() }
                } else { notifications.openSystemSettings() }
            }.controlSize(.small).fixedSize().disabled(notifications.requestingAuthorization)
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
