import UPicLocalization
import Foundation
import UPicData
import UPicDomain
import UPicPlugins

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
        try Task.checkCancellation()
        guard !files.isEmpty else { throw UPicError.message(L10n.tr("请提供至少一个文件。")) }
        let transfer = try NativeTransfer(directory: store.directory.appendingPathComponent("Receipts"))
        defer { transfer.finishTasksAndInvalidate() }
        let coordinator = UploadCoordinator(store: store, catalog: catalog,
            runtime: QuickJSPluginRuntime(catalog: catalog), transfer: transfer,
            checkpoints: checkpoints, executionScope: .newJobsOnly)
        let ids = try await coordinator.enqueue(files: files, destination: destination, expectedGeneration: generation)
        do {
            let attempts = await coordinator.admittedAttemptIDs(in: generation)
            var results = try UploadInvocationResults(ids: ids, attempts: attempts)
            while true {
                try Task.checkCancellation()
                let jobs = try await store.snapshot(expectedGeneration: generation).jobs
                let ownJobs = try results.observe(jobs)
                if ownJobs.allSatisfy(\.state.isTerminal) {
                    let failed = ownJobs.filter { $0.state != .succeeded }
                    guard failed.isEmpty else {
                        let successes = ownJobs.filter { $0.state == .succeeded }.count
                        throw UPicError.message(L10n.tr("\(successes) 个文件已上传，\(failed.count) 个未完成。已完成链接已保留在 uPic 历史中：\(failed.first?.errorMessage ?? L10n.tr("请查看任务状态"))"))
                    }
                    return try UploadInvocationResults.successfulLinks(from: ownJobs)
                }
                try await Task.sleep(for: .milliseconds(400))
            }
        } catch {
            do { try await coordinator.cancelOwnedAdmissions(Set(ids), expectedGeneration: generation) }
            catch { await coordinator.stopForAccountChange() }
            throw error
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
