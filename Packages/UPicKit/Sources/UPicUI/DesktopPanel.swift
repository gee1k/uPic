#if os(macOS)
import SwiftUI

/// Shared spacing and elevated surfaces for desktop detail, preview, and modal panels.
struct DesktopPanelHeader: View {
    let title: String
    let symbol: String
    var subtitle: String? = nil
    var tint: Color = UPicTheme.brandAzure
    var showsBrandMark: Bool = false

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 12) {
                if showsBrandMark {
                    UPicCloudMark(size: 30)
                } else {
                    MacTintedBadge(symbol: symbol, color: tint, size: 30)
                }
                VStack(alignment: .leading, spacing: 2) {
                    Text(title)
                        .font(.headline)
                        .lineLimit(1)
                        .truncationMode(.middle)
                        .help(title)
                    if let subtitle, !subtitle.isEmpty {
                        Text(subtitle)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                }
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 20)
            .padding(.vertical, 13)
            .background(Color(nsColor: .windowBackgroundColor))
            Divider()
        }
        .fixedSize(horizontal: false, vertical: true)
    }
}

struct DesktopPanelGroup<Content: View>: View {
    @ViewBuilder let content: Content

    var body: some View {
        VStack(alignment: .leading, spacing: 12) { content }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(16)
            .macFlagshipCard(radius: MacTheme.cardRadius)
    }
}

struct DesktopPanelFooter<Content: View>: View {
    @ViewBuilder let content: Content

    var body: some View {
        VStack(spacing: 0) {
            Divider()
            HStack(spacing: 10) { content }
                .font(.callout).controlSize(.regular).buttonStyle(.bordered)
                .padding(.horizontal, 20).padding(.vertical, 13)
                .background(Color(nsColor: .windowBackgroundColor))
                .accessibilityElement(children: .contain)
        }
        .fixedSize(horizontal: false, vertical: true)
    }
}
#endif
