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
}

/// An in-app explanation of the current data flow, paired with a link to the
/// full published privacy policy at https://upic.svend.cc.
struct PrivacyDataView: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.locale) private var locale

    var body: some View {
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
                    text: L10n.tr("文件从当前设备直接上传到你选择的存储服务。uPic 不使用文件中转服务器。")
                )
                iosPrivacyCard(
                    title: L10n.tr("iCloud 同步"),
                    symbol: "icloud.fill",
                    color: .cyan,
                    id: "cloud",
                    text: L10n.tr("登录 iCloud 后，上传目标、访问凭据、偏好设置和历史自动同步。缩略图受设置中的空间上限约束，原文件和上传队列不参与此同步。")
                )
                iosPrivacyCard(
                    title: L10n.tr("访问凭据"),
                    symbol: "key.fill",
                    color: .orange,
                    id: "credentials",
                    text: L10n.tr("访问凭据随上传目标保存在本机资料库，并通过 iCloud 私有记录同步。上传恢复信息使用系统钥匙串。")
                )
                iosPrivacyCard(
                    title: L10n.tr("第三方插件"),
                    symbol: "puzzlepiece.extension.fill",
                    color: .indigo,
                    id: "plugins",
                    text: L10n.tr("已信任的插件可读取当前上传目标的配置与访问凭据，上传请求只能发往获准的服务地址。可在插件详情查看权限，请只安装可信来源的插件。")
                )
                iosPrivacyCard(
                    title: L10n.tr("购买"),
                    symbol: "checkmark.seal.fill",
                    color: .green,
                    id: "purchases",
                    text: L10n.tr("App 内购买和恢复购买由 Apple 的 App Store 处理。uPic 根据经过验证的购买结果启用 Pro。")
                )

                VStack(alignment: .leading, spacing: 10) {
                    HStack(spacing: 10) {
                        IOSSettingsBadge(symbol: "trash.fill", color: .red)
                        Text(L10n.tr("删除数据"))
                            .font(.headline)
                    }
                    explanationText(L10n.tr("删除历史会从列表移除记录并清理缩略图，不会删除存储服务上的文件。"), id: "deletion")
                    Divider()
                    explanationText(L10n.tr("为同步删除状态，链接元数据和删除标记仍会保留。远端文件请前往对应存储服务删除。"), id: "retention")
                }
                .padding(16)
                .frame(maxWidth: .infinity, alignment: .leading)
                .iosFlagshipCard(radius: UPicTheme.tileRadius)

                Link(destination: UPicWebsite.privacyPolicy(for: locale)) {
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
                }
                .buttonStyle(.plain)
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
                    L10n.tr("文件从当前设备直接上传到你选择的存储服务。uPic 不使用文件中转服务器。"))
                macPrivacyCard(L10n.tr("iCloud 同步"), symbol: "icloud.fill", color: .cyan, id: "cloud",
                    L10n.tr("登录 iCloud 后，上传目标、访问凭据、偏好设置和历史自动同步。缩略图受设置中的空间上限约束，原文件和上传队列不参与此同步。"))
                macPrivacyCard(L10n.tr("访问凭据"), symbol: "key.fill", color: .orange, id: "credentials",
                    L10n.tr("访问凭据随上传目标保存在本机资料库，并通过 iCloud 私有记录同步。上传恢复信息使用系统钥匙串。"))
                macPrivacyCard(L10n.tr("第三方插件"), symbol: "puzzlepiece.extension.fill", color: .indigo, id: "plugins",
                    L10n.tr("已信任的插件可读取当前上传目标的配置与访问凭据，上传请求只能发往获准的服务地址。可在插件详情查看权限，请只安装可信来源的插件。"))
                macPrivacyCard(L10n.tr("购买"), symbol: "checkmark.seal.fill", color: .green, id: "purchases",
                    L10n.tr("App 内购买和恢复购买由 Apple 的 App Store 处理。uPic 根据经过验证的购买结果启用 Pro。"))

                DesktopPanelGroup {
                    HStack(spacing: 9) {
                        MacSettingsBadge(symbol: "trash.fill", color: .red, size: 22)
                        Text(L10n.tr("删除数据")).font(.subheadline.weight(.semibold))
                    }
                    explanationText(L10n.tr("删除历史会从列表移除记录并清理缩略图，不会删除存储服务上的文件。"), id: "deletion")
                    Divider()
                    explanationText(L10n.tr("为同步删除状态，链接元数据和删除标记仍会保留。远端文件请前往对应存储服务删除。"), id: "retention")
                }

                Link(destination: UPicWebsite.privacyPolicy(for: locale)) {
                    HStack(spacing: 10) {
                        MacSettingsBadge(symbol: "doc.text.fill", color: UPicTheme.brandAzure, size: 22)
                        Text(L10n.tr("查看完整隐私政策"))
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(.primary)
                        Spacer(minLength: 8)
                        Text("upic.svend.cc")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                        Image(systemName: "arrow.up.right")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(.tertiary)
                    }
                    .padding(.horizontal, 14)
                    .padding(.vertical, 12)
                    .macRowHover(radius: 10)
                    .macFlagshipCard(radius: MacTheme.cardRadius)
                }
                .buttonStyle(.plain)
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
