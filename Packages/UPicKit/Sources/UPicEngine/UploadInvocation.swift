import UPicLocalization
import Foundation
import UPicData
import UPicDomain
import UPicPlugins

/// Per-file outcome produced by `UploadInvocation.uploadBatch`.
/// Preserves exact input order so partial batch failures never discard
/// already-uploaded links.
public struct UploadBatchItemOutcome: Sendable, Equatable {
    public let jobID: UUID
    public let filename: String
    public let uploadFilename: String
    public let state: UploadState
    public let url: String?
    public let originalByteCount: Int64?
    public let uploadedByteCount: Int64?
    public let errorMessage: String?

    public init(
        jobID: UUID,
        filename: String,
        uploadFilename: String,
        state: UploadState,
        url: String?,
        originalByteCount: Int64?,
        uploadedByteCount: Int64?,
        errorMessage: String?
    ) {
        self.jobID = jobID
        self.filename = filename
        self.uploadFilename = uploadFilename
        self.state = state
        self.url = url
        self.originalByteCount = originalByteCount
        self.uploadedByteCount = uploadedByteCount
        self.errorMessage = errorMessage
    }

    public var succeeded: Bool {
        state == .succeeded && url != nil
    }
}

/// One caller owns only the attempts it admits. A main-app retry may reuse a
/// job ID, but cannot replace this invocation's result or cancellation scope.
public struct UploadInvocation: Sendable {
    private let store: LibraryStore
    private let catalog: PluginCatalog
    private let checkpoints: any UploadCheckpointing

    public init(store: LibraryStore, catalog: PluginCatalog, checkpoints: any UploadCheckpointing) {
        self.store = store; self.catalog = catalog; self.checkpoints = checkpoints
    }

    /// The caller checks upload access before admission. Durable jobs, receipts
    /// and checkpoints remain available to the main app for explicit recovery.
    public func upload(files: [URL], destination: Destination, expectedGeneration generation: UUID) async throws -> [String] {
        let ownJobs = try await executeJobs(files: files, destination: destination, expectedGeneration: generation)
        let failed = ownJobs.filter { $0.state != .succeeded }
        guard failed.isEmpty else {
            let successes = ownJobs.filter { $0.state == .succeeded }.count
            throw UPicError.message(L10n.tr("\(successes) 个文件已上传，\(failed.count) 个未完成。已完成链接已保留在 uPic 历史中：\(failed.first?.errorMessage ?? L10n.tr("请查看任务状态"))"))
        }
        return try UploadInvocationResults.successfulLinks(from: ownJobs)
    }

    /// Uploads a batch and returns one structured outcome per file in exact input
    /// order. Partial failures preserve successful links instead of throwing away
    /// the whole batch.
    public func uploadBatch(files: [URL], destination: Destination, expectedGeneration generation: UUID) async throws -> [UploadBatchItemOutcome] {
        let ownJobs = try await executeJobs(files: files, destination: destination, expectedGeneration: generation)
        return ownJobs.map { job in
            if job.state == .succeeded, let link = job.resultURL, !link.isEmpty {
                do {
                    try PluginNetworkPolicy.validateResultURL(link)
                    return UploadBatchItemOutcome(
                        jobID: job.id,
                        filename: job.filename,
                        uploadFilename: job.effectiveUploadFilename,
                        state: .succeeded,
                        url: link,
                        originalByteCount: job.originalByteCount,
                        uploadedByteCount: job.uploadedByteCount,
                        errorMessage: nil
                    )
                } catch {
                    return UploadBatchItemOutcome(
                        jobID: job.id,
                        filename: job.filename,
                        uploadFilename: job.effectiveUploadFilename,
                        state: .failed,
                        url: nil,
                        originalByteCount: job.originalByteCount,
                        uploadedByteCount: job.uploadedByteCount,
                        errorMessage: L10n.tr("上传结果中有文件缺少有效链接，请在 uPic 中检查任务和历史。")
                    )
                }
            }
            return UploadBatchItemOutcome(
                jobID: job.id,
                filename: job.filename,
                uploadFilename: job.effectiveUploadFilename,
                state: job.state,
                url: nil,
                originalByteCount: job.originalByteCount,
                uploadedByteCount: job.uploadedByteCount,
                errorMessage: job.errorMessage ?? job.state.label
            )
        }
    }

    private func executeJobs(files: [URL], destination: Destination, expectedGeneration generation: UUID) async throws -> [UploadJob] {
        try Task.checkCancellation()
        guard !files.isEmpty else { throw UPicError.message(L10n.tr("请提供至少一个文件。")) }
        let transfer = try NativeTransfer(directory: store.directory.appendingPathComponent("Receipts"))
        defer { transfer.finishTasksAndInvalidate() }
        let coordinator = UploadCoordinator(store: store, catalog: catalog,
            runtime: QuickJSPluginRuntime(catalog: catalog), transfer: transfer,
            checkpoints: checkpoints, executionScope: .newJobsOnly)
        let ids = try await coordinator.enqueue(files: files, destination: destination, expectedGeneration: generation,
                                                suppressAutoCopy: true)
        do {
            let attempts = await coordinator.admittedAttemptIDs(in: generation)
            var results = try UploadInvocationResults(ids: ids, attempts: attempts)
            // Subscribe before the first job check so no .jobs/.account transition
            // committed after that read can be missed.
            let changeStream = await store.changeEvents()
            let wakeup = InvocationWakeupSignal()
            let observerTask = Task {
                for await kind in changeStream {
                    if kind == .jobs || kind == .account {
                        wakeup.signal()
                    }
                }
            }
            defer { observerTask.cancel() }
            while true {
                try Task.checkCancellation()
                let jobs: [UploadJob]
                if ids.count == 1, let onlyID = ids.first {
                    jobs = try await store.job(id: onlyID, expectedGeneration: generation).map { [$0] } ?? []
                } else {
                    jobs = try await store.jobs(expectedGeneration: generation)
                }
                let ownJobs = try results.observe(jobs)
                if ownJobs.allSatisfy(\.state.isTerminal) {
                    return ownJobs
                }
                try await wakeup.wait(timeout: .seconds(2))
            }
        } catch {
            do { try await coordinator.cancelOwnedAdmissions(Set(ids), expectedGeneration: generation) }
            catch { await coordinator.stopForAccountChange() }
            throw error
        }
    }
}

private final class InvocationWakeupSignal: @unchecked Sendable {
    private let lock = NSLock()
    private var signaled = false
    private var waitEpoch: UInt64 = 0
    private var continuation: CheckedContinuation<Void, any Error>?

    func signal(ifEpoch expectedEpoch: UInt64? = nil) {
        let waiter: CheckedContinuation<Void, any Error>? = lock.withLock {
            if let expectedEpoch, waitEpoch != expectedEpoch { return nil }
            if let continuation {
                self.continuation = nil
                return continuation
            }
            signaled = true
            return nil
        }
        waiter?.resume()
    }

    func wait(timeout: Duration) async throws {
        try Task.checkCancellation()
        let epoch: UInt64? = lock.withLock {
            if signaled {
                signaled = false
                return nil
            }
            waitEpoch &+= 1
            return waitEpoch
        }
        guard let epoch else { return }
        let timeoutTask = Task {
            try? await Task.sleep(for: timeout)
            self.signal(ifEpoch: epoch)
        }
        defer { timeoutTask.cancel() }
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, any Error>) in
                enum Action { case resume, cancel, wait }
                let action: Action = lock.withLock {
                    if Task.isCancelled { return .cancel }
                    if signaled {
                        signaled = false
                        return .resume
                    }
                    self.continuation = continuation
                    return .wait
                }
                switch action {
                case .resume: continuation.resume()
                case .cancel: continuation.resume(throwing: CancellationError())
                case .wait: break
                }
            }
        } onCancel: {
            let waiter: CheckedContinuation<Void, any Error>? = lock.withLock {
                let pending = self.continuation
                self.continuation = nil
                return pending
            }
            waiter?.resume(throwing: CancellationError())
        }
    }
}

/// Keep the first observed terminal result. Polling must never adopt a retry
/// performed elsewhere, even when its business job ID is unchanged.
struct UploadInvocationResults {
    private let ids: [UUID]
    private let attempts: [UUID: UUID]
    private var observed: [UUID: UploadJob] = [:]

    init(ids: [UUID], attempts: [UUID: UUID]) throws {
        guard !ids.isEmpty, ids.allSatisfy({ attempts[$0] != nil }) else {
            throw UPicError.message(L10n.tr("无法确认本次上传任务，请在 uPic 中检查任务状态。"))
        }
        self.ids = ids; self.attempts = attempts
    }

    mutating func observe(_ jobs: [UploadJob]) throws -> [UploadJob] {
        let current = Dictionary(uniqueKeysWithValues: jobs.map { ($0.id, $0) })
        return try ids.map { id in
            if let previous = observed[id], previous.state.isTerminal { return previous }
            guard let job = current[id], job.executionAttemptID == attempts[id] else {
                throw UPicError.message(L10n.tr("本次上传任务已被重新尝试或移除，请在 uPic 中检查任务和历史。"))
            }
            observed[id] = job
            return job
        }
    }

    static func successfulLinks(from jobs: [UploadJob]) throws -> [String] {
        let failure = UPicError.message(L10n.tr("上传结果中有文件缺少有效链接，请在 uPic 中检查任务和历史。"))
        return try jobs.map { job in
            guard job.state == .succeeded, let link = job.resultURL, !link.isEmpty else { throw failure }
            do { try PluginNetworkPolicy.validateResultURL(link) }
            catch { throw failure }
            return link
        }
    }
}
