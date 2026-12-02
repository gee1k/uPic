#if os(macOS)
import AppKit
import SwiftUI

/// Single-line credentials must not inherit prose substitutions when revealed.
/// The plain field owns its editor so these settings do not affect other fields.
@MainActor
struct MacCredentialTextField: NSViewRepresentable {
    @Binding var text: String
    var isRevealed: Bool
    let label: String
    let placeholder: String
    let identifier: String
    var isEditable = true
    @Environment(\.isEnabled) private var isEnabled

    init(text: Binding<String>, isRevealed: Bool, label: String, placeholder: String,
         identifier: String, isEditable: Bool = true) {
        _text = text
        self.isRevealed = isRevealed
        self.label = label
        self.placeholder = placeholder
        self.identifier = identifier
        self.isEditable = isEditable
    }

    func makeCoordinator() -> Coordinator { Coordinator(text: $text) }

    func makeNSView(context: Context) -> FieldContainer {
        makeFieldContainer(coordinator: context.coordinator, enabled: isEnabled)
    }

    func updateNSView(_ view: FieldContainer, context: Context) {
        updateFieldContainer(view, coordinator: context.coordinator, enabled: isEnabled)
    }

    func makeFieldContainer(coordinator: Coordinator, enabled: Bool = true) -> FieldContainer {
        let view = FieldContainer()
        view.plainField.delegate = coordinator
        view.secureField.delegate = coordinator
        updateFieldContainer(view, coordinator: coordinator, enabled: enabled)
        return view
    }

    func updateFieldContainer(_ view: FieldContainer, coordinator: Coordinator, enabled: Bool = true) {
        coordinator.text = $text
        coordinator.updatingFromBinding = true
        defer { coordinator.updatingFromBinding = false }

        let previous = view.activeField
        let editor = previous.currentEditor() as? NSTextView
        let selection = editor?.selectedRange()
        let next = isRevealed ? view.plainField : view.secureField
        let canEdit = isEditable && enabled
        let changesField = previous !== next
        if editor != nil && (changesField || !canEdit) {
            view.window?.makeFirstResponder(nil)
        }

        for field in [view.plainField, view.secureField] {
            if !field.stringValue.utf8.elementsEqual(text.utf8) { field.stringValue = text }
            field.isEnabled = canEdit
            field.isEditable = canEdit
            field.placeholderString = placeholder
            // AppKit exposes a text field through its cell. Making the control
            // view an accessibility element hides that cell and loses the native
            // text/secure-text role. Keep the inactive cell out of the hierarchy
            // without supplying a custom accessibility value for credentials.
            field.cell?.setAccessibilityLabel(label)
            field.cell?.setAccessibilityIdentifier(identifier)
            field.cell?.setAccessibilityElement(field === next)
            field.isHidden = field !== next
        }
        view.activeField = next

        if let selection, canEdit {
            if changesField { view.window?.makeFirstResponder(next) }
            if let currentEditor = next.currentEditor() as? NSTextView {
                let count = text.utf16.count
                let location = min(selection.location, count)
                let length = min(selection.length, count - location)
                let clamped = NSRange(location: location, length: length)
                if currentEditor.selectedRange() != clamped { currentEditor.setSelectedRange(clamped) }
            }
        }
    }

    @MainActor final class Coordinator: NSObject, NSTextFieldDelegate {
        var text: Binding<String>
        var updatingFromBinding = false
        init(text: Binding<String>) { self.text = text }

        func controlTextDidChange(_ notification: Notification) {
            guard !updatingFromBinding, let field = notification.object as? NSTextField,
                  field.isEnabled, field.isEditable,
                  !text.wrappedValue.utf8.elementsEqual(field.stringValue.utf8) else { return }
            text.wrappedValue = field.stringValue
        }
    }

    @MainActor final class FieldContainer: NSView {
        let plainField = NSTextField()
        let secureField = NSSecureTextField()
        fileprivate(set) var activeField: NSTextField

        init() {
            activeField = secureField
            super.init(frame: NSRect(x: 0, y: 0, width: 200, height: 22))
            plainField.cell = PlainCredentialCell(textCell: "")
            secureField.cell = SecureCredentialCell(textCell: "")
            for field in [plainField, secureField] {
                field.isBezeled = true
                field.bezelStyle = .roundedBezel
                field.font = .systemFont(ofSize: NSFont.systemFontSize)
                field.focusRingType = .default
                field.isSelectable = true
                field.maximumNumberOfLines = 1
                field.cell?.usesSingleLineMode = true
                field.cell?.wraps = false
                field.cell?.isScrollable = true
                field.lineBreakMode = .byClipping
                field.isAutomaticTextCompletionEnabled = false
                field.frame = bounds
                field.autoresizingMask = [.width, .height]
                field.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
                addSubview(field)
            }
            plainField.isHidden = true
        }

        required init?(coder: NSCoder) { nil }
        override var intrinsicContentSize: NSSize {
            NSSize(width: NSView.noIntrinsicMetric,
                   height: max(plainField.intrinsicContentSize.height, secureField.intrinsicContentSize.height))
        }
    }
}

@MainActor private final class PlainCredentialCell: NSTextFieldCell {
    private let credentialEditor: NSTextView = {
        let editor = NSTextView()
        editor.isFieldEditor = true
        editor.isRichText = false
        editor.importsGraphics = false
        return editor
    }()

    // NSCell's public override supplies a dedicated editor without replacing the
    // NSWindow delegate or changing the shared editor used by ordinary fields.
    override func fieldEditor(for controlView: NSView) -> NSTextView? { credentialEditor }
    override func setUpFieldEditorAttributes(_ textObj: NSText) -> NSText {
        let editor = super.setUpFieldEditorAttributes(textObj)
        configureCredentialEditor(editor)
        return editor
    }
}

@MainActor private final class SecureCredentialCell: NSSecureTextFieldCell {
    override func setUpFieldEditorAttributes(_ textObj: NSText) -> NSText {
        let editor = super.setUpFieldEditorAttributes(textObj)
        configureCredentialEditor(editor)
        return editor
    }
}

@MainActor private func configureCredentialEditor(_ text: NSText) {
    guard let editor = text as? NSTextView else { return }
    editor.smartInsertDeleteEnabled = false
    editor.isAutomaticQuoteSubstitutionEnabled = false
    editor.isAutomaticDashSubstitutionEnabled = false
    editor.isAutomaticTextReplacementEnabled = false
    editor.isAutomaticSpellingCorrectionEnabled = false
    editor.isContinuousSpellCheckingEnabled = false
    editor.isGrammarCheckingEnabled = false
    editor.isAutomaticLinkDetectionEnabled = false
    editor.isAutomaticDataDetectionEnabled = false
    editor.isAutomaticTextCompletionEnabled = false
    editor.enabledTextCheckingTypes = 0
    editor.writingToolsBehavior = .none
}
#endif
