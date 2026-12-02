import UPicLocalization
import Foundation
import UPicDomain

/// A presentation of local work, independent of the selected destination.
/// Aggregate progress gives each file equal weight; it is not a byte counter.
public struct UploadStatusSummary: Equatable, Sendable {
    public enum Phase: Equatable, Sendable {
        case idle, preparing, uploading, finishing, succeeded, failed, cancelled, uncertain
    }
    public var phase: Phase = .idle
    public var total = 0
    public var active = 0
    public var succeeded = 0
    public var failed = 0
    public var cancelled = 0
    public var uncertain = 0
    public var progress: Double?
    public init() {}
    public var isActive: Bool { active > 0 }
    public var percentage: Int? { progress.map { Int(($0 * 100).rounded(.down)) } }
    public var title: String {
        switch phase {
        case .idle: "uPic"
        case .preparing: L10n.tr("正在准备 \(active) 个文件…")
        case .uploading: L10n.tr("正在上传 \(active) 个文件") + (percentage.map { " · \($0)%" } ?? "")
        case .finishing: L10n.tr("正在处理上传结果…")
        case .succeeded: L10n.tr("已上传 \(succeeded) 个文件")
        case .failed: succeeded > 0 ? L10n.tr("\(succeeded) 个已上传，\(failed) 个失败") : L10n.tr("\(failed) 个文件上传失败")
        case .uncertain: L10n.tr("\(uncertain) 个上传结果待确认")
        case .cancelled: succeeded > 0 ? L10n.tr("\(succeeded) 个已上传，其余已取消") : L10n.tr("上传已取消")
        }
    }
}

/// Tracks attempts observed in this app session. Opening an existing library
/// does not replay old successes or failures. A library/account switch resets
/// all feedback. Terminal feedback is short-lived, and retries start anew.
public struct UploadStatusTracker: Sendable {
    private var generation: UUID?
    private var knownAttempts: [UUID: UUID] = [:]
    private var trackedAttempts: [UUID: UUID] = [:]
    private var completionExpires: Date?
    public init() {}

    public mutating func observe(jobs: [UploadJob], generation: UUID?, now: Date = .now) -> UploadStatusSummary {
        guard let generation else {
            self = .init()
            return .init()
        }
        let baseline = self.generation != generation
        if baseline {
            self.generation = generation
            knownAttempts = Dictionary(uniqueKeysWithValues: jobs.map { ($0.id, $0.executionAttemptID) })
            trackedAttempts = [:]
            completionExpires = nil
        }
        let active = jobs.filter { !$0.state.isTerminal }
        let newAttempts = baseline ? [] : jobs.filter { knownAttempts[$0.id] != $0.executionAttemptID }
        if completionExpires != nil && (!active.isEmpty || !newAttempts.isEmpty) {
            trackedAttempts = [:]
            completionExpires = nil
        }
        let batches = Set(active.map(\.batchID) + newAttempts.map(\.batchID))
        for job in jobs where batches.contains(job.batchID) {
            trackedAttempts[job.id] = job.executionAttemptID
        }
        knownAttempts = Dictionary(uniqueKeysWithValues: jobs.map { ($0.id, $0.executionAttemptID) })
        let tracked = jobs.filter { trackedAttempts[$0.id] == $0.executionAttemptID }
        guard !tracked.isEmpty else {
            trackedAttempts = [:]; completionExpires = nil
            return .init()
        }
        var summary = UploadStatusSummary()
        summary.total = tracked.count
        summary.active = tracked.filter { !$0.state.isTerminal }.count
        summary.succeeded = tracked.filter { $0.state == .succeeded }.count
        summary.failed = tracked.filter { $0.state == .failed }.count
        summary.cancelled = tracked.filter { $0.state == .cancelled }.count
        summary.uncertain = tracked.filter { $0.state == .uncertain }.count
        if summary.isActive {
            completionExpires = nil
            if tracked.contains(where: { $0.state == .uploading }) { summary.phase = .uploading }
            else if tracked.contains(where: { $0.state == .queued || $0.state == .preparing }) { summary.phase = .preparing }
            else { summary.phase = .finishing }
            if summary.phase != .preparing {
                summary.progress = tracked.reduce(0) { partial, job in
                    if job.state.isTerminal { return partial + 1 }
                    if job.state == .finishing { return partial + 0.99 }
                    return partial + (job.progress.isFinite ? min(0.99, max(0, job.progress)) : 0)
                } / Double(tracked.count)
            }
        } else {
            if completionExpires == nil { completionExpires = now.addingTimeInterval(6) }
            if let completionExpires, now >= completionExpires {
                trackedAttempts = [:]; self.completionExpires = nil
                return .init()
            }
            if summary.uncertain > 0 { summary.phase = .uncertain }
            else if summary.failed > 0 { summary.phase = .failed }
            else if summary.cancelled > 0 { summary.phase = .cancelled }
            else { summary.phase = .succeeded }
        }
        return summary
    }
}
