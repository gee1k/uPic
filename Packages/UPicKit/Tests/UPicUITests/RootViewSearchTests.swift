#if os(macOS)
import AppKit
import SwiftUI
import Testing
@testable import UPicUI

@MainActor @Suite(.serialized)
struct RootViewSearchTests {
    @Test func historyCommandsRestoreResultsAndKeepNativeEscapeForNonemptyQueries() async throws {
        _ = NSApplication.shared
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 420, height: 220),
                              styleMask: [.titled], backing: .buffered, defer: false)
        defer { window.makeFirstResponder(nil) }
        let results = NSTableView(frame: NSRect(x: 0, y: 0, width: 420, height: 180))
        results.addTableColumn(NSTableColumn(identifier: .init("filename")))
        let field = MacSearchField.SearchField(frame: NSRect(x: 0, y: 185, width: 220, height: 28))
        field.returnsToHistory = true
        let coordinator = MacSearchField.Coordinator(text: .constant(""))
        field.delegate = coordinator
        window.contentView?.addSubview(results)
        #expect(window.makeFirstResponder(results))
        #expect(window.firstResponder === results)

        // A search request can arrive before the history tab attaches its field.
        field.requestSearchFocus()
        window.contentView?.addSubview(field)
        await withCheckedContinuation { continuation in
            DispatchQueue.main.async { continuation.resume() }
        }
        let editor = try #require(field.currentEditor() as? NSTextView)
        editor.string = "screenshot"
        #expect(!coordinator.control(field, textView: editor, doCommandBy: #selector(NSResponder.cancelOperation(_:))))
        #expect(!coordinator.control(field, textView: editor, doCommandBy: #selector(NSText.copy(_:))))
        #expect(window.firstResponder === editor)
        for command in [#selector(NSResponder.insertNewline(_:)), #selector(NSResponder.moveDown(_:)),
                        #selector(NSResponder.cancelOperation(_:))] {
            #expect(window.makeFirstResponder(field))
            let current = try #require(field.currentEditor() as? NSTextView)
            current.string = command == #selector(NSResponder.cancelOperation(_:)) ? "" : "screenshot"
            #expect(coordinator.control(field, textView: current, doCommandBy: command))
            #expect(window.firstResponder === results)
        }
    }

    @Test func destinationSearchKeepsNativeEditingCommands() {
        _ = NSApplication.shared
        let field = MacSearchField.SearchField()
        let coordinator = MacSearchField.Coordinator(text: .constant(""))
        let editor = NSTextView()
        #expect(!coordinator.control(field, textView: editor, doCommandBy: #selector(NSResponder.moveDown(_:))))
    }
}
#endif
