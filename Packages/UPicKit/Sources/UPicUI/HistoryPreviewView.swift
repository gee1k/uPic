import SwiftUI
import UPicDomain
import UPicLocalization
#if os(iOS)
import UIKit
#endif

/// Presented only after a user requests an image preview. A local thumbnail remains visible
/// while the public image loads, and also when the device is offline or the remote file fails.
struct HistoryPreviewView: View {
    let record: UploadRecord
    var thumbnailData: @MainActor () async -> Data? = { nil }
    var copy: (() -> Bool)? = nil
    @Environment(\.dismiss) private var dismiss
    @State private var thumbnail: HistoryPreviewImage?
    @State private var original: HistoryPreviewImage?
    @State private var loading = true
    @State private var failure: String?
    @State private var retry = 0
    @State private var zoom: CGFloat = 1
    @GestureState private var magnification: CGFloat = 1
    @State private var offset: CGSize = .zero
    @GestureState private var translation: CGSize = .zero
    @State private var copied = false
    @State private var copyRevision = 0
    private var image: HistoryPreviewImage? { original ?? thumbnail }
    private var currentZoom: CGFloat { min(4, max(1, zoom * magnification)) }

    var body: some View {
        #if os(macOS)
        VStack(spacing: 0) {
            DesktopPanelHeader(title: record.filename, symbol: "photo", subtitle: record.destinationName)
            canvas
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .clipped()
            DesktopPanelFooter {
                zoomControls
                Spacer(minLength: 12)
                if let copy {
                    Button {
                        copyRevision += 1
                        copied = copy()
                    } label: {
                        Label(copied ? L10n.tr("已复制") : L10n.tr("复制链接"),
                              systemImage: copied ? "checkmark" : "doc.on.doc")
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(copied ? .green : UPicTheme.brandAzure)
                    .accessibilityIdentifier("history.preview.copy")
                }
                if let url = URL(string: record.url), HistoryPreviewRequest.isPublicLink(url) {
                    Link(destination: url) { Image(systemName: "arrow.up.right.square") }
                        .buttonStyle(.bordered)
                        .help(L10n.tr("在浏览器中打开"))
                        .accessibilityLabel(L10n.tr("在浏览器中打开"))
                }
                Button(L10n.tr("完成")) { dismiss() }.keyboardShortcut(.cancelAction)
                    .accessibilityIdentifier("history.preview.done")
            }
        }
        .frame(width: 780, height: 580)
        .background(Color(nsColor: .windowBackgroundColor))
        .task(id: retry) { await load() }
        .task(id: copyRevision) {
            guard copied else { return }
            do { try await Task.sleep(for: .seconds(2)) } catch { return }
            copied = false
        }
        #else
        NavigationStack {
            canvas
                .navigationTitle(record.filename)
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .confirmationAction) {
                        Button(L10n.tr("完成")) { dismiss() }
                            .accessibilityIdentifier("history.preview.done")
                    }
                    ToolbarItemGroup(placement: .bottomBar) {
                        zoomControls
                        Spacer()
                        if let copy {
                            Button {
                                copyRevision += 1
                                copied = copy()
                            } label: {
                                Image(systemName: copied ? "checkmark" : "doc.on.doc")
                                    .foregroundStyle(copied ? .green : .primary)
                                    .contentTransition(.symbolEffect(.replace))
                            }
                            .accessibilityLabel(copied ? L10n.tr("已复制") : L10n.tr("复制链接"))
                            .accessibilityIdentifier("history.preview.copy")
                        }
                        if let url = URL(string: record.url), HistoryPreviewRequest.isPublicLink(url) {
                            Link(destination: url) { Image(systemName: "safari") }
                                .accessibilityLabel(L10n.tr("在浏览器中打开"))
                        }
                    }
                }
        }
        .preferredColorScheme(.dark)
        .task(id: retry) { await load() }
        .task(id: copyRevision) {
            guard copied else { return }
            do { try await Task.sleep(for: .seconds(2)) } catch { return }
            copied = false
        }
        .onReceive(NotificationCenter.default.publisher(for: UIApplication.didReceiveMemoryWarningNotification)) { _ in
            Task { await HistoryPreviewLoader.shared.clear() }
        }
        #endif
    }

    private var canvas: some View {
        GeometryReader { geometry in
            ZStack(alignment: .bottom) {
                Color.black
                if let image {
                    Image(decorative: image.image, scale: 1)
                        .resizable().scaledToFit()
                        .frame(width: geometry.size.width, height: geometry.size.height)
                        .scaleEffect(currentZoom)
                        .offset(boundedOffset(in: geometry.size))
                        .accessibilityElement(children: .ignore)
                        .accessibilityAddTraits(.isImage)
                        .accessibilityLabel(record.filename)
                        .accessibilityIdentifier("history.preview.image")
                        .gesture(MagnifyGesture().updating($magnification) { value, state, _ in
                            state = value.magnification
                        }.onEnded { value in
                            zoom = min(4, max(1, zoom * value.magnification))
                            if zoom == 1 { offset = .zero }
                        })
                        .simultaneousGesture(DragGesture().updating($translation) { value, state, _ in
                            if zoom > 1 { state = value.translation }
                        }.onEnded { value in
                            if zoom > 1 { offset = boundedOffset(in: geometry.size, adding: value.translation) }
                        })
                        .onTapGesture(count: 2) { resetZoom(to: zoom > 1 ? 1 : 2) }
                } else if !loading {
                    ContentUnavailableView {
                        Label(L10n.tr("无法预览图片"), systemImage: "photo.badge.exclamationmark")
                    } description: {
                        Text(failure ?? L10n.tr("这类文件暂不支持图片预览。"))
                    }
                    .foregroundStyle(.white)
                    .frame(maxHeight: .infinity)
                }
                status.padding(16)
            }
            .clipped()
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("history.preview.canvas")
    }

    @ViewBuilder private var status: some View {
        if loading {
            HStack(spacing: 10) {
                ProgressView().controlSize(.small).tint(.white)
                Text(L10n.tr("正在加载清晰图片…"))
            }.font(.caption.weight(.medium)).foregroundStyle(.white)
                .padding(.horizontal, 16).padding(.vertical, 10)
                .background(.ultraThinMaterial, in: Capsule())
                .overlay { Capsule().strokeBorder(.white.opacity(0.16), lineWidth: 0.5) }
                .accessibilityIdentifier("history.preview.loading")
        } else if let failure {
            VStack(spacing: 10) {
                if image != nil { Text(failure).font(.caption).multilineTextAlignment(.center) }
                if HistoryPreviewRequest.supports(record) {
                    Button { retry += 1 } label: { Label(L10n.tr("重试"), systemImage: "arrow.clockwise") }
                        .buttonStyle(.bordered).tint(.white)
                        .accessibilityIdentifier("history.preview.retry")
                }
            }.foregroundStyle(.white).padding(14)
                .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
                .overlay { RoundedRectangle(cornerRadius: 16, style: .continuous).strokeBorder(.white.opacity(0.16), lineWidth: 0.5) }
        } else if original?.isAnimation == true {
            Text(L10n.tr("动图预览显示首帧"))
                .font(.caption.weight(.medium)).foregroundStyle(.white.opacity(0.88))
                .padding(.horizontal, 14).padding(.vertical, 8)
                .background(.ultraThinMaterial, in: Capsule())
                .overlay { Capsule().strokeBorder(.white.opacity(0.14), lineWidth: 0.5) }
        }
    }

    private var zoomControls: some View {
        HStack(spacing: 10) {
            Button { resetZoom(to: max(1, zoom - 0.5)) } label: { Image(systemName: "minus.magnifyingglass") }
                #if os(macOS)
                .keyboardShortcut("-", modifiers: .command)
                .help(L10n.tr("缩小图片"))
                #endif
                .disabled(image == nil || zoom <= 1)
                .accessibilityLabel(L10n.tr("缩小图片"))
            Text(zoom, format: .percent.precision(.fractionLength(0))).font(.caption.monospacedDigit())
                .frame(minWidth: 38)
            Button { resetZoom(to: min(4, zoom + 0.5)) } label: { Image(systemName: "plus.magnifyingglass") }
                #if os(macOS)
                .keyboardShortcut("+", modifiers: .command)
                .help(L10n.tr("放大图片"))
                #endif
                .disabled(image == nil || zoom >= 4)
                .accessibilityLabel(L10n.tr("放大图片"))
            #if os(iOS)
            Button(L10n.tr("适应画面")) { resetZoom(to: 1) }
                .font(.subheadline)
                .disabled(image == nil || zoom == 1)
            #else
            Button(L10n.tr("适应窗口")) { resetZoom(to: 1) }
                .keyboardShortcut("0", modifiers: .command)
                .disabled(image == nil || zoom == 1)
            #endif
        }
        #if os(iOS)
        .padding(.horizontal, 4)
        #endif
        .buttonStyle(.borderless)
    }

    private func resetZoom(to value: CGFloat) { zoom = value; offset = .zero }
    private func boundedOffset(in size: CGSize, adding delta: CGSize? = nil) -> CGSize {
        let extra = delta ?? translation
        return CGSize(width: min(size.width * (currentZoom - 1) / 2,
                                 max(-size.width * (currentZoom - 1) / 2, offset.width + extra.width)),
                      height: min(size.height * (currentZoom - 1) / 2,
                                  max(-size.height * (currentZoom - 1) / 2, offset.height + extra.height)))
    }

    @MainActor private func load() async {
        loading = true; failure = nil
        if thumbnail == nil, let bytes = await thumbnailData() {
            let decoded = await HistoryPreviewLoader.thumbnail(bytes)
            guard !Task.isCancelled else { return }
            thumbnail = decoded
        }
        guard !Task.isCancelled else { return }
        do {
            let request = try HistoryPreviewRequest(record: record)
            let loaded = try await HistoryPreviewLoader.shared.load(request, refresh: retry > 0)
            guard !Task.isCancelled else { return }
            original = loaded
            loading = false
        } catch is CancellationError {
            // SwiftUI cancels the task when the sheet closes; no late UI mutation or error alert.
        } catch {
            guard !Task.isCancelled else { return }
            failure = message(for: error)
            loading = false
        }
    }

    private func message(for error: any Error) -> String {
        switch error {
        case HistoryPreviewError.unsupportedImage:
            L10n.tr("这类文件暂不支持图片预览。")
        case HistoryPreviewError.tooLarge:
            L10n.tr("图片较大，请在浏览器中查看原图。")
        case HistoryPreviewError.httpStatus(404), HistoryPreviewError.httpStatus(410):
            thumbnail == nil ? L10n.tr("原图已不可用。") : L10n.tr("原图已不可用，已有缩略图仍可查看。")
        case HistoryPreviewError.invalidURL, HistoryPreviewError.redirectRejected:
            L10n.tr("此链接无法用于图片预览。")
        case HistoryPreviewError.invalidImage, HistoryPreviewError.unexpectedContent:
            L10n.tr("链接未返回可预览的图片。")
        default:
            thumbnail == nil ? L10n.tr("原图暂时无法加载。") : L10n.tr("原图暂时无法加载，已有缩略图仍可查看。")
        }
    }
}
