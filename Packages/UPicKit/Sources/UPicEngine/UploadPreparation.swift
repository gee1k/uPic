import Foundation
import UPicDomain

/// Disk and ImageIO work must not occupy the coordinator's executor. These
/// calls stay in the caller's Task, including its cancellation state.
enum UploadPreparation {
    @concurrent static func stage(_ source: URL, directory: URL, id: UUID, options: ImageOptions) async throws -> URL {
        try Task.checkCancellation()
        let file = try UploadFiles.stage(source, directory: directory, id: id, options: options)
        do {
            try Task.checkCancellation()
            return file
        } catch {
            try? FileManager.default.removeItem(at: file)
            throw error
        }
    }

    @concurrent static func describe(_ file: URL, name: String) async throws -> UploadFileInfo {
        try Task.checkCancellation()
        let info = try UploadFiles.describe(file, name: name)
        try Task.checkCancellation()
        return info
    }

    @concurrent static func multipart(file: URL, info: UploadFileInfo, body: UploadBody,
                                      to output: URL, boundary: String) async throws {
        try Task.checkCancellation()
        try UploadFiles.multipart(file: file, info: info, body: body, to: output, boundary: boundary)
        try Task.checkCancellation()
    }

    @concurrent static func thumbnail(_ file: URL) async throws -> Data? {
        try Task.checkCancellation()
        let bytes = UploadFiles.thumbnail(file)
        try Task.checkCancellation()
        return bytes
    }
}
