import UPicLocalization
import Foundation
import SwiftUI
import Testing
@testable import UPicUI
#if os(macOS)
import AppKit
#else
import UIKit
#endif

@Suite(.serialized) @MainActor
struct NativePlainTextEditorTests {
    private let pem = "-----BEGIN PUBLIC KEY-----\r\nU1lOVEhFVElD\r\n-----END PUBLIC KEY-----\r\n"

    @Test func nativeInputDisablesProseSubstitutionsAndDetection() {
        let box = TextBox("")
        let editor = makeEditor(box)
        let view = editor.makeTextView(coordinator: editor.makeCoordinator())
        #if os(macOS)
        #expect(!view.isRichText && !view.importsGraphics)
        #expect(!view.smartInsertDeleteEnabled && !view.isAutomaticQuoteSubstitutionEnabled)
        #expect(!view.isAutomaticDashSubstitutionEnabled && !view.isAutomaticTextReplacementEnabled)
        #expect(!view.isAutomaticSpellingCorrectionEnabled && !view.isContinuousSpellCheckingEnabled)
        #expect(!view.isGrammarCheckingEnabled && !view.isAutomaticLinkDetectionEnabled)
        #expect(!view.isAutomaticDataDetectionEnabled && !view.isAutomaticTextCompletionEnabled)
        #expect(view.enabledTextCheckingTypes == 0 && view.writingToolsBehavior == .none)
        #else
        #expect(view.autocorrectionType == .no && view.autocapitalizationType == .none)
        #expect(view.spellCheckingType == .no && view.smartQuotesType == .no)
        #expect(view.smartDashesType == .no && view.smartInsertDeleteType == .no)
        #expect(view.inlinePredictionType == .no && view.mathExpressionCompletionType == .no)
        #expect(view.dataDetectorTypes.isEmpty && view.writingToolsBehavior == .none)
        #expect(view.textContentType == nil)
        #endif
    }

    @Test func loadingAndRefreshingCRLFPreservesBytesAndSelectionWithoutPublishingAnEdit() {
        let box = TextBox(pem)
        let editor = makeEditor(box)
        let coordinator = editor.makeCoordinator()
        let view = editor.makeTextView(coordinator: coordinator)
        let selection = NSRange(location: 8, length: 6)
        #if os(macOS)
        view.setSelectedRange(selection)
        #else
        view.selectedRange = selection
        #endif
        editor.updateTextView(view, coordinator: coordinator)
        #if os(macOS)
        #expect(Data(view.string.utf8) == Data(pem.utf8))
        #expect(view.selectedRange() == selection)
        #else
        #expect(Data(view.text.utf8) == Data(pem.utf8))
        #expect(view.selectedRange == selection)
        #endif
        #expect(Data(box.value.utf8) == Data(pem.utf8))
        #expect(box.writes == 0)
    }

    @Test func nativeCharacterInsertionKeepsPEMDashesAndStraightQuotes() {
        let box = TextBox("")
        let editor = makeEditor(box)
        let coordinator = editor.makeCoordinator()
        let view = editor.makeTextView(coordinator: coordinator)
        let typed = "-----BEGIN PUBLIC KEY-----\n\"synthetic\" 'quoted' -- ...\n-----END PUBLIC KEY-----\n"
        for character in typed {
            #if os(macOS)
            view.insertText(String(character), replacementRange: view.selectedRange())
            #else
            view.insertText(String(character))
            #endif
        }
        #if os(macOS)
        #expect(Data(view.string.utf8) == Data(typed.utf8))
        #else
        #expect(Data(view.text.utf8) == Data(typed.utf8))
        #endif
        #expect(Data(box.value.utf8) == Data(typed.utf8))
        #expect(box.writes > 0)
    }

    @Test func externalReplacementPreservesExactEncodingAndClampsTheCaret() {
        let box = TextBox(pem)
        let editor = makeEditor(box)
        let coordinator = editor.makeCoordinator()
        let view = editor.makeTextView(coordinator: coordinator)
        #if os(macOS)
        view.setSelectedRange(NSRange(location: pem.utf16.count, length: 0))
        #else
        view.selectedRange = NSRange(location: pem.utf16.count, length: 0)
        #endif
        box.value = "e\u{301}\r\n"
        editor.updateTextView(view, coordinator: coordinator)
        box.value = "\u{e9}\r\n" // Swift String == regards these as equivalent; their bytes are not.
        editor.updateTextView(view, coordinator: coordinator)
        #if os(macOS)
        #expect(Data(view.string.utf8) == Data(box.value.utf8))
        #expect(view.selectedRange().location <= box.value.utf16.count)
        #else
        #expect(Data(view.text.utf8) == Data(box.value.utf8))
        #expect(view.selectedRange.location <= box.value.utf16.count)
        #endif
        #expect(box.writes == 0)
    }

    @Test func disabledEditingAndAccessibilityFollowUpdatedConfiguration() {
        let box = TextBox(pem)
        var editor = makeEditor(box)
        let coordinator = editor.makeCoordinator()
        let view = editor.makeTextView(coordinator: coordinator)
        editor = NativePlainTextEditor(text: box.binding, accessibilityLabel: "Updated synthetic text",
                                       accessibilityIdentifier: "plain.updated", isEditable: false)
        editor.updateTextView(view, coordinator: coordinator)
        #expect(!view.isEditable && view.isSelectable)
        #if os(macOS)
        #expect(view.accessibilityLabel() == "Updated synthetic text")
        #expect(view.accessibilityIdentifier() == "plain.updated")
        #else
        #expect(view.accessibilityLabel == "Updated synthetic text")
        #expect(view.accessibilityIdentifier == "plain.updated")
        #endif
        editor.isEditable = true
        editor.updateTextView(view, coordinator: coordinator, enabled: false)
        #expect(!view.isEditable)
        editor.updateTextView(view, coordinator: coordinator, enabled: true)
        #expect(view.isEditable)
        #expect(box.writes == 0)
    }

    #if os(iOS)
    @Test func keyboardDoneTargetsOnlyItsEditorAndReturnKeepsNewlines() throws {
        let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let previousKeyWindow = scene.windows.first { $0.isKeyWindow }
        let window = UIWindow(windowScene: scene)
        let controller = UIViewController()
        window.rootViewController = controller
        window.makeKeyAndVisible()
        defer { window.isHidden = true; previousKeyWindow?.makeKey() }

        let box = TextBox(pem)
        let editor = makeEditor(box)
        let coordinator = editor.makeCoordinator()
        let view = editor.makeTextView(coordinator: coordinator)
        view.frame = CGRect(x: 0, y: 0, width: 300, height: 120)
        controller.view.addSubview(view)
        let toolbar = try #require(view.inputAccessoryView as? UIToolbar)
        let done = try #require(toolbar.items?.last)
        #expect(toolbar.items?.count == 2)
        #expect(done.title == L10n.tr("完成"))
        #expect(done.style == .prominent)
        #expect(done.accessibilityIdentifier == "plain.synthetic.dismissKeyboard")
        #expect(done.target === view)
        let action = try #require(done.action)
        #expect(view.becomeFirstResponder())
        view.selectedRange = NSRange(location: pem.utf16.count, length: 0)
        view.insertText("\n")
        #expect(Data(box.value.utf8) == Data((pem + "\n").utf8))
        #expect(view.isFirstResponder)
        let writesBeforeDismiss = box.writes
        #expect(UIApplication.shared.sendAction(action, to: done.target, from: done, for: nil))
        #expect(!view.isFirstResponder)
        #expect(Data(view.text.utf8) == Data((pem + "\n").utf8))
        #expect(box.writes == writesBeforeDismiss)

        // A stale toolbar action must not resign another editor or any global keyboard.
        let other = UITextView(frame: CGRect(x: 0, y: 130, width: 300, height: 120))
        controller.view.addSubview(other)
        #expect(other.becomeFirstResponder())
        _ = UIApplication.shared.sendAction(action, to: done.target, from: done, for: nil)
        #expect(other.isFirstResponder)
        other.resignFirstResponder()
    }
    #endif

    private func makeEditor(_ box: TextBox) -> NativePlainTextEditor {
        NativePlainTextEditor(text: box.binding, accessibilityLabel: "Synthetic configuration",
                              accessibilityIdentifier: "plain.synthetic")
    }
}

@MainActor private final class TextBox {
    var value: String
    var writes = 0
    init(_ value: String) { self.value = value }
    var binding: Binding<String> {
        Binding(get: { self.value }, set: { self.value = $0; self.writes += 1 })
    }
}
