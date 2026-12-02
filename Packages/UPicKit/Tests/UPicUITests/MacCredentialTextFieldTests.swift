#if os(macOS)
import AppKit
import SwiftUI
import Testing
@testable import UPicUI

@Suite(.serialized) @MainActor
struct MacCredentialTextFieldTests {
    private let typed = "-----BEGIN PUBLIC KEY----- \"synthetic\" 'quoted' -- ... "

    @Test func revealedInputPreventsActualSmartPunctuationThatChangesAnOrdinaryField() throws {
        let ordinary = NSTextField(frame: NSRect(x: 0, y: 0, width: 400, height: 24))
        let ordinaryWindow = window(containing: ordinary)
        defer { ordinaryWindow.makeFirstResponder(nil) }
        let ordinaryEditor = try beginEditing(ordinary, in: ordinaryWindow)
        enableSmartPunctuation(ordinaryEditor)
        insert(typed, into: ordinaryEditor)
        #expect(!ordinaryEditor.string.utf8.elementsEqual(typed.utf8))
        #expect(ordinaryEditor.string.contains("—") && ordinaryEditor.string.contains("“"))

        let box = CredentialBox("")
        let input = component(box, revealed: true)
        let coordinator = input.makeCoordinator()
        let view = input.makeFieldContainer(coordinator: coordinator)
        let credentialWindow = window(containing: view)
        defer { credentialWindow.makeFirstResponder(nil) }
        // Simulate per-editor prose preferences before AppKit starts editing.
        let candidate = try #require(view.plainField.cell?.fieldEditor(for: view.plainField))
        enableSmartPunctuation(candidate)
        let editor = try beginEditing(view.activeField, in: credentialWindow)
        #expect(!editor.isAutomaticQuoteSubstitutionEnabled && !editor.isAutomaticDashSubstitutionEnabled)
        #expect(!editor.isAutomaticTextReplacementEnabled && editor.enabledTextCheckingTypes == 0)
        #expect(editor.writingToolsBehavior == .none)
        insert(typed, into: editor)
        #expect(Data(editor.string.utf8) == Data(typed.utf8))
        #expect(Data(box.value.utf8) == Data(typed.utf8))
        #expect(box.writes > 0)
        #expect(!credentialWindow.isVisible && !ordinaryWindow.isVisible)
    }

    @Test func hidingAndRevealingPreserveBytesSelectionFocusAndTheNextEdit() throws {
        let original = "synthetic-e\u{301}-token"
        let box = CredentialBox(original)
        var input = component(box, revealed: false)
        let coordinator = input.makeCoordinator()
        let view = input.makeFieldContainer(coordinator: coordinator)
        let host = window(containing: view)
        defer { host.makeFirstResponder(nil) }
        let initial = try beginEditing(view.activeField, in: host)
        let selection = NSRange(location: 2, length: 4)
        initial.setSelectedRange(selection)

        for revealed in [true, false, true, false] {
            input.isRevealed = revealed
            input.updateFieldContainer(view, coordinator: coordinator)
            let editor = try #require(view.activeField.currentEditor() as? NSTextView)
            #expect(host.firstResponder === editor)
            #expect(editor.selectedRange() == selection)
            #expect(Data(editor.string.utf8) == Data(original.utf8))
            #expect(Data(box.value.utf8) == Data(original.utf8))
            #expect(box.writes == 0)
            #expect(view.secureField.isHidden == revealed)
            #expect(view.plainField.isHidden != revealed)
            #expect((view.activeField is NSSecureTextField) != revealed)
        }
        let editor = try #require(view.activeField.currentEditor() as? NSTextView)
        editor.insertText("--\"", replacementRange: editor.selectedRange())
        let expected = (original as NSString).replacingCharacters(in: selection, with: "--\"")
        #expect(Data(box.value.utf8) == Data(expected.utf8))
    }

    @Test func refreshingExactBytesKeepsTheCaretAndDoesNotPublishAnEdit() throws {
        let box = CredentialBox("e\u{301}-synthetic")
        let input = component(box, revealed: true)
        let coordinator = input.makeCoordinator()
        let view = input.makeFieldContainer(coordinator: coordinator)
        let host = window(containing: view)
        defer { host.makeFirstResponder(nil) }
        let editor = try beginEditing(view.activeField, in: host)
        editor.setSelectedRange(NSRange(location: 3, length: 2))
        input.updateFieldContainer(view, coordinator: coordinator)
        #expect(editor.selectedRange() == NSRange(location: 3, length: 2))
        box.value = "\u{e9}-synthetic"
        input.updateFieldContainer(view, coordinator: coordinator)
        #expect(Data(editor.string.utf8) == Data(box.value.utf8))
        box.value = "x"
        input.updateFieldContainer(view, coordinator: coordinator)
        #expect(editor.selectedRange() == NSRange(location: 1, length: 0))
        #expect(box.writes == 0)
    }

    @Test func disabledStateEndsEditingAndAccessibilityTracksTheVisibleField() throws {
        let box = CredentialBox("synthetic")
        let input = component(box, revealed: false)
        let coordinator = input.makeCoordinator()
        let view = input.makeFieldContainer(coordinator: coordinator)
        let host = window(containing: view)
        defer { host.makeFirstResponder(nil) }
        _ = try beginEditing(view.activeField, in: host)
        input.updateFieldContainer(view, coordinator: coordinator, enabled: false)
        #expect(view.activeField.currentEditor() == nil)
        #expect(!view.plainField.isEnabled && !view.secureField.isEnabled)
        #expect(!view.plainField.isEditable && !view.secureField.isEditable)
        var updated = MacCredentialTextField(text: box.binding, isRevealed: true, label: "Updated credential",
                                            placeholder: "Synthetic only", identifier: "credential.updated")
        updated.updateFieldContainer(view, coordinator: coordinator)
        #expect(view.activeField.isEnabled && view.activeField.isEditable)
        let accessibleCell = try #require(view.activeField.cell)
        #expect(accessibleCell.accessibilityLabel() == "Updated credential")
        #expect(accessibleCell.accessibilityIdentifier() == "credential.updated")
        #expect(accessibleCell.isAccessibilityElement())
        #expect(view.secureField.cell?.isAccessibilityElement() == false)
        updated.isEditable = false
        updated.updateFieldContainer(view, coordinator: coordinator)
        #expect(!view.activeField.isEnabled && !view.activeField.isEditable)
        #expect(box.writes == 0)
    }

    @Test func accessibilityExposesOnlyTheNativeActiveTextCellAndKeepsHiddenValuesPrivate() throws {
        let box = CredentialBox("synthetic-e\u{301}-secret")
        var input = component(box, revealed: false)
        let coordinator = input.makeCoordinator()
        let view = input.makeFieldContainer(coordinator: coordinator)

        for revealed in [false, true, false] {
            input.isRevealed = revealed
            input.updateFieldContainer(view, coordinator: coordinator)
            let elements = NSAccessibility.unignoredChildren(from: view.subviews)
            #expect(elements.count == 1)
            let cell = try #require(elements.first as? NSCell)
            #expect(cell === view.activeField.cell)
            #expect(cell.accessibilityRole() == .textField)
            #expect(cell.accessibilitySubrole() == (revealed ? nil : .secureTextField))
            #expect(cell.accessibilityIdentifier() == "credential.synthetic")
            #expect(cell.accessibilityLabel() == "Synthetic credential")

            // Compare with the actual native control instead of assuming a
            // particular masking glyph or publishing the underlying secret.
            let native: NSTextField = revealed ? NSTextField() : NSSecureTextField()
            native.stringValue = box.value
            let nativeValue = try #require(native.cell?.accessibilityValue() as? String)
            let value = try #require(cell.accessibilityValue() as? String)
            #expect(value.utf8.elementsEqual(nativeValue.utf8))
            #expect(value.utf8.elementsEqual(box.value.utf8) == revealed)
        }
        #expect(box.writes == 0)
    }

    @Test func credentialEditorDoesNotChangeOrdinaryFieldsInTheSameWindow() throws {
        let box = CredentialBox("")
        let input = component(box, revealed: true)
        let coordinator = input.makeCoordinator()
        let view = input.makeFieldContainer(coordinator: coordinator)
        let host = window(containing: view)
        defer { host.makeFirstResponder(nil) }
        let ordinary = NSTextField(frame: NSRect(x: 0, y: 30, width: 400, height: 24))
        host.contentView?.addSubview(ordinary)
        let ordinaryEditor = try beginEditing(ordinary, in: host)
        enableSmartPunctuation(ordinaryEditor)
        let credentialEditor = try beginEditing(view.activeField, in: host)
        #expect(credentialEditor !== ordinaryEditor)
        #expect(!credentialEditor.isAutomaticDashSubstitutionEnabled)
        let returned = try beginEditing(ordinary, in: host)
        #expect(returned === ordinaryEditor)
        #expect(returned.isAutomaticDashSubstitutionEnabled && returned.isAutomaticQuoteSubstitutionEnabled)
    }

    private func component(_ box: CredentialBox, revealed: Bool) -> MacCredentialTextField {
        MacCredentialTextField(text: box.binding, isRevealed: revealed, label: "Synthetic credential",
                               placeholder: "Synthetic only", identifier: "credential.synthetic")
    }

    private func window(containing view: NSView) -> NSWindow {
        _ = NSApplication.shared
        let host = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 400, height: 80),
                            styleMask: [.titled], backing: .buffered, defer: false)
        let content = NSView(frame: NSRect(x: 0, y: 0, width: 400, height: 80))
        view.frame = NSRect(x: 0, y: 0, width: 400, height: 24)
        content.addSubview(view)
        host.contentView = content
        return host
    }

    private func beginEditing(_ field: NSTextField, in window: NSWindow) throws -> NSTextView {
        #expect(window.makeFirstResponder(field))
        field.selectText(nil)
        return try #require(field.currentEditor() as? NSTextView)
    }

    private func enableSmartPunctuation(_ editor: NSTextView) {
        editor.isAutomaticDashSubstitutionEnabled = true
        editor.isAutomaticQuoteSubstitutionEnabled = true
        editor.isAutomaticTextReplacementEnabled = true
    }

    private func insert(_ value: String, into editor: NSTextView) {
        for character in value {
            editor.insertText(String(character), replacementRange: editor.selectedRange())
            // AppKit schedules automatic text checking on the run loop, just as
            // between actual keyboard events. A tight loop skips that path.
            RunLoop.current.run(until: Date().addingTimeInterval(0.03))
        }
        // The unit-test host has no application event loop. Exercise AppKit’s
        // public checking pipeline with the editor’s actual enabled types.
        editor.checkText(in: NSRange(location: 0, length: editor.string.utf16.count),
                         types: editor.enabledTextCheckingTypes, options: [:])
        RunLoop.current.run(until: Date().addingTimeInterval(0.3))
    }
}

@MainActor private final class CredentialBox {
    var value: String
    var writes = 0
    init(_ value: String) { self.value = value }
    var binding: Binding<String> {
        Binding(get: { self.value }, set: { self.value = $0; self.writes += 1 })
    }
}
#endif
