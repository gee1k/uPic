#if os(macOS)
import SwiftUI
import UPicDomain
import UPicLocalization

/// A bounded desktop detail panel with a selectable filename and formatted link.
struct DesktopHistoryDetail<Thumbnail: View>: View {
    let record: UploadRecord
    let output: String
    var formatLabel: String = OutputFormat.url.label
    var compressionSummary: String? = nil
    var reuploadTargets: [Destination] = []
    var isReuploading: Bool = false
    var reupload: ((Destination) -> Void)? = nil
    let copy: () -> Bool
    var copyFormatted: ((OutputFormat, String?) -> Bool)? = nil
    var customTemplates: [OutputTemplatePreset] = []
    let close: () -> Void
    var delete: (() -> Void)? = nil
    var preview: (() -> Void)? = nil
    var thumbnailData: @MainActor () async -> Data? = { nil }
    @ViewBuilder let thumbnail: Thumbnail
    @Environment(\.locale) private var locale
    @State private var contentHeight: CGFloat = 340
    @State private var showingPreview = false
    @State private var copiedAs = false
    @State private var copyAsRevision = 0

    var body: some View {
        VStack(spacing: 0) {
            DesktopPanelHeader(title: L10n.tr("文件详情"), symbol: "doc.text.magnifyingglass")
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    heroCard
                    linkCard
                }
                .padding(20)
                .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { contentHeight = $0 }
            }
            .frame(height: min(max(contentHeight, 260), 420))
            .background(MacCanvasBackground())

            DesktopPanelFooter {
                ShareCopyButton(title: L10n.tr("复制链接"), hint: record.filename,
                                identifier: "history.detail.copy", prominent: true, isDefault: true, action: copy)
                if let copyFormatted {
                    Menu {
                        CopyAsMenuItems(customTemplates: customTemplates) { format, template, _ in
                            copyAsRevision += 1
                            copiedAs = copyFormatted(format, template)
                        }
                    } label: {
                        Label(copiedAs ? L10n.tr("已复制") : L10n.tr("复制为"),
                              systemImage: copiedAs ? "checkmark" : "doc.on.clipboard")
                            .foregroundStyle(copiedAs ? .green : .primary)
                    }
                    .menuStyle(.borderedButton)
                    .fixedSize()
                    .accessibilityLabel(copiedAs ? L10n.tr("已复制") : L10n.tr("复制为"))
                    .accessibilityIdentifier("history.detail.copyAs")
                }
                ShareLink(item: output) { Image(systemName: "square.and.arrow.up") }
                    .buttonStyle(.bordered)
                    .help(L10n.tr("分享链接")).accessibilityLabel(L10n.tr("分享链接"))
                    .accessibilityIdentifier("history.detail.share")
                if let url = URL(string: record.url), HistoryPreviewRequest.isPublicLink(url) {
                    Link(destination: url) { Image(systemName: "arrow.up.right.square") }
                        .buttonStyle(.bordered)
                        .help(L10n.tr("在浏览器中打开")).accessibilityLabel(L10n.tr("在浏览器中打开"))
                        .accessibilityIdentifier("history.detail.open")
                    if !reuploadTargets.isEmpty, let reupload {
                        Menu {
                            ForEach(reuploadTargets) { target in
                                Button(target.name) { reupload(target) }
                            }
                        } label: {
                            if isReuploading {
                                ProgressView().controlSize(.small)
                            } else {
                                Image(systemName: "arrow.triangle.2.circlepath")
                            }
                        }
                        .menuStyle(.borderedButton)
                        .fixedSize()
                        .disabled(isReuploading)
                        .help(L10n.tr("转存到其他目标"))
                        .accessibilityLabel(L10n.tr("转存到其他目标"))
                        .accessibilityIdentifier("history.detail.reupload")
                    }
                }
                if let delete {
                    Button(role: .destructive, action: delete) { Image(systemName: "trash") }
                        .disabled(isReuploading)
                        .help(L10n.tr("删除历史记录"))
                        .accessibilityLabel(L10n.tr("删除历史记录"))
                        .accessibilityIdentifier("history.detail.delete")
                }
                Spacer(minLength: 0)
                Button(L10n.tr("完成"), action: close).keyboardShortcut(.cancelAction)
                    .accessibilityIdentifier("history.detail.done")
            }
        }
        .font(.callout)
        .frame(width: 560)
        .background(Color(nsColor: .windowBackgroundColor))
        .sheet(isPresented: $showingPreview) {
            HistoryPreviewView(
                record: record,
                thumbnailData: thumbnailData,
                copy: copy,
                copyFormatted: copyFormatted,
                customTemplates: customTemplates,
                output: output
            )
        }
        .task(id: copyAsRevision) {
            guard copiedAs else { return }
            do { try await Task.sleep(for: .seconds(2)) } catch { return }
            copiedAs = false
        }
    }

    private var heroCard: some View {
        let supportsPreview = HistoryPreviewRequest.supports(record)
        return VStack(alignment: .leading, spacing: 0) {
            if supportsPreview {
                Button {
                    if let preview { preview() }
                    else { showingPreview = true }
                } label: {
                    ZStack(alignment: .bottomTrailing) {
                        Rectangle()
                            .fill(Color.primary.opacity(0.05))
                            .frame(height: 176)
                            .overlay { thumbnail }
                            .clipped()

                        HStack(spacing: 5) {
                            Image(systemName: "arrow.up.left.and.arrow.down.right")
                                .font(.caption2.weight(.semibold))
                            Text(L10n.tr("查看大图"))
                                .font(.caption.weight(.semibold))
                        }
                        .foregroundStyle(.white)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 5)
                        .background(.black.opacity(0.62), in: Capsule())
                        .overlay { Capsule().strokeBorder(.white.opacity(0.22), lineWidth: 0.5) }
                        .padding(10)
                    }
                }
                .buttonStyle(MacCardButtonStyle(.media, cornerRadius: MacTheme.cardRadius, hoverTint: UPicTheme.brandAzure))
                .help(L10n.tr("预览图片"))
                .accessibilityLabel(L10n.tr("预览图片"))
                .accessibilityIdentifier("history.detail.preview")
                Divider()
            }

            VStack(alignment: .leading, spacing: 10) {
                HStack(alignment: .top, spacing: 12) {
                    if !supportsPreview {
                        thumbnail
                            .frame(width: 48, height: 48)
                            .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                            .overlay {
                                RoundedRectangle(cornerRadius: 10, style: .continuous)
                                    .strokeBorder(Color.primary.opacity(0.08), lineWidth: 0.5)
                            }
                            .accessibilityHidden(true)
                    }
                    VStack(alignment: .leading, spacing: 8) {
                        Text(record.filename)
                            .font(.headline)
                            .textSelection(.enabled)
                            .fixedSize(horizontal: false, vertical: true)
                            .accessibilityIdentifier("history.detail.filename")
                        ViewThatFits(in: .horizontal) {
                            HStack(spacing: 6) {
                                MacMetadataPill(text: L10n.tr("已完成"), symbol: "checkmark.circle.fill", tint: .green, prominent: true)
                                    .fixedSize(horizontal: true, vertical: false)
                                MacMetadataPill(text: record.destinationName, symbol: "externaldrive.fill", tint: UPicTheme.brandAzure, prominent: true)
                                    .fixedSize(horizontal: true, vertical: false)
                                if let compressionSummary {
                                    MacMetadataPill(text: compressionSummary, symbol: "arrow.down.right.and.arrow.up.left", tint: .green, prominent: true)
                                        .fixedSize(horizontal: true, vertical: false)
                                } else if record.byteCount > 0 {
                                    MacMetadataPill(text: ByteCountFormatter.string(fromByteCount: record.byteCount, countStyle: .file), symbol: "doc")
                                        .fixedSize(horizontal: true, vertical: false)
                                }
                            }
                            VStack(alignment: .leading, spacing: 6) {
                                HStack(spacing: 6) {
                                    MacMetadataPill(text: L10n.tr("已完成"), symbol: "checkmark.circle.fill", tint: .green, prominent: true)
                                        .layoutPriority(1)
                                    MacMetadataPill(text: record.destinationName, symbol: "externaldrive.fill", tint: UPicTheme.brandAzure, prominent: true)
                                }
                                if let compressionSummary {
                                    MacMetadataPill(text: compressionSummary, symbol: "arrow.down.right.and.arrow.up.left", tint: .green, prominent: true)
                                } else if record.byteCount > 0 {
                                    MacMetadataPill(text: ByteCountFormatter.string(fromByteCount: record.byteCount, countStyle: .file), symbol: "doc")
                                }
                            }
                        }
                    }
                }
                Divider()
                HStack(spacing: 6) {
                    Image(systemName: "clock")
                        .font(.caption)
                    Text(L10n.tr("上传时间"))
                    Spacer()
                    Text(record.createdAt, format: .dateTime.year().month().day().hour().minute().locale(locale))
                        .monospacedDigit()
                }
                .font(.caption)
                .foregroundStyle(.secondary)
            }
            .padding(16)
        }
        .clipShape(RoundedRectangle(cornerRadius: MacTheme.cardRadius, style: .continuous))
        .macFlagshipCard(radius: MacTheme.cardRadius)
    }

    private var linkCard: some View {
        DesktopPanelGroup {
            HStack {
                Text(L10n.tr("链接"))
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.secondary)
                Spacer()
                MacMetadataPill(text: formatLabel, symbol: "link", tint: UPicTheme.brandAzure, prominent: true)
            }
            Text(output)
                .font(.callout.monospaced())
                .textSelection(.enabled)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(10)
                .background(
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .fill(Color.primary.opacity(0.045))
                )
                .accessibilityIdentifier("history.detail.url")
        }
    }
}
#endif
