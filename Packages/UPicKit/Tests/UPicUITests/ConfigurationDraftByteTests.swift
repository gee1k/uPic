import Foundation
import Testing
import UPicDomain
@testable import UPicUI

@MainActor struct ConfigurationDraftByteTests {
    @Test func fileSavePreferencesParticipateInUnsavedDraftIncludingExactPathBytes() {
        let original = draft(name: "Photos", values: [:])
        var edited = original
        edited.fileSaveOptions.directoryMode = .root
        #expect(edited != original)
        edited = original
        edited.fileSaveOptions.nameMode = .originalWithRandom
        #expect(edited != original)
        edited = original
        edited.fileSaveOptions.directoryTemplate = "cafe\u{301}/{year}"
        var composed = edited
        composed.fileSaveOptions.directoryTemplate = "caf\u{e9}/{year}"
        #expect(edited != composed)
        composed = edited
        composed.fileSaveOptions.nameTemplate = "photo-{random}"
        #expect(edited != composed)
        #expect(original == draft(name: "Photos", values: [:]))
    }

    @Test func canonicallyEquivalentSecretEditsAreDirtyWithoutChangingFriendlyNameSemantics() {
        let decomposed = "synthetic-e\u{301}-credential\r\n"
        let composed = "synthetic-\u{e9}-credential\r\n"
        let original = draft(name: "Cafe\u{301}", values: ["secret": decomposed])
        let edited = draft(name: "Caf\u{e9}", values: ["secret": composed])
        #expect(decomposed == composed)
        #expect(original != edited)
        #expect(original == draft(name: "Caf\u{e9}", values: ["secret": decomposed]))
        #expect(original != draft(name: "Cafe\u{301}", values: ["other": decomposed]))
        #expect(original != draft(name: "Cafe\u{301}", values: ["secret": decomposed, "token": ""]))
        #expect(original == draft(name: "Cafe\u{301}", values: ["secret": decomposed]))
    }

    @Test func byteOnlyTemplateDraftIsPreservedWhenSavedPreferencesRefresh() {
        let decomposed = "cafe\u{301}: {url}"
        let composed = "caf\u{e9}: {url}"
        let initial = OutputTemplateDraft(saved: decomposed)
        var edited = initial
        edited.text = composed
        #expect(edited != initial && edited.isModified && edited.canSave)
        edited.receive(decomposed)
        #expect(Data(edited.text.utf8) == Data(composed.utf8))
        #expect(edited.isModified)
        edited.restoreSaved()
        #expect(Data(edited.text.utf8) == Data(decomposed.utf8))
        #expect(!edited.isModified)
        edited.receive(composed)
        #expect(Data(edited.text.utf8) == Data(composed.utf8))
        #expect(edited != initial && !edited.isModified)
    }

    @Test func outputFormatAndByteExactURLSuffixParticipateInDestinationDraft() {
        let original = draft(name: "CDN", values: [:])
        var formatChanged = original
        formatChanged.outputFormat = .webp
        #expect(formatChanged != original)

        var decomposedSuffix = original
        decomposedSuffix.urlSuffix = "?style=cafe\u{301}"
        var composedSuffix = original
        composedSuffix.urlSuffix = "?style=caf\u{e9}"
        #expect(decomposedSuffix != original)
        #expect(decomposedSuffix != composedSuffix)
    }

    private func draft(name: String, values: [String: String]) -> DestinationEditor.EditorDraft {
        .init(name: name, pluginID: "synthetic.plugin", values: values, apiAddress: "", bucketName: "",
              splitEndpoint: false, resize: false, maximumDimension: 2048, compress: false,
              quality: 0.85, convert: false, stripLocation: false)
    }
}
