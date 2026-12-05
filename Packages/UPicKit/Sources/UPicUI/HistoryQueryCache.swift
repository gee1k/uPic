import Foundation
import UPicDomain

/// Reuses the last visible list and target filter list across refreshes with unchanged history.
/// This is deliberately not observable: filling a cache during body evaluation
/// must not schedule another view update. Array values preserve copy-on-write
/// isolation if a caller changes an input or returned result later.
@MainActor final class HistoryQueryCache {
    private struct Entry {
        let query: HistoryQuery
        let revision: UInt64?
        let records: [UploadRecord]?
        let visible: [UploadRecord]
    }
    private struct TargetsEntry {
        let revision: UInt64
        let targets: [(id: UUID, name: String)]
    }
    private var entry: Entry?
    private var targetsEntry: TargetsEntry?
    internal private(set) var applyComputeCountForTesting = 0
    internal private(set) var targetsComputeCountForTesting = 0

    /// O(1) cache hit keyed by `(query, recordsRevision)` for `AppModel`-backed views.
    func apply(_ query: HistoryQuery, to records: [UploadRecord], revision: UInt64) -> [UploadRecord] {
        if let entry, entry.revision == revision, entry.query == query {
            return entry.visible
        }
        applyComputeCountForTesting += 1
        let visible = query.apply(to: records)
        entry = Entry(query: query, revision: revision, records: nil, visible: visible)
        return visible
    }

    /// Value-compared fallback for standalone callers/tests without a revision counter.
    func apply(_ query: HistoryQuery, to records: [UploadRecord]) -> [UploadRecord] {
        if let entry, entry.revision == nil, entry.query == query, entry.records == records {
            return entry.visible
        }
        applyComputeCountForTesting += 1
        let visible = query.apply(to: records)
        entry = Entry(query: query, revision: nil, records: records, visible: visible)
        return visible
    }

    /// Caches `HistoryQuery.targets(in:)` keyed by `recordsRevision` so views
    /// do not scan the entire history twice per body pass.
    func targets(in records: [UploadRecord], revision: UInt64) -> [(id: UUID, name: String)] {
        if let targetsEntry, targetsEntry.revision == revision {
            return targetsEntry.targets
        }
        targetsComputeCountForTesting += 1
        let computed = HistoryQuery.targets(in: records)
        targetsEntry = TargetsEntry(revision: revision, targets: computed)
        return computed
    }

    func reset() {
        entry = nil
        targetsEntry = nil
    }
}
