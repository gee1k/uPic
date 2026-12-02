#if os(macOS)
import SwiftUI
import UPicDomain
import UPicLocalization

/// A bounded detail panel; the original filename and URL remain selectable.
struct DesktopHistoryDetail<Thumbnail: View>: View {
    let record: UploadRecord
    let output: String
    let copy: () -> Bool
    let close: () -> Void
    var thumbnailData: @MainActor () async -> Data? = { nil }
    @ViewBuilder let thumbnail: Thumbnail
    @Environment(\.locale) private var locale
    @State private var contentHeight: CGFloat = 240
    @State private var showingPreview = false

    var body: some View {
        VStack(spacing: 0) {
            DesktopPanelHeader(title: L10n.tr("文件详情"), symbol: "doc.text.magnifyingglass")
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    DesktopPanelGroup {
                        HStack(alignment: .top, spacing: 14) {
                            if HistoryPreviewRequest.supports(record) {
                                Button { showingPreview = true } label: {
                                    thumbnail.frame(width: 56, height: 56)
                                        .clipShape(RoundedRectangle(cornerRadius: 8))
                                        .overlay(alignment: .bottomTrailing) {
                                            Image(systemName: "plus.magnifyingglass")
                                                .font(.caption2).foregroundStyle(.white)
                                                .padding(4).background(.black.opacity(0.65), in: Circle())
                                                .padding(2)
                                        }
                                }.buttonStyle(.plain)
                                    .help(L10n.tr("预览图片"))
                                    .accessibilityLabel(L10n.tr("预览图片"))
                                    .accessibilityIdentifier("history.detail.preview")
                            } else {
                                thumbnail.frame(width: 56, height: 56)
                                    .clipShape(RoundedRectangle(cornerRadius: 8))
                                    .accessibilityHidden(true)
                            }
                            VStack(alignment: .leading, spacing: 6) {
                                Text(record.filename).font(.headline).textSelection(.enabled)
                                    .fixedSize(horizontal: false, vertical: true)
                                    .accessibilityIdentifier("history.detail.filename")
                                HStack(spacing: 6) {
                                    Image(systemName: "checkmark.circle.fill").foregroundStyle(.green)
                                    Text(L10n.tr("已完成"))
                                    Text("·")
                                    Text(record.destinationName)
                                }.font(.caption).foregroundStyle(.secondary)
                                Text(record.byteCount, format: .byteCount(style: .file))
                                    .font(.caption).foregroundStyle(.secondary)
                            }.frame(maxWidth: .infinity, alignment: .leading)
                        }
                        Divider()
                        LabeledContent(L10n.tr("上传时间")) {
                            Text(record.createdAt, format: .dateTime.year().month().day().hour().minute().locale(locale))
                        }.font(.caption).foregroundStyle(.secondary)
                    }
                    DesktopPanelGroup {
                        Text(L10n.tr("链接")).font(.caption).foregroundStyle(.secondary)
                        Text(record.url).font(.callout).textSelection(.enabled)
                            .fixedSize(horizontal: false, vertical: true)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .accessibilityIdentifier("history.detail.url")
                    }
                }
                .padding(20)
                .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { contentHeight = $0 }
            }.frame(height: min(contentHeight, 420))
            DesktopPanelFooter {
                ShareCopyButton(title: L10n.tr("复制链接"), hint: record.filename,
                                identifier: "history.detail.copy", prominent: true, isDefault: true, action: copy)
                ShareLink(item: output) { Image(systemName: "square.and.arrow.up") }
                    .buttonStyle(.borderless)
                    .help(L10n.tr("分享链接")).accessibilityLabel(L10n.tr("分享链接"))
                    .accessibilityIdentifier("history.detail.share")
                if let url = URL(string: record.url), HistoryPreviewRequest.isPublicLink(url) {
                    Link(destination: url) { Image(systemName: "arrow.up.right.square") }
                        .buttonStyle(.borderless)
                        .help(L10n.tr("在浏览器中打开")).accessibilityLabel(L10n.tr("在浏览器中打开"))
                        .accessibilityIdentifier("history.detail.open")
                }
                Spacer(minLength: 0)
                Button(L10n.tr("完成"), action: close).keyboardShortcut(.cancelAction)
                    .accessibilityIdentifier("history.detail.done")
            }
        }
        .font(.callout)
        .frame(width: 460)
        .background(Color(nsColor: .windowBackgroundColor))
        .sheet(isPresented: $showingPreview) {
            HistoryPreviewView(record: record, thumbnailData: thumbnailData)
        }
    }
}
#endif
