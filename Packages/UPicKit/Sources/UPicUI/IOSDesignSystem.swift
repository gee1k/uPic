#if os(iOS)
import SwiftUI

/// Visual tokens and reusable surfaces for the native iOS flagship experience.
/// Anchored to uPic's cyan-to-azure cloud brand mark and adaptive iOS system materials.
enum UPicTheme {
    static let brandSky = Color(red: 0.16, green: 0.72, blue: 1.0)
    static let brandAzure = Color(red: 0.04, green: 0.49, blue: 1.0)

    static let brandGradient = LinearGradient(
        colors: [brandSky, brandAzure],
        startPoint: .topLeading,
        endPoint: .bottomTrailing
    )

    static let subtleBrandTint = LinearGradient(
        colors: [brandSky.opacity(0.14), brandAzure.opacity(0.06)],
        startPoint: .topLeading,
        endPoint: .bottomTrailing
    )

    static let canvasBackground = Color(uiColor: .systemGroupedBackground)
    static let surface = Color(uiColor: .secondarySystemGroupedBackground)
    static let elevatedSurface = Color(uiColor: .tertiarySystemGroupedBackground)

    static let cardRadius: CGFloat = 22
    static let tileRadius: CGFloat = 18
    static let badgeRadius: CGFloat = 8
    static let pageHorizontalPadding: CGFloat = 20
    static let readableContentMaxWidth: CGFloat = 760
    static let sheetContentMaxWidth: CGFloat = 620
    static let wideGridMaxWidth: CGFloat = 1080
}

/// Brand mark matching uPic's AppIcon: cyan-to-azure cloud with an upward arrow.
struct UPicCloudMark: View {
    var size: CGFloat = 64

    var body: some View {
        let radius = size * 0.24
        ZStack {
            RoundedRectangle(cornerRadius: radius, style: .continuous)
                .fill(UPicTheme.brandGradient)
            RoundedRectangle(cornerRadius: radius, style: .continuous)
                .strokeBorder(.white.opacity(0.28), lineWidth: 1)
            Image(systemName: "icloud.and.arrow.up.fill")
                .font(.system(size: size * 0.44, weight: .semibold))
                .foregroundStyle(.white)
                .shadow(color: UPicTheme.brandAzure.opacity(0.35), radius: size * 0.08, y: size * 0.04)
        }
        .frame(width: size, height: size)
        .shadow(color: UPicTheme.brandAzure.opacity(0.24), radius: size * 0.18, y: size * 0.08)
        .accessibilityHidden(true)
    }
}

/// Apple Settings-style rounded square icon badge for uniform visual alignment.
struct IOSSettingsBadge: View {
    let symbol: String
    let color: Color
    var size: CGFloat = 29

    var body: some View {
        ZStack {
            RoundedRectangle(cornerRadius: size * 0.26, style: .continuous)
                .fill(color.gradient)
            Image(systemName: symbol)
                .font(.system(size: size * 0.5, weight: .semibold))
                .foregroundStyle(.white)
        }
        .frame(width: size, height: size)
        .accessibilityHidden(true)
    }
}

/// Soft tinted circular/rounded glyph container for action tiles and feature rows.
struct IOSTintedSymbolBadge: View {
    let symbol: String
    let color: Color
    var size: CGFloat = 40

    var body: some View {
        ZStack {
            RoundedRectangle(cornerRadius: size * 0.30, style: .continuous)
                .fill(color.opacity(0.13))
            Image(systemName: symbol)
                .font(.system(size: size * 0.44, weight: .semibold))
                .foregroundStyle(color)
        }
        .frame(width: size, height: size)
        .accessibilityHidden(true)
    }
}

/// Compact capsule tag for destination capabilities and status summaries.
struct IOSMetadataPill: View {
    let text: String
    var symbol: String? = nil
    var tint: Color = .secondary
    var prominent: Bool = false

    var body: some View {
        HStack(spacing: 4) {
            if let symbol {
                Image(systemName: symbol)
                    .font(.caption2.weight(.semibold))
            }
            Text(text)
                .font(.caption.weight(prominent ? .semibold : .medium))
                .lineLimit(1)
        }
        .foregroundStyle(prominent ? tint : .secondary)
        .padding(.horizontal, 9)
        .padding(.vertical, 4)
        .background(
            Capsule(style: .continuous)
                .fill(prominent ? tint.opacity(0.13) : Color.primary.opacity(0.055))
        )
    }
}

/// Crisp adaptive card surface with hairline edge and restrained ambient lift.
private struct IOSFlagshipCardModifier: ViewModifier {
    @Environment(\.colorScheme) private var colorScheme
    let radius: CGFloat

    func body(content: Content) -> some View {
        content
            .background(
                RoundedRectangle(cornerRadius: radius, style: .continuous)
                    .fill(UPicTheme.surface)
            )
            .overlay {
                RoundedRectangle(cornerRadius: radius, style: .continuous)
                    .strokeBorder(
                        Color.primary.opacity(colorScheme == .dark ? 0.10 : 0.055),
                        lineWidth: 0.5
                    )
            }
            .shadow(
                color: colorScheme == .dark ? .clear : .black.opacity(0.035),
                radius: 10,
                y: 3
            )
    }
}

/// Tactile press scale for custom iOS action cards and gallery tiles.
struct IOSCardPressStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed ? 0.982 : 1.0)
            .opacity(configuration.isPressed ? 0.92 : 1.0)
            .animation(.snappy(duration: 0.16), value: configuration.isPressed)
    }
}

extension View {
    func iosFlagshipCard(radius: CGFloat = UPicTheme.cardRadius) -> some View {
        modifier(IOSFlagshipCardModifier(radius: radius))
    }

    /// Constrains content to a comfortable reading measure on iPad while
    /// keeping full width on compact iPhones.
    func iosCenteredColumn(maxWidth: CGFloat = UPicTheme.readableContentMaxWidth) -> some View {
        frame(maxWidth: maxWidth, alignment: .leading)
            .frame(maxWidth: .infinity, alignment: .center)
    }
}
#endif
