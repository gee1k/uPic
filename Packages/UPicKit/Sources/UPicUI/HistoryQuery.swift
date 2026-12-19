import UPicLocalization
import Foundation
import UniformTypeIdentifiers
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

    enum FileTypeFilter: String, CaseIterable, Identifiable {
        case all, images, videos, files
        var id: Self { self }
        var label: String {
            switch self {
            case .all: L10n.tr("全部")
            case .images: L10n.tr("图片")
            case .videos: L10n.tr("视频")
            case .files: L10n.tr("其他文件")
            }
        }
        var symbol: String {
            switch self {
            case .all: "square.grid.2x2"
            case .images: "photo"
            case .videos: "film"
            case .files: "doc"
            }
        }

        func matches(_ record: UploadRecord) -> Bool {
            switch self {
            case .all: true
            case .images: Self.category(for: record) == .images
            case .videos: Self.category(for: record) == .videos
            case .files: Self.category(for: record) == .files
            }
        }

        static func category(for record: UploadRecord) -> FileTypeFilter {
            let mime = record.mimeType.lowercased()
                .split(separator: ";", omittingEmptySubsequences: false)
                .first.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) } ?? ""
            if mime.hasPrefix("image/") { return .images }
            if mime.hasPrefix("video/") { return .videos }
            if mime.isEmpty || mime == "application/octet-stream" {
                let ext = (record.filename as NSString).pathExtension.lowercased()
                if !ext.isEmpty, let type = UTType(filenameExtension: ext) {
                    if type.conforms(to: .image) { return .images }
                    if type.conforms(to: .movie) || type.conforms(to: .video) { return .videos }
                }
            }
            return .files
        }
    }

    var search = ""
    var destinationID: UUID?
    var fileType: FileTypeFilter = .all
    var order: Order = .newest
    var isFiltering: Bool {
        !search.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || destinationID != nil || fileType != .all
    }

    func matches(_ record: UploadRecord) -> Bool {
        matches(record, search: search.trimmingCharacters(in: .whitespacesAndNewlines))
    }

    private func matches(_ record: UploadRecord, search: String) -> Bool {
        record.deletedAt == nil
            && (destinationID == nil || record.destinationID == destinationID)
            && fileType.matches(record)
            && (search.isEmpty
                || record.filename.localizedStandardContains(search)
                || record.destinationName.localizedStandardContains(search)
                || record.url.localizedStandardContains(search)
                || record.remoteKey?.localizedStandardContains(search) == true)
    }

    static func timestampStyle(for date: Date, now: Date = .now, calendar: Calendar = .current) -> Date.FormatStyle {
        let style = Date.FormatStyle(calendar: calendar, timeZone: calendar.timeZone)
            .month(.twoDigits).day(.twoDigits).hour().minute()
        return calendar.isDate(date, equalTo: now, toGranularity: .year) ? style : style.year()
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

/// Manages history multi-selection and preserves visible sort order for batch copy.
struct HistoryBatchSelection: Equatable {
    var isActive = false
    private(set) var selectedIDs: Set<UUID> = []
    private(set) var anchorID: UUID?

    var count: Int { selectedIDs.count }

    mutating func enter(selecting initialID: UUID? = nil) {
        isActive = true
        anchorID = initialID
        if let initialID { selectedIDs.insert(initialID) }
    }

    mutating func exit() {
        isActive = false
        clear()
    }

    mutating func toggle(_ id: UUID) {
        anchorID = id
        if selectedIDs.contains(id) { selectedIDs.remove(id) }
        else { selectedIDs.insert(id) }
    }

    mutating func extend(to id: UUID, in visibleRecords: [UploadRecord]) {
        guard let end = visibleRecords.firstIndex(where: { $0.id == id }) else { return }
        guard let anchorID, let start = visibleRecords.firstIndex(where: { $0.id == anchorID }) else {
            self.anchorID = id
            selectedIDs.insert(id)
            return
        }
        selectedIDs.formUnion(visibleRecords[min(start, end)...max(start, end)].map(\.id))
    }

    func usesBatchMenu(for id: UUID) -> Bool {
        isActive && count > 1 && selectedIDs.contains(id)
    }

    mutating func selectAll(in visibleRecords: [UploadRecord]) {
        anchorID = visibleRecords.first?.id
        selectedIDs = Set(visibleRecords.map(\.id))
    }

    mutating func clear() {
        selectedIDs.removeAll()
        anchorID = nil
    }

    mutating func reconcile(with visibleRecords: [UploadRecord]) {
        let visibleIDs = Set(visibleRecords.map(\.id))
        selectedIDs.formIntersection(visibleIDs)
        if let anchorID, !visibleIDs.contains(anchorID) { self.anchorID = nil }
    }

    func orderedRecords(from visibleRecords: [UploadRecord]) -> [UploadRecord] {
        visibleRecords.filter { selectedIDs.contains($0.id) }
    }

    func formattedOutput(from visibleRecords: [UploadRecord], render: (UploadRecord) -> String) -> String {
        orderedRecords(from: visibleRecords).map(render).joined(separator: "\n")
    }
}
