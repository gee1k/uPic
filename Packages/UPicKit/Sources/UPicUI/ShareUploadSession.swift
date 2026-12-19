import UPicLocalization
import Foundation
import Observation
import UPicEngine
import UPicData
import UPicDomain

/// Owns preparation and submission until it is safe to finish the extension.
@MainActor @Observable final class ShareUploadSession {
    enum Phase { case preparing, ready, submitting, submitted, accountChanged, closing, finished }

    let model: AppModel
    private let context: NSExtensionContext
    private(set) var phase = Phase.preparing
    private(set) var files: [URL] = []
    var customFilenames: [URL: String] = [:]
    var compressionOverride: Bool?
    private(set) var message: String?
    private(set) var jobIDs: Set<UUID> = []
    private(set) var jobGeneration: UUID?
    private(set) var submissionTarget: Destination?
    private(set) var ownJobs: [UploadJob] = []
    private(set) var successfulJobs: [UploadJob] = []
    private(set) var hasActiveUploads = false
    private(set) var retryingID: UUID?
    @ObservationIgnored private var initialGeneration: UUID?
    private var accountChanged = false
    @ObservationIgnored private var preparationStarted = false
    @ObservationIgnored private var observedJobs: [UUID: UploadJob] = [:]
    @ObservationIgnored private var admittedAttempts: [UUID: UUID] = [:]
    @ObservationIgnored private var preparationTask: Task<Void, Never>?
    @ObservationIgnored private var submissionTask: Task<Void, Never>?
    @ObservationIgnored private var closingTask: Task<Void, Never>?
    @ObservationIgnored private var cleanupTask: Task<Void, Never>?

    init(model: AppModel, context: NSExtensionContext) {
        self.model = model; self.context = context
        initialGeneration = model.snapshotGeneration
    }

    func observeJobs() {
        guard jobGeneration == model.snapshotGeneration else {
            if !ownJobs.isEmpty { ownJobs = [] }
            if !successfulJobs.isEmpty { successfulJobs = [] }
            if hasActiveUploads { hasActiveUploads = false }
            return
        }
        let latest = ShareAttemptPresentation.jobs(
            current: model.jobs,
            retained: observedJobs,
            admittedAttempts: admittedAttempts
        )
        observedJobs = Dictionary(uniqueKeysWithValues: latest.map { ($0.id, $0) })
        if ownJobs != latest {
            ownJobs = latest
        }
        let nextSuccessful = latest.filter { $0.state == .succeeded && $0.resultURL != nil }
        if successfulJobs != nextSuccessful {
            successfulJobs = nextSuccessful
        }
        let nextActive = latest.contains { !$0.state.isTerminal }
        if hasActiveUploads != nextActive {
            hasActiveUploads = nextActive
        }
    }
    func formattedOutput(format: OutputFormat? = nil, customTemplate: String? = nil) -> String {
        ShareCopyFormatting.renderBatch(successfulJobs, format: format, customTemplate: customTemplate, model: model)
    }
    func formattedOutput(for job: UploadJob, format: OutputFormat? = nil, customTemplate: String? = nil) -> String? {
        ShareCopyFormatting.render(job: job, format: format, customTemplate: customTemplate, model: model)
    }
    var selectedDestination: Destination? { submissionTarget ?? model.selectedDestination }
    var hasImageFiles: Bool {
        files.contains(where: UploadFiles.isProcessableImage)
    }
    var supportsCompressionToggle: Bool {
        guard phase == .ready || phase == .submitting, hasImageFiles, let destination = selectedDestination else { return false }
        return destination.imageOptions.outputFormat != .png
    }
    var isCompressionEnabled: Bool {
        get {
            if let compressionOverride { return compressionOverride }
            guard let options = selectedDestination?.imageOptions else { return false }
            switch options.outputFormat {
            case .original:
                return options.jpegQuality != nil
            case .jpeg, .webp, .avif:
                return true
            case .png:
                return false
            }
        }
        set { compressionOverride = newValue }
    }
    func resetCompressionOverride() {
        compressionOverride = nil
    }
    func effectiveDestination(from base: Destination) -> Destination {
        guard let override = compressionOverride else { return base }
        guard base.imageOptions.outputFormat != .png else { return base }
        var copy = base
        if override {
            if copy.imageOptions.outputFormat == .original {
                copy.imageOptions.outputFormat = .jpeg
            }
            if copy.imageOptions.jpegQuality == nil {
                copy.imageOptions.jpegQuality = 0.80
            }
        } else {
            copy.imageOptions.outputFormat = .original
            copy.imageOptions.jpegQuality = nil
            copy.imageOptions.convertHEICToJPEG = false
        }
        return copy
    }
    nonisolated static func sanitizedFilename(_ input: String, originalFilename: String) -> String {
        let trimmed = input.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return originalFilename }
        let cleaned = trimmed
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "\\", with: "_")
            .replacingOccurrences(of: ":", with: "_")
            .filter { !$0.isNewline && $0 != "\0" }
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleaned.isEmpty, cleaned != ".", cleaned != ".." else { return originalFilename }
        let originalExt = (originalFilename as NSString).pathExtension
        guard !originalExt.isEmpty else { return cleaned }
        return cleaned.lowercased().hasSuffix("." + originalExt.lowercased()) ? cleaned : cleaned + "." + originalExt
    }

    /// Keep successfully renamed items addressable when a later rename fails.
    /// The user can correct that item and submit again without losing the batch.
    func applyCustomFilenames() async throws -> [URL] {
        for index in files.indices {
            try Task.checkCancellation()
            let file = files[index]
            guard let raw = customFilenames[file] else { continue }
            let desired = Self.sanitizedFilename(raw, originalFilename: file.lastPathComponent)
            guard desired != file.lastPathComponent else { continue }
            let target = file.deletingLastPathComponent().appendingPathComponent(desired)
            do {
                try await Task.detached(priority: .userInitiated) {
                    try FileManager.default.moveItem(at: file, to: target)
                }.value
            } catch {
                throw UPicError.message(L10n.tr("无法重命名“\(file.lastPathComponent)”，请换一个文件名后重试。"))
            }
            files[index] = target
            customFilenames[file] = nil
            customFilenames[target] = raw
        }
        return files
    }

    var targetIssue: String? {
        // Once submitted, the target is the captured job configuration. A later
        // catalog/configuration refresh must not describe a different target.
        guard submissionTarget == nil else { return nil }
        guard let destination = selectedDestination else {
            return model.destinations.isEmpty ? L10n.tr("请先打开 uPic，在“上传目标”中添加配置，再重新分享。") : L10n.tr("请选择一个上传目标。")
        }
        switch model.configurationState(for: destination) {
        case .ready: return nil
        case .missing: return L10n.tr("配置或访问凭据尚未就绪。请打开 uPic，在“上传目标”中检查此目标，并等待 iCloud 同步完成。")
        case .invalidFileSaveRule: return L10n.tr("文件保存规则无效。请打开 uPic，在“上传目标”中调整后再重新分享。")
        case .pluginMissing: return L10n.tr("请打开 uPic，在“插件”中安装此目标需要的插件，再重新分享。")
        case .pluginDisabled: return L10n.tr("此插件已停用。请打开 uPic，在“插件”中启用后再重新分享。")
        case .permissionNeeded: return L10n.tr("请打开 uPic，在“插件”中确认此版本的权限，再重新分享。")
        }
    }
    var canSubmit: Bool {
        phase == .ready && !accountChanged && !files.isEmpty && targetIssue == nil
            && model.snapshotGeneration != nil && model.entitlements.canUpload
    }

    func prepare() async {
        guard !preparationStarted, phase == .preparing else { return }
        preparationStarted = true
        let task = Task { @MainActor in
            defer { preparationTask = nil }
            do {
                let received = try await SharedFiles.receive(context.inputItems)
                guard phase == .preparing, !Task.isCancelled else { SharedFiles.cleanUp(received); return }
                files = received; phase = .ready
            } catch is CancellationError {
                if phase == .preparing { phase = .ready }
            } catch {
                guard phase == .preparing else { return }
                // Preparation is atomic. Do not imply that an earlier supported
                // attachment was accepted when a later provider failed.
                let detail = (error as? UPicError)?.localizedDescription
                    ?? L10n.tr("部分文件暂时无法读取，请重新选择，或先将文件保存到“文件”后再分享。")
                message = L10n.tr("这批文件未上传。\(detail)")
                phase = .ready
            }
        }
        preparationTask = task
        await withTaskCancellationHandler { await task.value } onCancel: { task.cancel() }
    }

    func submit() {
        guard canSubmit, let selection = model.captureUploadSelection() else { return }
        guard initialGeneration == nil || initialGeneration == selection.generation else {
            Task { await generationChanged(to: selection.generation) }
            return
        }
        initialGeneration = selection.generation
        jobGeneration = selection.generation
        let targetDestination = effectiveDestination(from: selection.destination)
        submissionTarget = targetDestination
        message = nil; model.error = nil; phase = .submitting
        submissionTask = Task { @MainActor in
            defer { submissionTask = nil }
            let selectedFiles: [URL]
            do { selectedFiles = try await applyCustomFilenames() }
            catch {
                guard phase == .submitting, !Task.isCancelled else { return }
                submissionTarget = nil
                message = error.localizedDescription
                phase = .ready
                return
            }
            guard !Task.isCancelled else { return }
            let ids = await model.upload(selectedFiles, to: targetDestination, expectedGeneration: selection.generation)
            jobIDs.formUnion(ids)
            admittedAttempts = await model.uploader.admittedAttemptIDs(in: selection.generation)
                .filter { jobIDs.contains($0.key) }
            observeJobs()
            if !ids.isEmpty {
                // UploadCoordinator has already staged/cloned these files into LibraryStore.
                // Reclaim Share Extension temp storage immediately instead of keeping copies until dismissal.
                let admittedFiles = files
                files = []
                customFilenames = [:]
                let previousCleanup = cleanupTask
                cleanupTask = Task.detached(priority: .utility) {
                    await previousCleanup?.value
                    for root in Set(admittedFiles.compactMap { SharedFileCopy.root(containing: $0) }) {
                        SharedFileCopy.removeRoot(root)
                    }
                }
            }
            guard phase == .submitting, !Task.isCancelled else { return }
            if ids.isEmpty { submissionTarget = nil }
            phase = ids.isEmpty ? .ready : .submitted
        }
    }

    func retry(_ job: UploadJob) {
        guard phase == .submitted, submissionTask == nil, job.state == .failed,
              admittedAttempts[job.id] == job.executionAttemptID,
              let generation = jobGeneration, model.snapshotGeneration == generation else { return }
        retryingID = job.id
        message = nil
        model.error = nil
        submissionTask = Task {
            defer { retryingID = nil; submissionTask = nil }
            await model.retryUpload(job.id, acknowledgePossibleDuplicate: false, expectedGeneration: generation,
                                    expectedAttemptID: job.executionAttemptID)
            // Only adopt a retry admitted by this extension, never a main-app retry.
            admittedAttempts = await model.uploader.admittedAttemptIDs(in: generation)
                .filter { jobIDs.contains($0.key) }
            observeJobs()
        }
    }

    func generationChanged(to generation: UUID?) async {
        guard let generation, phase != .finished else { return }
        guard let initialGeneration else { self.initialGeneration = generation; return }
        guard generation != initialGeneration else { return }
        accountChanged = true
        observeJobs()
        if phase != .closing { phase = .accountChanged }
        message = L10n.tr("iCloud 账户已变化，本次分享已停止。请关闭后重新分享。")
        // Cancel this coordinator's native work. Never substitute the new
        // account's generation when cancelling IDs captured by this session.
        await model.uploader.stopForAccountChange()
        do { try await stopWork() }
        catch { message = L10n.tr("iCloud 账户已变化，请关闭本次分享后重新打开 uPic。") }
    }

    /// Explicit close awaits file-provider cancellation and upload admission
    /// before telling the host that it may terminate the extension process.
    func close(completingRequest: Bool = true) async {
        if let closingTask { await closingTask.value; return }
        guard phase != .finished else { return }
        let previous = phase
        phase = .closing
        let task = Task { @MainActor in
            do {
                try await stopWork()
                phase = .finished
                if completingRequest { context.completeRequest(returningItems: nil) }
            } catch {
                message = L10n.tr("暂时无法停止上传，请再次关闭重试。")
                phase = accountChanged ? .accountChanged : previous
            }
        }
        closingTask = task
        await task.value
        closingTask = nil
    }

    private func stopWork() async throws {
        preparationTask?.cancel(); submissionTask?.cancel()
        model.stopMonitoring()
        let preparing = preparationTask, submitting = submissionTask
        await preparing?.value
        await submitting?.value
        // Read after awaiting admission: its result may have arrived during close.
        let staged = files; files = []
        await cleanupTask?.value
        cleanupTask = nil
        defer { SharedFiles.cleanUp(staged) }
        guard let generation = jobGeneration else { return }
        try await ShareUploadAdmission(ids: jobIDs, generation: generation).stop(using: model)
    }
}

/// The admission belongs to one account generation even after the UI switches
/// libraries. Closing it must never reinterpret its IDs in a new account.
struct ShareUploadAdmission {
    let ids: Set<UUID>
    let generation: UUID

    @MainActor func stop(using model: AppModel) async throws {
        guard try await model.store.accountGeneration() == generation else {
            await model.uploader.stopForAccountChange()
            return
        }
        do {
            try await model.uploader.cancelOwnedAdmissions(ids, expectedGeneration: generation)
        } catch LibraryError.accountChanged {
            await model.uploader.stopForAccountChange()
        }
    }
}

/// A later retry reuses the job ID, but belongs to a different attempt. Retain a
/// terminal state the share session already observed; never adopt the retry.
enum ShareAttemptPresentation {
    static func jobs(current: [UploadJob], retained: [UUID: UploadJob], admittedAttempts: [UUID: UUID]) -> [UploadJob] {
        let currentByID = Dictionary(uniqueKeysWithValues: current.map { ($0.id, $0) })
        return admittedAttempts.compactMap { id, attempt in
            if let job = currentByID[id], job.executionAttemptID == attempt { return job }
            if let old = retained[id], old.executionAttemptID == attempt, old.state.isTerminal { return old }
            return nil
        }.sorted { $0.position < $1.position }
    }
}

/// Formats completed share jobs in the active preference format or a one-shot
/// Copy As format/preset without mutating global `AppPreferences`.
@MainActor
enum ShareCopyFormatting {
    static func render(
        job: UploadJob,
        format: OutputFormat? = nil,
        customTemplate: String? = nil,
        model: AppModel
    ) -> String? {
        guard job.state == .succeeded, let url = job.resultURL else { return nil }
        if format == nil && customTemplate == nil {
            return model.output(url: url, for: job)
        }
        let targetFormat = customTemplate != nil ? .custom : (format ?? model.preferences.outputFormat)
        return UploadOutputFormatting.render(
            url: url,
            for: job,
            format: targetFormat,
            customTemplate: customTemplate,
            model: model
        )
    }

    static func renderBatch(
        _ jobs: [UploadJob],
        format: OutputFormat? = nil,
        customTemplate: String? = nil,
        model: AppModel
    ) -> String {
        let successful = jobs
            .filter { $0.state == .succeeded && $0.resultURL != nil }
            .sorted { $0.position < $1.position }
        if format == nil && customTemplate == nil {
            return successful.compactMap { job in
                job.resultURL.map { model.output(url: $0, for: job) }
            }.joined(separator: "\n")
        }
        let targetFormat = customTemplate != nil ? .custom : (format ?? model.preferences.outputFormat)
        return UploadOutputFormatting.renderBatch(
            successful,
            format: targetFormat,
            customTemplate: customTemplate,
            model: model
        )
    }
}
