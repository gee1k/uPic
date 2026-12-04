import Foundation
import Testing
import UPicDomain
import UPicLocalization
@testable import UPicUI

@Suite struct HistoryQueryTests {
    @Test func targetIdentityAndWhitespaceSearchCombineWithoutMutatingRecords() {
        let first = UUID(), second = UUID()
        let records = [record(first, "Shared name", "image2.png", 20), record(second, "Shared name", "image1.png", 10)]
        let before = records
        let query = HistoryQuery(search: "  image  ", destinationID: first)
        #expect(query.apply(to: records).map(\.id) == [records[0].id])
        #expect(query.matches(records[0]))
        #expect(!query.matches(records[1]))
        #expect(records == before)
        #expect(HistoryQuery(search: " \n ").isFiltering == false)
    }

    @Test func allSortOrdersAndEqualTimestampTiesAreStable() {
        let target = UUID()
        var records = [record(target, "Target", "image10.png", 10), record(target, "Target", "image2.png", 20), record(target, "Target", "image1.png", 20)]
        records[1].id = UUID(uuidString: "00000000-0000-0000-0000-000000000002")!
        records[2].id = UUID(uuidString: "00000000-0000-0000-0000-000000000001")!
        #expect(HistoryQuery().apply(to: records).map(\.filename) == ["image1.png", "image2.png", "image10.png"])
        #expect(HistoryQuery(order: .oldest).apply(to: records).map(\.filename) == ["image10.png", "image1.png", "image2.png"])
        #expect(HistoryQuery(order: .filename).apply(to: records).map(\.filename) == ["image1.png", "image2.png", "image10.png"])
    }

    @Test func historicalTargetsKeepLatestNameAndExcludeTombstones() {
        let first = UUID(), second = UUID()
        var tombstone = record(second, "Deleted record", "private.png", 30)
        tombstone.deletedAt = Date(timeIntervalSince1970: 31)
        let records = [record(first, "Old name", "one.png", 10), record(first, "Renamed", "two.png", 20), tombstone]
        let targets = HistoryQuery.targets(in: records)
        #expect(targets.count == 1)
        #expect(targets.first?.id == first)
        #expect(targets.first?.name == "Renamed")
        #expect(HistoryQuery().apply(to: records).count == 2)
    }

    @Test func fileTypeFilterClassifiesImagesVideosAndOtherFilesWithExtensionFallback() {
        let target = UUID()
        let img = record(target, "Target", "photo.webp", 40, mime: "image/webp")
        let fallbackImg = record(target, "Target", "legacy.png", 35, mime: "application/octet-stream")
        let vid = record(target, "Target", "clip.mp4", 30, mime: "video/mp4")
        let fallbackVid = record(target, "Target", "movie.mov", 25, mime: "")
        let doc = record(target, "Target", "report.pdf", 20, mime: "application/pdf")
        let archive = record(target, "Target", "backup.zip", 10, mime: "application/octet-stream")
        let records = [img, fallbackImg, vid, fallbackVid, doc, archive]

        #expect(HistoryQuery(fileType: .all).isFiltering == false)
        #expect(HistoryQuery(fileType: .images).isFiltering == true)
        #expect(HistoryQuery(fileType: .images).apply(to: records).map(\.id) == [img.id, fallbackImg.id])
        #expect(HistoryQuery(fileType: .videos).apply(to: records).map(\.id) == [vid.id, fallbackVid.id])
        #expect(HistoryQuery(fileType: .files).apply(to: records).map(\.id) == [doc.id, archive.id])
        #expect(HistoryQuery(search: "photo", fileType: .images).apply(to: records).map(\.id) == [img.id])
        #expect(HistoryQuery(search: "photo", fileType: .videos).apply(to: records).isEmpty)
        #expect(HistoryQuery.FileTypeFilter.files.label == L10n.tr("其他文件"))
    }

    @Test func batchSelectionPreservesVisibleOrderReconcilesFiltersAndFormatsLines() {
        let target = UUID()
        let a = record(target, "Target", "a.png", 30)
        let b = record(target, "Target", "b.png", 20)
        let c = record(target, "Target", "c.png", 10)
        let visible = [a, b, c]

        var selection = HistoryBatchSelection()
        selection.enter(selecting: c.id)
        selection.toggle(a.id)
        #expect(selection.isActive)
        #expect(selection.orderedRecords(from: visible).map(\.id) == [a.id, c.id])
        let output = selection.formattedOutput(from: visible) { "![\($0.filename)](\($0.url))" }
        #expect(output == "![a.png](\(a.url))\n![c.png](\(c.url))")

        selection.selectAll(in: visible)
        #expect(selection.count == 3)
        selection.reconcile(with: [a, b])
        #expect(selection.selectedIDs == Set([a.id, b.id]))

        selection.clear()
        #expect(selection.selectedIDs.isEmpty && selection.isActive)
        selection.exit()
        #expect(!selection.isActive && selection.selectedIDs.isEmpty)
    }

    private func record(_ target: UUID, _ name: String, _ filename: String, _ timestamp: TimeInterval, mime: String = "image/png") -> UploadRecord {
        UploadRecord(destinationID: target, destinationName: name, pluginID: "synthetic.plugin", filename: filename,
            mimeType: mime, byteCount: 4, url: "https://example.invalid/\(filename)", createdAt: Date(timeIntervalSince1970: timestamp))
    }
}
