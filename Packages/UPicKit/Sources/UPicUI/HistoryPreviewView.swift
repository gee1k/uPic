import SwiftUI
import UPicDomain
import UPicLocalization
#if os(macOS)
import AppKit
#elseif os(iOS)
import UIKit
#endif

/// Presented only after a user requests an image preview. A local thumbnail remains visible
/// while the public image loads, and also when the device is offline or the remote file fails.
struct HistoryPreviewView: View {
    let record: UploadRecord
    var thumbnailData: @MainActor () async -> Data? = { nil }
    var copy: (() -> Bool)? = nil
    var copyFormatted: ((OutputFormat, String?) -> Bool)? = nil
    var customTemplates: [OutputTemplatePreset] = []
    @Environment(\.dismiss) private var dismiss
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    #if os(iOS)
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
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
        .frame(width: 780, height: 580)
        .background(Color(nsColor: .windowBackgroundColor))
        .background {
            PreviewSpaceDismissMonitor { dismiss() }
                .accessibilityHidden(true)
        }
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
                                if copied {
                                    copySuccessRevision &+= 1
                                }
                            } label: {
                                Image(systemName: copied ? "checkmark" : "doc.on.doc")
                                    .foregroundStyle(copied ? .green : .primary)
                                    .contentTransition(.symbolEffect(.replace))
                            }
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
        .environment(\.colorScheme, .dark)
        .presentationBackground(.black)
        .background(ScopedDarkSheetAppearance().accessibilityHidden(true))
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
        .upicSensoryFeedback(.success, trigger: copySuccessRevision)
        .upicSensoryFeedback(.selection, trigger: zoomHapticRevision)
        .upicSensoryFeedback(.lightImpact, trigger: doubleTapZoomRevision)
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
                        .onTapGesture(count: 2) {
                            resetZoom(to: zoom > 1 ? 1 : 2)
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
        #if os(iOS)
        let isCompact = horizontalSizeClass == .compact
        return HStack(spacing: isCompact ? 4 : 10) {
            Button {
                let target = max(1, zoom - 0.5)
                if target != zoom { zoomHapticRevision &+= 1 }
                resetZoom(to: target)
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

            Text(zoom, format: .percent.precision(.fractionLength(0)))
                .font(.caption.weight(.medium).monospacedDigit())
                .lineLimit(1)
                .fixedSize()
                .frame(minWidth: isCompact ? 36 : 38)
                .foregroundStyle(image == nil ? .secondary : .primary)
                .accessibilityIdentifier("history.preview.zoom")
                .accessibilityShowsLargeContentViewer {
                    Text(zoom, format: .percent.precision(.fractionLength(0)))
                }

            Button {
                let target = min(4, zoom + 0.5)
                if target != zoom { zoomHapticRevision &+= 1 }
                resetZoom(to: target)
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
                    resetZoom(to: 1)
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
                    resetZoom(to: 1)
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
            Button { resetZoom(to: max(1, zoom - 0.5)) } label: {
                Image(systemName: "minus.magnifyingglass")
                    .opacity(canZoomOut ? 1 : 0.38)
            }
                .keyboardShortcut("-", modifiers: .command)
                .help(L10n.tr("缩小图片"))
                .disabled(!canZoomOut)
                .accessibilityLabel(L10n.tr("缩小图片"))
                .accessibilityIdentifier("history.preview.zoomOut")
            Text(zoom, format: .percent.precision(.fractionLength(0)))
                .font(.caption.monospacedDigit())
                .frame(minWidth: 38)
                .accessibilityIdentifier("history.preview.zoom")
            Button { resetZoom(to: min(4, zoom + 0.5)) } label: {
                Image(systemName: "plus.magnifyingglass")
                    .opacity(canZoomIn ? 1 : 0.38)
            }
                .keyboardShortcut("+", modifiers: .command)
                .help(L10n.tr("放大图片"))
                .disabled(!canZoomIn)
                .accessibilityLabel(L10n.tr("放大图片"))
                .accessibilityIdentifier("history.preview.zoomIn")
            Button { resetZoom(to: 1) } label: {
                Text(L10n.tr("适应窗口"))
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

    private func resetZoom(to value: CGFloat) {
        if reduceMotion {
            zoom = value
            offset = .zero
        } else {
            withAnimation(.snappy(duration: 0.22)) {
                zoom = value
                offset = .zero
            }
        }
    }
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

/// Window-scoped local key monitor so plain Space dismisses the active preview sheet
/// regardless of which button last held focus, without interfering with Esc or ⌘ shortcuts.
private struct PreviewSpaceDismissMonitor: NSViewRepresentable {
    let onDismiss: @MainActor () -> Void

    func makeNSView(context: Context) -> SpaceDismissHostView {
        let view = SpaceDismissHostView()
        view.onDismiss = onDismiss
        return view
    }

    func updateNSView(_ nsView: SpaceDismissHostView, context: Context) {
        nsView.onDismiss = onDismiss
    }

    static func dismantleNSView(_ nsView: SpaceDismissHostView, coordinator: ()) {
        nsView.tearDownMonitor()
    }
}

final class SpaceDismissHostView: NSView {
    var onDismiss: (@MainActor () -> Void)?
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
              HistoryPreviewKeyHandler.shouldDismissOnSpace(
                  keyCode: keyCode,
                  characters: characters,
                  modifiers: modifiers,
                  isRepeat: isRepeat,
                  isEditingText: window.firstResponder is NSTextView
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
