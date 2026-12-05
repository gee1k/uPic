import Foundation
import Testing
import UPicDomain
@testable import UPicUI

@MainActor @Suite struct HistoryQueryCacheTests {
    @Test func queryChangesSearchOrderAndTargetIndependently() {
        let first = UUID(), second = UUID()
        let records = [record(first, "Alpha", "image10.png", 10),
                       record(first, "Alpha", "image2.png", 30),
                       record(second, "Beta", "note.txt", 20)]
        let cache = HistoryQueryCache()
        #expect(cache.apply(HistoryQuery(), to: records).map(\.filename) == ["image2.png", "note.txt", "image10.png"])
        #expect(cache.apply(HistoryQuery(order: .oldest), to: records).map(\.filename) == ["image10.png", "note.txt", "image2.png"])
        #expect(cache.apply(HistoryQuery(order: .filename), to: records).map(\.filename) == ["image2.png", "image10.png", "note.txt"])
        #expect(cache.apply(HistoryQuery(search: "image"), to: records).map(\.filename) == ["image2.png", "image10.png"])
        #expect(cache.apply(HistoryQuery(destinationID: second), to: records).map(\.filename) == ["note.txt"])
        #expect(cache.apply(HistoryQuery(search: "image", destinationID: second), to: records).isEmpty)
        #expect(cache.apply(HistoryQuery(), to: records).count == 3)
    }

    @Test func sameIDsAndTimestampsDoNotHideContentChanges() {
        let target = UUID()
        var records = [record(target, "Target", "z.png", 10), record(target, "Target", "b.png", 20)]
        let cache = HistoryQueryCache()
        let query = HistoryQuery(order: .filename)
        let before = cache.apply(query, to: records)
        #expect(before.map(\.filename) == ["b.png", "z.png"])
        // A refresh may correct record content without supplying a new id or
        // timestamp. Cache validity includes values displayed and copied.
        records[0].filename = "a.png"
        records[0].url = "https://example.invalid/corrected.png"
        records[0].thumbnailName = "corrected.thumbnail"
        let after = cache.apply(query, to: records)
        #expect(after.map(\.filename) == ["a.png", "b.png"])
        #expect(after.first?.url == "https://example.invalid/corrected.png")
        #expect(after.first?.thumbnailName == "corrected.thumbnail")
        #expect(before.last?.filename == "z.png")

        records[0].destinationName = "Renamed target"
        #expect(cache.apply(HistoryQuery(search: "Renamed"), to: records).map(\.id) == [records[0].id])
        records[0].destinationName = "Other target"
        #expect(cache.apply(HistoryQuery(search: "Renamed"), to: records).isEmpty)
    }

    @Test func deletionEmptyInputAndResetCannotResurrectOldRows() {
        let target = UUID()
        var records = [record(target, "Target", "one.png", 10), record(target, "Target", "two.png", 20)]
        let cache = HistoryQueryCache()
        let query = HistoryQuery()
        #expect(cache.apply(query, to: records).count == 2)
        records[1].deletedAt = Date(timeIntervalSince1970: 40)
        #expect(cache.apply(query, to: records).map(\.id) == [records[0].id])
        records.removeFirst()
        #expect(cache.apply(query, to: records).isEmpty)
        #expect(cache.apply(query, to: []).isEmpty)
        cache.reset()
        #expect(cache.apply(query, to: []).isEmpty)

        let replacement = record(UUID(), "New account", "fresh.png", 50)
        #expect(cache.apply(query, to: [replacement]) == [replacement])
    }

    @Test func equalDecodedInputAndReturnedArrayMutationsStayIsolated() throws {
        let records = [record(UUID(), "Target", "original.png", 10)]
        let equalSnapshot = try JSONDecoder().decode([UploadRecord].self, from: JSONEncoder().encode(records))
        let cache = HistoryQueryCache()
        let query = HistoryQuery()
        var visible = cache.apply(query, to: records)
        #expect(cache.apply(query, to: equalSnapshot) == records)
        visible[0].filename = "caller-only.png"
        visible.removeAll()
        #expect(cache.apply(query, to: records) == records)
        #expect(records.first?.filename == "original.png")
    }

    @Test func revisionKeyedCacheHitsInO1AndInvalidatesOnRevisionOrQueryChange() {
        let first = UUID(), second = UUID()
        var records = [
            record(first, "Alpha", "b.png", 10),
            record(second, "Beta", "a.png", 20)
        ]
        let cache = HistoryQueryCache()
        let query = HistoryQuery(order: .filename)

        let firstResult = cache.apply(query, to: records, revision: 1)
        #expect(firstResult.map(\.filename) == ["a.png", "b.png"])
        #expect(cache.applyComputeCountForTesting == 1)

        // Repeated calls with the same (query, revision) hit cache in O(1) without recomputing.
        let secondResult = cache.apply(query, to: records, revision: 1)
        #expect(secondResult == firstResult)
        #expect(cache.applyComputeCountForTesting == 1)

        // Changing query recomputes even at the same revision.
        let filtered = cache.apply(HistoryQuery(destinationID: first), to: records, revision: 1)
        #expect(filtered.map(\.filename) == ["b.png"])
        #expect(cache.applyComputeCountForTesting == 2)

        // Incrementing revision invalidates and picks up modified record content.
        records[0].filename = "0.png"
        let updated = cache.apply(query, to: records, revision: 2)
        #expect(updated.map(\.filename) == ["0.png", "a.png"])
        #expect(cache.applyComputeCountForTesting == 3)

        // Targets cache hits on unchanged revision and invalidates on revision change or reset.
        let targets1 = cache.targets(in: records, revision: 2)
        #expect(targets1.map(\.name) == ["Alpha", "Beta"])
        #expect(cache.targetsComputeCountForTesting == 1)
        let targets2 = cache.targets(in: records, revision: 2)
        #expect(targets2.map(\.id) == targets1.map(\.id))
        #expect(cache.targetsComputeCountForTesting == 1)

        records[0].destinationName = "Renamed Alpha"
        let targets3 = cache.targets(in: records, revision: 3)
        #expect(targets3.map(\.name) == ["Beta", "Renamed Alpha"])
        #expect(cache.targetsComputeCountForTesting == 2)

        cache.reset()
        _ = cache.targets(in: records, revision: 3)
        #expect(cache.targetsComputeCountForTesting == 3)
    }

    private func record(_ target: UUID, _ name: String, _ filename: String, _ timestamp: TimeInterval) -> UploadRecord {
        UploadRecord(destinationID: target, destinationName: name, pluginID: "synthetic.plugin", filename: filename,
                     mimeType: "image/png", byteCount: 4, url: "https://example.invalid/fixture.png",
                     createdAt: Date(timeIntervalSince1970: timestamp), updatedAt: Date(timeIntervalSince1970: timestamp))
    }
}
