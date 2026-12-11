import SwiftUI
import UniformTypeIdentifiers
import UPicLocalization
import UPicDomain
import UPicPlugins
import UPicEngine
@testable import UPicUI
#if os(macOS)
import AppKit
#endif

/// A standalone UI-test host. Result/form fixtures use local bindings only.
/// The opt-in page fixture uses a private temporary library, cloud disabled,
/// extension-only commerce reads and an inert plugin. Monitoring never starts.
@main
struct ComponentReviewApp: App {
    #if os(macOS)
    @Environment(\.openWindow) private var openWindow
    @Environment(\.scenePhase) private var scenePhase
    @State private var didPresentInitialWindow = false
    private static let windowID = "share-component-review"
    #endif

    var body: some Scene {
        #if os(macOS)
        Window(isStoreCapture ? "uPic" : "分享结果组件验收", id: Self.windowID) {
            review
        }
        .defaultSize(width: isStoreCapture ? 1080 : isActivityReview ? (ProcessInfo.processInfo.arguments.contains("--minimum-window") ? 720 : 760) : ProcessInfo.processInfo.arguments.contains("--ui-polish-form-preview") ? 560 : 460,
                     height: isStoreCapture ? 720 : isActivityReview ? (ProcessInfo.processInfo.arguments.contains("--minimum-window") ? 432 : 480) : ProcessInfo.processInfo.arguments.contains("--share-panel-preview") ? 300 : ProcessInfo.processInfo.arguments.contains("--history-panel-preview") ? 340 : ProcessInfo.processInfo.arguments.contains("--ui-polish-form-preview") ? 560 : 760)
        .defaultLaunchBehavior(.presented)
        .restorationBehavior(.disabled)
        .onChange(of: scenePhase, initial: true) { _, _ in
            // Like the shipping app, request the window from the Scene's
            // initial lifecycle event, even if no content has appeared yet.
            // Activation alone does not request a closed/missing SwiftUI window.
            guard !didPresentInitialWindow else { return }
            didPresentInitialWindow = true
            DispatchQueue.main.async {
                NSApp.unhide(nil)
                NSApp.activate(ignoringOtherApps: true)
                openWindow(id: Self.windowID)
            }
        }
        #else
        WindowGroup("分享结果组件验收") {
            review
        }
        #endif
    }

    private var isActivityReview: Bool {
        ProcessInfo.processInfo.arguments.contains { $0.hasPrefix("upload-") || $0.hasPrefix("history-") }
    }

    private var isStoreCapture: Bool { ProcessInfo.processInfo.arguments.contains("--store-screenshots") }

    @ViewBuilder private var review: some View {
        if isStoreCapture {
            StoreScreenshotReview()
        } else if ProcessInfo.processInfo.arguments.contains("--ui-polish-page") {
            IsolatedPageReview()
        } else if ProcessInfo.processInfo.arguments.contains("--ui-polish-form-preview") || ProcessInfo.processInfo.arguments.contains("--ui-polish-share-preview") {
            UIPolishReview()
        } else {
        #if os(macOS)
        if ProcessInfo.processInfo.arguments.contains("--history-panel-preview") {
            HistoryPanelReview()
        } else if ProcessInfo.processInfo.arguments.contains("--share-panel-preview") {
            SharePanelReview()
        } else {
            componentReview
        }
        #else
        componentReview
        #endif
        }
    }

    private var componentReview: some View {
        SharePresentationReview()
            .environment(\.locale, Locale(identifier: "zh_CN"))
            .environment(\.dynamicTypeSize, .accessibility5)
    }
}

#if os(macOS)
private struct HistoryPanelReview: View {
    private let record = UploadRecord(destinationID: UUID(), destinationName: "R2", pluginID: "app.upic.s3",
                                     filename: "截图-5533754F-BEDB-462C-98F7-1A60767EC85A.png",
                                     mimeType: "image/png", byteCount: 1_024_000,
                                     url: "https://example.invalid/2026/10/07/a61be438-130c-4554-b0e1-87af71292b19.png",
                                     originalByteCount: 4_200_000, uploadedByteCount: 1_024_000)
    var body: some View {
        DesktopHistoryDetail(record: record, output: record.url,
                             compressionSummary: CompressionSavingsFormatter.format(for: record),
                             copy: { true }, close: {}) {
            Image(systemName: "photo").font(.title).foregroundStyle(.secondary)
                .frame(width: 56, height: 56).background(.quaternary)
        }
        .preferredColorScheme(ProcessInfo.processInfo.arguments.contains("--light-appearance") ? .light : .dark)
    }
}

/// Renders the shipping panel with synthetic results, without creating a model
/// or accessing files, accounts, the network, or the system clipboard.
private struct SharePanelReview: View {
    @State private var copyCalls = 0
    private let destination = Destination(name: "R2", pluginID: "app.upic.s3",
                                          configuration: ["_upic.storageService": "r2"])
    private let customTemplates = [
        OutputTemplatePreset(name: "BBCode", template: "[img]{url}[/img]")
    ]
    private var jobs: [UploadJob] {
        let arguments = ProcessInfo.processInfo.arguments
        let longName = arguments.contains("--long-name")
        let first = UploadJob(destination: destination, pluginVersion: "1.0.0",
                             filename: longName ? SharePresentationFixtures.successName : "travel-photo.jpg",
                             stagedFileName: "unused", objectKey: "unused", state: .succeeded,
                             resultURL: "https://example.invalid/travel-photo.jpg",
                             originalByteCount: 4_200_000, uploadedByteCount: 1_100_000)
        guard arguments.contains("--mixed-results") else { return [first] }
        var second = UploadJob(destination: destination, pluginVersion: "1.0.0",
                               filename: "travel-video.mov", stagedFileName: "unused", objectKey: "unused",
                               state: .failed, errorMessage: "测试失败：访问权限不足，请检查上传目标。")
        second.position = 1
        return [first, second]
    }
    var body: some View {
        MacSharePanel(closeTitle: L10n.tr("完成"), canClose: true, showsUpload: false,
                      canUpload: false, isClosing: false, close: {}, upload: {},
                      resultOutput: "https://example.invalid/travel-photo.jpg", successfulCount: 1,
                      resultIsFinal: true,
                      copy: { copyCalls += 1; return true },
                      customTemplates: customTemplates,
                      copyAs: { _, _ in copyCalls += 1; return true }) {
            ScrollView {
                MacShareResults(jobs: jobs, destination: destination,
                                customTemplates: customTemplates,
                                copy: { _ in copyCalls += 1; return true },
                                copyAs: { _, _, _ in copyCalls += 1; return true })
                    .padding(20)
            }
        }
        .frame(minWidth: 360, minHeight: 300)
        .preferredColorScheme(ProcessInfo.processInfo.arguments.contains("--light-appearance") ? .light : .dark)
    }
}
#endif

private struct SharePresentationReview: View {
    @State private var copyCalls = 0

    private let jobs: [UploadJob] = {
        let target = Destination(name: "本机分享排版测试", pluginID: "test.share.presentation")
        return [
            UploadJob(id: SharePresentationFixtures.successID, destination: target, pluginVersion: "1.0.0",
                      filename: SharePresentationFixtures.successName, stagedFileName: "unused-success.heic",
                      objectKey: "unused-success.heic", state: .succeeded,
                      resultURL: "https://example.invalid/synthetic-success.heic",
                      originalByteCount: 4_200_000, uploadedByteCount: 1_100_000),
            UploadJob(id: SharePresentationFixtures.failureID, destination: target, pluginVersion: "1.0.0",
                      filename: SharePresentationFixtures.failureName, stagedFileName: "unused-failure.heic",
                      objectKey: "unused-failure.heic", state: .failed,
                      errorMessage: SharePresentationFixtures.failureMessage)
        ]
    }()

    var body: some View {
        #if os(iOS)
        NavigationStack {
            VStack(spacing: 0) {
                Form {
                    Section("分享结果") { results }
                }
                .accessibilityIdentifier("component.results")
                footer
            }
            .navigationTitle("分享结果组件验收")
            .navigationBarTitleDisplayMode(.inline)
        }
        #else
        VStack(spacing: 0) {
            ScrollView {
                VStack(alignment: .leading, spacing: 20) {
                    results
                }
                .frame(maxWidth: 360, alignment: .leading)
                .padding(20)
                .frame(maxWidth: .infinity, alignment: .center)
            }
            .font(.system(size: 34))
            .accessibilityIdentifier("component.results")
            Divider()
            footer
        }
        .frame(minWidth: 420, minHeight: 600)
        #endif
    }

    @ViewBuilder private var results: some View {
        ForEach(jobs) { job in
            ShareJobStatusView(job: job) {
                // Only exercise the component's action/acknowledgement path.
                // This deliberately does not write to the real clipboard.
                copyCalls += 1
                return true
            }
            .frame(maxWidth: 360, alignment: .leading)
            #if os(macOS)
            if job.id != jobs.last?.id { Divider() }
            #endif
        }
    }

    private var footer: some View {
        Text("合成复制次数：\(copyCalls)")
            .font(.caption)
            .padding(12)
            .frame(maxWidth: .infinity, alignment: .leading)
            .accessibilityIdentifier("component.copyCount")
    }
}

/// Production layout components with local bindings only. No accounts, store,
/// entitlement manager, network request or system clipboard are created.
struct UIPolishReview: View {
    @State private var options = FileSaveOptions()
    @State private var expanded = true
    @State private var resize = false
    @State private var maximumDimension = 2048
    @State private var compress = false
    @State private var quality = 0.85
    @State private var convert = false
    @State private var stripLocation = false
    @State private var copies = 0
    private var arguments: [String] { ProcessInfo.processInfo.arguments }
    private let destination = Destination(name: "Cloudflare R2", pluginID: "app.upic.s3",
                                          configuration: ["_upic.storageService": "r2"])
    private let customTemplates = [
        OutputTemplatePreset(name: "BBCode", template: "[img]{url}[/img]")
    ]
    private var jobs: [UploadJob] {
        let first = UploadJob(destination: destination, pluginVersion: "1.0.0",
                              filename: arguments.contains("--long-name") ? SharePresentationFixtures.successName : "IMG_0355.PNG",
                              stagedFileName: "unused", objectKey: "unused", state: .succeeded,
                              resultURL: "https://example.invalid/IMG_0355.PNG",
                              originalByteCount: 4_200_000, uploadedByteCount: 1_100_000)
        guard arguments.contains("--multi-results") else { return [first] }
        var second = UploadJob(destination: destination, pluginVersion: "1.0.0",
                               filename: "IMG_0356.PNG", stagedFileName: "unused2", objectKey: "unused2",
                               state: .succeeded, resultURL: "https://example.invalid/IMG_0356.PNG")
        second.position = 1
        return [first, second]
    }
    private var successfulOutput: String {
        jobs.compactMap { $0.state == .succeeded ? $0.resultURL : nil }.joined(separator: "\n")
    }

    init() {
        var initial = FileSaveOptions()
        if ProcessInfo.processInfo.arguments.contains("--original-name") { initial.nameMode = .original }
        _options = State(initialValue: initial)
    }

    var body: some View {
        content
            .preferredColorScheme(arguments.contains("--light-appearance") ? .light : .dark)
            .dynamicTypeSize(arguments.contains("--accessibility-text") ? .accessibility3 : .large)
    }

    @ViewBuilder private var content: some View {
        #if os(iOS)
        NavigationStack {
            if arguments.contains("--ui-polish-share-preview") {
                Form {
                    IOSShareResults(jobs: jobs, destination: destination,
                                    successfulOutput: successfulOutput,
                                    customTemplates: customTemplates,
                                    copyAll: { copies += 1; return true },
                                    copyAllAs: { _, _ in copies += 1; return true },
                                    copy: { _ in copies += 1; return true },
                                    copyAs: { _, _, _ in copies += 1; return true })
                    Section { Text("Synthetic copy count: \(copies)").accessibilityIdentifier("polish.copyCount") }
                }
                .navigationTitle(L10n.tr("通过 uPic 上传"))
                .navigationBarTitleDisplayMode(.inline)
                .toolbar { ToolbarItem(placement: .confirmationAction) { Button(L10n.tr("完成")) {} } }
            } else {
                ScrollView {
                    VStack(alignment: .leading, spacing: IOSFormStyle.sectionSpacing) {
                        FileSaveOptionsEditor(options: $options, capability: arguments.contains("--server-assigned") ? .serverAssigned : .objectKey)
                        ImageProcessingOptionsSection(isExpanded: $expanded, resize: $resize,
                                                      maximumDimension: $maximumDimension, compress: $compress,
                                                      quality: $quality, convert: $convert, stripLocation: $stripLocation)
                    }
                    .padding(.horizontal, UPicTheme.pageHorizontalPadding)
                    .padding(.top, 12)
                    .padding(.bottom, 28)
                    .iosCenteredColumn(maxWidth: UPicTheme.sheetContentMaxWidth)
                }
                .background(UPicTheme.canvasBackground.ignoresSafeArea())
                .navigationTitle(L10n.tr("编辑上传目标"))
                .navigationBarTitleDisplayMode(.inline)
                .toolbar { ToolbarItem(placement: .confirmationAction) { Button(L10n.tr("完成")) {} } }
            }
        }
        #else
        VStack(spacing: 0) {
            DesktopPanelHeader(title: L10n.tr("编辑上传目标"), symbol: "externaldrive")
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    Text(L10n.tr("文件保存")).font(.subheadline.weight(.semibold)).foregroundStyle(.secondary)
                    FileSaveOptionsEditor(options: $options, capability: .objectKey)
                    Divider()
                    Text(L10n.tr("图片处理")).font(.subheadline.weight(.semibold)).foregroundStyle(.secondary)
                    MacImageProcessingOptionsEditor(resize: $resize, maximumDimension: $maximumDimension,
                                                    compress: $compress, quality: $quality, convert: $convert,
                                                    stripLocation: $stripLocation)
                }.padding(20).frame(maxWidth: .infinity, alignment: .leading)
            }
            DesktopPanelFooter { Spacer(); Button(L10n.tr("完成")) {} }
        }
        .frame(minWidth: 460, maxWidth: .infinity, minHeight: 520, maxHeight: .infinity)
        .textFieldStyle(.roundedBorder)
        #endif
    }
}


/// Actual remaining pages with a fresh private model. No monitoring, upload,
/// CloudKit, StoreKit products or real credential namespace is used.
private struct IsolatedPageReview: View {
    @State private var model: AppModel?
    @State private var fixture: Destination?
    @State private var failure: String?
    #if os(iOS)
    @State private var dropCoordinator = IOSAppDropCoordinator()
    #endif
    private var arguments: [String] { ProcessInfo.processInfo.arguments }
    private var page: String {
        guard let index = arguments.firstIndex(of: "--ui-polish-page"), index + 1 < arguments.count else { return "settings" }
        return arguments[index + 1]
    }
    var body: some View {
        Group {
            if let model {
                if page.hasPrefix("upload-") || page.hasPrefix("history-") {
                    #if os(iOS)
                    ActivityPageReview(model: model, page: page, dropCoordinator: dropCoordinator)
                    #else
                    ActivityPageReview(model: model, page: page)
                    #endif
                } else if page == "pro" { ProView(model: model) }
                else {
                    NavigationStack {
                        Group {
                            if page == "connection" {
                                DestinationEditor(model: model, existing: fixture)
                            } else if page == "plugins" {
                                PluginsView(model: model)
                            } else {
                                PreferencesView(model: model)
                                    .navigationTitle(L10n.tr("设置"))
                                    #if os(iOS)
                                    .navigationBarTitleDisplayMode(.inline)
                                    #endif
                            }
                        }
                    }
                }
            } else if let failure {
                Text(failure).accessibilityIdentifier("polish.fixtureFailure")
            } else { ProgressView().accessibilityIdentifier("polish.fixtureLoading") }
        }
        .preferredColorScheme(arguments.contains("--light-appearance") ? .light : .dark)
        .dynamicTypeSize(arguments.contains("--accessibility5") ? .accessibility5 : arguments.contains("--accessibility-text") ? .accessibility3 : .large)
        .task {
            guard model == nil, failure == nil else { return }
            do {
                let root = FileManager.default.temporaryDirectory.appendingPathComponent("UPic-Page-Review-" + UUID().uuidString)
                let isolated: AppModel
                if page == "upload-preparing" {
                    isolated = try AppModel(directory: root, preparationAccessCheck: {
                        do { try await Task.sleep(for: .seconds(3_600)) } catch { }
                        return false
                    })
                } else {
                    isolated = try AppModel(directory: root, allowsCloudSync: false, entitlementSource: .sharedSnapshot)
                }
                if page == "upload-empty" || page == "history-empty" {
                    await isolated.refresh()
                    model = isolated
                    return
                }
                let package = root.appendingPathComponent("source.upicplugin")
                try FileManager.default.createDirectory(at: package.appendingPathComponent("locales"), withIntermediateDirectories: true)
                try Data(PageReviewMetadata.manifest.utf8).write(to: package.appendingPathComponent("manifest.json"))
                try Data(PageReviewMetadata.english.utf8).write(to: package.appendingPathComponent("locales/en.json"))
                try Data(PageReviewMetadata.chinese.utf8).write(to: package.appendingPathComponent("locales/zh-Hans.json"))
                try Data("function prepareUpload(){throw new Error('UI_ONLY_NO_UPLOAD');} function finishUpload(){throw new Error('UI_ONLY_NO_UPLOAD');}".utf8)
                    .write(to: package.appendingPathComponent("plugin.js"))
                _ = try await isolated.catalog.install(from: package, trust: true)
                let generation = try await isolated.store.accountGeneration()
                let target = Destination(name: "R2 UI Fixture", pluginID: "app.upic.s3", configuration: [
                    "_upic.storageService": "r2", "endpoint": "https://example.invalid/ui-only", "region": "auto",
                    "publicBaseURL": "https://cdn.example.invalid", "accessKey": "UI_FIXTURE_IDENTIFIER",
                    "secretKey": "UI_FIXTURE_SECRET_NOT_A_CREDENTIAL", "sessionToken": "UI_FIXTURE_TOKEN_NOT_A_CREDENTIAL"
                ], configuredPluginVersion: "0.1.8")
                let saved = try await isolated.store.saveDestination(target, intent: .create, expectedGeneration: generation)
                if page.hasPrefix("upload-") || page.hasPrefix("history-") {
                    try await ActivityPageFixtures.seed(page: page, model: isolated, target: saved, generation: generation)
                }
                await isolated.refresh()
                fixture = target
                if page == "upload-notice" { isolated.uploadNotice = L10n.tr("已清理本机缓存，已有历史不受影响。") }
                model = isolated
                if page == "upload-preparing" {
                    #if os(iOS)
                    let provider = NSItemProvider(item: Data("ui-fixture".utf8) as NSData, typeIdentifier: UTType.png.identifier)
                    _ = dropCoordinator.performDrop(
                        providers: [provider],
                        model: isolated,
                        hasBlockingModal: false,
                        switchToUpload: {}
                    )
                    #else
                    isolated.requestFileSelection()
                    #endif
                }
            } catch { failure = String(describing: error) }
        }
    }
}

/// Production upload/history pages without RootView's monitoring lifecycle.
/// Their native tab/navigation container reserves the same phone safe areas.
private struct ActivityPageReview: View {
    let model: AppModel
    let page: String
    #if os(iOS)
    let dropCoordinator: IOSAppDropCoordinator
    #endif
    @State private var selected = 0
    var body: some View {
        #if os(iOS)
        TabView(selection: $selected) {
            Tab(L10n.tr("上传"), systemImage: "arrow.up.circle", value: 0) {
                NavigationStack {
                    UploadView(model: model, addDestination: {}, managePlugins: {}, dropCoordinator: dropCoordinator)
                        .navigationTitle(L10n.tr("上传")).navigationBarTitleDisplayMode(.large)
                }
            }
            Tab(L10n.tr("历史"), systemImage: "clock", value: 1) {
                NavigationStack {
                    HistoryView(model: model)
                        .navigationTitle(L10n.tr("历史")).navigationBarTitleDisplayMode(.large)
                }
            }
            if ProcessInfo.processInfo.arguments.contains("--adaptive-review") {
                Tab(L10n.tr("上传目标"), systemImage: "externaldrive", value: 2) {
                    NavigationStack {
                        DestinationsView(model: model).navigationTitle(L10n.tr("上传目标"))
                    }
                }
                Tab(L10n.tr("设置"), systemImage: "gearshape", value: 3) {
                    NavigationStack {
                        PreferencesView(model: model).navigationTitle(L10n.tr("设置"))
                    }
                }
            }
        }.tabViewStyle(.sidebarAdaptable)
            .onAppear { selected = page.hasPrefix("history-") ? 1 : 0 }
        #else
        Group {
            if page.hasPrefix("history-") { HistoryView(model: model, searchRequest: .constant(0)) }
            else { UploadView(model: model, addDestination: {}, managePlugins: {}) }
        }.frame(minWidth: ProcessInfo.processInfo.arguments.contains("--minimum-window") ? 720 : 760,
                minHeight: ProcessInfo.processInfo.arguments.contains("--minimum-window") ? 432 : 480)
            .background(ActivityWindowGeometryProbe())
        #endif
    }
}

#if os(macOS)
/// Read-only native window measurements for the opt-in activity fixture.
private struct ActivityWindowGeometryProbe: NSViewRepresentable {
    func makeNSView(context: Context) -> ProbeView { ProbeView() }
    func updateNSView(_ view: ProbeView, context: Context) {
        DispatchQueue.main.async { view.recordMeasurements() }
    }

    final class ProbeView: NSView {
        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            DispatchQueue.main.async { self.recordMeasurements() }
        }
        func recordMeasurements() {
            let arguments = ProcessInfo.processInfo.arguments
            guard let index = arguments.firstIndex(of: "--window-geometry-path"),
                  arguments.indices.contains(index + 1), let window,
                  let contentView = window.contentView else { return }
            func dimensions(_ rect: NSRect) -> [String: CGFloat] {
                ["width": rect.width, "height": rect.height]
            }
            let measurements = ["windowFrame": dimensions(window.frame),
                                "contentViewBounds": dimensions(contentView.bounds),
                                "contentLayoutRect": dimensions(window.contentLayoutRect)]
            guard let data = try? JSONSerialization.data(withJSONObject: measurements, options: [.prettyPrinted, .sortedKeys]) else { return }
            try? data.write(to: URL(fileURLWithPath: arguments[index + 1]), options: .atomic)
        }
    }
}
#endif

private enum ActivityPageFixtures {
    @MainActor static func seed(page: String, model: AppModel, target: Destination, generation: UUID) async throws {
        let preferences = AppPreferences(defaultDestinationID: target.id, copyAfterUpload: false)
        try await model.store.savePreferences(preferences, expectedGeneration: generation)
        if page == "history-list" || page == "upload-recent" {
            for (index, name) in ["设计稿_首页视觉方案与长文件名检查.pdf", "Product presentation draft and final layout review.pdf", "项目说明.txt"].enumerated() {
                let record = UploadRecord(id: UUID(uuidString: String(format: "00000000-0000-0000-0000-%012d", 101 + index))!,
                    destinationID: target.id, destinationName: "设计素材 · R2", pluginID: target.pluginID,
                    filename: name, mimeType: index == 2 ? "text/plain" : "application/pdf",
                    byteCount: index == 0 ? 620_000 : 1_024,
                    url: "upic-ui-fixture://record/\(index)", createdAt: Date(timeIntervalSince1970: 1_791_350_000 - Double(index * 600)),
                    originalByteCount: index == 0 ? 2_400_000 : nil,
                    uploadedByteCount: index == 0 ? 620_000 : nil)
                try await model.store.saveRecord(record, expectedGeneration: generation)
            }
        }
        if page == "upload-active" || page == "upload-feedback" || page == "upload-failures" {
            var original = target
            original.imageOptions = ImageOptions(maximumDimension: 2_048)
            let states: [UploadState] = page == "upload-active" ? [.uploading, .queued] : page == "upload-failures" ? [.failed, .failed] : [.failed, .cancelled, .uncertain, .succeeded]
            let batch = UUID(uuidString: "00000000-0000-0000-0000-000000000200")!
            let names = ["设计素材_首页长文件名和错误反馈检查.pdf", "Product presentation draft and final layout review.pdf", "结果确认.txt", "完成的设计素材.pdf"]
            let jobs = states.enumerated().map { index, state in
                UploadJob(id: UUID(uuidString: String(format: "00000000-0000-0000-0000-%012d", 201 + index))!,
                    batchID: batch, position: index, destination: original, pluginVersion: "0.1.8", filename: names[index],
                    stagedFileName: "inert-\(index).txt", objectKey: "inert-\(index)", state: state, progress: state == .uploading ? 0.42 : 0,
                    errorMessage: state == .failed ? "UI fixture: check the upload target's access permissions before retrying. 本机测试：请检查上传目标的访问权限后再重试。" : state == .cancelled ? L10n.tr("已停止此任务。若数据已经送达存储服务，远端文件可能仍然存在。") : state == .uncertain ? L10n.tr("远端可能已经有这个文件。确认重新上传？") : nil,
                    resultURL: state == .succeeded ? "upic-ui-fixture://completed" : nil,
                    originalByteCount: state == .succeeded ? 2_400_000 : nil,
                    uploadedByteCount: state == .succeeded ? 620_000 : nil)
            }
            try await model.store.saveJobs(jobs, expectedGeneration: generation)
        }
    }
}

/// Official metadata is frozen for display/localization. The executable is
/// replaced above by a throwing stub; these sources cannot transfer a file.
private enum PageReviewMetadata {
    static let manifest = #"""
    {
      "version": "0.1.8",
      "sdkVersion": 2,
      "publisher": "uPic",
      "entry": "plugin.js",
      "allowedHosts": [],
      "endpointFields": [
        "endpoint"
      ],
      "fields": [
        {
          "id": "endpoint",
          "label": "上传地址",
          "type": "text",
          "required": true,
          "placeholder": "https://my-bucket.s3.us-east-1.amazonaws.com",
          "help": "包含存储桶的完整 HTTPS 地址。R2 示例：https://ACCOUNT.r2.cloudflarestorage.com/BUCKET；MinIO 示例：https://minio.example.com/BUCKET。"
        },
        {
          "id": "region",
          "label": "存储区域",
          "type": "text",
          "required": true,
          "defaultValue": "us-east-1",
          "help": "R2 填 auto；Amazon S3 填实际区域；MinIO 使用服务端配置的区域。"
        },
        {
          "id": "publicBaseURL",
          "label": "公开访问地址",
          "type": "text",
          "required": true,
          "placeholder": "https://images.example.com",
          "help": "对应存储桶的公开访问或 CDN HTTPS 地址。"
        },
        {
          "id": "accessKey",
          "label": "Access Key ID",
          "type": "secret",
          "required": true,
          "credentialRole": "identifier"
        },
        {
          "id": "secretKey",
          "label": "Secret Key",
          "type": "secret",
          "required": true,
          "credentialRole": "secret"
        },
        {
          "id": "sessionToken",
          "label": "临时安全令牌",
          "type": "secret",
          "required": false,
          "help": "使用临时凭据时填写；本版不自动刷新临时凭据。",
          "credentialRole": "secret"
        }
      ],
      "id": "app.upic.s3",
      "name": "S3 兼容存储",
      "description": "支持 Cloudflare R2、Amazon S3、MinIO 与其他 S3 兼容服务。",
      "homepage": "https://docs.aws.amazon.com/AmazonS3/latest/developerguide/sig-v4-header-based-auth.html",
      "requiredCapabilities": [
        "upload.naming",
        "metadata.localization"
      ],
      "fileSaveCapability": "objectKey",
      "defaultLocale": "zh-Hans",
      "localizations": {
        "en": "locales/en.json",
        "zh-Hans": "locales/zh-Hans.json"
      }
    }
    """#
    static let english = #"""
    {
      "plugin.name": "S3-Compatible Storage",
      "plugin.description": "Connect Cloudflare R2, Amazon S3, MinIO, and other S3-compatible services.",
      "fields.endpoint.label": "Upload Endpoint",
      "fields.endpoint.help": "Complete HTTPS endpoint including the bucket. R2: https://ACCOUNT.r2.cloudflarestorage.com/BUCKET; MinIO: https://minio.example.com/BUCKET.",
      "fields.endpoint.placeholder": "https://my-bucket.s3.us-east-1.amazonaws.com",
      "fields.region.label": "Region",
      "fields.region.help": "Use auto for R2, the bucket region for Amazon S3, or the configured server region for MinIO.",
      "fields.publicBaseURL.label": "Public URL",
      "fields.publicBaseURL.help": "HTTPS address with public access or a CDN configured. This plugin does not change bucket permissions.",
      "fields.publicBaseURL.placeholder": "https://images.example.com",
      "fields.accessKey.label": "Access Key ID",
      "fields.secretKey.label": "Secret Key",
      "fields.sessionToken.label": "Session Token",
      "fields.sessionToken.help": "Enter this when using temporary credentials. Automatic renewal is not supported."
    }
    """#
    static let chinese = #"""
    {
      "plugin.name": "S3 兼容存储",
      "plugin.description": "支持 Cloudflare R2、Amazon S3、MinIO 与其他 S3 兼容服务。",
      "fields.endpoint.label": "上传地址",
      "fields.endpoint.help": "包含存储桶的完整 HTTPS 地址。R2 示例：https://ACCOUNT.r2.cloudflarestorage.com/BUCKET；MinIO 示例：https://minio.example.com/BUCKET。",
      "fields.endpoint.placeholder": "https://my-bucket.s3.us-east-1.amazonaws.com",
      "fields.region.label": "存储区域",
      "fields.region.help": "R2 填 auto；Amazon S3 填实际区域；MinIO 使用服务端配置的区域。",
      "fields.publicBaseURL.label": "公开访问地址",
      "fields.publicBaseURL.help": "对应存储桶的公开访问或 CDN HTTPS 地址。",
      "fields.publicBaseURL.placeholder": "https://images.example.com",
      "fields.accessKey.label": "Access Key ID",
      "fields.secretKey.label": "Secret Key",
      "fields.sessionToken.label": "临时安全令牌",
      "fields.sessionToken.help": "使用临时凭据时填写；本版不自动刷新临时凭据。"
    }
    """#
}

/// Opt-in marketing capture: shipping RootView with an isolated, disposable
/// library and original demonstration media. No cloud, purchases or uploads.
private struct StoreScreenshotReview: View {
    @State private var model: AppModel?
    @State private var failure: String?
    var body: some View {
        Group {
            if let model {
                RootView(model: model).task {
                    if ProcessInfo.processInfo.arguments.contains("--store-commerce"),
                       ProcessInfo.processInfo.environment["UPIC_STORE_HOSTED_CAPTURE"] != "1" { model.showPro = true }
                }
            }
            else if let failure { Text(failure).accessibilityIdentifier("store.failure") }
            else { ProgressView().accessibilityIdentifier("store.loading") }
        }
        .preferredColorScheme(ProcessInfo.processInfo.arguments.contains("--store-dark") ? .dark : .light)
        .task {
            guard model == nil, failure == nil else { return }
            #if os(macOS)
            StoreNativeCapture.installCaptureShortcut()
            #endif
            do { model = try await StoreScreenshotFixtures.makeModel() }
            catch { failure = String(describing: error) }
        }
    }
}

#if os(macOS)
/// Renders only this disposable host's native view hierarchy. Unlike a desktop
/// recording, it cannot include the user's desktop, pointer or recording badge.
enum StoreNativeCapture {
    @MainActor static var index = 0
    @MainActor static var eventMonitor: Any?
    @MainActor static func installCaptureShortcut() {
        guard eventMonitor == nil else { return }
        eventMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
            if event.keyCode == 40,
               event.modifierFlags.intersection(.deviceIndependentFlagsMask) == [.command, .option, .control] {
                MainActor.assumeIsolated { export() }
                return nil
            }
            return event
        }
    }
    @MainActor static func export(from parent: NSWindow? = nil) {
        guard let folder = ProcessInfo.processInfo.environment["UPIC_STORE_CAPTURE_DIR"],
              let host = parent ?? NSApp.keyWindow,
              let window = host.attachedSheet ?? Optional(host),
              let content = window.contentView?.superview else { return }
        // Exclude macOS's title strip, which can contain a screen-capture badge.
        // Keep the actual app toolbar and all product content untouched.
        var bounds = content.bounds
        if window.sheetParent == nil && window.styleMask.contains(.titled) {
            bounds.size.height -= 32
            if content.isFlipped { bounds.origin.y += 32 }
        }
        guard let bitmap = content.bitmapImageRepForCachingDisplay(in: bounds) else { return }
        content.cacheDisplay(in: bounds, to: bitmap)
        let names = ProcessInfo.processInfo.arguments.contains("--store-commerce") ? ["offer"] :
            ["01-upload", "02-history", "03-preview", "04-targets", "05-naming", "06-plugins"]
        guard index < names.count, let png = bitmap.representation(using: .png, properties: [:]) else { return }
        let target = URL(fileURLWithPath: folder, isDirectory: true)
        try? FileManager.default.createDirectory(at: target, withIntermediateDirectories: true)
        try? png.write(to: target.appendingPathComponent(names[index] + ".png"), options: .atomic)
        index += 1
    }
}
#endif

enum StoreScreenshotFixtures {
    static var resources: URL {
        Bundle.main.resourceURL!.appendingPathComponent("StoreCaptureData", isDirectory: true)
    }
    @MainActor static func makeModel() async throws -> AppModel {
        // RootView's existing DEBUG lifecycle seam must be set before launch.
        precondition(ProcessInfo.processInfo.environment["UPIC_LIVE_ICLOUD_TEST"] == "1")
        let commerce = ProcessInfo.processInfo.arguments.contains("--store-commerce")
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("UPic-Store-Capture-" + UUID().uuidString)
        let model = try AppModel(directory: root, allowsCloudSync: false, entitlementSource: commerce ? .appStore : .sharedSnapshot)
        let plugins = resources.appendingPathComponent("OfficialPlugins")
        for source in try FileManager.default.contentsOfDirectory(at: plugins, includingPropertiesForKeys: nil) {
            guard FileManager.default.fileExists(atPath: source.appendingPathComponent("manifest.json").path) else { continue }
            let inert = root.appendingPathComponent(source.lastPathComponent + ".upicplugin")
            try FileManager.default.copyItem(at: source, to: inert)
            // Only display metadata; no executable provider can upload here.
            try Data("function prepareUpload(){throw new Error('STORE_CAPTURE_NO_UPLOAD');} function finishUpload(){throw new Error('STORE_CAPTURE_NO_UPLOAD');}".utf8)
                .write(to: inert.appendingPathComponent("plugin.js"), options: .atomic)
            _ = try await model.catalog.install(from: inert, trust: true)
        }
        let english = Locale.preferredLanguages.first?.hasPrefix("en") == true
        let generation = try await model.store.accountGeneration()
        let destination = Destination(id: UUID(uuidString: "00000000-0000-0000-0000-000000000001")!,
            name: english ? "My Photos · R2" : "照片空间 · R2", pluginID: "app.upic.s3",
            configuration: ["_upic.storageService": "r2", "endpoint": "https://demo.r2.cloudflarestorage.com/photos",
                            "region": "auto", "publicBaseURL": "https://images.example.com",
                            "accessKey": "example-access-key", "secretKey": "example-secret-key"],
            imageOptions: ImageOptions(maximumDimension: 2_048, jpegQuality: 0.85, convertHEICToJPEG: true, removeLocation: true),
            configuredPluginVersion: "0.1.8",
            fileSaveOptions: .init(directoryMode: .byDate, nameMode: .originalWithRandom))
        _ = try await model.store.saveDestination(destination, intent: .create, expectedGeneration: generation)
        let second = Destination(id: UUID(uuidString: "00000000-0000-0000-0000-000000000002")!,
            name: english ? "Design Assets · S3" : "设计素材 · S3", pluginID: "app.upic.s3",
            configuration: ["_upic.storageService": "amazon", "endpoint": "https://design-assets.s3.eu-west-1.amazonaws.com", "region": "eu-west-1",
                            "publicBaseURL": "https://assets.example.com", "accessKey": "example-access-key", "secretKey": "example-secret-key"],
            configuredPluginVersion: "0.1.8")
        _ = try await model.store.saveDestination(second, intent: .create, expectedGeneration: generation)
        let third = Destination(id: UUID(uuidString: "00000000-0000-0000-0000-000000000003")!,
            name: english ? "Blog Media · OSS" : "博客图床 · OSS", pluginID: "app.upic.oss",
            configuration: ["endpoint": "https://oss-cn-hangzhou.aliyuncs.com", "bucket": "blog-media", "region": "cn-hangzhou",
                            "publicBaseURL": "https://cdn.example.com", "accessKey": "example-key-id", "secretKey": "example-key-secret"],
            configuredPluginVersion: "0.1.7")
        _ = try await model.store.saveDestination(third, intent: .create, expectedGeneration: generation)
        let fourth = Destination(id: UUID(uuidString: "00000000-0000-0000-0000-000000000004")!,
            name: english ? "Team Docs · COS" : "团队文档 · COS", pluginID: "app.upic.cos",
            configuration: ["endpoint": "https://team-docs-1250000000.cos.ap-shanghai.myqcloud.com",
                            "publicBaseURL": "https://docs.example.com", "accessKey": "example-secret-id", "secretKey": "example-secret-key"],
            configuredPluginVersion: "0.1.7")
        _ = try await model.store.saveDestination(fourth, intent: .create, expectedGeneration: generation)
        try await model.store.savePreferences(AppPreferences(defaultDestinationID: destination.id, outputFormat: .markdown, copyAfterUpload: true), expectedGeneration: generation)

        struct DemoEntry {
            let asset: String?
            let zhName: String
            let enName: String
            let destination: Destination
            let url: String
            let inUploadFeed: Bool
        }
        let entries: [DemoEntry] = [
            DemoEntry(asset: "coast.png", zhName: "夏日海岸.png", enName: "Summer Coast.png", destination: destination, url: "http://127.0.0.1:8349/coast.png", inUploadFeed: true),
            DemoEntry(asset: "alpine.png", zhName: "雪山湖泊.png", enName: "Alpine Lake.png", destination: destination, url: "http://127.0.0.1:8349/alpine.png", inUploadFeed: true),
            DemoEntry(asset: "courtyard.png", zhName: "日光庭院.png", enName: "Sunlit Courtyard.png", destination: second, url: "http://127.0.0.1:8349/courtyard.png", inUploadFeed: true),
            DemoEntry(asset: "horizon.png", zhName: "灯塔海岬.png", enName: "Coastal Lighthouse.png", destination: third, url: "http://127.0.0.1:8349/horizon.png", inUploadFeed: false),
            DemoEntry(asset: "forest.png", zhName: "晨雾林径.png", enName: "Misty Forest.png", destination: destination, url: "http://127.0.0.1:8349/forest.png", inUploadFeed: false),
            DemoEntry(asset: "workspace.png", zhName: "极简桌面.png", enName: "Studio Desk.png", destination: second, url: "http://127.0.0.1:8349/workspace.png", inUploadFeed: false),
            DemoEntry(asset: nil, zhName: "旅行手记.txt", enName: "Travel Notes.txt", destination: fourth, url: "https://docs.example.com/2026/12/02/travel-notes.txt", inUploadFeed: true),
            DemoEntry(asset: nil, zhName: "发布清单.md", enName: "Release Notes.md", destination: fourth, url: "https://docs.example.com/2026/12/02/release-notes.md", inUploadFeed: false),
        ]
        var jobs: [UploadJob] = []
        var jobPosition = 0
        for (index, entry) in entries.enumerated() {
            let date = Date(timeIntervalSince1970: 1_796_201_400 - Double(index * 1_200))
            let recordID = UUID(uuidString: String(format: "00000000-0000-0000-0000-%012d", 101 + index))!
            let filename = english ? entry.enName : entry.zhName
            let thumb: String?
            let byteCount: Int64
            let payload: Data
            if let asset = entry.asset {
                let assetURL = resources.appendingPathComponent(asset)
                let data = try Data(contentsOf: assetURL)
                let thumbnail = UploadFiles.thumbnail(assetURL)!
                thumb = try await model.store.writeThumbnail(thumbnail, for: recordID, expectedGeneration: generation)
                byteCount = Int64(data.count)
                payload = data
            } else {
                thumb = nil
                payload = Data("Notes from the coast.\n".utf8)
                byteCount = 1_428
            }
            let record = UploadRecord(id: recordID, destinationID: entry.destination.id, destinationName: entry.destination.name,
                pluginID: entry.destination.pluginID, filename: filename, mimeType: entry.asset != nil ? "image/png" : "text/plain",
                byteCount: byteCount, url: entry.url, thumbnailName: thumb, createdAt: date, updatedAt: date)
            try await model.store.saveRecord(record, expectedGeneration: generation)
            if entry.inUploadFeed {
                let stagedName = "demo-\(index)" + (entry.asset != nil ? ".png" : ".txt")
                try payload.write(to: model.store.stagingDirectory.appendingPathComponent(stagedName))
                jobs.append(UploadJob(id: UUID(uuidString: String(format: "00000000-0000-0000-0000-%012d", 201 + jobPosition))!,
                    batchID: UUID(uuidString: "00000000-0000-0000-0000-000000000200")!, position: jobPosition,
                    destination: entry.destination, pluginVersion: entry.destination.configuredPluginVersion ?? "0.1.8",
                    filename: filename, stagedFileName: stagedName,
                    objectKey: "2026/12/02/" + stagedName, state: .succeeded, progress: 1, resultURL: entry.url, createdAt: date, updatedAt: date))
                jobPosition += 1
            }
        }
        try await model.store.saveJobs(jobs, expectedGeneration: generation)
        await model.refresh()
        return model
    }
}
