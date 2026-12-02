import Foundation
import UPicDomain

/// A delayed confirmation must use the account that presented this record.
struct HistoryRecordDeletionIntent {
    let id: UUID
    let filename: String
    let generation: UUID

    init(record: UploadRecord, generation: UUID) {
        id = record.id
        filename = record.filename
        self.generation = generation
    }
}
