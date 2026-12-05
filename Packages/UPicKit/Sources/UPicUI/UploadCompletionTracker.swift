import Foundation
import UPicDomain
import CryptoKit

/// A batch result from attempts observed locally, never a replay of upload history.
public struct UploadCompletion: Sendable, Equatable {
    public let batchID: UUID
    public let jobs: [UploadJob]
    /// Stable across process restarts, but changes when an upload is retried.
    public var notificationIdentifier: String {
        let attempts = jobs.map { $0.executionAttemptID.uuidString }.sorted().joined(separator: ",")
        let digest = SHA256.hash(data: Data(attempts.utf8)).map { String(format: "%02x", $0) }.joined()
        return "upload." + batchID.uuidString + "." + digest
    }
    public var succeeded: Int { jobs.filter { $0.state == .succeeded }.count }
    public var failed: Int { jobs.filter { $0.state == .failed }.count }
    public var uncertain: Int { jobs.filter { $0.state == .uncertain }.count }
    public var cancelled: Int { jobs.filter { $0.state == .cancelled }.count }
}

/// Emits once per observed batch attempt. Admission records also cover files
/// that finish between snapshots; retries get a fresh execution attempt ID.
public struct UploadCompletionTracker: Sendable {
    private var generation: UUID?
    private var admittedIDs: Set<UUID> = []
    private var attempts: [UUID: UUID] = [:]
    private var deliveredAttempts: Set<UUID> = []
    public init() {}

    var trackedAttemptCount: Int { attempts.count }
    var deliveredAttemptCount: Int { deliveredAttempts.count }

    public mutating func admit(_ ids: [UUID], generation: UUID) {
        selectGeneration(generation)
        admittedIDs.formUnion(ids)
    }

    public mutating func observe(jobs: [UploadJob], generation: UUID?) -> [UploadCompletion] {
        guard let generation else { self = .init(); return [] }
        selectGeneration(generation)
        for job in jobs where !job.state.isTerminal || admittedIDs.contains(job.id) {
            attempts[job.id] = job.executionAttemptID
            admittedIDs.remove(job.id)
        }
        let batches = Dictionary(grouping: jobs, by: \.batchID)
        var completions: [UploadCompletion] = []
        for (batchID, batch) in batches where batch.allSatisfy(\.state.isTerminal) {
            let result = batch.filter {
                attempts[$0.id] == $0.executionAttemptID && !deliveredAttempts.contains($0.executionAttemptID)
            }.sorted { $0.position < $1.position }
            guard !result.isEmpty else { continue }
            result.forEach { deliveredAttempts.insert($0.executionAttemptID) }
            // Cancelling is deliberate. Preserve it in mixed results without
            // presenting a batch of cancellations as an upload failure.
            if result.contains(where: { $0.state != .cancelled }) {
                completions.append(.init(batchID: batchID, jobs: result))
            }
        }
        if !attempts.isEmpty || !deliveredAttempts.isEmpty {
            var liveJobIDs = Set<UUID>()
            var liveAttemptIDs = Set<UUID>()
            liveJobIDs.reserveCapacity(jobs.count)
            liveAttemptIDs.reserveCapacity(jobs.count)
            for job in jobs {
                liveJobIDs.insert(job.id)
                liveAttemptIDs.insert(job.executionAttemptID)
            }
            attempts = attempts.filter { liveJobIDs.contains($0.key) }
            deliveredAttempts.formIntersection(liveAttemptIDs)
        }
        return completions.sorted { ($0.jobs.first?.createdAt ?? .distantPast) < ($1.jobs.first?.createdAt ?? .distantPast) }
    }

    /// A transient notification-center failure must not discard the completion.
    /// The next snapshot retries it; successful submissions remain deduplicated.
    public mutating func retryDelivery(of completion: UploadCompletion) {
        deliveredAttempts.subtract(completion.jobs.map(\.executionAttemptID))
    }

    private mutating func selectGeneration(_ generation: UUID) {
        guard self.generation != generation else { return }
        self = .init()
        self.generation = generation
    }
}
