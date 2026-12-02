import Foundation
import Testing
import UPicDomain
import UPicData

struct ExactConfigurationBytesTests {
    @Test func byteOnlyTemplatePatchPersistsToSnapshotAndAnIndependentReopenedStore() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("UPicTemplateBytes-\(UUID())")
        defer { try? FileManager.default.removeItem(at: directory) }
        let expected = "caf\u{e9}: {filename} | {url}\r\n"
        try await saveTemplateEdit(directory: directory, composed: expected)
        let reopened = try LibraryStore(directory: directory, allowsCloudSync: false)
        let preferences = try await reopened.snapshot().preferences
        #expect(Data(preferences.outputTemplate.utf8) == Data(expected.utf8))
        #expect(preferences.outputFormat == .custom)
        #expect(!preferences.copyAfterUpload)
    }

    private func saveTemplateEdit(directory: URL, composed: String) async throws {
        let store = try LibraryStore(directory: directory, allowsCloudSync: false)
        let generation = try await store.accountGeneration()
        let decomposed = "cafe\u{301}: {filename} | {url}\r\n"
        try await store.updatePreferences(changes: [.outputFormat(.custom), .outputTemplate(decomposed), .copyAfterUpload(false)],
                                          expectedGeneration: generation)
        let original = try await store.snapshot().preferences
        #expect(Data(original.outputTemplate.utf8) == Data(decomposed.utf8))
        var edit = original
        edit.outputTemplate = composed
        let changes = PreferenceChange.changes(from: original, to: edit)
        #expect(changes == [.outputTemplate(composed)])
        try await store.updatePreferences(changes: changes, expectedGeneration: generation)
        let updated = try await store.snapshot().preferences
        #expect(Data(updated.outputTemplate.utf8) == Data(composed.utf8))
        #expect(updated.updatedAt > original.updatedAt)
    }

    @Test func byteOnlyCredentialUpdatePersistsWithANewRevisionAndSurvivesReopen() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("UPicCredentialBytes-\(UUID())")
        defer { try? FileManager.default.removeItem(at: directory) }
        let expected = "synthetic-\u{e9}-credential\r\n"
        let updated = try await saveCredentialEdit(directory: directory, composed: expected)
        let reopened = try LibraryStore(directory: directory, allowsCloudSync: false)
        let stored = try #require(try await reopened.snapshot().destinations.first)
        #expect(stored.revision == updated.revision)
        #expect(Data(try #require(stored.configuration["secret"]).utf8) == Data(expected.utf8))
        #expect(stored.configuration["publicBaseURL"] == "https://example.invalid/")
    }

    private func saveCredentialEdit(directory: URL, composed: String) async throws -> Destination {
        let store = try LibraryStore(directory: directory, allowsCloudSync: false)
        let generation = try await store.accountGeneration()
        let input = Destination(name: "Synthetic target", pluginID: "synthetic.plugin", configuration: [
            "secret": "synthetic-e\u{301}-credential\r\n", "publicBaseURL": "https://example.invalid/"
        ])
        let original = try await store.saveDestination(input, intent: .create, expectedGeneration: generation)
        var edit = original
        edit.configuration["secret"] = composed
        let updated = try await store.saveDestination(edit, intent: .update(expectedRevision: original.revision),
                                                       expectedGeneration: generation)
        #expect(updated.revision != original.revision)
        let saved = try #require(try await store.snapshot().destinations.first)
        #expect(Data(try #require(saved.configuration["secret"]).utf8) == Data(composed.utf8))
        return updated
    }
}
