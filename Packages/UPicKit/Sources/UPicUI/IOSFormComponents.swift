#if os(iOS)
import SwiftUI
import UIKit
import UPicLocalization

/// Shared geometry and spacing tokens for iOS 26/27-style editing forms:
/// Apple Calendar-inspired standalone white pills with native font-metric
/// adaptive height (zero hardcoded line-height offsets) and homogeneous
/// option cards with restrained monochrome outline symbols.
enum IOSFormStyle {
    static let fieldRadius: CGFloat = 18
    static let cardRadius: CGFloat = 22
    static let sectionSpacing: CGFloat = 26
    static let headerToContentSpacing: CGFloat = 10
    static let itemSpacing: CGFloat = 12
    static let surfaceToNoteSpacing: CGFloat = 6
    static let rowHorizontalPadding: CGFloat = 16
    static let rowVerticalPadding: CGFloat = 12
    static let rowMinHeight: CGFloat = 48
    static let iconWidth: CGFloat = 22
    static let iconTextSpacing: CGFloat = 12

    @MainActor
    static func dismissKeyboard() {
        UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil)
    }
}

enum IOSFormSurfaceState: Equatable {
    case normal
    case error
}

private struct IOSFormSurfaceModifier: ViewModifier {
    @Environment(\.colorScheme) private var colorScheme
    let radius: CGFloat
    let state: IOSFormSurfaceState

    func body(content: Content) -> some View {
        content
            .background(
                RoundedRectangle(cornerRadius: radius, style: .continuous)
                    .fill(UPicTheme.surface)
                    .shadow(
                        color: colorScheme == .dark ? .clear : .black.opacity(0.025),
                        radius: 6,
                        y: 2
                    )
            )
            .overlay {
                RoundedRectangle(cornerRadius: radius, style: .continuous)
                    .strokeBorder(strokeColor, lineWidth: strokeWidth)
                    .allowsHitTesting(false)
            }
            .animation(.easeOut(duration: 0.16), value: state)
    }

    private var strokeColor: Color {
        switch state {
        case .normal:
            Color.primary.opacity(colorScheme == .dark ? 0.10 : 0.05)
        case .error:
            Color.red.opacity(colorScheme == .dark ? 0.85 : 0.70)
        }
    }

    private var strokeWidth: CGFloat {
        state == .normal ? 0.5 : 1.25
    }
}

extension View {
    func iosFormSurface(
        radius: CGFloat = IOSFormStyle.fieldRadius,
        state: IOSFormSurfaceState = .normal
    ) -> some View {
        modifier(IOSFormSurfaceModifier(radius: radius, state: state))
    }
}

/// Top-level form section with Level-1 primary header, consistent item rhythm,
/// and optional section-level footer note.
struct IOSFormSection<Content: View, Footer: View>: View {
    let title: String?
    @ViewBuilder let content: Content
    @ViewBuilder let footer: Footer

    init(
        _ title: String? = nil,
        @ViewBuilder content: () -> Content,
        @ViewBuilder footer: () -> Footer
    ) {
        self.title = title
        self.content = content()
        self.footer = footer()
    }

    init(
        _ title: String? = nil,
        @ViewBuilder content: () -> Content
    ) where Footer == EmptyView {
        self.title = title
        self.content = content()
        self.footer = EmptyView()
    }

    var body: some View {
        VStack(alignment: .leading, spacing: IOSFormStyle.headerToContentSpacing) {
            if let title, !title.isEmpty {
                Text(title)
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(.primary)
                    .padding(.leading, 4)
                    .accessibilityAddTraits(.isHeader)
            }
            VStack(alignment: .leading, spacing: IOSFormStyle.itemSpacing) {
                content
            }
            if Footer.self != EmptyView.self {
                footer
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.horizontal, 6)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

/// Homogeneous multi-row card (for grouped selectors, toggles, disclosures,
/// or previews) using Apple's iOS 26/27 generous card radius.
struct IOSFormCard<Content: View>: View {
    var radius: CGFloat = IOSFormStyle.cardRadius
    @ViewBuilder let content: Content

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            content
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .iosFormSurface(radius: radius)
    }
}

/// Hairline separator aligned with either plain text rows or monochrome-icon rows.
struct IOSFormDivider: View {
    var hasLeadingIcon: Bool = false

    var body: some View {
        Divider()
            .padding(
                .leading,
                hasLeadingIcon
                    ? IOSFormStyle.rowHorizontalPadding + IOSFormStyle.iconWidth + IOSFormStyle.iconTextSpacing
                    : IOSFormStyle.rowHorizontalPadding
            )
    }
}

/// Restrained monochrome outline symbol used inside editing form cards.
struct IOSFormRowIcon: View {
    let symbol: String
    var color: Color = .secondary

    var body: some View {
        Image(systemName: symbol)
            .font(.system(size: 16, weight: .regular))
            .foregroundStyle(color)
            .frame(width: IOSFormStyle.iconWidth, alignment: .center)
            .accessibilityHidden(true)
    }
}

/// Native-metric adaptive standalone input pill container.
/// Uses an invisible native font sizer (`caption2` + `valueFont`) so the pill
/// automatically takes the exact native 2-line height for any iOS version,
/// script, or Dynamic Type size — guaranteeing 0.0pt shift across empty,
/// focused, and populated states without any hardcoded height or offset values.
struct IOSFormLabeledField<Control: View, Trailing: View>: View {
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    let title: String?
    var symbol: String? = nil
    var isEmpty: Bool = true
    var isFocused: Bool = false
    var heroStyle: Bool = false
    var valueFont: Font = .body
    var errorMessage: String? = nil
    var errorIdentifier: String? = nil
    var help: String? = nil
    var helpIdentifier: String? = nil
    var helpAccessibilityLabel: String? = nil
    var onActivate: (() -> Void)? = nil
    @ViewBuilder let control: Control
    @ViewBuilder let trailing: Trailing

    init(
        title: String?,
        symbol: String? = nil,
        isEmpty: Bool = true,
        isFocused: Bool = false,
        heroStyle: Bool = false,
        valueFont: Font = .body,
        errorMessage: String? = nil,
        errorIdentifier: String? = nil,
        help: String? = nil,
        helpIdentifier: String? = nil,
        helpAccessibilityLabel: String? = nil,
        onActivate: (() -> Void)? = nil,
        @ViewBuilder control: () -> Control,
        @ViewBuilder trailing: () -> Trailing
    ) {
        self.title = title
        self.symbol = symbol
        self.isEmpty = isEmpty
        self.isFocused = isFocused
        self.heroStyle = heroStyle
        self.valueFont = valueFont
        self.errorMessage = errorMessage
        self.errorIdentifier = errorIdentifier
        self.help = help
        self.helpIdentifier = helpIdentifier
        self.helpAccessibilityLabel = helpAccessibilityLabel
        self.onActivate = onActivate
        self.control = control()
        self.trailing = trailing()
    }

    init(
        title: String?,
        symbol: String? = nil,
        isEmpty: Bool = true,
        isFocused: Bool = false,
        heroStyle: Bool = false,
        valueFont: Font = .body,
        errorMessage: String? = nil,
        errorIdentifier: String? = nil,
        help: String? = nil,
        helpIdentifier: String? = nil,
        helpAccessibilityLabel: String? = nil,
        onActivate: (() -> Void)? = nil,
        @ViewBuilder control: () -> Control
    ) where Trailing == EmptyView {
        self.init(
            title: title,
            symbol: symbol,
            isEmpty: isEmpty,
            isFocused: isFocused,
            heroStyle: heroStyle,
            valueFont: valueFont,
            errorMessage: errorMessage,
            errorIdentifier: errorIdentifier,
            help: help,
            helpIdentifier: helpIdentifier,
            helpAccessibilityLabel: helpAccessibilityLabel,
            onActivate: onActivate,
            control: control,
            trailing: { EmptyView() }
        )
    }

    private var surfaceState: IOSFormSurfaceState {
        errorMessage != nil ? .error : .normal
    }

    private var isFloated: Bool {
        isFocused || !isEmpty
    }

    var body: some View {
        VStack(alignment: .leading, spacing: IOSFormStyle.surfaceToNoteSpacing) {
            HStack(alignment: .center, spacing: 8) {
                HStack(alignment: .center, spacing: IOSFormStyle.iconTextSpacing) {
                    if let symbol {
                        IOSFormRowIcon(
                            symbol: symbol,
                            color: isFocused ? UPicTheme.brandAzure : .secondary
                        )
                        .animation(.easeOut(duration: 0.16), value: isFocused)
                    }
                    fieldBody
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .contentShape(Rectangle())
                .onTapGesture {
                    onActivate?()
                }

                if Trailing.self != EmptyView.self {
                    trailing
                }
            }
            .padding(.horizontal, IOSFormStyle.rowHorizontalPadding)
            .padding(.vertical, heroStyle ? 12 : 8)
            .frame(maxWidth: .infinity, minHeight: IOSFormStyle.rowMinHeight, alignment: .leading)
            .iosFormSurface(radius: IOSFormStyle.fieldRadius, state: surfaceState)

            if let errorMessage {
                Label(errorMessage, systemImage: "exclamationmark.circle.fill")
                    .font(.footnote)
                    .foregroundStyle(.red)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.horizontal, 6)
                    .accessibilityElement(children: .ignore)
                    .accessibilityLabel(errorMessage)
                    .modifier(OptionalAccessibilityIdentifier(id: errorIdentifier))
            }
            if let help, !help.isEmpty {
                Text(help)
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.horizontal, 6)
                    .modifier(OptionalAccessibilityLabel(label: helpAccessibilityLabel))
                    .modifier(OptionalAccessibilityIdentifier(id: helpIdentifier))
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    @ViewBuilder private var fieldBody: some View {
        if heroStyle || title == nil || title?.isEmpty == true {
            control
        } else if dynamicTypeSize.isAccessibilitySize {
            VStack(alignment: .leading, spacing: 3) {
                if let title {
                    Text(title)
                        .font(.footnote.weight(.medium))
                        .foregroundStyle(isFocused ? UPicTheme.brandAzure : .secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                control
            }
        } else if let title {
            IOSFloatingFieldLayout(isFloated: isFloated) {
                Text(title)
                    .font(.caption2.weight(.medium))
                    .foregroundStyle(isFocused ? UPicTheme.brandAzure : .secondary)
                    .lineLimit(1)
                    .truncationMode(.tail)
                    .opacity(isFloated ? 1 : 0)
                    .accessibilityHidden(true)

                Text(title)
                    .font(valueFont)
                    .lineLimit(1)
                    .hidden()
                    .accessibilityHidden(true)

                control
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }
}

/// Pure SwiftUI `Layout` that measures the actual caption label and actual input
/// control directly so the pill height stays locked to `caption + spacing + max(ref, control)`
/// across every iOS version, script (CJK/Latin), and Dynamic Type size (0.0pt height shift),
/// while centering `control` vertically when idle and resting it below the caption when floated.
private struct IOSFloatingFieldLayout: Layout {
    var isFloated: Bool
    var spacing: CGFloat = 2

    func sizeThatFits(
        proposal: ProposedViewSize,
        subviews: Subviews,
        cache: inout ()
    ) -> CGSize {
        guard subviews.count == 3 else {
            return subviews.last?.sizeThatFits(proposal) ?? .zero
        }
        let widthProposal = ProposedViewSize(width: proposal.width, height: nil)
        let captionSize = subviews[0].sizeThatFits(widthProposal)
        let refValueSize = subviews[1].sizeThatFits(widthProposal)
        let controlSize = subviews[2].sizeThatFits(widthProposal)
        let width = proposal.width ?? max(captionSize.width, refValueSize.width, controlSize.width)
        let rowHeight = max(refValueSize.height, controlSize.height)
        return CGSize(
            width: width,
            height: captionSize.height + spacing + rowHeight
        )
    }

    func placeSubviews(
        in bounds: CGRect,
        proposal: ProposedViewSize,
        subviews: Subviews,
        cache: inout ()
    ) {
        guard subviews.count == 3 else {
            subviews.last?.place(at: bounds.origin, proposal: proposal)
            return
        }
        let widthProposal = ProposedViewSize(width: bounds.width, height: nil)
        let captionSize = subviews[0].sizeThatFits(widthProposal)
        let refValueSize = subviews[1].sizeThatFits(widthProposal)
        let controlSize = subviews[2].sizeThatFits(widthProposal)
        let rowHeight = max(refValueSize.height, controlSize.height)

        subviews[0].place(
            at: CGPoint(x: bounds.minX, y: bounds.minY),
            anchor: .topLeading,
            proposal: ProposedViewSize(width: bounds.width, height: captionSize.height)
        )
        subviews[1].place(
            at: CGPoint(x: bounds.minX, y: bounds.minY),
            anchor: .topLeading,
            proposal: ProposedViewSize(width: bounds.width, height: refValueSize.height)
        )

        let controlY: CGFloat = isFloated
            ? bounds.minY + captionSize.height + spacing + (rowHeight - controlSize.height) / 2
            : bounds.minY + (bounds.height - controlSize.height) / 2
        subviews[2].place(
            at: CGPoint(x: bounds.minX, y: controlY),
            anchor: .topLeading,
            proposal: ProposedViewSize(width: bounds.width, height: controlSize.height)
        )
    }
}

/// Self-contained iOS text input pill that manages its own `@FocusState`,
/// whole-pill tap activation, native prompt switching (field title when idle,
/// format example when focused), and zero-shift adaptive height.
struct IOSFormTextField<Trailing: View>: View {
    let title: String
    @Binding var text: String
    var symbol: String? = nil
    var example: String? = nil
    var heroStyle: Bool = false
    var font: Font = .body
    var keyboardType: UIKeyboardType = .default
    var textContentType: UITextContentType? = nil
    var autocapitalization: TextInputAutocapitalization = .never
    var autocorrectionDisabled: Bool = true
    var submitLabel: SubmitLabel = .done
    var isDisabled: Bool = false
    var errorMessage: String? = nil
    var errorIdentifier: String? = nil
    var help: String? = nil
    var helpIdentifier: String? = nil
    var helpAccessibilityLabel: String? = nil
    var accessibilityLabelText: String? = nil
    var accessibilityIdentifier: String? = nil
    var onSubmit: (() -> Void)? = nil
    @ViewBuilder let trailing: Trailing

    @FocusState private var isFocused: Bool

    init(
        _ title: String,
        text: Binding<String>,
        symbol: String? = nil,
        example: String? = nil,
        heroStyle: Bool = false,
        font: Font = .body,
        keyboardType: UIKeyboardType = .default,
        textContentType: UITextContentType? = nil,
        autocapitalization: TextInputAutocapitalization = .never,
        autocorrectionDisabled: Bool = true,
        submitLabel: SubmitLabel = .done,
        isDisabled: Bool = false,
        errorMessage: String? = nil,
        errorIdentifier: String? = nil,
        help: String? = nil,
        helpIdentifier: String? = nil,
        helpAccessibilityLabel: String? = nil,
        accessibilityLabel: String? = nil,
        accessibilityIdentifier: String? = nil,
        onSubmit: (() -> Void)? = nil,
        @ViewBuilder trailing: () -> Trailing
    ) {
        self.title = title
        _text = text
        self.symbol = symbol
        self.example = example
        self.heroStyle = heroStyle
        self.font = font
        self.keyboardType = keyboardType
        self.textContentType = textContentType
        self.autocapitalization = autocapitalization
        self.autocorrectionDisabled = autocorrectionDisabled
        self.submitLabel = submitLabel
        self.isDisabled = isDisabled
        self.errorMessage = errorMessage
        self.errorIdentifier = errorIdentifier
        self.help = help
        self.helpIdentifier = helpIdentifier
        self.helpAccessibilityLabel = helpAccessibilityLabel
        self.accessibilityLabelText = accessibilityLabel
        self.accessibilityIdentifier = accessibilityIdentifier
        self.onSubmit = onSubmit
        self.trailing = trailing()
    }

    init(
        _ title: String,
        text: Binding<String>,
        symbol: String? = nil,
        example: String? = nil,
        heroStyle: Bool = false,
        font: Font = .body,
        keyboardType: UIKeyboardType = .default,
        textContentType: UITextContentType? = nil,
        autocapitalization: TextInputAutocapitalization = .never,
        autocorrectionDisabled: Bool = true,
        submitLabel: SubmitLabel = .done,
        isDisabled: Bool = false,
        errorMessage: String? = nil,
        errorIdentifier: String? = nil,
        help: String? = nil,
        helpIdentifier: String? = nil,
        helpAccessibilityLabel: String? = nil,
        accessibilityLabel: String? = nil,
        accessibilityIdentifier: String? = nil,
        onSubmit: (() -> Void)? = nil
    ) where Trailing == EmptyView {
        self.init(
            title,
            text: text,
            symbol: symbol,
            example: example,
            heroStyle: heroStyle,
            font: font,
            keyboardType: keyboardType,
            textContentType: textContentType,
            autocapitalization: autocapitalization,
            autocorrectionDisabled: autocorrectionDisabled,
            submitLabel: submitLabel,
            isDisabled: isDisabled,
            errorMessage: errorMessage,
            errorIdentifier: errorIdentifier,
            help: help,
            helpIdentifier: helpIdentifier,
            helpAccessibilityLabel: helpAccessibilityLabel,
            accessibilityLabel: accessibilityLabel,
            accessibilityIdentifier: accessibilityIdentifier,
            onSubmit: onSubmit,
            trailing: { EmptyView() }
        )
    }

    private var promptText: String {
        if isFocused {
            return (example?.isEmpty == false) ? (example ?? "") : ""
        }
        return title
    }

    var body: some View {
        IOSFormLabeledField(
            title: title,
            symbol: symbol,
            isEmpty: text.isEmpty,
            isFocused: isFocused,
            heroStyle: heroStyle,
            valueFont: font,
            errorMessage: errorMessage,
            errorIdentifier: errorIdentifier,
            help: help,
            helpIdentifier: helpIdentifier,
            helpAccessibilityLabel: helpAccessibilityLabel,
            onActivate: {
                if !isDisabled { isFocused = true }
            }
        ) {
            TextField(
                accessibilityLabelText ?? title,
                text: $text,
                prompt: Text(verbatim: promptText)
                    .foregroundStyle(Color(uiColor: .placeholderText))
            )
            .font(font)
            .foregroundStyle(.primary)
            .keyboardType(keyboardType)
            .textContentType(textContentType)
            .textInputAutocapitalization(autocapitalization)
            .autocorrectionDisabled(autocorrectionDisabled)
            .submitLabel(submitLabel)
            .disabled(isDisabled)
            .focused($isFocused)
            .onSubmit {
                if let onSubmit {
                    onSubmit()
                } else {
                    isFocused = false
                }
            }
            .accessibilityLabel(accessibilityLabelText ?? title)
            .modifier(OptionalAccessibilityIdentifier(id: accessibilityIdentifier))
        } trailing: {
            trailing
        }
    }
}

/// Standalone or card-embedded single-line menu picker row.
/// Uses a full-row `Menu` tap target so tapping anywhere on the row opens
/// the in-place iOS menu without pushing another navigation page.
struct IOSFormMenuPickerRow<MenuContent: View>: View {
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    let title: String
    let value: String
    var symbol: String? = nil
    var accessibilityID: String? = nil
    var isStandalone: Bool = false
    @ViewBuilder let menuContent: MenuContent

    var body: some View {
        let menu = Menu {
            menuContent
        } label: {
            rowLabel
                .padding(.horizontal, IOSFormStyle.rowHorizontalPadding)
                .padding(.vertical, IOSFormStyle.rowVerticalPadding)
                .frame(maxWidth: .infinity, minHeight: IOSFormStyle.rowMinHeight, alignment: .leading)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(title)
        .accessibilityValue(value)
        .modifier(OptionalAccessibilityIdentifier(id: accessibilityID))

        if isStandalone {
            menu.iosFormSurface(radius: IOSFormStyle.fieldRadius)
        } else {
            menu
        }
    }

    @ViewBuilder private var rowLabel: some View {
        if dynamicTypeSize.isAccessibilitySize {
            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: IOSFormStyle.iconTextSpacing) {
                    if let symbol { IOSFormRowIcon(symbol: symbol) }
                    Text(title)
                        .font(.body)
                        .foregroundStyle(.primary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                HStack(spacing: 6) {
                    Text(value)
                        .font(.body)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                    Spacer(minLength: 4)
                    Image(systemName: "chevron.up.chevron.down")
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(.tertiary)
                }
            }
        } else {
            HStack(spacing: IOSFormStyle.iconTextSpacing) {
                if let symbol { IOSFormRowIcon(symbol: symbol) }
                Text(title)
                    .font(.body)
                    .foregroundStyle(.primary)
                    .lineLimit(1)
                    .layoutPriority(1)
                Spacer(minLength: 10)
                HStack(spacing: 5) {
                    Text(value)
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .truncationMode(.tail)
                    Image(systemName: "chevron.up.chevron.down")
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(.tertiary)
                        .accessibilityHidden(true)
                }
            }
        }
    }
}

/// Standalone or card-embedded native toggle row with optional monochrome icon.
struct IOSFormToggleRow: View {
    let title: String
    @Binding var isOn: Bool
    var symbol: String? = nil
    var accessibilityID: String? = nil
    var isStandalone: Bool = false

    var body: some View {
        let row = Toggle(isOn: $isOn) {
            HStack(spacing: IOSFormStyle.iconTextSpacing) {
                if let symbol { IOSFormRowIcon(symbol: symbol) }
                Text(title)
                    .font(.body)
                    .foregroundStyle(.primary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(.horizontal, IOSFormStyle.rowHorizontalPadding)
        .padding(.vertical, 9)
        .frame(maxWidth: .infinity, minHeight: IOSFormStyle.rowMinHeight, alignment: .leading)
        .modifier(OptionalAccessibilityIdentifier(id: accessibilityID))

        if isStandalone {
            row.iosFormSurface(radius: IOSFormStyle.fieldRadius)
        } else {
            row
        }
    }
}

/// Standalone or card-embedded disclosure header with monochrome icon and
/// optional compact status pill (e.g. "已开启").
struct IOSFormDisclosureRow: View {
    let title: String
    @Binding var isExpanded: Bool
    var symbol: String? = nil
    var statusText: String? = nil
    var statusTint: Color = UPicTheme.brandAzure
    var accessibilityID: String? = nil
    var accessibilityHintText: String? = nil
    var isStandalone: Bool = false

    var body: some View {
        let button = Button {
            withAnimation(.snappy(duration: 0.22)) {
                isExpanded.toggle()
            }
        } label: {
            HStack(spacing: IOSFormStyle.iconTextSpacing) {
                if let symbol { IOSFormRowIcon(symbol: symbol) }
                Text(title)
                    .font(.body)
                    .foregroundStyle(.primary)
                    .fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 8)
                if let statusText, !statusText.isEmpty {
                    IOSMetadataPill(text: statusText, tint: statusTint, prominent: true)
                        .fixedSize()
                }
                Image(systemName: isExpanded ? "chevron.down" : "chevron.right")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.tertiary)
                    .accessibilityHidden(true)
            }
            .padding(.horizontal, IOSFormStyle.rowHorizontalPadding)
            .padding(.vertical, IOSFormStyle.rowVerticalPadding)
            .frame(maxWidth: .infinity, minHeight: IOSFormStyle.rowMinHeight, alignment: .leading)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityValue(isExpanded ? L10n.tr("已展开") : L10n.tr("已折叠"))
        .modifier(OptionalAccessibilityHint(hint: accessibilityHintText))
        .modifier(OptionalAccessibilityIdentifier(id: accessibilityID))

        if isStandalone {
            button.iosFormSurface(radius: IOSFormStyle.fieldRadius)
        } else {
            button
        }
    }
}

private struct OptionalAccessibilityIdentifier: ViewModifier {
    let id: String?
    func body(content: Content) -> some View {
        if let id, !id.isEmpty {
            content.accessibilityIdentifier(id)
        } else {
            content
        }
    }
}

private struct OptionalAccessibilityLabel: ViewModifier {
    let label: String?
    func body(content: Content) -> some View {
        if let label, !label.isEmpty {
            content.accessibilityLabel(label)
        } else {
            content
        }
    }
}

private struct OptionalAccessibilityHint: ViewModifier {
    let hint: String?
    func body(content: Content) -> some View {
        if let hint, !hint.isEmpty {
            content.accessibilityHint(hint)
        } else {
            content
        }
    }
}
#endif
