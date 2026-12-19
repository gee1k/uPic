import AppIntents
import Foundation
import UPicDomain
import UPicLocalization
import UPicUI

/// Public, credential-free AppEntity representing a historical upload record
/// for Siri, Apple Intelligence, and Apple Shortcuts on macOS, iOS, and iPadOS.
struct UploadRecordEntity: AppEntity {
    static let typeDisplayRepresentation: TypeDisplayRepresentation = "上传记录"
    static let defaultQuery = UploadRecordEntityQuery()

    let id: UUID
    @Property(title: "文件名") var filename: String
    @Property(title: "链接地址") var url: String
    @Property(title: "目标名称") var destinationName: String
    @Property(title: "上传时间") var createdAt: Date

    init(id: UUID, filename: String, url: String, destinationName: String, createdAt: Date) {
        self.id = id
        self.filename = filename
        self.url = url
        self.destinationName = destinationName
        self.createdAt = createdAt
    }

    var displayRepresentation: DisplayRepresentation {
        DisplayRepresentation(title: "\(filename)", subtitle: "\(destinationName)")
    }
}

struct UploadRecordEntityQuery: EntityStringQuery {
    func entities(for identifiers: [UUID]) async throws -> [UploadRecordEntity] {
        let all = try await Self.records(matching: nil, limit: nil)
        let byID = Dictionary(uniqueKeysWithValues: all.map { ($0.id, $0) })
        return identifiers.compactMap { byID[$0] }
    }

    func suggestedEntities() async throws -> [UploadRecordEntity] {
        try await Self.records(matching: nil, limit: 20)
    }

    func entities(matching string: String) async throws -> [UploadRecordEntity] {
        try await Self.records(matching: string, limit: 20)
    }

    @MainActor
    static func records(matching rawQuery: String?, limit: Int?) async throws -> [UploadRecordEntity] {
        guard let model = AppEnvironment.model else {
            throw UPicError.message(L10n.tr("无法打开 uPic 资料库。"))
        }
        await model.prepareAutomaticSync()
        let generation = try await model.store.accountGeneration()
        let snapshot = try await model.store.snapshot(expectedGeneration: generation)
        let search = rawQuery?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let filtered = snapshot.records
            .filter { record in
                record.deletedAt == nil
                    && (search.isEmpty
                        || record.filename.localizedStandardContains(search)
                        || record.destinationName.localizedStandardContains(search))
            }
            .sorted { left, right in
                if left.createdAt != right.createdAt { return left.createdAt > right.createdAt }
                return left.id.uuidString < right.id.uuidString
            }
        let limited = limit.map { Array(filtered.prefix(max(1, $0))) } ?? filtered
        return limited.map { record in
            UploadRecordEntity(
                id: record.id,
                filename: record.filename,
                url: record.url,
                destinationName: record.destinationName,
                createdAt: record.createdAt
            )
        }
    }
}
