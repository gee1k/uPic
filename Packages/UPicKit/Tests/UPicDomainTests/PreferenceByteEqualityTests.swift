import Foundation
import Testing
import UPicDomain

struct PreferenceByteEqualityTests {
    @Test func canonicallyEquivalentTemplateEditsProduceADistinctPreferencePatch() {
        let decomposed = "cafe\u{301}: {url}\r\n"
        let composed = "caf\u{e9}: {url}\r\n"
        #expect(decomposed == composed) // Demonstrate why ordinary equality is insufficient.
        #expect(Data(decomposed.utf8) != Data(composed.utf8))
        let before = AppPreferences(outputFormat: .custom, outputTemplate: decomposed)
        var after = before
        after.outputTemplate = composed
        #expect(before != after)
        #expect(PreferenceChange.changes(from: before, to: after) == [.outputTemplate(composed)])
        #expect(PreferenceChange.outputTemplate(composed) != .outputTemplate(decomposed))
        #expect(PreferenceChange.changes(from: after, to: after).isEmpty)
    }

    @Test func otherPreferenceFieldsStillParticipateInEqualityAndPatches() {
        let id = UUID()
        let before = AppPreferences(updatedAt: .distantPast)
        var after = before
        after.defaultDestinationID = id
        after.outputFormat = .markdown
        after.copyAfterUpload = false
        after.thumbnailBudgetBytes = 42
        #expect(before != after)
        #expect(PreferenceChange.changes(from: before, to: after) == [
            .defaultDestinationID(id), .outputFormat(.markdown), .copyAfterUpload(false), .thumbnailBudgetBytes(42)
        ])
        #expect(PreferenceChange.defaultDestinationID(id) != .defaultDestinationIfUnset(id))
        var newer = before
        newer.updatedAt = .now
        #expect(newer != before)
        #expect(PreferenceChange.changes(from: before, to: newer).isEmpty)
    }
}
