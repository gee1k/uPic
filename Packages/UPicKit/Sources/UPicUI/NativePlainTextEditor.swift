import UPicLocalization
import SwiftUI
#if os(macOS)
import AppKit
#else
import UIKit
#endif

/// Edits configuration data without prose substitutions. A SwiftUI update with
/// the same UTF-8 bytes never replaces native text storage or its selection.
@MainActor
struct NativePlainTextEditor {
    @Binding var text: String
    let accessibilityLabel: String
    let accessibilityIdentifier: String
    var isEditable = true
    @Environment(\.isEnabled) private var isEnabled

    init(text: Binding<String>, accessibilityLabel: String, accessibilityIdentifier: String, isEditable: Bool = true) {
        _text = text
        self.accessibilityLabel = accessibilityLabel
        self.accessibilityIdentifier = accessibilityIdentifier
        self.isEditable = isEditable
    }

    private static func clamped(_ range: NSRange, length: Int) -> NSRange {
        let location = min(range.location, length)
        return NSRange(location: location, length: min(range.length, length - location))
    }
}

#if os(macOS)
extension NativePlainTextEditor: NSViewRepresentable {
    func makeCoordinator() -> Coordinator { Coordinator(text: $text) }

    func makeNSView(context: Context) -> NSScrollView {
        let scroll = NSScrollView()
        scroll.borderType = .noBorder
        scroll.drawsBackground = false
        scroll.hasVerticalScroller = true
        scroll.hasHorizontalScroller = false
        scroll.autohidesScrollers = true
        scroll.documentView = makeTextView(coordinator: context.coordinator, enabled: isEnabled)
        return scroll
    }

    func updateNSView(_ scroll: NSScrollView, context: Context) {
        guard let view = scroll.documentView as? NSTextView else { return }
        updateTextView(view, coordinator: context.coordinator, enabled: isEnabled)
    }

    func makeTextView(coordinator: Coordinator, enabled: Bool = true) -> NSTextView {
        let view = NSTextView(frame: .zero)
        view.isRichText = false
        view.importsGraphics = false
        view.allowsUndo = true
        view.isSelectable = true
        view.drawsBackground = false
        view.font = .monospacedSystemFont(ofSize: NSFont.systemFontSize, weight: .regular)
        view.textColor = .textColor
        view.textContainerInset = NSSize(width: 6, height: 8)
        view.isHorizontallyResizable = false
        view.isVerticallyResizable = true
        view.autoresizingMask = [.width]
        view.minSize = .zero
        view.maxSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude)
        view.textContainer?.widthTracksTextView = true
        view.textContainer?.containerSize = NSSize(width: 0, height: CGFloat.greatestFiniteMagnitude)
        view.smartInsertDeleteEnabled = false
        view.isAutomaticQuoteSubstitutionEnabled = false
        view.isAutomaticDashSubstitutionEnabled = false
        view.isAutomaticTextReplacementEnabled = false
        view.isAutomaticSpellingCorrectionEnabled = false
        view.isContinuousSpellCheckingEnabled = false
        view.isGrammarCheckingEnabled = false
        view.isAutomaticLinkDetectionEnabled = false
        view.isAutomaticDataDetectionEnabled = false
        view.isAutomaticTextCompletionEnabled = false
        view.enabledTextCheckingTypes = 0
        view.writingToolsBehavior = .none
        updateTextView(view, coordinator: coordinator, enabled: enabled)
        view.delegate = coordinator
        return view
    }

    func updateTextView(_ view: NSTextView, coordinator: Coordinator, enabled: Bool = true) {
        coordinator.text = $text
        view.isEditable = isEditable && enabled
        view.setAccessibilityLabel(accessibilityLabel)
        view.setAccessibilityIdentifier(accessibilityIdentifier)
        guard !view.string.utf8.elementsEqual(text.utf8) else { return }
        let selection = view.selectedRange()
        coordinator.updatingFromBinding = true
        defer { coordinator.updatingFromBinding = false }
        view.string = text
        view.setSelectedRange(Self.clamped(selection, length: (text as NSString).length))
    }

    final class Coordinator: NSObject, NSTextViewDelegate {
        var text: Binding<String>
        var updatingFromBinding = false
        init(text: Binding<String>) { self.text = text }

        func textDidChange(_ notification: Notification) {
            guard !updatingFromBinding, let view = notification.object as? NSTextView,
                  view.isEditable, !view.string.utf8.elementsEqual(text.wrappedValue.utf8) else { return }
            text.wrappedValue = view.string
        }
    }
}
#else
extension NativePlainTextEditor: UIViewRepresentable {
    func makeCoordinator() -> Coordinator { Coordinator(text: $text) }
    func makeUIView(context: Context) -> UITextView { makeTextView(coordinator: context.coordinator, enabled: isEnabled) }
    func updateUIView(_ view: UITextView, context: Context) { updateTextView(view, coordinator: context.coordinator, enabled: isEnabled) }

    func makeTextView(coordinator: Coordinator, enabled: Bool = true) -> UITextView {
        let view = UITextView()
        view.isSelectable = true
        view.isScrollEnabled = true
        view.backgroundColor = .clear
        view.font = UIFontMetrics(forTextStyle: .body)
            .scaledFont(for: .monospacedSystemFont(ofSize: 17, weight: .regular))
        view.adjustsFontForContentSizeCategory = true
        view.textColor = .label
        view.textContainerInset = UIEdgeInsets(top: 8, left: 6, bottom: 8, right: 6)
        view.autocapitalizationType = .none
        view.autocorrectionType = .no
        view.spellCheckingType = .no
        view.smartQuotesType = .no
        view.smartDashesType = .no
        view.smartInsertDeleteType = .no
        view.inlinePredictionType = .no
        view.mathExpressionCompletionType = .no
        #if compiler(>=6.4)
        if #available(iOS 27, *) { view.grammarCheckingType = .no }
        #endif
        view.dataDetectorTypes = []
        view.writingToolsBehavior = .none
        view.textContentType = nil
        let toolbar = UIToolbar()
        let done = UIBarButtonItem(title: L10n.tr("完成"), style: .prominent, target: view,
                                   action: #selector(UIResponder.resignFirstResponder))
        done.accessibilityIdentifier = accessibilityIdentifier + ".dismissKeyboard"
        toolbar.items = [UIBarButtonItem(systemItem: .flexibleSpace), done]
        toolbar.sizeToFit()
        view.inputAccessoryView = toolbar
        updateTextView(view, coordinator: coordinator, enabled: enabled)
        view.delegate = coordinator
        return view
    }

    func updateTextView(_ view: UITextView, coordinator: Coordinator, enabled: Bool = true) {
        coordinator.text = $text
        view.isEditable = isEditable && enabled
        view.accessibilityLabel = accessibilityLabel
        view.accessibilityIdentifier = accessibilityIdentifier
        guard !(view.text ?? "").utf8.elementsEqual(text.utf8) else { return }
        let selection = view.selectedRange
        let offset = view.contentOffset
        coordinator.updatingFromBinding = true
        defer { coordinator.updatingFromBinding = false }
        view.text = text
        view.selectedRange = Self.clamped(selection, length: (text as NSString).length)
        view.setContentOffset(offset, animated: false)
    }

    final class Coordinator: NSObject, UITextViewDelegate {
        var text: Binding<String>
        var updatingFromBinding = false
        init(text: Binding<String>) { self.text = text }

        func textViewDidChange(_ view: UITextView) {
            let value = view.text ?? ""
            guard !updatingFromBinding, view.isEditable,
                  !value.utf8.elementsEqual(text.wrappedValue.utf8) else { return }
            text.wrappedValue = value
        }
    }
}
#endif
