import Foundation
import XCTest
import UPicDomain
import UPicEngine
@testable import UPicUI
#if os(macOS)
import AppKit
#else
import UIKit
#endif

final class OutputTemplateTests: XCTestCase {
    func testClearingDraftKeepsSavedTemplateAndCannotBeSaved() {
        var draft = OutputTemplateDraft(saved: "![{filename}]({url})")
        draft.text = " \n\t"
        XCTAssertEqual(draft.saved, "![{filename}]({url})")
        XCTAssertTrue(draft.isModified)
        XCTAssertFalse(draft.canSave)
        draft.restoreSaved()
        XCTAssertEqual(draft.text, "![{filename}]({url})")
        XCTAssertFalse(draft.isModified)
    }

    func testIncomingPreferenceChangesPreserveUnsavedDraftAndRevertToLatestSaved() {
        var draft = OutputTemplateDraft(saved: "{url}")
        draft.text = "  {filename} | {url}\n"
        draft.receive("<a href=\"{url}\">{filename}</a>")
        XCTAssertEqual(draft.text, "  {filename} | {url}\n")
        XCTAssertTrue(draft.canSave)
        draft.restoreSaved()
        XCTAssertEqual(draft.text, "<a href=\"{url}\">{filename}</a>")
        XCTAssertFalse(draft.canSave)
    }

    func testCleanDraftFollowsSavedValueAndExactSaveAcknowledgementEndsEditing() {
        var draft = OutputTemplateDraft(saved: "{url}")
        draft.receive("{filename}")
        XCTAssertEqual(draft.text, "{filename}")
        draft.text = "literal text without tokens"
        XCTAssertTrue(draft.canSave)
        draft.receive(draft.text)
        XCTAssertFalse(draft.isModified)
        XCTAssertFalse(draft.canSave)
    }

    @MainActor func testLegacyEmptyTemplateProducesLinkAndRecoveryPersistsAcrossReopen() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("UPicOutputTemplate-\(UUID())")
        defer { try? FileManager.default.removeItem(at: directory) }
        let model = try AppModel(directory: directory, checkpoints: MemoryUploadCheckpointStore())
        let generation = try await model.store.accountGeneration()
        try await model.store.updatePreferences(changes: [.outputFormat(.custom), .outputTemplate(" \n")], expectedGeneration: generation)
        await model.refresh()
        XCTAssertEqual(model.output(url: "https://example.com/photo.jpg", filename: "photo.jpg"), "https://example.com/photo.jpg")
        XCTAssertEqual(model.snapshot.preferences.outputTemplate, " \n", "Fallback must not silently rewrite existing settings.")

        await model.updatePreferences(changes: [.outputTemplate("{url}")], expectedGeneration: generation)
        let reopened = try AppModel(directory: directory, checkpoints: MemoryUploadCheckpointStore())
        await reopened.refresh()
        XCTAssertEqual(reopened.snapshot.preferences.outputTemplate, "{url}")
        XCTAssertEqual(reopened.snapshot.preferences.outputFormat, .custom)
    }

    @MainActor func testInvalidCopyReportsFailureWithoutChangingTheClipboard() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("UPicOutputTemplate-\(UUID())")
        defer { try? FileManager.default.removeItem(at: directory) }
        let model = try AppModel(directory: directory, checkpoints: MemoryUploadCheckpointStore())
        // Inspect only the change counter; never read, save, or replace the
        // user's clipboard content to exercise the refusal path.
        #if os(macOS)
        let previousChange = NSPasteboard.general.changeCount
        #else
        let previousChange = UIPasteboard.general.changeCount
        #endif
        XCTAssertFalse(model.copy(""))
        XCTAssertFalse(model.copy(" \t\n\u{3000}"))
        XCTAssertNotNil(model.error)
        #if os(macOS)
        XCTAssertEqual(NSPasteboard.general.changeCount, previousChange)
        #else
        XCTAssertEqual(UIPasteboard.general.changeCount, previousChange)
        #endif
    }
}
