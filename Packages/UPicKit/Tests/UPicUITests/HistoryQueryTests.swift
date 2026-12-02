import Foundation
import Testing
import UPicDomain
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

    private func record(_ target: UUID, _ name: String, _ filename: String, _ timestamp: TimeInterval) -> UploadRecord {
        UploadRecord(destinationID: target, destinationName: name, pluginID: "synthetic.plugin", filename: filename,
            mimeType: "image/png", byteCount: 4, url: "https://example.invalid/fixture.png", createdAt: Date(timeIntervalSince1970: timestamp))
    }
}
