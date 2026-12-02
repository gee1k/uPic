#if os(macOS)
import SwiftUI

/// Shared spacing and surfaces for desktop detail and result panels.
struct DesktopPanelHeader: View {
    let title: String
    let symbol: String

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: symbol)
                .font(.system(size: 18, weight: .medium))
                .foregroundStyle(.tint)
                .accessibilityHidden(true)
            Text(title).font(.headline)
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 20).padding(.vertical, 12)
        Divider()
    }
}

struct DesktopPanelGroup<Content: View>: View {
    @ViewBuilder let content: Content

    var body: some View {
        VStack(alignment: .leading, spacing: 12) { content }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(14)
            .background(.quaternary.opacity(0.5), in: RoundedRectangle(cornerRadius: 10))
            .overlay {
                RoundedRectangle(cornerRadius: 10)
                    .strokeBorder(Color(nsColor: .separatorColor).opacity(0.45), lineWidth: 0.5)
                    .allowsHitTesting(false)
            }
    }
}

struct DesktopPanelFooter<Content: View>: View {
    @ViewBuilder let content: Content

    var body: some View {
        Divider()
        HStack(spacing: 10) { content }
            .font(.callout).controlSize(.regular).buttonStyle(.bordered)
            .padding(.horizontal, 20).padding(.vertical, 12)
            .accessibilityElement(children: .contain)
    }
}
#endif
