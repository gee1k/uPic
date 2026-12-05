#if os(macOS)
import AppKit
import SwiftUI

/// Desktop visual tokens and reusable surfaces crafted for macOS Tahoe / Sequoia.
/// Shares uPic's cyan-to-azure brand identity while staying 100% authentic macOS.
enum MacTheme {
    static let cardRadius: CGFloat = 12
    static let controlRadius: CGFloat = 10
    static let tileRadius: CGFloat = 10
    static let pageHorizontalPadding: CGFloat = 22

    static let windowBackground = Color(nsColor: .windowBackgroundColor)
    static let cardSurface = Color(nsColor: .controlBackgroundColor)
    static let wellSurface = Color(nsColor: .textBackgroundColor)
}

/// Crisp adaptive macOS backdrop: subtle elevated contrast in Light Mode and
/// clean native window depth in Dark Mode.
struct MacCanvasBackground: View {
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        if colorScheme == .dark {
            Color(nsColor: .windowBackgroundColor)
        } else {
            Color(nsColor: .windowBackgroundColor)
                .overlay(Color.black.opacity(0.022))
        }
    }
}

/// macOS System Settings–style rounded-square gradient SF Symbol badge.
struct MacSettingsBadge: View {
    let symbol: String
    let color: Color
    var size: CGFloat = 26

    var body: some View {
        ZStack {
            RoundedRectangle(cornerRadius: size * 0.25, style: .continuous)
                .fill(color.gradient)
            Image(systemName: symbol)
                .font(.system(size: size * 0.5, weight: .semibold))
                .foregroundStyle(.white)
        }
        .frame(width: size, height: size)
        .accessibilityHidden(true)
    }
}

/// Soft tinted rounded-square container for desktop panel headers, cards, and empty states.
struct MacTintedBadge: View {
    let symbol: String
    let color: Color
    var size: CGFloat = 34

    var body: some View {
        ZStack {
            RoundedRectangle(cornerRadius: size * 0.28, style: .continuous)
                .fill(color.opacity(0.13))
            Image(systemName: symbol)
                .font(.system(size: size * 0.44, weight: .semibold))
                .foregroundStyle(color)
        }
        .frame(width: size, height: size)
        .accessibilityHidden(true)
    }
}

/// Compact capsule tag for desktop status, version, format, and capability metadata.
struct MacMetadataPill: View {
    let text: String
    var symbol: String? = nil
    var tint: Color = .secondary
    var prominent: Bool = false

    var body: some View {
        HStack(spacing: 4) {
            if let symbol {
                Image(systemName: symbol)
                    .font(.system(size: 9.5, weight: .semibold))
            }
            Text(text)
                .font(.caption.weight(prominent ? .semibold : .medium))
                .lineLimit(1)
        }
        .foregroundStyle(prominent ? tint : .secondary)
        .padding(.horizontal, 8)
        .padding(.vertical, 3)
        .background(
            Capsule(style: .continuous)
                .fill(prominent ? tint.opacity(0.13) : Color.primary.opacity(0.06))
        )
    }
}

/// Crisp desktop card with hairline separator stroke and feather-light Light Mode lift.
private struct MacFlagshipCardModifier: ViewModifier {
    @Environment(\.colorScheme) private var colorScheme
    let radius: CGFloat

    func body(content: Content) -> some View {
        content
            .background(
                RoundedRectangle(cornerRadius: radius, style: .continuous)
                    .fill(colorScheme == .dark ? Color.white.opacity(0.045) : Color(nsColor: .controlBackgroundColor))
                    .shadow(
                        color: colorScheme == .dark ? .clear : .black.opacity(0.03),
                        radius: 6,
                        y: 2
                    )
            )
            .overlay {
                RoundedRectangle(cornerRadius: radius, style: .continuous)
                    .strokeBorder(
                        colorScheme == .dark ? Color.white.opacity(0.10) : Color.black.opacity(0.08),
                        lineWidth: 0.5
                    )
                    .allowsHitTesting(false)
            }
    }
}

/// Subtle desktop mouse hover border and surface feedback for interactive tiles.
/// Respects `@Environment(\.isEnabled)` and clears hover state on disable or disappear.
private struct MacHoverHighlightModifier: ViewModifier {
    @Environment(\.isEnabled) private var isEnabled
    let radius: CGFloat
    var tint: Color = UPicTheme.brandAzure
    @State private var pointerState = UPicMacPointerState()

    func body(content: Content) -> some View {
        let hovered = pointerState.effectiveHovered(isEnabled: isEnabled)
        content
            .overlay {
                RoundedRectangle(cornerRadius: radius, style: .continuous)
                    .strokeBorder(hovered ? tint.opacity(0.45) : .clear, lineWidth: 1)
                    .allowsHitTesting(false)
                    .animation(.easeOut(duration: UPicInteractionTokens.macHoverDuration), value: hovered)
            }
            .onHover { pointerState.setHovered($0, isEnabled: isEnabled) }
            .onChange(of: isEnabled) { _, enabled in
                pointerState.handleEnabledChange(enabled)
            }
            .onDisappear {
                pointerState.reset()
            }
    }
}

/// Subtle desktop mouse hover fill for clickable rows, icon buttons, and list items.
/// Respects `@Environment(\.isEnabled)` and clears hover state on disable or disappear.
private struct MacRowHoverModifier: ViewModifier {
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.isEnabled) private var isEnabled
    let radius: CGFloat
    @State private var pointerState = UPicMacPointerState()

    func body(content: Content) -> some View {
        let hovered = pointerState.effectiveHovered(isEnabled: isEnabled)
        let hoverFill = UPicInteractionTokens.macRowHoverFill(for: colorScheme).color
        content
            .background {
                RoundedRectangle(cornerRadius: radius, style: .continuous)
                    .fill(hovered ? hoverFill : .clear)
                    .animation(.easeOut(duration: UPicInteractionTokens.macHoverDuration), value: hovered)
            }
            .onHover { pointerState.setHovered($0, isEnabled: isEnabled) }
            .onChange(of: isEnabled) { _, enabled in
                pointerState.handleEnabledChange(enabled)
            }
            .onDisappear {
                pointerState.reset()
            }
    }
}

/// Uniform rounded icon tile used for storage service logos across desktop lists and headers.
struct MacServiceIconTile: View {
    let service: StorageService
    var tileSize: CGFloat = 36
    var iconSize: CGFloat = 22
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        ZStack {
            RoundedRectangle(cornerRadius: tileSize * 0.25, style: .continuous)
                .fill(colorScheme == .dark ? Color.white.opacity(0.07) : Color.black.opacity(0.04))
            StorageServiceIcon(service: service, size: iconSize)
        }
        .frame(width: tileSize, height: tileSize)
        .accessibilityHidden(true)
    }
}

extension View {
    func macFlagshipCard(radius: CGFloat = MacTheme.cardRadius) -> some View {
        modifier(MacFlagshipCardModifier(radius: radius))
    }

    func macHoverHighlight(radius: CGFloat = MacTheme.cardRadius, tint: Color = UPicTheme.brandAzure) -> some View {
        modifier(MacHoverHighlightModifier(radius: radius, tint: tint))
    }

    func macRowHover(radius: CGFloat = 8) -> some View {
        modifier(MacRowHoverModifier(radius: radius))
    }
}
#endif
