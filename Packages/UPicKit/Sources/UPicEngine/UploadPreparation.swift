import Foundation
import UPicDomain

/// Disk and ImageIO work must not occupy the coordinator's executor. These
/// calls stay in the caller's Task, including its cancellation state.
enum UploadPreparation {
    @concurrent static func stage(_ source: URL, directory: URL, id: UUID, options: ImageOptions) async throws -> URL {
        try await stageWithMetadata(source, directory: directory, id: id, options: options).url
    }

    @concurrent static func stageWithMetadata(_ source: URL, directory: URL, id: UUID, options: ImageOptions) async throws -> UploadFiles.StagedUploadFile {
        try Task.checkCancellation()
        let staged = try UploadFiles.stageWithMetadata(source, directory: directory, id: id, options: options)
        do {
            try Task.checkCancellation()
            return staged
        } catch {
            try? FileManager.default.removeItem(at: staged.url)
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

    @concurrent static func jsonBase64(file: URL, body: UploadBody, to output: URL) async throws {
        try Task.checkCancellation()
        try UploadFiles.jsonBase64(file: file, body: body, to: output)
        try Task.checkCancellation()
    }

    @concurrent static func thumbnail(_ file: URL) async throws -> Data? {
        try Task.checkCancellation()
        let bytes = UploadFiles.thumbnail(file)
        try Task.checkCancellation()
        return bytes
    }
}
