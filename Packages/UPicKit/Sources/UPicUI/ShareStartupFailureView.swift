import UPicLocalization
import SwiftUI
import UPicData

/// A failed shared-store bootstrap still needs an explicit extension exit.
public struct ShareStartupFailureView: View {
    private let message: String
    private let close: () -> Void

    public init(error: any Error, close: @escaping () -> Void) {
        message = (error as? LibraryError)?.localizedDescription
            ?? L10n.tr("暂时无法打开共享资料库，请先打开 uPic 检查后再重新分享。")
        self.close = close
    }

    public var body: some View {
        VStack(spacing: 16) {
            #if os(iOS)
            IOSTintedSymbolBadge(symbol: "externaldrive.badge.exclamationmark", color: .orange, size: 58)
            Text(L10n.tr("无法准备分享")).font(.title3.weight(.semibold))
            Text(message).font(.subheadline).foregroundStyle(.secondary).multilineTextAlignment(.center)
            Button(action: close) {
                Text(L10n.tr("关闭"))
                    .font(.headline)
                    .padding(.horizontal, 24)
                    .padding(.vertical, 6)
            }
            .buttonStyle(.borderedProminent)
            .buttonBorderShape(.capsule)
            .tint(UPicTheme.brandAzure)
            .padding(.top, 4)
            .accessibilityIdentifier("share.close")
            #else
            MacTintedBadge(symbol: "externaldrive.badge.exclamationmark", color: .orange, size: 54)
            Text(L10n.tr("无法准备分享")).font(.title3.weight(.semibold))
            Text(message).font(.callout).foregroundStyle(.secondary).multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
            Button(L10n.tr("关闭"), action: close)
                .buttonStyle(.borderedProminent)
                .tint(UPicTheme.brandAzure)
                .keyboardShortcut(.cancelAction)
                .accessibilityIdentifier("share.close")
            #endif
        }.padding(28).frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

/// Branded recovery screen when the main app's shared library fails to bootstrap.
public struct LibraryStartupFailureView: View {
    private let message: String

    public init(error: any Error) {
        self.message = error.localizedDescription
    }

    public var body: some View {
        VStack(spacing: 20) {
            Spacer(minLength: 40)
            #if os(iOS)
            IOSTintedSymbolBadge(symbol: "externaldrive.badge.exclamationmark", color: .orange, size: 68)
            #else
            MacTintedBadge(symbol: "externaldrive.badge.exclamationmark", color: .orange, size: 62)
            #endif
            VStack(spacing: 8) {
                Text(L10n.tr("无法打开资料库"))
                    .font(.title2.weight(.bold))
                    .multilineTextAlignment(.center)
                Text(message)
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .padding(.horizontal, 16)
            Spacer(minLength: 40)
        }
        .padding(28)
        .frame(maxWidth: 460)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        #if os(iOS)
        .background(UPicTheme.canvasBackground.ignoresSafeArea())
        #else
        .background(MacCanvasBackground())
        #endif
    }
}
