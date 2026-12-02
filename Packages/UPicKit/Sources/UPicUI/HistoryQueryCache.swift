import UPicDomain

/// Reuses the last visible list across refreshes with unchanged history.
/// This is deliberately not observable: filling a cache during body evaluation
/// must not schedule another view update. Array values preserve copy-on-write
/// isolation if a caller changes an input or returned result later.
@MainActor final class HistoryQueryCache {
    private struct Entry {
        let query: HistoryQuery
        let records: [UploadRecord]
        let visible: [UploadRecord]
    }
    private var entry: Entry?

    func apply(_ query: HistoryQuery, to records: [UploadRecord]) -> [UploadRecord] {
        if let entry, entry.query == query, entry.records == records {
            return entry.visible
        }
        let visible = query.apply(to: records)
        entry = Entry(query: query, records: records, visible: visible)
        return visible
    }

    func reset() { entry = nil }
}
