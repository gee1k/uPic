import UPicLocalization
import Foundation
import UPicDomain

/// The visible ordering also determines the order of copied links. Filtering
/// uses immutable destination IDs so two similarly named targets stay distinct.
struct HistoryQuery: Equatable {
    enum Order: String, CaseIterable, Identifiable {
        case newest, oldest, filename
        var id: Self { self }
        var label: String {
            switch self {
            case .newest: L10n.tr("最新上传优先")
            case .oldest: L10n.tr("最早上传优先")
            case .filename: L10n.tr("文件名")
            }
        }
    }
    var search = ""
    var destinationID: UUID?
    var order: Order = .newest
    var isFiltering: Bool { !search.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || destinationID != nil }

    func matches(_ record: UploadRecord) -> Bool {
        matches(record, search: search.trimmingCharacters(in: .whitespacesAndNewlines))
    }

    private func matches(_ record: UploadRecord, search: String) -> Bool {
        record.deletedAt == nil && (destinationID == nil || record.destinationID == destinationID)
            && (search.isEmpty || record.filename.localizedStandardContains(search) || record.destinationName.localizedStandardContains(search))
    }

    func apply(to records: [UploadRecord]) -> [UploadRecord] {
        let text = search.trimmingCharacters(in: .whitespacesAndNewlines)
        return records.filter { matches($0, search: text) }.sorted { left, right in
            if order == .filename {
                let comparison = left.filename.localizedStandardCompare(right.filename)
                if comparison != .orderedSame { return comparison == .orderedAscending }
            }
            if left.createdAt != right.createdAt {
                return order == .oldest ? left.createdAt < right.createdAt : left.createdAt > right.createdAt
            }
            return left.id.uuidString < right.id.uuidString
        }
    }

    /// Use the latest historical name, including targets that were later removed.
    static func targets(in records: [UploadRecord]) -> [(id: UUID, name: String)] {
        var latest: [UUID: UploadRecord] = [:]
        for record in records where record.deletedAt == nil {
            if let previous = latest[record.destinationID],
               previous.createdAt > record.createdAt || (previous.createdAt == record.createdAt && previous.id.uuidString < record.id.uuidString) {
                continue
            }
            latest[record.destinationID] = record
        }
        return latest.map { (id: $0.key, name: $0.value.destinationName) }.sorted {
            let comparison = $0.name.localizedStandardCompare($1.name)
            return comparison == .orderedSame ? $0.id.uuidString < $1.id.uuidString : comparison == .orderedAscending
        }
    }
}
