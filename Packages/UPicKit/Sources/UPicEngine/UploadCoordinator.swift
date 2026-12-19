import UPicLocalization
import Foundation
import Darwin
import UniformTypeIdentifiers
import UPicDomain
import UPicPlugins
import UPicData

/// Main-app coordinators resume the library. A share session may only execute
/// jobs it admitted itself, including a retry the person explicitly requested.
public enum UploadExecutionScope: Sendable, Equatable {
    case library
    case newJobsOnly
}

public actor UploadCoordinator {
    public let store: LibraryStore
    public nonisolated let executionScope: UploadExecutionScope
    private let catalog: PluginCatalog
    private let runtime: any PluginExecuting
    private let checkpoints: any UploadCheckpointing
    private let fileActivity: FileRuntimeActivity.Factory
    private let stepExecutor: @Sendable (URLRequest) async throws -> PluginResponse
    public nonisolated let transfer: NativeTransfer
    private var processing: Set<UUID> = []
    private var processingTasks: [UUID: Task<Void, Never>] = [:]
    private var generations: [UUID: UUID] = [:]
    private var processingAttempts: [UUID: UUID] = [:]
    private var cancellations: [UUID: UUID] = [:]
    private var lastPersistedProgress: [UUID: Double] = [:]
    private var needsRescheduleAfterSlotFrees = false
    private var didPruneTaskLocks = false
    private struct ScopedAdmission: Equatable {
        let generation: UUID
        let attemptID: UUID
        let token = UUID()
    }
    private var scopedAdmissions: [UUID: ScopedAdmission] = [:]
    // Completion ends permission to execute that attempt, but the share UI
    // may still present or auto-copy its own completed results.
    private var sessionJobs: [UUID: ScopedAdmission] = [:]
    private var presentationAttempts: [UUID: ScopedAdmission] = [:]
    private static let maxConcurrentUploads = 3
    private static let activeStates: Set<UploadState> = [.queued, .preparing, .uploading, .finishing]

    public init(store: LibraryStore, catalog: PluginCatalog, runtime: any PluginExecuting,
                transfer: NativeTransfer,
                checkpoints: any UploadCheckpointing = MemoryUploadCheckpointStore(),
                executionScope: UploadExecutionScope = .library,
                fileActivity: @escaping FileRuntimeActivity.Factory = FileRuntimeActivity.begin,
                stepExecutor: (@Sendable (URLRequest) async throws -> PluginResponse)? = nil) {
        self.store = store; self.catalog = catalog; self.runtime = runtime
        self.transfer = transfer
        self.checkpoints = checkpoints
        self.executionScope = executionScope
        self.fileActivity = fileActivity
        self.stepExecutor = stepExecutor ?? { try await NoRedirectHTTPClient.send($0) }
        transfer.setProgressHandler { [weak self] id, progress in
            Task { await self?.updateProgress(id, progress) }
        }
    }

    /// Admission is checked by the caller before this operation. A batch admitted before trial expiry continues.
    public func enqueue(files: [URL], destination: Destination, expectedGeneration: UUID? = nil,
                        suppressAutoCopy: Bool = false) async throws -> [UUID] {
        try Task.checkCancellation()
        let namingDate = Date.now
        let namingTimeZone = TimeZone.current
        let generation: UUID
        if let expectedGeneration { generation = expectedGeneration }
        else { generation = try await store.accountGeneration() }
        guard let currentDestination = try await store.destination(id: destination.id, expectedGeneration: generation),
              currentDestination.revision == destination.revision else {
            throw UPicError.message(L10n.tr("上传目标已更改，请重新选择后上传。"))
        }
        let package: PluginPackage
        do {
            package = try await catalog.authorizedPackage(id: destination.pluginID).package
        } catch PluginFailure.untrusted {
            throw UPicError.message(L10n.tr("请先在插件中确认此插件的发布者和权限。"))
        }
        _ = try PluginConfiguration(destination.configuration, manifest: package.manifest,
                                    displayManifest: package.localizedManifest())
        let capability = package.manifest.effectiveFileSaveCapability
        try destination.fileSaveOptions.validate(capability: capability)
        let batchID = UUID()
        var jobs: [UploadJob] = []
        var stagedFiles: [URL] = []
        var admitted = false
        do {
            for (position, source) in files.enumerated() {
                try Task.checkCancellation()
                let id = UUID()
                let staged = try await UploadPreparation.stageWithMetadata(source, directory: store.stagingDirectory, id: id, options: destination.imageOptions)
                let file = staged.url
                stagedFiles.append(file)
                let name: String
                if file.pathExtension != source.pathExtension { name = source.deletingPathExtension().lastPathComponent + "." + file.pathExtension }
                else { name = source.lastPathComponent }
                let location: FileSaveLocation
                if capability == .serverAssigned {
                    // Old plugins have not promised naming control. Preserve their ABI input.
                    let date = namingDate.formatted(.iso8601.year().month().day().dateSeparator(.dash))
                    location = .init(objectKey: "\(date)/\(id.uuidString.lowercased()).\(file.pathExtension.isEmpty ? "bin" : file.pathExtension)", filename: name)
                } else {
                    var rules = destination.fileSaveOptions
                    if capability == .filename { rules.directoryMode = .root }
                    location = try rules.resolve(filename: name, date: namingDate, identifier: id, timeZone: namingTimeZone, contentMD5: staged.md5)
                }
                jobs.append(UploadJob(id: id, batchID: batchID, position: position, destination: destination,
                    pluginVersion: package.manifest.version, filename: source.lastPathComponent, stagedFileName: file.lastPathComponent, objectKey: location.objectKey,
                    createdAt: namingDate, transferSessionID: transfer.identifier, uploadFilename: location.filename,
                    originalByteCount: staged.originalByteCount, uploadedByteCount: staged.stagedByteCount,
                    stagedSHA256: staged.sha256, stagedMD5: staged.md5, hasCheckpoint: false,
                    suppressAutoCopy: suppressAutoCopy ? true : nil))
            }
            try Task.checkCancellation()
            try await store.saveJobs(jobs, expectedGeneration: generation, requiringDestination: destination)
            admitted = true
            recordAdmissions(jobs, generation: generation)
            if Task.isCancelled {
                // Cancellation may arrive while the database commits. Preserve
                // the admitted files and explicitly stop the whole batch before
                // throwing, since the caller will not receive its job IDs.
                if executionScope == .newJobsOnly {
                    try? await cancelOwnedAdmissions(Set(jobs.map(\.id)), expectedGeneration: generation)
                } else {
                    for job in jobs { try? await cancel(job.id, expectedGeneration: generation) }
                }
                throw CancellationError()
            }
        } catch {
            if !admitted {
                for file in stagedFiles { try? FileManager.default.removeItem(at: file) }
            }
            throw error
        }
        Task { await self.runPending() }
        return jobs.map(\.id)
    }

    public func runPending() async {
        guard !Task.isCancelled else { return }
        guard let generation = try? await store.accountGeneration() else { return }
        var attemptedAttempts: [UUID: UUID] = [:]
        let initialBatch = await launchAvailableJobs(in: generation, excluding: &attemptedAttempts)
        guard !initialBatch.isEmpty else { return }

        // Cancelling this scheduler only stops launching additional jobs.
        // Already-admitted unstructured upload tasks stop only through cancel/account/runtime expiration.
        await withTaskGroup(of: Void.self) { group in
            for task in initialBatch {
                group.addTask { await task.value }
            }
            while await group.next() != nil {
                guard !Task.isCancelled else { continue }
                guard (try? await store.accountGeneration()) == generation else { continue }
                let nextBatch = await launchAvailableJobs(in: generation, excluding: &attemptedAttempts)
                for task in nextBatch {
                    group.addTask { await task.value }
                }
            }
        }
    }

    private func launchAvailableJobs(in generation: UUID,
                                     excluding attemptedAttempts: inout [UUID: UUID]) async -> [Task<Void, Never>] {
        guard !Task.isCancelled else { return [] }
        let admissionsBeforeFetch = scopedAdmissions
        guard let jobs = try? await store.jobs(expectedGeneration: generation) else { return [] }
        guard !Task.isCancelled else { return [] }
        let currentJobs = Dictionary(uniqueKeysWithValues: jobs.map { ($0.id, $0) })
        for (id, admission) in admissionsBeforeFetch where admission.generation == generation &&
            (currentJobs[id]?.state.isTerminal != false || currentJobs[id]?.executionAttemptID != admission.attemptID) {
            retireAdmission(id, matching: admission)
            if currentJobs[id]?.state != .succeeded || currentJobs[id]?.executionAttemptID != admission.attemptID {
                retireResultOwnership(id, matching: admission)
            }
        }
        if !didPruneTaskLocks {
            didPruneTaskLocks = true
            let activeIDs = Set(jobs.lazy.filter { !$0.state.isTerminal }.map(\.id)).union(processing)
            pruneStaleTaskLocks(keeping: activeIDs)
        }
        let externallyCancelled = processing.filter { currentJobs[$0]?.state == .cancelled }
        for id in externallyCancelled {
            cancellations[id] = generation
            processingTasks[id]?.cancel()
            transfer.cancelImmediately(id)
        }
        var started: [Task<Void, Never>] = []
        var sawUnstartedEligible = false
        for job in jobs where !job.state.isTerminal {
            guard permitsExecution(of: job, generation: generation) else { continue }
            guard !processing.contains(job.id) else { continue }
            guard cancellations[job.id] != generation else { continue }
            guard attemptedAttempts[job.id] != job.executionAttemptID else { continue }
            guard processing.count < Self.maxConcurrentUploads else {
                sawUnstartedEligible = true
                break
            }
            processing.insert(job.id)
            generations[job.id] = generation
            processingAttempts[job.id] = job.executionAttemptID
            attemptedAttempts[job.id] = job.executionAttemptID
            // Register before any suspension so another runPending pass
            // cannot start this job while its disk work runs off this actor.
            let task = Task { await self.process(job) }
            processingTasks[job.id] = task
            started.append(task)
        }
        if sawUnstartedEligible && started.isEmpty {
            needsRescheduleAfterSlotFrees = true
        }
        return started
    }

    private func permitsExecution(of job: UploadJob, generation: UUID) -> Bool {
        executionScope == .library || (scopedAdmissions[job.id]?.generation == generation &&
            scopedAdmissions[job.id]?.attemptID == job.executionAttemptID)
    }

    private func recordAdmissions(_ jobs: [UploadJob], generation: UUID) {
        guard executionScope == .newJobsOnly else { return }
        for job in jobs {
            let admission = ScopedAdmission(generation: generation, attemptID: job.executionAttemptID)
            scopedAdmissions[job.id] = admission
            sessionJobs[job.id] = admission
            presentationAttempts[job.id] = admission
        }
    }

    private func retireAdmission(_ id: UUID, matching admission: ScopedAdmission?) {
        guard let admission, scopedAdmissions[id] == admission else { return }
        scopedAdmissions.removeValue(forKey: id)
    }

    private func retireResultOwnership(_ id: UUID, matching admission: ScopedAdmission?) {
        guard let admission, sessionJobs[id] == admission else { return }
        sessionJobs.removeValue(forKey: id)
    }

    /// Successful results remain owned after the execution grant ends. Failed
    /// attempts cannot authorize auto-copy of a later retry by another process.
    public func ownedResultJobIDs(in generation: UUID) async -> Set<UUID> {
        guard let jobs = try? await store.jobs(expectedGeneration: generation) else { return [] }
        return Set(jobs.filter { job in
            job.state == .succeeded && sessionJobs[job.id]?.generation == generation &&
                sessionJobs[job.id]?.attemptID == job.executionAttemptID
        }.map(\.id))
    }

    /// Stable presentation identity survives failure, but grants neither new
    /// execution nor ownership of a later retry by another coordinator.
    public func admittedAttemptIDs(in generation: UUID) -> [UUID: UUID] {
        presentationAttempts.filter { $0.value.generation == generation }.mapValues(\.attemptID)
    }

    /// Close a share session without cancelling another coordinator's retry.
    /// Stop tracked native work before suspension, then compare the durable
    /// attempt in the same transaction that marks the job cancelled.
    public func cancelOwnedAdmissions(_ ids: Set<UUID>, expectedGeneration generation: UUID) async throws {
        let admissions = scopedAdmissions.filter { ids.contains($0.key) && $0.value.generation == generation }
        for (id, admission) in admissions {
            cancellations[id] = generation
            lastPersistedProgress.removeValue(forKey: id)
            if generations[id] == generation && processingAttempts[id] == admission.attemptID {
                stopTrackedWork(ids: [id], generation: generation)
            }
        }
        for (id, admission) in admissions {
            guard scopedAdmissions[id] == admission else { continue }
            guard var job = try await store.job(id: id, expectedGeneration: generation),
                  job.executionAttemptID == admission.attemptID, !job.state.isTerminal else {
                retireAdmission(id, matching: admission)
                continue
            }
            job.state = .cancelled; job.updatedAt = .now
            job.errorMessage = L10n.tr("已停止此任务。若数据已经送达存储服务，远端文件可能仍然存在。")
            _ = try await store.updateExistingJob(job, expectedGeneration: generation,
                expectedStates: Self.activeStates, expectedAttemptID: admission.attemptID)
            retireAdmission(id, matching: admission)
            retireResultOwnership(id, matching: admission)
        }
    }

    /// An account-change notification must stop only work this coordinator is
    /// allowed to run. Opening a share extension must not cancel the app's queue.
    public func cancelPendingForAccountChange(expectedGeneration generation: UUID) async throws {
        let jobs = try await store.jobs(expectedGeneration: generation)
        let ids = jobs.filter {
            !$0.state.isTerminal && permitsExecution(of: $0, generation: generation)
        }.map(\.id)
        if executionScope == .newJobsOnly {
            try await cancelOwnedAdmissions(Set(ids), expectedGeneration: generation)
            presentationAttempts = presentationAttempts.filter { $0.value.generation != generation }
            return
        }
        for id in ids {
            cancellations[id] = generation
            lastPersistedProgress.removeValue(forKey: id)
        }
        scopedAdmissions = scopedAdmissions.filter { $0.value.generation != generation }
        sessionJobs = sessionJobs.filter { $0.value.generation != generation }
        presentationAttempts = presentationAttempts.filter { $0.value.generation != generation }
        for id in ids { try? await cancel(id, expectedGeneration: generation) }
    }

    public func cancel(_ id: UUID, expectedGeneration: UUID? = nil) async throws {
        let generation: UUID
        if let expectedGeneration { generation = expectedGeneration }
        else { generation = try await store.accountGeneration() }
        guard var job = try await store.job(id: id, expectedGeneration: generation),
              !job.state.isTerminal || job.state == .cancelled else { return }
        guard generations[id] == nil || generations[id] == generation else { throw LibraryError.accountChanged }
        cancellations[id] = generation
        lastPersistedProgress.removeValue(forKey: id)
        stopTrackedWork(ids: [id], generation: generation)
        let admission = scopedAdmissions[id]
        if !job.state.isTerminal {
            job.state = .cancelled; job.updatedAt = .now
            job.errorMessage = L10n.tr("已停止此任务。若数据已经送达存储服务，远端文件可能仍然存在。")
            do { _ = try await store.updateExistingJob(job, expectedGeneration: generation, expectedStates: Self.activeStates) }
            catch { stopTrackedWork(ids: [id], generation: generation); throw error }
        }
        retireAdmission(id, matching: admission)
        retireResultOwnership(id, matching: admission)
        stopTrackedWork(ids: [id], generation: generation)
    }

    public func retry(_ id: UUID, acknowledgePossibleDuplicate: Bool = false,
                      useCurrentDestination: Bool = false, expectedGeneration: UUID? = nil,
                      expectedAttemptID: UUID? = nil) async throws {
        try await FileRuntimeActivity.perform(reason: "uPic Retry Upload", factory: fileActivity) {
            try await self.retryWithRuntime(id, acknowledgePossibleDuplicate: acknowledgePossibleDuplicate,
                                            useCurrentDestination: useCurrentDestination, expectedGeneration: expectedGeneration,
                                            expectedAttemptID: expectedAttemptID)
        }
    }

    private func retryWithRuntime(_ id: UUID, acknowledgePossibleDuplicate: Bool,
                                  useCurrentDestination: Bool, expectedGeneration: UUID?, expectedAttemptID: UUID?) async throws {
        try Task.checkCancellation()
        let generation: UUID
        if let expectedGeneration { generation = expectedGeneration }
        else { generation = try await store.accountGeneration() }
        try Task.checkCancellation()
        guard let descriptor = try acquireTaskLock(id) else { throw UPicError.message(L10n.tr("原上传任务正在停止或处理结果，请稍后重试。")) }
        defer { flock(descriptor, LOCK_UN); close(descriptor) }
        guard var job = try await store.job(id: id, expectedGeneration: generation) else { return }
        try Task.checkCancellation()
        if let expectedAttemptID, job.executionAttemptID != expectedAttemptID {
            throw UPicError.message(L10n.tr("任务状态已改变，请刷新后重试。"))
        }
        guard job.state == .failed || (acknowledgePossibleDuplicate && [.uncertain, .cancelled].contains(job.state)) else {
            throw UPicError.message(L10n.tr("此任务可能已经上传成功。请先检查存储服务，再确认是否重新上传。"))
        }
        let existingStagedFile = store.stagingDirectory.appendingPathComponent(job.stagedFileName)
        guard FileManager.default.fileExists(atPath: existingStagedFile.path) else {
            throw UPicError.message(L10n.tr("本机的待上传文件已不存在，请重新选择文件。"))
        }
        let previousState = job.state
        let previousAttempt = job.executionAttemptID
        let newAttemptID = UUID()
        var createdStagedFile: URL?
        var committed = false
        defer {
            if !committed, let createdStagedFile {
                try? FileManager.default.removeItem(at: createdStagedFile)
            }
        }
        if useCurrentDestination {
            guard let currentDestination = try await store.destination(id: job.destination.id, expectedGeneration: generation) else {
                throw UPicError.message(L10n.tr("原上传目标已删除，无法使用当前配置重试。"))
            }
            let package = try await catalog.authorizedPackage(id: currentDestination.pluginID).package
            _ = try PluginConfiguration(currentDestination.configuration, manifest: package.manifest,
                                        displayManifest: package.localizedManifest())
            let capability = package.manifest.effectiveFileSaveCapability
            try currentDestination.fileSaveOptions.validate(capability: capability)
            try Task.checkCancellation()

            var activeStagedFile = existingStagedFile
            let contentMD5: String
            let contentSHA256: String
            let stagedByteCount: Int64
            let originalByteCount: Int64
            if currentDestination.imageOptions != job.destination.imageOptions && currentDestination.imageOptions.isActive {
                let staged = try await UploadPreparation.stageWithMetadata(
                    existingStagedFile,
                    directory: store.stagingDirectory,
                    id: newAttemptID,
                    options: currentDestination.imageOptions
                )
                let expectedUnprocessedName = newAttemptID.uuidString
                    + (existingStagedFile.pathExtension.isEmpty ? "" : "." + existingStagedFile.pathExtension)
                if staged.url.lastPathComponent == expectedUnprocessedName {
                    try? FileManager.default.removeItem(at: staged.url)
                    activeStagedFile = existingStagedFile
                } else {
                    createdStagedFile = staged.url
                    activeStagedFile = staged.url
                }
                contentMD5 = staged.md5
                contentSHA256 = staged.sha256
                stagedByteCount = staged.stagedByteCount
                originalByteCount = job.originalByteCount ?? staged.originalByteCount
            } else if let cached = Self.cachedFileInfo(for: job, at: existingStagedFile) {
                contentMD5 = cached.md5
                contentSHA256 = cached.sha256
                stagedByteCount = cached.size
                originalByteCount = job.originalByteCount ?? cached.size
            } else {
                let described = try await UploadPreparation.describe(existingStagedFile, name: job.filename)
                contentMD5 = described.md5
                contentSHA256 = described.sha256
                stagedByteCount = described.size
                originalByteCount = job.originalByteCount ?? described.size
            }

            let originalNameURL = URL(fileURLWithPath: job.filename)
            let effectiveSourceName: String
            if !activeStagedFile.pathExtension.isEmpty && activeStagedFile.pathExtension != originalNameURL.pathExtension {
                effectiveSourceName = originalNameURL.deletingPathExtension().lastPathComponent + "." + activeStagedFile.pathExtension
            } else {
                effectiveSourceName = job.filename
            }

            let namingDate = Date.now
            let namingTimeZone = TimeZone.current
            let location: FileSaveLocation
            if capability == .serverAssigned {
                let date = namingDate.formatted(.iso8601.year().month().day().dateSeparator(.dash))
                let ext = activeStagedFile.pathExtension
                location = .init(objectKey: "\(date)/\(job.id.uuidString.lowercased()).\(ext.isEmpty ? "bin" : ext)",
                                 filename: effectiveSourceName)
            } else {
                var rules = currentDestination.fileSaveOptions
                if capability == .filename { rules.directoryMode = .root }
                location = try rules.resolve(filename: effectiveSourceName, date: namingDate, identifier: job.id,
                                             timeZone: namingTimeZone, contentMD5: contentMD5)
            }

            try Task.checkCancellation()
            guard let latestDestination = try await store.destination(id: currentDestination.id, expectedGeneration: generation),
                  latestDestination.revision == currentDestination.revision else {
                throw UPicError.message(L10n.tr("上传目标已更改，请重新选择。"))
            }
            let rechecked = try await catalog.authorizedPackage(id: currentDestination.pluginID).package
            if rechecked.manifest.version != package.manifest.version {
                try await catalog.requireExecutionAuthorization(for: package)
            }

            job.destination = currentDestination
            job.pluginVersion = package.manifest.version
            job.stagedFileName = activeStagedFile.lastPathComponent
            job.objectKey = location.objectKey
            job.uploadFilename = location.filename
            job.originalByteCount = originalByteCount
            job.uploadedByteCount = stagedByteCount
            job.stagedSHA256 = contentSHA256
            job.stagedMD5 = contentMD5
        } else {
            _ = try await catalog.authorizedPackage(id: job.destination.pluginID, version: job.pluginVersion)
        }
        try Task.checkCancellation()
        try transfer.forget(id)
        try checkpoints.remove(id: id)
        job.hasCheckpoint = false
        job.state = .queued; job.progress = 0; job.errorMessage = nil; job.updatedAt = .now
        job.attemptID = newAttemptID
        // An explicit user retry is a new interactive attempt.
        job.suppressAutoCopy = nil
        job.transferSessionID = transfer.identifier
        guard try await store.updateExistingJob(job, expectedGeneration: generation,
                                                expectedStates: [previousState], expectedAttemptID: previousAttempt) else {
            throw UPicError.message(L10n.tr("任务状态已改变，请刷新后重试。"))
        }
        committed = true
        if let createdStagedFile, createdStagedFile != existingStagedFile {
            try? FileManager.default.removeItem(at: existingStagedFile)
        }
        recordAdmissions([job], generation: generation)
        cancellations.removeValue(forKey: id)
        lastPersistedProgress.removeValue(forKey: id)
        Task { await self.runPending() }
    }

    private func taskLockURL(for id: UUID) -> URL {
        store.directory.appendingPathComponent("TaskLocks", isDirectory: true).appendingPathComponent(id.uuidString)
    }

    private func acquireTaskLock(_ id: UUID) throws -> Int32? {
        let locks = store.directory.appendingPathComponent("TaskLocks", isDirectory: true)
        try FileManager.default.createDirectory(at: locks, withIntermediateDirectories: true,
                                                attributes: [.posixPermissions: 0o700])
        let lockPath = locks.appendingPathComponent(id.uuidString).path
        // Verify fstat(fd) == lstat(path) after locking so an inode unlinked concurrently
        // by a completing worker can never grant a second process a simultaneous lock.
        for _ in 0..<8 {
            let descriptor = open(lockPath, O_CREAT | O_RDWR | O_CLOEXEC | O_NOFOLLOW, S_IRUSR | S_IWUSR)
            guard descriptor >= 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
            guard flock(descriptor, LOCK_EX | LOCK_NB) == 0 else {
                let code = errno; close(descriptor)
                if code == EWOULDBLOCK { return nil }
                throw POSIXError(POSIXErrorCode(rawValue: code) ?? .EIO)
            }
            var fdStat = stat()
            var pathStat = stat()
            if fstat(descriptor, &fdStat) == 0,
               lstat(lockPath, &pathStat) == 0,
               fdStat.st_dev == pathStat.st_dev,
               fdStat.st_ino == pathStat.st_ino {
                return descriptor
            }
            flock(descriptor, LOCK_UN)
            close(descriptor)
        }
        return nil
    }

    private func unlinkTaskLock(_ id: UUID, holding descriptor: Int32) {
        let lockPath = taskLockURL(for: id).path
        var fdStat = stat()
        var pathStat = stat()
        guard fstat(descriptor, &fdStat) == 0,
              lstat(lockPath, &pathStat) == 0,
              fdStat.st_dev == pathStat.st_dev,
              fdStat.st_ino == pathStat.st_ino else { return }
        _ = unlink(lockPath)
    }

    private func pruneStaleTaskLocks(keeping activeIDs: Set<UUID>) {
        let locks = store.directory.appendingPathComponent("TaskLocks", isDirectory: true)
        guard let names = try? FileManager.default.contentsOfDirectory(atPath: locks.path), !names.isEmpty else { return }
        for name in names {
            guard let id = UUID(uuidString: name), !activeIDs.contains(id) else { continue }
            let lockPath = locks.appendingPathComponent(name).path
            let descriptor = open(lockPath, O_RDWR | O_CLOEXEC | O_NOFOLLOW)
            guard descriptor >= 0 else { continue }
            defer { close(descriptor) }
            guard flock(descriptor, LOCK_EX | LOCK_NB) == 0 else { continue }
            defer { flock(descriptor, LOCK_UN) }
            var fdStat = stat()
            var pathStat = stat()
            if fstat(descriptor, &fdStat) == 0,
               lstat(lockPath, &pathStat) == 0,
               fdStat.st_dev == pathStat.st_dev,
               fdStat.st_ino == pathStat.st_ino {
                _ = unlink(lockPath)
            }
        }
    }

    private func process(_ initial: UploadJob) async {
        guard let generation = generations[initial.id] else { return }
        defer {
            processing.remove(initial.id)
            processingTasks.removeValue(forKey: initial.id)
            generations.removeValue(forKey: initial.id)
            processingAttempts.removeValue(forKey: initial.id)
            lastPersistedProgress.removeValue(forKey: initial.id)
            if cancellations[initial.id] == generation { cancellations.removeValue(forKey: initial.id) }
            if needsRescheduleAfterSlotFrees {
                needsRescheduleAfterSlotFrees = false
                Task { await self.runPending() }
            }
        }
        do {
            try await FileRuntimeActivity.perform(reason: "uPic Upload Execution", factory: fileActivity) {
                await self.processWithRuntime(initial, generation: generation)
            }
        } catch {
            // Runtime was not available: leave unstarted work queued. Existing
            // work observes cancellation and persists its delivery uncertainty.
        }
    }

    private func processWithRuntime(_ initial: UploadJob, generation: UUID) async {
        guard !Task.isCancelled else { return }
        guard let descriptor = try? acquireTaskLock(initial.id) else { return }
        var shouldUnlinkTaskLock = false
        defer {
            if shouldUnlinkTaskLock {
                unlinkTaskLock(initial.id, holding: descriptor)
            }
            flock(descriptor, LOCK_UN)
            close(descriptor)
        }
        let admission = scopedAdmissions[initial.id]
        // A different process may have finished or removed this job after runPending read the queue.
        let fetchedJob: UploadJob?
        do {
            fetchedJob = try await store.job(id: initial.id, expectedGeneration: generation)
        } catch {
            return
        }
        guard var job = fetchedJob else {
            shouldUnlinkTaskLock = true
            return
        }
        guard permitsExecution(of: job, generation: generation) else { return }
        processingAttempts[job.id] = job.executionAttemptID
        guard !job.state.isTerminal else {
            shouldUnlinkTaskLock = true
            retireAdmission(job.id, matching: admission)
            if job.state != .succeeded { retireResultOwnership(job.id, matching: admission) }
            return
        }
        // Holding the task lock makes this one execution attempt. Its grant
        // cannot carry over to a retry initiated by another coordinator.
        var completedSuccessfully = false
        defer {
            retireAdmission(job.id, matching: admission)
            if !completedSuccessfully { retireResultOwnership(job.id, matching: admission) }
        }
        let admittedState = job.state
        let file = store.stagingDirectory.appendingPathComponent(job.stagedFileName)
        let bodyURL = store.stagingDirectory.appendingPathComponent(job.id.uuidString + ".multipart")
        defer { try? FileManager.default.removeItem(at: bodyURL) }
        do {
            try Task.checkCancellation()
            let package = try await catalog.authorizedPackage(id: job.destination.pluginID, version: job.pluginVersion).package
            let configuration = try PluginConfiguration(job.destination.configuration, manifest: package.manifest,
                                                        displayManifest: package.localizedManifest())
            let shouldLoadCheckpoint = job.hasCheckpoint != false || job.state != .queued
            let checkpoint = shouldLoadCheckpoint ? try checkpoints.load(id: job.id) : nil
            let info: UploadFileInfo
            if let checkpoint {
                info = checkpoint.file
            } else if let cached = Self.cachedFileInfo(for: job, at: file) {
                info = cached
            } else {
                info = try await UploadPreparation.describe(file, name: job.effectiveUploadFilename)
            }
            try Task.checkCancellation()
            var context = PluginContext(config: configuration.values, secrets: configuration.secrets, file: info, objectKey: job.objectKey)
            let prepared: PreparedUpload
            if let checkpoint {
                context.timestamp = checkpoint.timestamp; context.nowSeconds = checkpoint.nowSeconds
                prepared = checkpoint.prepared
            } else {
                guard [.queued, .preparing].contains(admittedState) else {
                    throw UPicError.message(L10n.tr("无法确认此次上传是否已完成，请检查远端文件后再决定是否重试。"))
                }
                prepared = try await PluginUploadStepper.prepare(
                    plugin: package,
                    context: context,
                    runtime: runtime,
                    authorize: { [catalog] in try await catalog.requireExecutionAuthorization(for: package) },
                    send: stepExecutor
                )
                try Task.checkCancellation()
                // Persist .preparing + hasCheckpoint=true before writing to Keychain so an
                // interrupted upload always recovers its checkpoint instead of colliding on retry.
                job.state = .preparing
                job.hasCheckpoint = true
                job.updatedAt = .now
                guard try await store.updateExistingJob(job, expectedGeneration: generation, expectedStates: [.queued, .preparing]) else {
                    throw CancellationError()
                }
                try checkpoints.save(UploadCheckpoint(prepared: prepared, context: context), id: job.id)
            }
            try PluginNetworkPolicy.validate(prepared, plugin: package, configuration: configuration.values)
            try Task.checkCancellation()
            guard cancellations[job.id] != generation else { return }
            let receipt: TransferReceipt
            if let recovered = transfer.receipt(for: job.id) { receipt = recovered }
            else if await transfer.activeIDs().contains(job.id) {
                receipt = await transfer.waitForExisting(job.id)
            } else {
                guard admittedState == .queued || admittedState == .preparing else {
                    throw UPicError.message(L10n.tr("上传连接已中断，无法确定存储服务是否收到了文件。请检查远端后再决定是否重试。"))
                }
                if checkpoint != nil {
                    job.state = .preparing
                    job.hasCheckpoint = true
                    job.updatedAt = .now
                    guard try await store.updateExistingJob(job, expectedGeneration: generation, expectedStates: [.queued, .preparing]) else {
                        throw CancellationError()
                    }
                }
                try Task.checkCancellation()
                guard let url = URL(string: prepared.url) else { throw UPicError.message(L10n.tr("插件返回了无效上传地址。")) }
                var request = URLRequest(url: url); request.httpMethod = prepared.method
                for (key, value) in prepared.headers { request.setValue(value, forHTTPHeaderField: key) }
                let uploadFile: URL
                switch prepared.body.kind {
                case .multipart:
                    let boundary = "uPic-\(UUID().uuidString)"
                    try? FileManager.default.removeItem(at: bodyURL)
                    try await UploadPreparation.multipart(file: file, info: info, body: prepared.body, to: bodyURL, boundary: boundary)
                    request.setValue("multipart/form-data; boundary=\(boundary)", forHTTPHeaderField: "Content-Type")
                    uploadFile = bodyURL
                case .jsonBase64:
                    try? FileManager.default.removeItem(at: bodyURL)
                    try await UploadPreparation.jsonBase64(file: file, body: prepared.body, to: bodyURL)
                    if !prepared.headers.keys.contains(where: { $0.lowercased() == "content-type" }) {
                        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
                    }
                    uploadFile = bodyURL
                case .file:
                    uploadFile = file
                }
                try Task.checkCancellation()
                if let expiry = prepared.expiresAt, expiry <= Int64(Date.now.timeIntervalSince1970) { throw UPicError.message(L10n.tr("上传授权已过期，请重试。")) }
                guard cancellations[job.id] != generation else { return }
                if let preflights = prepared.preflight, !preflights.isEmpty {
                    try await catalog.requireExecutionAuthorization(for: package)
                    try await runPreflight(preflights)
                    try Task.checkCancellation()
                    guard cancellations[job.id] != generation else { throw CancellationError() }
                }
                job.state = .uploading; job.updatedAt = .now
                guard try await store.updateExistingJob(job, expectedGeneration: generation, expectedStates: [.preparing]) else { throw CancellationError() }
                guard cancellations[job.id] != generation else { throw CancellationError() }
                try await catalog.requireExecutionAuthorization(for: package)
                try Task.checkCancellation()
                guard cancellations[job.id] != generation else { throw CancellationError() }
                receipt = await transfer.upload(id: job.id, request: request, file: uploadFile)
            }
            try Task.checkCancellation()
            if cancellations[job.id] == generation || receipt.cancelled {
                job.state = .cancelled; job.errorMessage = L10n.tr("任务已取消，远端文件可能已经存在。")
            } else if let message = receipt.error {
                job.state = .uncertain; job.errorMessage = L10n.tr("传输中断：\(message)。请检查远端后再决定是否重试。")
            } else if let response = receipt.response {
                if try await store.job(id: job.id, expectedGeneration: generation)?.state == .cancelled {
                    cancellations[job.id] = generation; throw CancellationError()
                }
                job.state = .finishing; job.updatedAt = .now
                guard try await store.updateExistingJob(job, expectedGeneration: generation, expectedStates: Self.activeStates) else { throw CancellationError() }
                let result: UploadResult
                do {
                    result = try await runtime.finish(plugin: package, context: context, prepared: prepared, response: response)
                } catch PluginFailure.executionFailed {
                    // The plugin gets the first opportunity to accept its protocol's
                    // response. Only a failed finish hook may use this host-owned
                    // status explanation; never expose a script exception or body.
                    if let message = Self.httpFailureMessage(status: response.status) {
                        throw UPicError.message(message)
                    }
                    throw PluginFailure.executionFailed
                }
                try Task.checkCancellation()
                do { try PluginNetworkPolicy.validateResultURL(result.url) }
                catch { throw UPicError.message(L10n.tr("插件返回的结果不是有效的网页链接。")) }
                let record = UploadRecord(id: job.id, destinationID: job.destination.id, destinationName: job.destination.name,
                    pluginID: job.destination.pluginID, filename: job.filename, mimeType: info.mimeType,
                    byteCount: info.size, url: result.url, remoteID: result.remoteID,
                    originalByteCount: job.originalByteCount, uploadedByteCount: info.size,
                    remoteKey: job.objectKey)
                var succeeded = job
                succeeded.state = .succeeded; succeeded.progress = 1; succeeded.resultURL = result.url
                succeeded.uploadedByteCount = info.size
                succeeded.hasCheckpoint = false
                succeeded.errorMessage = nil; succeeded.updatedAt = .now
                let thumbnail = try await UploadPreparation.thumbnail(file)
                try Task.checkCancellation()
                guard try await store.completeUpload(succeeded, record: record, thumbnailData: thumbnail, expectedGeneration: generation) else { return }
                completedSuccessfully = true
                retireAdmission(job.id, matching: admission)
                job = succeeded
            } else { job.state = .uncertain; job.errorMessage = L10n.tr("未收到存储服务响应，请检查远端文件。") }
        } catch {
            if Task.isCancelled || error is CancellationError || cancellations[job.id] == generation { job.state = .cancelled }
            else if [.uploading, .finishing].contains(job.state) {
                // An explicit HTTP rejection is safe to present as failed; unknown delivery is not.
                let status = transfer.receipt(for: job.id)?.response?.status
                job.state = (status.map { (400..<500).contains($0) } ?? false) ? .failed : .uncertain
            } else { job.state = .failed }
            job.errorMessage = job.state == .cancelled
                ? L10n.tr("已停止此任务。若数据已经送达存储服务，远端文件可能仍然存在。")
                : error.localizedDescription
        }
        job.updatedAt = .now
        if job.state != .succeeded {
            if let updated = try? await store.updateExistingJob(job, expectedGeneration: generation, expectedStates: Self.activeStates) {
                if updated {
                    retireAdmission(job.id, matching: admission)
                }
                shouldUnlinkTaskLock = true
            }
        } else {
            shouldUnlinkTaskLock = true
            try? FileManager.default.removeItem(at: file)
            try? FileManager.default.removeItem(at: bodyURL)
            try? transfer.forget(job.id)
            try? checkpoints.remove(id: job.id)
        }
    }

    private static func cachedFileInfo(for job: UploadJob, at file: URL) -> UploadFileInfo? {
        guard let sha256 = job.stagedSHA256, !sha256.isEmpty,
              let md5 = job.stagedMD5, !md5.isEmpty,
              let expectedSize = job.uploadedByteCount, expectedSize >= 0 else {
            return nil
        }
        var attributes = stat()
        guard lstat(file.path, &attributes) == 0,
              (attributes.st_mode & S_IFMT) == S_IFREG,
              Int64(attributes.st_size) == expectedSize else {
            return nil
        }
        let name = job.effectiveUploadFilename
        return UploadFileInfo(
            name: name,
            size: expectedSize,
            mimeType: mimeType(forExtension: (name as NSString).pathExtension),
            sha256: sha256,
            md5: md5
        )
    }

    private static func mimeType(forExtension suffix: String) -> String {
        // Common upload MIME types must not depend on a running Launch Services daemon.
        let known = ["jpg": "image/jpeg", "jpeg": "image/jpeg", "jfif": "image/jpeg", "png": "image/png",
                     "gif": "image/gif", "webp": "image/webp", "avif": "image/avif", "heic": "image/heic",
                     "heif": "image/heif", "tif": "image/tiff", "tiff": "image/tiff", "bmp": "image/bmp",
                     "svg": "image/svg+xml", "txt": "text/plain", "json": "application/json", "pdf": "application/pdf",
                     "mp4": "video/mp4", "mov": "video/quicktime", "zip": "application/zip"]
        return known[suffix.lowercased()] ?? UTType(filenameExtension: suffix)?.preferredMIMEType ?? "application/octet-stream"
    }

    private static func httpFailureMessage(status: Int) -> String? {
        let reason: String
        switch status {
        case 400: reason = L10n.tr("存储服务认为上传请求无效，请检查上传目标配置")
        case 401: reason = L10n.tr("存储服务未通过身份验证，请检查访问凭据")
        case 403: reason = L10n.tr("存储服务拒绝访问，请检查访问凭据和上传权限")
        case 404: reason = L10n.tr("存储服务未找到上传地址，请检查服务地址和存储桶")
        case 413: reason = L10n.tr("文件超过存储服务允许的大小")
        case 415: reason = L10n.tr("存储服务不支持此文件类型")
        case 422: reason = L10n.tr("存储服务无法处理此请求，可能是同名文件已存在或参数无效")
        case 429: reason = L10n.tr("上传请求过于频繁，请稍后重试")
        case 500: reason = L10n.tr("存储服务发生内部错误")
        case 502: reason = L10n.tr("存储服务的网关响应异常")
        case 503: reason = L10n.tr("存储服务暂时不可用")
        case 504: reason = L10n.tr("存储服务的网关等待响应超时")
        default: return nil
        }
        let message = L10n.tr("\(reason)（HTTP \(status)）。")
        return status >= 500
            ? L10n.tr("\(message)无法确认文件是否已保存，请检查远端后再决定是否重试。")
            : message
    }

    func updateProgress(_ id: UUID, _ progress: Double) async {
        guard progress.isFinite else { return }
        let clamped = min(max(progress, 0), 1)
        guard let generation = generations[id], let attempt = processingAttempts[id] else { return }
        guard cancellations[id] != generation else { return }
        let previous = lastPersistedProgress[id]
        let last = previous ?? 0
        guard clamped > last else { return }
        guard clamped >= 1.0 || clamped - last >= 0.02 else { return }
        lastPersistedProgress[id] = clamped
        do {
            try await store.updateJobProgress(id: id, progress: clamped, expectedGeneration: generation,
                                              expectedAttemptID: attempt)
        } catch {
            if lastPersistedProgress[id] == clamped && processingAttempts[id] == attempt {
                if let previous { lastPersistedProgress[id] = previous }
                else { lastPersistedProgress.removeValue(forKey: id) }
            }
        }
    }
    public func stopForAccountChange() async {
        let current = try? await store.accountGeneration()
        needsRescheduleAfterSlotFrees = false
        scopedAdmissions = scopedAdmissions.filter { $0.value.generation == current }
        sessionJobs = sessionJobs.filter { $0.value.generation == current }
        presentationAttempts = presentationAttempts.filter { $0.value.generation == current }
        lastPersistedProgress = lastPersistedProgress.filter { generations[$0.key] == current }
        let ids = processing.union(await transfer.activeIDs()).filter { generations[$0] != current }
        for id in ids {
            if let generation = generations[id] { cancellations[id] = generation }
            lastPersistedProgress.removeValue(forKey: id)
            processingTasks[id]?.cancel()
            await transfer.cancel(id)
        }
    }
    public func stopForExpiration(ids: Set<UUID>, expectedGeneration generation: UUID) async {
        guard (try? await store.accountGeneration()) == generation else {
            // The system callback belongs to its original account. Never apply
            // its IDs to the new account, even when a business UUID is repeated.
            stopTrackedWork(ids: ids, generation: generation)
            return
        }
        // Include queued/preparing work so runPending cannot start the next file
        // after the system withdraws the batch's continued-processing runtime.
        for id in ids { cancellations[id] = generation }
        stopTrackedWork(ids: ids, generation: generation)
        for id in ids {
            do { try await cancel(id, expectedGeneration: generation) }
            catch {
                // The account can change between any two suspension points.
                // Only tracked work from the old account may then be stopped.
                stopTrackedWork(ids: ids, generation: generation)
                return
            }
        }
    }
    private func stopTrackedWork(ids: Set<UUID>, generation: UUID) {
        for id in ids where generations[id] == generation {
            cancellations[id] = generation
            processingTasks[id]?.cancel()
            transfer.cancelImmediately(id)
        }
    }
    public func discard(_ id: UUID, expectedGeneration: UUID? = nil, expectedAttemptID: UUID? = nil) async throws {
        try await FileRuntimeActivity.perform(reason: "uPic Remove Upload", factory: fileActivity) {
            try await self.discardWithRuntime(id, expectedGeneration: expectedGeneration, expectedAttemptID: expectedAttemptID)
        }
    }

    private func discardWithRuntime(_ id: UUID, expectedGeneration: UUID?, expectedAttemptID: UUID?) async throws {
        try Task.checkCancellation()
        let generation: UUID
        if let expectedGeneration { generation = expectedGeneration }
        else { generation = try await store.accountGeneration() }
        try Task.checkCancellation()
        guard let descriptor = try acquireTaskLock(id) else { throw UPicError.message(L10n.tr("原上传任务尚未停止，请稍后再移除。")) }
        var shouldUnlinkTaskLock = false
        defer {
            if shouldUnlinkTaskLock {
                unlinkTaskLock(id, holding: descriptor)
            }
            flock(descriptor, LOCK_UN)
            close(descriptor)
        }
        guard let job = try await store.job(id: id, expectedGeneration: generation), job.state.isTerminal else {
            throw UPicError.message(L10n.tr("请先停止上传，再移除任务。"))
        }
        if let expectedAttemptID, job.executionAttemptID != expectedAttemptID {
            throw UPicError.message(L10n.tr("任务状态已改变，请刷新后重试。"))
        }
        try Task.checkCancellation()
        try await store.deleteJob(id: id, expectedGeneration: generation)
        shouldUnlinkTaskLock = true
        scopedAdmissions.removeValue(forKey: id)
        sessionJobs.removeValue(forKey: id)
        presentationAttempts.removeValue(forKey: id)
        lastPersistedProgress.removeValue(forKey: id)
        defer {
            try? transfer.forget(id); cancellations.removeValue(forKey: id)
            try? FileManager.default.removeItem(at: store.stagingDirectory.appendingPathComponent(job.stagedFileName))
            try? FileManager.default.removeItem(at: store.stagingDirectory.appendingPathComponent(id.uuidString + ".multipart"))
        }
        try checkpoints.remove(id: id)
    }

    private static func nonEmptyIdentifier(_ value: String?) -> String? {
        guard let value, !value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
        return value
    }

    public func canDeleteRemoteObject(for record: UploadRecord, expectedGeneration: UUID? = nil) async -> Bool {
        guard record.deletedAt == nil else { return false }
        guard Self.nonEmptyIdentifier(record.remoteKey) != nil || Self.nonEmptyIdentifier(record.remoteID) != nil else { return false }
        let generation: UUID
        if let expectedGeneration { generation = expectedGeneration }
        else if let current = try? await store.accountGeneration() { generation = current }
        else { return false }
        guard let destination = try? await store.destination(id: record.destinationID, expectedGeneration: generation),
              destination.pluginID == record.pluginID else {
            return false
        }
        guard let authorized = try? await catalog.authorizedPackage(id: record.pluginID),
              authorized.package.manifest.supportsRemoteDelete else {
            return false
        }
        return true
    }

    /// Deletes the remote object associated with a history record using its plugin's `object.delete` capability.
    /// Does not remove the local history record from `LibraryStore`.
    public func deleteRemoteObject(for record: UploadRecord, expectedGeneration: UUID? = nil) async throws {
        try Task.checkCancellation()
        let generation: UUID
        if let expectedGeneration { generation = expectedGeneration }
        else { generation = try await store.accountGeneration() }
        guard let destination = try await store.destination(id: record.destinationID, expectedGeneration: generation),
              destination.pluginID == record.pluginID else {
            throw UPicError.message(L10n.tr("找不到此记录对应的上传目标，无法删除远端文件。"))
        }
        let package = try await catalog.authorizedPackage(id: record.pluginID).package
        guard package.manifest.supportsRemoteDelete else {
            throw UPicError.message(L10n.tr("此存储服务插件不支持删除远端文件。"))
        }
        let remoteID = Self.nonEmptyIdentifier(record.remoteID)
        let remoteKey = Self.nonEmptyIdentifier(record.remoteKey) ?? remoteID
        guard remoteKey != nil || remoteID != nil else {
            throw UPicError.message(L10n.tr("此历史记录缺少远端文件标识，无法删除远端文件。"))
        }
        let configuration = try PluginConfiguration(destination.configuration, manifest: package.manifest,
                                                    displayManifest: package.localizedManifest())
        let context = DeleteContext(
            config: configuration.values,
            secrets: configuration.secrets,
            record: DeleteRecordInfo(remoteKey: remoteKey, remoteID: remoteID,
                                     url: record.url, filename: record.filename)
        )
        let prepared = try await runtime.prepareDelete(plugin: package, context: context)
        try PluginNetworkPolicy.validate(prepared, plugin: package, configuration: configuration.values)
        try await catalog.requireExecutionAuthorization(for: package)
        try Task.checkCancellation()
        guard let url = URL(string: prepared.url) else {
            throw UPicError.message(L10n.tr("插件返回了无效上传地址。"))
        }
        var request = URLRequest(url: url)
        request.httpMethod = prepared.method
        for (key, value) in prepared.headers { request.setValue(value, forHTTPHeaderField: key) }
        if let body = prepared.body {
            request.httpBody = Data(body.utf8)
        }
        let response = try await NoRedirectHTTPClient.send(request)
        try Task.checkCancellation()
        let result: DeleteResult
        do {
            result = try await runtime.finishDelete(plugin: package, context: context, prepared: prepared, response: response)
        } catch PluginFailure.executionFailed {
            if let message = Self.httpFailureMessage(status: response.status) {
                throw UPicError.message(message)
            }
            throw UPicError.message(L10n.tr("未能删除远端文件，请检查存储服务状态或权限。"))
        }
        guard result.deleted else {
            throw UPicError.message(L10n.tr("未能删除远端文件，请检查存储服务状态或权限。"))
        }
    }

    private func runPreflight(_ steps: [PreparedPreflightRequest]) async throws {
        let acceptedStatuses: Set<Int> = [200, 201, 204, 301, 405, 409]
        for step in steps {
            try Task.checkCancellation()
            guard let url = URL(string: step.url) else {
                throw UPicError.message(L10n.tr("插件返回了无效上传地址。"))
            }
            var request = URLRequest(url: url)
            request.httpMethod = step.method
            for (key, value) in step.headers { request.setValue(value, forHTTPHeaderField: key) }
            let response = try await NoRedirectHTTPClient.send(request)
            guard acceptedStatuses.contains(response.status) else {
                if let message = Self.httpFailureMessage(status: response.status) {
                    throw UPicError.message(message)
                }
                throw UPicError.message(L10n.tr("未能完成操作"))
            }
        }
    }
}
