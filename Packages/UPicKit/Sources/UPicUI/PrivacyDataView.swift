import UPicLocalization
import SwiftUI

enum UPicWebsite {
    private static func usesChinese(_ locale: Locale) -> Bool {
        locale.language.languageCode?.identifier == "zh"
    }

    static func home(for locale: Locale) -> URL {
        URL(string: usesChinese(locale) ? "https://upic.svend.cc/" : "https://upic.svend.cc/en/")!
    }

    static func support(for locale: Locale) -> URL {
        URL(string: usesChinese(locale) ? "https://upic.svend.cc/support/" : "https://upic.svend.cc/en/support/")!
    }

    static func privacyPolicy(for locale: Locale) -> URL {
        URL(string: usesChinese(locale) ? "https://upic.svend.cc/privacy/" : "https://upic.svend.cc/en/privacy/")!
    }

    static let obsidianPluginReleases = URL(string: "https://github.com/gee1k/obsidian-upic/releases/latest")!
    static let integrationsReleases = URL(string: "https://github.com/gee1k/uPic-Integrations/releases/latest")!

    static func obsidianPluginGuide(for locale: Locale) -> URL {
        URL(
            string: usesChinese(locale)
                ? "https://github.com/gee1k/obsidian-upic/blob/main/README-cn.md"
                : "https://github.com/gee1k/obsidian-upic/blob/main/README.md"
        )!
    }

    static func raycastExtensionGuide(for locale: Locale) -> URL {
        URL(
            string: usesChinese(locale)
                ? "https://github.com/gee1k/uPic-Integrations/blob/main/integrations/raycast/README-cn.md"
                : "https://github.com/gee1k/uPic-Integrations/blob/main/integrations/raycast/README.md"
        )!
    }

    static func alfredWorkflowGuide(for locale: Locale) -> URL {
        URL(
            string: usesChinese(locale)
                ? "https://github.com/gee1k/uPic-Integrations/blob/main/integrations/alfred/README-cn.md"
                : "https://github.com/gee1k/uPic-Integrations/blob/main/integrations/alfred/README.md"
        )!
    }
}

/// An in-app explanation of the current data flow, paired with a link to the
/// full published privacy policy at https://upic.svend.cc.
struct PrivacyDataView: View {
    let model: AppModel
    @State private var registeredErrorPresenter = false
    @Environment(\.dismiss) private var dismiss
    @Environment(\.locale) private var locale
    @Environment(\.openURL) private var openURL

    var body: some View {
        content
            .onAppear {
                guard !registeredErrorPresenter else { return }
                registeredErrorPresenter = true
                model.modalErrorPresenterCount += 1
            }
            .onDisappear {
                guard registeredErrorPresenter else { return }
                registeredErrorPresenter = false
                model.modalErrorPresenterCount = max(0, model.modalErrorPresenterCount - 1)
            }
    }

    @ViewBuilder private var content: some View {
        #if os(macOS)
        VStack(spacing: 0) {
            DesktopPanelHeader(title: L10n.tr("隐私与数据"), symbol: "hand.raised.fill", tint: .green)
            information
            DesktopPanelFooter {
                Spacer()
                doneButton.buttonStyle(.borderedProminent).tint(UPicTheme.brandAzure).keyboardShortcut(.cancelAction)
            }
        }
        .frame(width: 580, height: 540)
        .background(MacCanvasBackground())
        #else
        NavigationStack {
            iosContent
                .navigationTitle(L10n.tr("隐私与数据"))
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .confirmationAction) {
                        doneButton
                    }
                }
        }
        #endif
    }

    #if os(iOS)
    private var iosContent: some View {
        ScrollView {
            VStack(spacing: 16) {
                VStack(spacing: 10) {
                    IOSTintedSymbolBadge(symbol: "hand.raised.fill", color: .green, size: 58)
                    Text(L10n.tr("你的文件只属于你"))
                        .font(.title3.weight(.bold))
                        .multilineTextAlignment(.center)
                    Text(L10n.tr("uPic 直连你自己的云存储，不经中转服务器，也不追踪你的使用习惯。"))
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .padding(.top, 8)
                .padding(.bottom, 4)
                .padding(.horizontal, 12)

                iosPrivacyCard(
                    title: L10n.tr("文件上传"),
                    symbol: "arrow.up.circle.fill",
                    color: UPicTheme.brandAzure,
                    id: "uploads",
                    text: L10n.tr("文件从本机直接上传到你配置的云存储。")
                )
                iosPrivacyCard(
                    title: L10n.tr("iCloud 同步"),
                    symbol: "icloud.fill",
                    color: .cyan,
                    id: "cloud",
                    text: L10n.tr("登录 iCloud 后，上传目标、凭据、设置和历史会自动同步；原文件和上传队列不会同步。")
                )
                iosPrivacyCard(
                    title: L10n.tr("访问凭据"),
                    symbol: "key.fill",
                    color: .orange,
                    id: "credentials",
                    text: L10n.tr("访问凭据保存在本机，并在登录 iCloud 后同步到你的其他设备。")
                )
                iosPrivacyCard(
                    title: L10n.tr("第三方插件"),
                    symbol: "puzzlepiece.extension.fill",
                    color: .indigo,
                    id: "plugins",
                    text: L10n.tr("已信任的插件仅可读取对应目标的凭据，并向已声明的地址发送请求。请只安装可信来源的插件。")
                )
                iosPrivacyCard(
                    title: L10n.tr("购买"),
                    symbol: "checkmark.seal.fill",
                    color: .green,
                    id: "purchases",
                    text: L10n.tr("购买与恢复购买由 App Store 处理。")
                )

                VStack(alignment: .leading, spacing: 10) {
                    HStack(spacing: 10) {
                        IOSSettingsBadge(symbol: "trash.fill", color: .red)
                        Text(L10n.tr("删除数据"))
                            .font(.headline)
                    }
                    explanationText(L10n.tr("删除历史记录会移除本机记录与缩略图。"), id: "deletion")
                    Divider()
                    explanationText(L10n.tr("默认保留远端文件；勾选“同时删除远端文件”时会一并清理。"), id: "retention")
                }
                .padding(16)
                .frame(maxWidth: .infinity, alignment: .leading)
                .iosFlagshipCard(radius: UPicTheme.tileRadius)

                Button { openURL(UPicWebsite.privacyPolicy(for: locale)) } label: {
                    HStack(spacing: 10) {
                        IOSSettingsBadge(symbol: "doc.text.fill", color: UPicTheme.brandAzure)
                        Text(L10n.tr("查看完整隐私政策"))
                            .font(.body.weight(.medium))
                            .foregroundStyle(.primary)
                        Spacer(minLength: 8)
                        Image(systemName: "arrow.up.right")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(.tertiary)
                    }
                    .padding(16)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .iosFlagshipCard(radius: UPicTheme.tileRadius)
                    .contentShape(RoundedRectangle(cornerRadius: UPicTheme.tileRadius, style: .continuous))
                }
                .buttonStyle(UPicTactileButtonStyle(.surfaceBar, cornerRadius: UPicTheme.tileRadius, haptic: .none))
                .accessibilityIdentifier("privacy.data.onlinePolicy")
            }
            .padding(.horizontal, UPicTheme.pageHorizontalPadding)
            .padding(.top, 6)
            .padding(.bottom, 28)
            .iosCenteredColumn(maxWidth: UPicTheme.sheetContentMaxWidth)
        }
        .background(UPicTheme.canvasBackground.ignoresSafeArea())
        .accessibilityIdentifier("privacy.data.content")
    }

    private func iosPrivacyCard(title: String, symbol: String, color: Color, id: String, text: String) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 10) {
                IOSSettingsBadge(symbol: symbol, color: color)
                Text(title).font(.headline)
            }
            explanationText(text, id: id)
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .iosFlagshipCard(radius: UPicTheme.tileRadius)
    }
    #endif

    #if os(macOS)
    private var information: some View {
        ScrollView {
            VStack(spacing: 14) {
                VStack(spacing: 8) {
                    MacTintedBadge(symbol: "hand.raised.fill", color: .green, size: 48)
                    Text(L10n.tr("你的文件只属于你"))
                        .font(.title3.weight(.bold))
                    Text(L10n.tr("uPic 直连你自己的云存储，不经中转服务器，也不追踪你的使用习惯。"))
                        .font(.callout)
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                }
                .padding(.top, 4)
                .padding(.bottom, 4)

                macPrivacyCard(L10n.tr("文件上传"), symbol: "arrow.up.circle.fill", color: UPicTheme.brandAzure, id: "uploads",
                    L10n.tr("文件从本机直接上传到你配置的云存储。"))
                macPrivacyCard(L10n.tr("iCloud 同步"), symbol: "icloud.fill", color: .cyan, id: "cloud",
                    L10n.tr("登录 iCloud 后，上传目标、凭据、设置和历史会自动同步；原文件和上传队列不会同步。"))
                macPrivacyCard(L10n.tr("访问凭据"), symbol: "key.fill", color: .orange, id: "credentials",
                    L10n.tr("访问凭据保存在本机，并在登录 iCloud 后同步到你的其他设备。"))
                macPrivacyCard(L10n.tr("第三方插件"), symbol: "puzzlepiece.extension.fill", color: .indigo, id: "plugins",
                    L10n.tr("已信任的插件仅可读取对应目标的凭据，并向已声明的地址发送请求。请只安装可信来源的插件。"))
                macPrivacyCard(L10n.tr("本地服务"), symbol: "network", color: UPicTheme.brandAzure, id: "localService",
                    L10n.tr("可选功能，默认关闭。仅监听本机回环地址（127.0.0.1）并要求访问密钥认证，调用记录仅保存在本机。"))
                macPrivacyCard(L10n.tr("购买"), symbol: "checkmark.seal.fill", color: .green, id: "purchases",
                    L10n.tr("购买与恢复购买由 App Store 处理。"))

                DesktopPanelGroup {
                    HStack(spacing: 9) {
                        MacSettingsBadge(symbol: "trash.fill", color: .red, size: 22)
                        Text(L10n.tr("删除数据")).font(.subheadline.weight(.semibold))
                    }
                    explanationText(L10n.tr("删除历史记录会移除本机记录与缩略图。"), id: "deletion")
                    Divider()
                    explanationText(L10n.tr("默认保留远端文件；勾选“同时删除远端文件”时会一并清理。"), id: "retention")
                }

                Button { openURL(UPicWebsite.privacyPolicy(for: locale)) } label: {
                    HStack(spacing: 10) {
                        MacSettingsBadge(symbol: "doc.text.fill", color: UPicTheme.brandAzure, size: 22)
                        Text(L10n.tr("查看完整隐私政策"))
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(.primary)
                        Spacer(minLength: 8)
                        Text(verbatim: "upic.svend.cc")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        Image(systemName: "arrow.up.right")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(.tertiary)
                    }
                    .padding(.horizontal, 14)
                    .padding(.vertical, 12)
                    .macFlagshipCard(radius: MacTheme.cardRadius)
                }
                .buttonStyle(MacCardButtonStyle(.surfaceBar, cornerRadius: MacTheme.cardRadius))
                .accessibilityIdentifier("privacy.data.onlinePolicy")
            }
            .padding(20)
            .frame(maxWidth: .infinity)
        }
        .accessibilityIdentifier("privacy.data.content")
    }

    private func macPrivacyCard(_ title: String, symbol: String, color: Color, id: String, _ text: String) -> some View {
        DesktopPanelGroup {
            HStack(spacing: 9) {
                MacSettingsBadge(symbol: symbol, color: color, size: 22)
                Text(title).font(.subheadline.weight(.semibold))
            }
            explanationText(text, id: id)
        }
    }
    #endif

    private func explanationText(_ text: String, id: String) -> some View {
        Text(text)
            .font(.callout)
            .foregroundStyle(.primary)
            .fixedSize(horizontal: false, vertical: true)
            .accessibilityLabel(text)
            .accessibilityIdentifier("privacy.data.\(id)")
    }

    private var doneButton: some View {
        Button(L10n.tr("完成")) { dismiss() }
            .accessibilityIdentifier("privacy.data.done")
    }
}
