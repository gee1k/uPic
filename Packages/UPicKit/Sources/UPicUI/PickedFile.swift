import Foundation
import CoreTransferable
import UniformTypeIdentifiers
import UPicEngine

struct PickedFile: Transferable {
    let url: URL
    static var transferRepresentation: some TransferRepresentation {
        FileRepresentation(contentType: .data) { file in SentTransferredFile(file.url) } importing: { received in
            // The source belongs to CoreTransferable. Finish our own copy before
            // returning from this importer, even when Photos supplies a temp file.
            try await importFile(received.file)
        }
    }

    static func importFile(_ source: URL) async throws -> PickedFile {
        PickedFile(url: try await TemporaryUploadFiles.copy(source))
    }
}
