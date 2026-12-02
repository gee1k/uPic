import Foundation
import Testing
import UPicEngine
@testable import UPicUI

struct PickedFileTests {
    @Test @MainActor func importerKeepsReceivedFilenameAndFinishesItsCopyBeforeSourceIsReleased() async throws {
        let sourceDirectory = FileManager.default.temporaryDirectory.appendingPathComponent("UPicPickedFileTests-\(UUID())")
        try FileManager.default.createDirectory(at: sourceDirectory, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: sourceDirectory) }
        let source = sourceDirectory.appendingPathComponent("雪山旅程.mov")
        let bytes = Data([0, 1, 2, 3, 255])
        try bytes.write(to: source)
        let first = try await PickedFile.importFile(source)
        let second = try await PickedFile.importFile(source)
        defer { TemporaryUploadFiles.cleanUp([first.url, second.url]) }
        // CoreTransferable may remove its temporary source after the importer
        // returns. Our own files must already be independent at that point.
        try FileManager.default.removeItem(at: source)
        #expect(first.url.lastPathComponent == "雪山旅程.mov")
        #expect(second.url.lastPathComponent == first.url.lastPathComponent)
        #expect(first.url.deletingLastPathComponent() != second.url.deletingLastPathComponent())
        #expect(try Data(contentsOf: first.url) == bytes)
        #expect(try Data(contentsOf: second.url) == bytes)
    }
}
