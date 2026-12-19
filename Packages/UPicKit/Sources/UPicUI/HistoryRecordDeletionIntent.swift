import Foundation
import UPicDomain
import UPicLocalization

/// A delayed confirmation must use the account that presented this record.
struct HistoryRecordDeletionIntent {
    let id: UUID
    let record: UploadRecord
    let filename: String
    let generation: UUID
    let supportsRemoteDelete: Bool

    init(record: UploadRecord, generation: UUID, supportsRemoteDelete: Bool = false) {
        id = record.id
        self.record = record
        filename = record.filename
        self.generation = generation
        self.supportsRemoteDelete = supportsRemoteDelete
    }

    @MainActor
    static func prepare(record: UploadRecord, generation: UUID, model: AppModel) async -> Self? {
        guard model.snapshotGeneration == generation, model.recordsByID[record.id] == record else { return nil }
        let supportsDelete = model.plugins.first { $0.manifest.id == record.pluginID }?.manifest.supportsRemoteDelete == true
        let canDeleteRemote = supportsDelete
            ? await model.canDeleteRemoteObject(for: record, expectedGeneration: generation) : false
        guard !Task.isCancelled, model.snapshotGeneration == generation,
              model.recordsByID[record.id] == record else { return nil }
        return Self(record: record, generation: generation, supportsRemoteDelete: canDeleteRemote)
    }

    var alertMessage: String {
        supportsRemoteDelete
            ? L10n.tr("会从同步的历史中移除“\(filename)”。你也可以同时从存储服务中删除远端文件，此操作不可撤销。")
            : L10n.tr("会从同步的历史中移除“\(filename)”。存储服务中的文件不受影响。")
    }

    @MainActor
    func confirm(in model: AppModel, alsoDeleteRemote: Bool) async {
        guard !alsoDeleteRemote || supportsRemoteDelete else { return }
        await model.deleteRecord(record, alsoDeleteRemote: alsoDeleteRemote, expectedGeneration: generation)
    }
}

/// Freeze only the visible selection when presenting the confirmation.
struct HistoryBatchDeletionIntent {
    let ids: Set<UUID>
    let generation: UUID

    init?(selectedIDs: Set<UUID>, visibleRecords: [UploadRecord], generation: UUID) {
        let ids = selectedIDs.intersection(visibleRecords.lazy.map(\.id))
        guard !ids.isEmpty else { return nil }
        self.ids = ids
        self.generation = generation
    }

    var alertTitle: String {
        ids.count == 1 ? L10n.tr("删除所选的 1 条历史记录？") : L10n.tr("删除所选的 \(ids.count) 条历史记录？")
    }

    var confirmButtonTitle: String {
        ids.count == 1 ? L10n.tr("删除记录") : L10n.tr("删除 \(ids.count) 条记录")
    }

    var alertMessage: String {
        ids.count == 1
            ? L10n.tr("这条记录将从同步的历史中移除。远端文件不受影响。")
            : L10n.tr("所选记录将从同步的历史中移除。远端文件不受影响。")
    }
}
