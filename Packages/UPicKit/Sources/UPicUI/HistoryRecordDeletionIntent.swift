import Foundation
import UPicDomain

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
}
