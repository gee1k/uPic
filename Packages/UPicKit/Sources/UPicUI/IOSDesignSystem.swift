import SwiftUI

/// Visual tokens and reusable surfaces anchored to uPic's cyan-to-azure cloud
/// brand mark and adaptive Apple system materials across iOS, iPadOS, and macOS.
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

    #if os(iOS)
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
    #endif
}

/// Brand mark matching uPic's AppIcon: layered blue cloud with curved upward arrow
/// on a crisp white continuous squircle tile.
struct UPicCloudMark: View {
    @Environment(\.colorScheme) private var colorScheme
    var size: CGFloat = 64

    private static let cloudImage: Image? = {
        guard let url = Bundle.module.url(forResource: "UPicBrandCloud", withExtension: "png"),
              let data = try? Data(contentsOf: url) else { return nil }
        #if os(macOS)
        guard let nsImage = NSImage(data: data) else { return nil }
        return Image(nsImage: nsImage)
        #else
        guard let uiImage = UIImage(data: data) else { return nil }
        return Image(uiImage: uiImage)
        #endif
    }()

    var body: some View {
        let radius = size * 0.23
        ZStack {
            RoundedRectangle(cornerRadius: radius, style: .continuous)
                .fill(.white)
            if let cloudImage = Self.cloudImage {
                cloudImage
                    .resizable()
                    .interpolation(.high)
                    .scaledToFit()
                    .frame(width: size * 0.86, height: size * 0.86)
                    .offset(x: size * 0.004, y: -size * 0.015)
                    .shadow(color: .black.opacity(0.10), radius: size * 0.04, y: size * 0.02)
            } else {
                Image(systemName: "icloud.and.arrow.up.fill")
                    .font(.system(size: size * 0.44, weight: .semibold))
                    .foregroundStyle(UPicTheme.brandGradient)
            }
            RoundedRectangle(cornerRadius: radius, style: .continuous)
                .strokeBorder(
                    colorScheme == .dark ? Color.white.opacity(0.16) : Color.black.opacity(0.08),
                    lineWidth: 0.75
                )
        }
        .frame(width: size, height: size)
        .shadow(
            color: colorScheme == .dark ? .black.opacity(0.42) : UPicTheme.brandAzure.opacity(0.16),
            radius: size * 0.16,
            y: size * 0.06
        )
        .accessibilityHidden(true)
    }
}

#if os(iOS)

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
                    .shadow(
                        color: colorScheme == .dark ? .clear : .black.opacity(0.035),
                        radius: 10,
                        y: 3
                    )
            )
            .overlay {
                RoundedRectangle(cornerRadius: radius, style: .continuous)
                    .strokeBorder(
                        Color.primary.opacity(colorScheme == .dark ? 0.10 : 0.055),
                        lineWidth: 0.5
                    )
                    .allowsHitTesting(false)
            }
    }
}

/// Compatibility press style forwarding to `UPicTactileButtonStyle(.surfaceTile)`.
/// Prefer `UPicTactileButtonStyle` directly so callers specify exact surface kind,
/// clipping shape, and semantic haptic feedback.
struct IOSCardPressStyle: PrimitiveButtonStyle {
    var kind: UPicInteractionSurfaceKind = .surfaceTile
    var cornerRadius: CGFloat = UPicTheme.tileRadius
    var haptic: UPicHaptic = .none

    func makeBody(configuration: Configuration) -> some View {
        UPicTactileButtonStyle(kind, cornerRadius: cornerRadius, haptic: haptic)
            .makeBody(configuration: configuration)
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
