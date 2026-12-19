import SwiftUI
import UniformTypeIdentifiers
import UPicDomain
import UPicLocalization
#if os(macOS)
import AppKit
#elseif os(iOS)
import UIKit
#endif

enum HistoryPreviewGeometry {
    static func clampedZoom(_ scale: CGFloat) -> CGFloat { min(4, max(1, scale)) }

    static func boundedOffset(_ offset: CGSize, scale: CGFloat, image: CGSize, in canvas: CGSize) -> CGSize {
        guard image.width > 0, image.height > 0, canvas.width > 0, canvas.height > 0 else { return .zero }
        let fit = min(canvas.width / image.width, canvas.height / image.height) * clampedZoom(scale)
        let x = max(0, (image.width * fit - canvas.width) / 2)
        let y = max(0, (image.height * fit - canvas.height) / 2)
        return CGSize(width: min(x, max(-x, offset.width)), height: min(y, max(-y, offset.height)))
    }

    static func scaledOffset(_ offset: CGSize, from oldScale: CGFloat, to newScale: CGFloat,
                             image: CGSize, in canvas: CGSize) -> CGSize {
        let factor = clampedZoom(newScale) / clampedZoom(oldScale)
        let scaled = CGSize(width: offset.width * factor, height: offset.height * factor)
        return boundedOffset(scaled, scale: newScale, image: image, in: canvas)
    }
}

private enum PreviewBackdrop: String, CaseIterable {
    case dark, light, checkerboard

    var label: String {
        switch self {
        case .dark: L10n.tr("深色背景")
        case .light: L10n.tr("浅色背景")
        case .checkerboard: L10n.tr("棋盘格背景")
        }
    }

    @ViewBuilder var surface: some View {
        switch self {
        case .dark: Color.black
        case .light: Color.white
        case .checkerboard:
            Canvas { context, size in
                let side: CGFloat = 16
                context.fill(Path(CGRect(origin: .zero, size: size)), with: .color(.white))
                var tiles = Path()
                for row in 0..<Int(ceil(size.height / side)) {
                    for column in stride(from: row % 2, to: Int(ceil(size.width / side)), by: 2) {
                        tiles.addRect(CGRect(x: CGFloat(column) * side, y: CGFloat(row) * side, width: side, height: side))
                    }
                }
                context.fill(tiles, with: .color(Color(white: 0.78)))
            }
        }
    }
}

#if os(iOS)
private struct PreviewImageDocument: FileDocument {
    static var readableContentTypes: [UTType] { [.image] }
    let bytes: Data
    init(_ source: HistoryPreviewSource) { bytes = source.data }
    init(configuration: ReadConfiguration) throws {
        guard let data = configuration.file.regularFileContents else { throw CocoaError(.fileReadCorruptFile) }
        bytes = data
    }
    func fileWrapper(configuration: WriteConfiguration) throws -> FileWrapper { FileWrapper(regularFileWithContents: bytes) }
}
#endif

/// Presented only after a user requests an image preview. A local thumbnail remains visible
/// while the public image loads, and also when the device is offline or the remote file fails.
struct HistoryPreviewView: View {
    let record: UploadRecord
    var thumbnailData: @MainActor () async -> Data? = { nil }
    var copy: (() -> Bool)? = nil
    var copyFormatted: ((OutputFormat, String?) -> Bool)? = nil
    var customTemplates: [OutputTemplatePreset] = []
    var output: String? = nil
    var previous: (() -> Void)? = nil
    var next: (() -> Void)? = nil
    var showDetails: (() -> Void)? = nil
    @AppStorage("upic.history.previewBackdrop") private var backdrop = PreviewBackdrop.dark
    @State private var canvasSize: CGSize = .zero
    @State private var actionError: String?
    @State private var imageNotice: String?
    @State private var imageNoticeRevision = 0
    @Environment(\.dismiss) private var dismiss
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    #if os(iOS)
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    @State private var exporting = false
    @State private var copySuccessRevision = 0
    @State private var zoomHapticRevision = 0
    @State private var doubleTapZoomRevision = 0
    #endif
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
    @State private var copiedAs = false
    @State private var copyAsRevision = 0
    private var image: HistoryPreviewImage? { original ?? thumbnail }
    private var currentZoom: CGFloat { HistoryPreviewGeometry.clampedZoom(zoom * magnification) }
    private var imageSize: CGSize {
        guard let image else { return .zero }
        return CGSize(width: image.image.width, height: image.image.height)
    }

    var body: some View {
        previewContent
            .task(id: retry) { await load() }
            .task(id: copyRevision) {
                guard copied else { return }
                do { try await Task.sleep(for: .seconds(2)) } catch { return }
                copied = false
            }
            .task(id: copyAsRevision) {
                guard copiedAs else { return }
                do { try await Task.sleep(for: .seconds(2)) } catch { return }
                copiedAs = false
            }
            .task(id: imageNoticeRevision) {
                guard imageNotice != nil else { return }
                do { try await Task.sleep(for: .seconds(2)) } catch { return }
                imageNotice = nil
            }
            .alert(L10n.tr("未能完成操作"), isPresented: Binding(
                get: { actionError != nil }, set: { if !$0 { actionError = nil } }
            )) {
                Button(L10n.tr("好"), role: .cancel) { actionError = nil }
            } message: {
                Text(actionError ?? "")
            }
    }

    private var previewContent: some View {
        #if os(macOS)
        VStack(spacing: 0) {
            DesktopPanelHeader(title: record.filename, symbol: "photo", subtitle: record.destinationName)
            canvas
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .clipped()
            DesktopPanelFooter {
                zoomControls.fixedSize()
                Spacer(minLength: 4)
                actionsMenu
                    .menuStyle(.borderlessButton)
                    .fixedSize()
                if let copy {
                    Button {
                        copyLink(using: copy)
                    } label: {
                        Label(copied ? L10n.tr("已复制") : L10n.tr("复制链接"),
                              systemImage: copied ? "checkmark" : "doc.on.doc")
                    }
                    .keyboardShortcut("c", modifiers: .command)
                    .buttonStyle(.borderedProminent)
                    .tint(copied ? .green : UPicTheme.brandAzure)
                    .accessibilityIdentifier("history.preview.copy")
                }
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
                    .accessibilityIdentifier("history.preview.copyAs")
                }
                if let url = URL(string: record.url), HistoryPreviewRequest.isPublicLink(url) {
                    Link(destination: url) { Image(systemName: "arrow.up.right.square") }
                        .buttonStyle(.bordered)
                        .help(L10n.tr("在浏览器中打开"))
                        .accessibilityLabel(L10n.tr("在浏览器中打开"))
                        .accessibilityIdentifier("history.preview.open")
                }
                Button(L10n.tr("完成")) { dismiss() }.keyboardShortcut(.cancelAction)
                    .accessibilityIdentifier("history.preview.done")
            }
        }
        .frame(minWidth: 640, idealWidth: 740, minHeight: 440, idealHeight: 540)
        .background(Color(nsColor: .windowBackgroundColor))
        .background {
            PreviewSpaceDismissMonitor(onDismiss: { dismiss() }, onShortcut: handleShortcut)
                .accessibilityHidden(true)
        }
        #else
        NavigationStack {
            canvas
                .navigationTitle(record.filename)
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .topBarLeading) { actionsMenu }
                    ToolbarItem(placement: .confirmationAction) {
                        Button(L10n.tr("完成")) { dismiss() }
                            .accessibilityIdentifier("history.preview.done")
                    }
                    ToolbarItemGroup(placement: .bottomBar) {
                        zoomControls
                        Spacer()
                        if let copy {
                            Button {
                                copyLink(using: copy)
                            } label: {
                                Image(systemName: copied ? "checkmark" : "doc.on.doc")
                                    .foregroundStyle(copied ? .green : .primary)
                                    .contentTransition(.symbolEffect(.replace))
                            }
                            .keyboardShortcut("c", modifiers: .command)
                            .accessibilityLabel(copied ? L10n.tr("已复制") : L10n.tr("复制链接"))
                            .accessibilityIdentifier("history.preview.copy")
                        }
                        if let copyFormatted {
                            Menu {
                                CopyAsMenuItems(customTemplates: customTemplates) { format, template, _ in
                                    copyAsRevision += 1
                                    copiedAs = copyFormatted(format, template)
                                    if copiedAs {
                                        copySuccessRevision &+= 1
                                    }
                                }
                            } label: {
                                Image(systemName: copiedAs ? "checkmark" : "doc.on.clipboard")
                                    .foregroundStyle(copiedAs ? .green : .primary)
                                    .contentTransition(.symbolEffect(.replace))
                            }
                            .accessibilityLabel(copiedAs ? L10n.tr("已复制") : L10n.tr("复制为"))
                            .accessibilityIdentifier("history.preview.copyAs")
                        }
                        if let url = URL(string: record.url), HistoryPreviewRequest.isPublicLink(url) {
                            Link(destination: url) { Image(systemName: "safari") }
                                .accessibilityLabel(L10n.tr("在浏览器中打开"))
                                .accessibilityIdentifier("history.preview.open")
                        }
                    }
                }
                .toolbarColorScheme(.dark, for: .navigationBar, .bottomBar)
        }
        .fileExporter(isPresented: $exporting, document: original.map { PreviewImageDocument($0.source) },
                      contentType: original?.source.type ?? .image,
                      defaultFilename: original?.source.filename(for: record.filename)) { result in
            switch result {
            case .success: showImageNotice(L10n.tr("已保存图片"))
            case .failure(let error):
                if (error as? CocoaError)?.code != .userCancelled { actionError = error.localizedDescription }
            }
        }
        .environment(\.colorScheme, .dark)
        .presentationBackground(.black)
        .background(ScopedDarkSheetAppearance().accessibilityHidden(true))
        .upicSensoryFeedback(.success, trigger: copySuccessRevision)
        .upicSensoryFeedback(.selection, trigger: zoomHapticRevision)
        .upicSensoryFeedback(.lightImpact, trigger: doubleTapZoomRevision)
        .onReceive(NotificationCenter.default.publisher(for: UIApplication.didReceiveMemoryWarningNotification)) { _ in
            Task { await HistoryPreviewLoader.shared.clear() }
        }
        #endif
    }

    @ViewBuilder private var navigationControls: some View {
        if previous != nil || next != nil {
            HStack {
                navigationButton(L10n.tr("上一张"), symbol: "chevron.left", action: previous, id: "history.preview.previous")
                Spacer()
                navigationButton(L10n.tr("下一张"), symbol: "chevron.right", action: next, id: "history.preview.next")
            }
            .padding(.horizontal, 8)
        }
    }

    private func navigationButton(_ title: String, symbol: String, action: (() -> Void)?, id: String) -> some View {
        Button { action?() } label: {
            Image(systemName: symbol)
                .font(.body.weight(.semibold))
                .foregroundStyle(.white)
                .frame(width: 36, height: 36)
                .background(.black.opacity(0.58), in: Circle())
                .frame(width: 44, height: 44)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(action == nil)
        .opacity(action == nil ? 0.4 : 1)
        .accessibilityLabel(title)
        .accessibilityIdentifier(id)
        .help(title)
    }

    private var actionsMenu: some View {
        Menu {
            if let showDetails {
                Button(L10n.tr("查看详情"), systemImage: "info.circle", action: showDetails)
                    .accessibilityIdentifier("history.preview.details")
            }
            ShareLink(item: output ?? record.url) {
                Label(L10n.tr("分享链接"), systemImage: "square.and.arrow.up")
            }
            .accessibilityIdentifier("history.preview.share")
            Button(L10n.tr("复制图片"), systemImage: "photo.on.rectangle", action: copyImage)
                .disabled(original == nil)
                .accessibilityIdentifier("history.preview.copyImage")
            Button(L10n.tr("保存图片…"), systemImage: "square.and.arrow.down", action: saveImage)
                .disabled(original == nil)
                .accessibilityIdentifier("history.preview.saveImage")
            Divider()
            Picker(L10n.tr("预览背景"), selection: $backdrop) {
                ForEach(PreviewBackdrop.allCases, id: \.self) { option in
                    Text(option.label).tag(option)
                }
            }
            .pickerStyle(.inline)
        } label: {
            Image(systemName: "ellipsis.circle")
        }
        .accessibilityLabel(L10n.tr("更多操作"))
        .accessibilityIdentifier("history.preview.actions")
    }

    private func showImageNotice(_ message: String) {
        imageNoticeRevision &+= 1
        imageNotice = message
        #if os(iOS)
        copySuccessRevision &+= 1
        #endif
    }

    private func copyLink(using copy: () -> Bool) {
        copyRevision &+= 1
        copied = copy()
        #if os(iOS)
        if copied { copySuccessRevision &+= 1 }
        #endif
    }

    private func copyImage() {
        guard let source = original?.source else { return }
        #if os(macOS)
        let board = NSPasteboard.general
        board.clearContents()
        guard board.setData(source.data, forType: NSPasteboard.PasteboardType(source.type.identifier)) else {
            actionError = L10n.tr("未能复制图片，请重试。")
            return
        }
        #else
        UIPasteboard.general.setData(source.data, forPasteboardType: source.type.identifier)
        #endif
        showImageNotice(L10n.tr("已复制图片"))
    }

    private func saveImage() {
        guard let source = original?.source else { return }
        #if os(macOS)
        let panel = NSSavePanel()
        panel.allowedContentTypes = [source.type]
        panel.nameFieldStringValue = source.filename(for: record.filename)
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do {
            try source.data.write(to: url, options: .atomic)
            showImageNotice(L10n.tr("已保存图片"))
        } catch {
            actionError = error.localizedDescription
        }
        #else
        exporting = true
        #endif
    }

    #if os(macOS)
    private func handleShortcut(_ keyCode: UInt16, _ characters: String?, _ flags: NSEvent.ModifierFlags) -> Bool {
        let modifiers = flags.intersection([.command, .option, .control, .shift])
        if modifiers == .command, characters?.lowercased() == "c", let copy {
            copyLink(using: copy)
            return true
        }
        if modifiers == .command, characters == "=", image != nil {
            setZoom(to: zoom + 0.5)
            return true
        }
        guard modifiers.isEmpty else { return false }
        switch keyCode {
        case 123: previous?()
        case 124: next?()
        default: return false
        }
        return true
    }
    #endif

    private var canvas: some View {
        GeometryReader { geometry in
            ZStack(alignment: .bottom) {
                backdrop.surface
                if let image {
                    Image(decorative: image.image, scale: 1)
                        .resizable().scaledToFit()
                        .frame(width: geometry.size.width, height: geometry.size.height)
                        .scaleEffect(currentZoom)
                        .offset(boundedOffset(translation, scale: currentZoom, in: geometry.size))
                        .contentShape(Rectangle())
                        .accessibilityElement(children: .ignore)
                        .accessibilityAddTraits(.isImage)
                        .accessibilityLabel(record.filename)
                        .accessibilityIdentifier("history.preview.image")
                        .gesture(MagnifyGesture().updating($magnification) { value, state, _ in
                            state = value.magnification
                        }.onEnded { value in
                            zoom = HistoryPreviewGeometry.clampedZoom(zoom * value.magnification)
                            offset = boundedOffset(.zero, scale: zoom, in: geometry.size)
                        })
                        .onTapGesture(count: 2) {
                            setZoom(to: zoom > 1 ? 1 : 2)
                            #if os(iOS)
                            doubleTapZoomRevision &+= 1
                            #endif
                        }
                } else if !loading {
                    ContentUnavailableView {
                        Label(L10n.tr("无法预览图片"), systemImage: "photo.badge.exclamationmark")
                    } description: {
                        Text(failure ?? L10n.tr("这类文件暂不支持图片预览。"))
                    }
                    .environment(\.colorScheme, backdrop == .dark ? .dark : .light)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .background(backdrop == .checkerboard ? Color.white.opacity(0.78) : .clear)
                }
                status.padding(16)
                    .environment(\.colorScheme, .dark)
            }
            .contentShape(Rectangle())
            .simultaneousGesture(dragGesture(in: geometry.size))
            .overlay { navigationControls }
            .onChange(of: geometry.size, initial: true) { _, size in
                canvasSize = size
                offset = boundedOffset(.zero, scale: zoom, in: size)
            }
            .onChange(of: imageSize) { _, _ in
                offset = boundedOffset(.zero, scale: zoom, in: geometry.size)
            }
            .clipped()
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("history.preview.canvas")
    }

    @ViewBuilder private var status: some View {
        if let imageNotice {
            Text(imageNotice)
                .font(.caption.weight(.medium)).foregroundStyle(.white)
                .padding(.horizontal, 14).padding(.vertical, 8)
                .background(.black.opacity(0.72), in: Capsule())
        } else if loading {
            HStack(spacing: 10) {
                ProgressView().controlSize(.small).tint(.white)
                Text(L10n.tr("正在加载清晰图片…"))
            }.font(.caption.weight(.medium)).foregroundStyle(.white)
                .padding(.horizontal, 16).padding(.vertical, 10)
                .background(.black.opacity(0.72), in: Capsule())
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
                .background(.black.opacity(0.72), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
                .overlay { RoundedRectangle(cornerRadius: 16, style: .continuous).strokeBorder(.white.opacity(0.16), lineWidth: 0.5) }
        } else if original?.isAnimation == true {
            Text(L10n.tr("动图预览显示首帧"))
                .font(.caption.weight(.medium)).foregroundStyle(.white.opacity(0.88))
                .padding(.horizontal, 14).padding(.vertical, 8)
                .background(.black.opacity(0.72), in: Capsule())
                .overlay { Capsule().strokeBorder(.white.opacity(0.14), lineWidth: 0.5) }
        }
    }

    private var zoomControls: some View {
        #if os(iOS)
        let isCompact = horizontalSizeClass == .compact
        return HStack(spacing: isCompact ? 4 : 10) {
            Button {
                let target = max(1, zoom - 0.5)
                if target != zoom { zoomHapticRevision &+= 1 }
                setZoom(to: target)
            } label: {
                Image(systemName: "minus.magnifyingglass")
                    .frame(minWidth: isCompact ? 26 : 30, minHeight: 32)
                    .contentShape(Rectangle())
            }
            .disabled(image == nil || zoom <= 1)
            .accessibilityLabel(L10n.tr("缩小图片"))
            .accessibilityIdentifier("history.preview.zoomOut")
            .accessibilityShowsLargeContentViewer {
                Label(L10n.tr("缩小图片"), systemImage: "minus.magnifyingglass")
            }

            Text(currentZoom, format: .percent.precision(.fractionLength(0)))
                .font(.caption.weight(.medium).monospacedDigit())
                .lineLimit(1)
                .fixedSize()
                .frame(minWidth: isCompact ? 36 : 38)
                .foregroundStyle(image == nil ? .secondary : .primary)
                .accessibilityIdentifier("history.preview.zoom")
                .accessibilityShowsLargeContentViewer {
                    Text(currentZoom, format: .percent.precision(.fractionLength(0)))
                }

            Button {
                let target = min(4, zoom + 0.5)
                if target != zoom { zoomHapticRevision &+= 1 }
                setZoom(to: target)
            } label: {
                Image(systemName: "plus.magnifyingglass")
                    .frame(minWidth: isCompact ? 26 : 30, minHeight: 32)
                    .contentShape(Rectangle())
            }
            .disabled(image == nil || zoom >= 4)
            .accessibilityLabel(L10n.tr("放大图片"))
            .accessibilityIdentifier("history.preview.zoomIn")
            .accessibilityShowsLargeContentViewer {
                Label(L10n.tr("放大图片"), systemImage: "plus.magnifyingglass")
            }

            if isCompact {
                Button {
                    if zoom != 1 { zoomHapticRevision &+= 1 }
                    setZoom(to: 1)
                } label: {
                    Image(systemName: "arrow.down.right.and.arrow.up.left")
                        .frame(minWidth: 26, minHeight: 32)
                        .contentShape(Rectangle())
                }
                .disabled(image == nil || zoom == 1)
                .accessibilityLabel(L10n.tr("适应画面"))
                .accessibilityIdentifier("history.preview.fit")
                .accessibilityShowsLargeContentViewer {
                    Label(L10n.tr("适应画面"), systemImage: "arrow.down.right.and.arrow.up.left")
                }
            } else {
                Button {
                    if zoom != 1 { zoomHapticRevision &+= 1 }
                    setZoom(to: 1)
                } label: {
                    Text(L10n.tr("适应画面"))
                        .font(.subheadline)
                        .lineLimit(1)
                        .fixedSize()
                }
                .disabled(image == nil || zoom == 1)
                .accessibilityIdentifier("history.preview.fit")
                .accessibilityShowsLargeContentViewer {
                    Label(L10n.tr("适应画面"), systemImage: "arrow.down.right.and.arrow.up.left")
                }
            }
        }
        .padding(.horizontal, isCompact ? 0 : 4)
        .fixedSize()
        .dynamicTypeSize(...DynamicTypeSize.large)
        .buttonStyle(.borderless)
        #else
        let canZoomOut = image != nil && zoom > 1
        let canZoomIn = image != nil && zoom < 4
        let canFit = image != nil && zoom != 1
        return HStack(spacing: 6) {
            Button { setZoom(to: max(1, zoom - 0.5)) } label: {
                Image(systemName: "minus.magnifyingglass")
                    .opacity(canZoomOut ? 1 : 0.38)
            }
                .keyboardShortcut("-", modifiers: .command)
                .help(L10n.tr("缩小图片"))
                .disabled(!canZoomOut)
                .accessibilityLabel(L10n.tr("缩小图片"))
                .accessibilityIdentifier("history.preview.zoomOut")
            Text(currentZoom, format: .percent.precision(.fractionLength(0)))
                .font(.caption.monospacedDigit())
                .frame(minWidth: 38)
                .accessibilityIdentifier("history.preview.zoom")
            Button { setZoom(to: min(4, zoom + 0.5)) } label: {
                Image(systemName: "plus.magnifyingglass")
                    .opacity(canZoomIn ? 1 : 0.38)
            }
                .keyboardShortcut("+", modifiers: .command)
                .help(L10n.tr("放大图片"))
                .disabled(!canZoomIn)
                .accessibilityLabel(L10n.tr("放大图片"))
                .accessibilityIdentifier("history.preview.zoomIn")
            Button { setZoom(to: 1) } label: {
                Text(L10n.tr("适应窗口"))
                    .lineLimit(1)
                    .fixedSize()
                    .padding(.horizontal, 6)
                    .opacity(canFit ? 1 : 0.38)
            }
                .keyboardShortcut("0", modifiers: .command)
                .disabled(!canFit)
                .accessibilityIdentifier("history.preview.fit")
        }
        .buttonStyle(MacIconButtonStyle(cornerRadius: 6, minSize: 24))
        #endif
    }

    private func setZoom(to value: CGFloat) {
        let target = HistoryPreviewGeometry.clampedZoom(value)
        let adjusted = HistoryPreviewGeometry.scaledOffset(offset, from: zoom, to: target, image: imageSize, in: canvasSize)
        withAnimation(reduceMotion ? nil : .snappy(duration: 0.22)) {
            zoom = target
            offset = adjusted
        }
    }

    private func boundedOffset(_ delta: CGSize, scale: CGFloat, in size: CGSize) -> CGSize {
        let proposed = CGSize(width: offset.width + delta.width, height: offset.height + delta.height)
        return HistoryPreviewGeometry.boundedOffset(proposed, scale: scale, image: imageSize, in: size)
    }

    private func dragGesture(in size: CGSize) -> some Gesture {
        DragGesture().updating($translation) { value, state, _ in
            if zoom > 1 { state = value.translation }
        }.onEnded { value in
            if zoom > 1 {
                offset = boundedOffset(value.translation, scale: zoom, in: size)
                return
            }
            #if os(iOS)
            let delta = value.translation
            if currentZoom == 1, abs(delta.width) >= 60, abs(delta.width) > abs(delta.height) * 1.5 {
                if delta.width < 0 { next?() } else { previous?() }
            }
            #endif
        }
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

/// Shared menu items for “复制为” (`Copy As`) format and custom preset actions.
/// Selecting a format copies once without mutating global output preferences.
struct CopyAsMenuItems: View {
    let customTemplates: [OutputTemplatePreset]
    let onSelect: (OutputFormat, String?, String) -> Void

    var body: some View {
        Button(OutputFormat.url.label) {
            onSelect(.url, nil, OutputFormat.url.label)
        }
        Button(OutputFormat.markdown.label) {
            onSelect(.markdown, nil, OutputFormat.markdown.label)
        }
        Button(OutputFormat.html.label) {
            onSelect(.html, nil, OutputFormat.html.label)
        }
        Button(L10n.tr("自定义模板")) {
            onSelect(.custom, nil, L10n.tr("自定义模板"))
        }
        if !customTemplates.isEmpty {
            Section(L10n.tr("模板预设")) {
                ForEach(customTemplates) { preset in
                    Button(preset.name) {
                        onSelect(.custom, preset.template, preset.name)
                    }
                }
            }
        }
    }
}

/// Renders single or batched history records in a chosen format or custom template preset
/// without mutating `AppPreferences.outputFormat` or `AppPreferences.outputTemplate`.
enum HistoryCopyFormatting {
    @MainActor
    static func render(
        record: UploadRecord,
        format: OutputFormat,
        customTemplate: String? = nil,
        model: AppModel
    ) -> String {
        if let customTemplate {
            let suffix = model.destinations.first(where: { $0.id == record.destinationID })?.urlSuffix ?? ""
            return OutputFormat.custom.render(
                url: record.url,
                filename: record.filename,
                template: customTemplate,
                encodeURLPath: model.preferences.encodeURLPath,
                urlSuffix: suffix
            )
        }
        return model.output(for: record, format: format)
    }

    @MainActor
    static func render(
        records: [UploadRecord],
        format: OutputFormat,
        customTemplate: String? = nil,
        model: AppModel
    ) -> String {
        records.map { render(record: $0, format: format, customTemplate: customTemplate, model: model) }
            .joined(separator: "\n")
    }
}

#if os(macOS)
/// Pure decision rules for QuickLook-style Space dismissal inside `HistoryPreviewView`.
enum HistoryPreviewKeyHandler {
    static let spaceKeyCode: UInt16 = 49

    static func shouldDismissOnSpace(
        keyCode: UInt16,
        characters: String?,
        modifiers: NSEvent.ModifierFlags,
        isRepeat: Bool,
        isEditingText: Bool
    ) -> Bool {
        guard !isRepeat, !isEditingText else { return false }
        let blockingModifiers: NSEvent.ModifierFlags = [.command, .option, .control, .shift]
        guard modifiers.intersection(blockingModifiers).isEmpty else { return false }
        return keyCode == spaceKeyCode || characters == " "
    }
}

/// Handle preview shortcuts only in the active sheet, regardless of which button has focus.
private struct PreviewSpaceDismissMonitor: NSViewRepresentable {
    let onDismiss: @MainActor () -> Void
    let onShortcut: @MainActor (UInt16, String?, NSEvent.ModifierFlags) -> Bool

    func makeNSView(context: Context) -> SpaceDismissHostView {
        let view = SpaceDismissHostView()
        view.onDismiss = onDismiss
        view.onShortcut = onShortcut
        return view
    }

    func updateNSView(_ nsView: SpaceDismissHostView, context: Context) {
        nsView.onDismiss = onDismiss
        nsView.onShortcut = onShortcut
    }

    static func dismantleNSView(_ nsView: SpaceDismissHostView, coordinator: ()) {
        nsView.tearDownMonitor()
    }
}

final class SpaceDismissHostView: NSView {
    var onDismiss: (@MainActor () -> Void)?
    var onShortcut: (@MainActor (UInt16, String?, NSEvent.ModifierFlags) -> Bool)?
    private var monitor: Any?
    private var didDismiss = false

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if window == nil {
            tearDownMonitor()
        } else {
            didDismiss = false
            installMonitorIfNeeded()
        }
    }

    private func installMonitorIfNeeded() {
        guard monitor == nil else { return }
        monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            let keyCode = event.keyCode
            let characters = event.charactersIgnoringModifiers
            let modifiers = event.modifierFlags
            let isRepeat = event.isARepeat
            let eventWindowNumber = event.windowNumber
            let consumed = MainActor.assumeIsolated {
                self?.handleKeyDown(
                    keyCode: keyCode,
                    characters: characters,
                    modifiers: modifiers,
                    isRepeat: isRepeat,
                    eventWindowNumber: eventWindowNumber
                ) ?? false
            }
            return consumed ? nil : event
        }
    }

    func handleKeyDown(
        keyCode: UInt16,
        characters: String?,
        modifiers: NSEvent.ModifierFlags,
        isRepeat: Bool,
        eventWindowNumber: Int
    ) -> Bool {
        guard !didDismiss,
              RunLoop.current.currentMode != .eventTracking,
              let window,
              window.isKeyWindow,
              window.attachedSheet == nil,
              eventWindowNumber == 0 || window.windowNumber == eventWindowNumber,
              !(window.firstResponder is NSTextView) else { return false }
        if onShortcut?(keyCode, characters, modifiers) == true { return true }
        guard HistoryPreviewKeyHandler.shouldDismissOnSpace(
            keyCode: keyCode,
            characters: characters,
            modifiers: modifiers,
            isRepeat: isRepeat,
            isEditingText: false
        ) else {
            return false
        }
        didDismiss = true
        onDismiss?()
        return true
    }

    func tearDownMonitor() {
        if let monitor {
            NSEvent.removeMonitor(monitor)
            self.monitor = nil
        }
    }
}
#endif

#if os(iOS)
/// Scopes dark UIKit interface style strictly to the presented preview sheet's root
/// controller. Using `.preferredColorScheme(.dark)` inside a `.sheet` bubbles up to
/// the presenting `UIWindow` and flashes the underlying Light Mode screen dark.
private struct ScopedDarkSheetAppearance: UIViewControllerRepresentable {
    func makeUIViewController(context: Context) -> Controller { Controller() }
    func updateUIViewController(_ uiViewController: Controller, context: Context) {
        uiViewController.applyScopedDarkStyle()
    }

    final class Controller: UIViewController {
        override func viewWillAppear(_ animated: Bool) {
            super.viewWillAppear(animated)
            applyScopedDarkStyle()
        }

        override func didMove(toParent parent: UIViewController?) {
            super.didMove(toParent: parent)
            applyScopedDarkStyle()
        }

        func applyScopedDarkStyle() {
            var cursor: UIViewController = self
            while let parent = cursor.parent {
                cursor = parent
            }
            guard cursor.presentingViewController != nil else { return }
            if cursor.overrideUserInterfaceStyle != .dark {
                cursor.overrideUserInterfaceStyle = .dark
            }
        }
    }
}
#endif
