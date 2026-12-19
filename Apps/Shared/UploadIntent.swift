import UPicLocalization
import AppIntents
import Foundation
import Photos
import UniformTypeIdentifiers
import UPicDomain
import UPicEngine
import UPicUI
#if os(macOS)
import AppKit
#else
import UIKit
#endif

enum UploadOutputFormatOption: String, AppEnum {
    case appDefault
    case url
    case markdown
    case html
    case custom

    static let typeDisplayRepresentation: TypeDisplayRepresentation = "链接格式"
    static let caseDisplayRepresentations: [UploadOutputFormatOption: DisplayRepresentation] = [
        .appDefault: "跟随应用设置",
        .url: "URL",
        .markdown: "Markdown",
        .html: "HTML",
        .custom: "自定义模板"
    ]

    func resolvedFormat(preferences: AppPreferences) -> OutputFormat {
        switch self {
        case .appDefault: preferences.outputFormat
        case .url: .url
        case .markdown: .markdown
        case .html: .html
        case .custom: .custom
        }
    }
}

enum UPicIntentLinkFormatter {
    static func format(
        url: String,
        filename: String,
        option: UploadOutputFormatOption?,
        preferences: AppPreferences,
        destination: Destination
    ) -> String {
        let resolved = (option ?? .appDefault).resolvedFormat(preferences: preferences)
        return resolved.render(
            url: url,
            filename: filename,
            template: preferences.outputTemplate,
            encodeURLPath: preferences.encodeURLPath,
            urlSuffix: destination.urlSuffix
        )
    }
}

struct UploadToUPic: AppIntent {
    // Static literals let AppIntents extract main-bundle resources at build time.
    // An explicit BundleDescription argument is not accepted by its extractor.
    static let title: LocalizedStringResource = "通过 uPic 上传"
    static let description = IntentDescription("将文件上传到你的存储服务，按输入顺序返回链接。")
    static let supportedModes: IntentModes = .background

    @Parameter(title: "文件", supportedContentTypes: [.data]) var files: [IntentFile]
    @Parameter(title: "上传目标") var target: DestinationEntity?
    @Parameter(title: "目标名称") var destinationName: String?
    @Parameter(title: "链接格式", default: .appDefault) var outputFormat: UploadOutputFormatOption?

    static var parameterSummary: some ParameterSummary {
        // AppIntents localizes parameter-token summaries from the main bundle.
        // Keep key-path tokens instead of converting this to a runtime String.
        Summary("上传 \(\.$files) 到 \(\.$target)") {
            \.$destinationName
            \.$outputFormat
        }
    }

    @MainActor func perform() async throws -> some IntentResult & ReturnsValue<[String]> {
        guard !files.isEmpty else { throw UPicError.message(L10n.tr("请提供至少一个文件。")) }
        #if os(macOS)
        if files.count == 1, MacShortcutTestProbe.shared.mightMatch(filename: files[0].filename) {
            let stagedURL = try await Self.prepare(files[0])
            defer { TemporaryUploadFiles.cleanUp([stagedURL]) }
            let info = try UploadFiles.describe(stagedURL, name: files[0].filename)
            if let token = MacShortcutTestProbe.shared.claimIfMatching(
                filename: files[0].filename,
                sha256: info.sha256
            ) {
                do {
                    try Task.checkCancellation()
                    guard !MacShortcutTestProbe.shared.isCancelled(token) else {
                        throw CancellationError()
                    }
                    let context = try await UPicIntentExecution.prepare(
                        target: target,
                        destinationName: destinationName
                    )
                    try Task.checkCancellation()
                    guard !MacShortcutTestProbe.shared.isCancelled(token) else {
                        throw CancellationError()
                    }
                    let outcome = try await context.model.runShortcutTestUpload(for: context.destination)
                    MacShortcutTestProbe.shared.recordSuccess(token, outcome: outcome)
                    return .result(value: [outcome.displayURL])
                } catch is CancellationError {
                    throw CancellationError()
                } catch {
                    MacShortcutTestProbe.shared.recordFailure(token, message: error.localizedDescription)
                    throw error
                }
            }
        }
        #endif
        let context = try await UPicIntentExecution.prepare(target: target, destinationName: destinationName)
        var urls: [URL] = []
        defer { TemporaryUploadFiles.cleanUp(urls) }
        for file in files {
            try Task.checkCancellation()
            urls.append(try await Self.prepare(file))
        }
        let links = try await UPicIntentExecution.uploadAndFormat(
            files: urls,
            context: context,
            outputFormat: outputFormat,
            copyToClipboard: false
        )
        return .result(value: links)
    }

    @concurrent private static func prepare(_ file: IntentFile) async throws -> URL {
        try Task.checkCancellation()
        if let source = file.fileURL {
            return try await TemporaryUploadFiles.copy(source, filename: file.filename)
        }
        // Accessing IntentFile.data may itself materialize the supplied data.
        // Keep that access, as well as writing it, off the main actor.
        return try await TemporaryUploadFiles.write(file.data, filename: file.filename)
    }
}

struct UploadClipboardIntent: AppIntent {
    static let title: LocalizedStringResource = "上传剪贴板内容"
    static let description = IntentDescription("上传剪贴板中的图片、文件、网络链接或文本，复制并返回格式化链接。")
    static let supportedModes: IntentModes = .background

    @Parameter(title: "上传目标") var target: DestinationEntity?
    @Parameter(title: "目标名称") var destinationName: String?
    @Parameter(title: "链接格式", default: .appDefault) var outputFormat: UploadOutputFormatOption?

    static var parameterSummary: some ParameterSummary {
        Summary("上传剪贴板内容到 \(\.$target)") {
            \.$destinationName
            \.$outputFormat
        }
    }

    @MainActor func perform() async throws -> some IntentResult & ReturnsValue<String> {
        let context = try await UPicIntentExecution.prepare(target: target, destinationName: destinationName)
        let urls = try await UPicIntentContentLoader.loadClipboardFiles()
        defer { TemporaryUploadFiles.cleanUp(urls) }
        let links = try await UPicIntentExecution.uploadAndFormat(
            files: urls,
            context: context,
            outputFormat: outputFormat,
            copyToClipboard: true
        )
        return .result(value: links.joined(separator: "\n"))
    }
}

struct UploadLatestScreenshotIntent: AppIntent {
    static let title: LocalizedStringResource = "上传最新截图"
    static let description = IntentDescription("获取相册中最近的一张截图并上传，复制并返回格式化链接。")
    static let supportedModes: IntentModes = .background

    @Parameter(title: "上传目标") var target: DestinationEntity?
    @Parameter(title: "目标名称") var destinationName: String?
    @Parameter(title: "链接格式", default: .appDefault) var outputFormat: UploadOutputFormatOption?

    static var parameterSummary: some ParameterSummary {
        Summary("上传最新截图到 \(\.$target)") {
            \.$destinationName
            \.$outputFormat
        }
    }

    @MainActor func perform() async throws -> some IntentResult & ReturnsValue<String> {
        let context = try await UPicIntentExecution.prepare(target: target, destinationName: destinationName)
        let url = try await UPicIntentContentLoader.loadLatestScreenshotFile()
        defer { TemporaryUploadFiles.cleanUp([url]) }
        let links = try await UPicIntentExecution.uploadAndFormat(
            files: [url],
            context: context,
            outputFormat: outputFormat,
            copyToClipboard: true
        )
        return .result(value: links.joined(separator: "\n"))
    }
}

struct UploadRemoteURLIntent: AppIntent {
    static let title: LocalizedStringResource = "转存网络链接"
    static let description = IntentDescription("下载公开的网络图片或文件链接并转存到你的存储服务，复制并返回格式化链接。")
    static let supportedModes: IntentModes = .background

    @Parameter(title: "链接地址") var url: URL
    @Parameter(title: "上传目标") var target: DestinationEntity?
    @Parameter(title: "目标名称") var destinationName: String?
    @Parameter(title: "链接格式", default: .appDefault) var outputFormat: UploadOutputFormatOption?

    static var parameterSummary: some ParameterSummary {
        Summary("转存 \(\.$url) 到 \(\.$target)") {
            \.$destinationName
            \.$outputFormat
        }
    }

    @MainActor func perform() async throws -> some IntentResult & ReturnsValue<String> {
        let context = try await UPicIntentExecution.prepare(target: target, destinationName: destinationName)
        let localFile = try await UPicIntentContentLoader.loadRemoteURLFile(from: url)
        defer { TemporaryUploadFiles.cleanUp([localFile]) }
        let links = try await UPicIntentExecution.uploadAndFormat(
            files: [localFile],
            context: context,
            outputFormat: outputFormat,
            copyToClipboard: true
        )
        return .result(value: links.joined(separator: "\n"))
    }
}

struct ListDestinationsIntent: AppIntent {
    static let title: LocalizedStringResource = "列出上传目标"
    static let description = IntentDescription("获取 uPic 中已配置的上传目标列表。")
    static let supportedModes: IntentModes = .background

    static var parameterSummary: some ParameterSummary {
        Summary("列出 uPic 上传目标")
    }

    @MainActor func perform() async throws -> some IntentResult & ReturnsValue<[DestinationEntity]> {
        let choices = try await DestinationEntityQuery().suggestedEntities()
        return .result(value: choices)
    }
}

struct SearchUploadHistoryIntent: AppIntent {
    static let title: LocalizedStringResource = "搜索上传历史"
    static let description = IntentDescription("按文件名或上传目标搜索 uPic 上传记录。")
    static let supportedModes: IntentModes = .background

    @Parameter(title: "关键词") var query: String?
    @Parameter(title: "数量限制", default: 10) var limit: Int?

    static var parameterSummary: some ParameterSummary {
        Summary("在 uPic 历史中搜索 \(\.$query)") {
            \.$limit
        }
    }

    @MainActor func perform() async throws -> some IntentResult & ReturnsValue<[UploadRecordEntity]> {
        let clampedLimit = min(max(limit ?? 10, 1), 50)
        let records = try await UploadRecordEntityQuery.records(matching: query, limit: clampedLimit)
        return .result(value: records)
    }
}

struct FormatHistoryLinkIntent: AppIntent {
    static let title: LocalizedStringResource = "获取历史链接"
    static let description = IntentDescription("按指定链接格式返回并可选复制一条历史上传记录的链接。")
    static let supportedModes: IntentModes = .background

    @Parameter(title: "上传记录") var record: UploadRecordEntity
    @Parameter(title: "链接格式", default: .appDefault) var outputFormat: UploadOutputFormatOption?
    @Parameter(title: "复制到剪贴板", default: true) var copyToClipboard: Bool

    static var parameterSummary: some ParameterSummary {
        Summary("获取 \(\.$record) 的链接") {
            \.$outputFormat
            \.$copyToClipboard
        }
    }

    @MainActor func perform() async throws -> some IntentResult & ReturnsValue<String> {
        guard let model = AppEnvironment.model else {
            throw UPicError.message(L10n.tr("无法打开 uPic 资料库。"))
        }
        await model.prepareAutomaticSync()
        let generation = try await model.store.accountGeneration()
        let snapshot = try await model.store.snapshot(expectedGeneration: generation)
        guard let stored = snapshot.records.first(where: { $0.id == record.id && $0.deletedAt == nil }) else {
            throw UPicError.message(L10n.tr("找不到对应的历史记录。"))
        }
        let resolvedFormat = (outputFormat ?? .appDefault).resolvedFormat(preferences: snapshot.preferences)
        let suffix = snapshot.destinations.first(where: { $0.id == stored.destinationID })?.urlSuffix ?? ""
        let formatted = resolvedFormat.render(
            url: stored.url,
            filename: stored.filename,
            template: snapshot.preferences.outputTemplate,
            encodeURLPath: snapshot.preferences.encodeURLPath,
            urlSuffix: suffix
        )
        if copyToClipboard {
            _ = model.copy(formatted)
        }
        return .result(value: formatted)
    }
}

struct SetDefaultDestinationIntent: AppIntent {
    static let title: LocalizedStringResource = "切换默认上传目标"
    static let description = IntentDescription("将指定的上传目标设为 uPic 默认上传目标。")
    static let supportedModes: IntentModes = .background

    @Parameter(title: "上传目标") var target: DestinationEntity

    static var parameterSummary: some ParameterSummary {
        Summary("将 \(\.$target) 设为默认上传目标")
    }

    @MainActor func perform() async throws -> some IntentResult & ReturnsValue<DestinationEntity> {
        guard let model = AppEnvironment.model else {
            throw UPicError.message(L10n.tr("无法打开 uPic 资料库。"))
        }
        await model.prepareAutomaticSync()
        let generation = try await model.store.accountGeneration()
        let snapshot = try await model.store.snapshot(expectedGeneration: generation)
        guard snapshot.destinations.contains(where: { $0.id == target.id }) else {
            throw UPicError.message(L10n.tr("所选上传目标已不存在。"))
        }
        try await model.store.updatePreferences(changes: [.defaultDestinationID(target.id)], expectedGeneration: generation)
        await model.refresh()
        #if os(iOS)
        await UPicWidgetSnapshotPublisher.shared.publishAndWait(from: model, force: true)
        #endif
        return .result(value: target)
    }
}

struct UPicShortcuts: AppShortcutsProvider {
    static var appShortcuts: [AppShortcut] {
        // Siri phrases use AppShortcuts.strings and the system application-name
        // token. The short title uses the ordinary main-bundle strings table.
        AppShortcut(
            intent: UploadToUPic(),
            phrases: ["使用 \(.applicationName) 上传文件"],
            shortTitle: "上传文件",
            systemImageName: "arrow.up.doc"
        )
        AppShortcut(
            intent: UploadClipboardIntent(),
            phrases: ["使用 \(.applicationName) 上传剪贴板"],
            shortTitle: "上传剪贴板",
            systemImageName: "doc.on.clipboard"
        )
        AppShortcut(
            intent: UploadLatestScreenshotIntent(),
            phrases: ["使用 \(.applicationName) 上传最新截图"],
            shortTitle: "上传最新截图",
            systemImageName: "camera.viewfinder"
        )
        AppShortcut(
            intent: UploadRemoteURLIntent(),
            phrases: ["使用 \(.applicationName) 转存网络链接"],
            shortTitle: "转存链接",
            systemImageName: "link.badge.plus"
        )
        AppShortcut(
            intent: SearchUploadHistoryIntent(),
            phrases: ["在 \(.applicationName) 中搜索上传历史"],
            shortTitle: "搜索上传历史",
            systemImageName: "clock.arrow.circlepath"
        )
    }
}

@MainActor private enum UPicIntentExecution {
    struct Context {
        let model: AppModel
        let destination: Destination
        let generation: UUID
        let preferences: AppPreferences
    }

    static func prepare(target: DestinationEntity?, destinationName: String?) async throws -> Context {
        #if os(macOS)
        (NSApp.delegate as? MacAppDelegate)?.markBackgroundUploadReceived()
        #endif
        guard let model = AppEnvironment.model else {
            throw UPicError.message(L10n.tr("无法打开 uPic 资料库。"))
        }
        await model.prepareAutomaticSync()
        let destination = try DestinationSelection.resolve(
            targetID: target?.id,
            name: destinationName,
            defaultID: model.snapshot.preferences.defaultDestinationID,
            destinations: model.destinations
        )
        guard let generation = model.snapshotGeneration else {
            throw UPicError.message(L10n.tr("资料库正在切换，请稍后重试。"))
        }
        let configuration = model.configurationState(for: destination)
        guard configuration == .ready else {
            throw UPicError.message(configuration.uploadIssue)
        }
        await model.entitlements.refreshIfNeeded()
        try Task.checkCancellation()
        guard try await model.store.accountGeneration() == generation else {
            throw UPicError.message(L10n.tr("资料库正在切换，请稍后重试。"))
        }
        guard model.entitlements.canUpload else {
            throw UPicError.message(L10n.tr("请在 uPic 中开启免费体验或恢复 Pro。"))
        }
        return Context(
            model: model,
            destination: destination,
            generation: generation,
            preferences: model.snapshot.preferences
        )
    }

    static func uploadAndFormat(
        files: [URL],
        context: Context,
        outputFormat: UploadOutputFormatOption?,
        copyToClipboard: Bool
    ) async throws -> [String] {
        guard !files.isEmpty else {
            throw UPicError.message(L10n.tr("请提供至少一个文件。"))
        }
        let invocation = UploadInvocation(
            store: context.model.store,
            catalog: context.model.catalog,
            checkpoints: UploadCheckpointStore(privateVault: context.model.vault)
        )
        let rawLinks: [String]
        do {
            rawLinks = try await invocation.upload(
                files: files,
                destination: context.destination,
                expectedGeneration: context.generation
            )
        } catch {
            // A partial batch can already have committed records to history.
            await refreshAfterUpload(context)
            throw error
        }
        let formatted = zip(files, rawLinks).map { file, rawURL in
            UPicIntentLinkFormatter.format(
                url: rawURL,
                filename: file.lastPathComponent,
                option: outputFormat,
                preferences: context.preferences,
                destination: context.destination
            )
        }
        if copyToClipboard {
            let combined = formatted.joined(separator: "\n")
            if !combined.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                _ = context.model.copy(combined)
            }
        }
        await refreshAfterUpload(context)
        return formatted
    }

    private static func refreshAfterUpload(_ context: Context) async {
        await context.model.refresh()
        #if os(iOS)
        await UPicWidgetSnapshotPublisher.shared.publishAndWait(from: context.model, force: true)
        #endif
    }
}

enum UPicIntentContentLoader {
    @MainActor static func loadClipboardFiles() async throws -> [URL] {
        try Task.checkCancellation()
        let shortID = String(UUID().uuidString.prefix(8)).lowercased()

        #if os(macOS)
        let pasteboard = NSPasteboard.general
        if let fileURLs = pasteboard.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL],
           !fileURLs.isEmpty {
            var copied: [URL] = []
            do {
                for source in fileURLs {
                    try Task.checkCancellation()
                    copied.append(try await TemporaryUploadFiles.copy(source, filename: source.lastPathComponent))
                }
                return copied
            } catch {
                TemporaryUploadFiles.cleanUp(copied)
                throw error
            }
        }

        if let imagePayload = try await ClipboardImagePayload.readMac(from: pasteboard) {
            let file = try await TemporaryUploadFiles.write(
                imagePayload.data,
                filename: "clipboard-\(shortID).\(imagePayload.fileExtension)"
            )
            return [file]
        }

        if let remoteURL = extractHTTPURL(from: pasteboard.string(forType: .URL))
            ?? extractHTTPURL(from: pasteboard.string(forType: .string)) {
            return [try await loadRemoteURLFile(from: remoteURL)]
        }

        if let text = pasteboard.string(forType: .string),
           !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            let file = try await TemporaryUploadFiles.write(
                Data(text.utf8),
                filename: "clipboard-\(shortID).txt"
            )
            return [file]
        }

        throw UPicError.message(L10n.tr("剪贴板中没有可上传的文件或图片。"))
        #else
        let pasteboard = UIPasteboard.general

        if let imagePayload = try await ClipboardImagePayload.readIOS(from: pasteboard) {
            let file = try await TemporaryUploadFiles.write(
                imagePayload.data,
                filename: "clipboard-\(shortID).\(imagePayload.fileExtension)"
            )
            return [file]
        }

        if let directURL = pasteboard.url, isPublicHTTPURL(directURL) {
            return [try await loadRemoteURLFile(from: directURL)]
        }
        if let remoteURL = extractHTTPURL(from: pasteboard.string) {
            return [try await loadRemoteURLFile(from: remoteURL)]
        }

        if let file = try await readIOSFileFromPasteboard(pasteboard, shortID: shortID) {
            return [file]
        }

        if let text = pasteboard.string,
           !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            let file = try await TemporaryUploadFiles.write(
                Data(text.utf8),
                filename: "clipboard-\(shortID).txt"
            )
            return [file]
        }

        throw UPicError.message(L10n.tr("剪贴板中没有可上传的文件或图片。"))
        #endif
    }

    static func loadRemoteURLFile(from url: URL) async throws -> URL {
        try Task.checkCancellation()
        guard isPublicHTTPURL(url) else {
            throw UPicError.message(String(localized: "请提供有效的 HTTP 或 HTTPS 链接。"))
        }
        let ownedDir = try TemporaryUploadFiles.makeStagingDirectory()
        var completed = false
        defer { if !completed { try? FileManager.default.removeItem(at: ownedDir) } }

        let downloaded = try await RemoteURLDownloader.download(from: url, into: ownedDir)
        try Task.checkCancellation()
        completed = true
        return downloaded
    }

    static func loadLatestScreenshotFile() async throws -> URL {
        try Task.checkCancellation()
        var status = PHPhotoLibrary.authorizationStatus(for: .readWrite)
        if status == .notDetermined {
            status = await PHPhotoLibrary.requestAuthorization(for: .readWrite)
        }
        guard status == .authorized || status == .limited else {
            throw UPicError.message(String(localized: "需要相册访问权限才能读取最新截图，请在系统设置中允许 uPic 访问照片。"))
        }

        let options = PHFetchOptions()
        options.predicate = NSPredicate(
            format: "(mediaSubtype & %d) != 0",
            PHAssetMediaSubtype.photoScreenshot.rawValue
        )
        options.sortDescriptors = [NSSortDescriptor(key: "creationDate", ascending: false)]
        options.fetchLimit = 1
        let assets = PHAsset.fetchAssets(with: .image, options: options)
        guard let asset = assets.firstObject else {
            throw UPicError.message(String(localized: "相册中没有找到可用的截图。"))
        }

        let (data, dataUTI) = try await requestImageData(for: asset)
        try Task.checkCancellation()

        let filename = resolvedScreenshotFilename(for: asset, dataUTI: dataUTI)
        return try await TemporaryUploadFiles.write(data, filename: filename)
    }

    private static func requestImageData(for asset: PHAsset) async throws -> (Data, String?) {
        let state = PhotoRequestState()
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                guard state.begin(continuation) else { return }
                let requestOptions = PHImageRequestOptions()
                requestOptions.version = .current
                requestOptions.deliveryMode = .highQualityFormat
                requestOptions.isNetworkAccessAllowed = true
                requestOptions.isSynchronous = false
                let requestID = PHImageManager.default().requestImageDataAndOrientation(
                    for: asset,
                    options: requestOptions
                ) { data, dataUTI, _, info in
                    if let cancelled = info?[PHImageCancelledKey] as? Bool, cancelled {
                        state.finish(.failure(CancellationError()))
                        return
                    }
                    if let error = info?[PHImageErrorKey] as? Error {
                        state.finish(.failure(error))
                        return
                    }
                    guard let data, !data.isEmpty else {
                        state.finish(.failure(UPicError.message(String(localized: "无法读取最新截图数据，请重试。"))))
                        return
                    }
                    state.finish(.success((data, dataUTI)))
                }
                state.setRequestID(requestID)
            }
        } onCancel: {
            state.cancel()
        }
    }

    private static func resolvedScreenshotFilename(for asset: PHAsset, dataUTI: String?) -> String {
        let renderedType = dataUTI.flatMap { UTType($0) }
        let inferredExt = renderedType == .jpeg ? "jpg" : renderedType?.preferredFilenameExtension ?? "png"
        let resources = PHAssetResource.assetResources(for: asset)
        let photo = resources.first { $0.type == .fullSizePhoto } ?? resources.first { $0.type == .photo }
        if let name = photo?.originalFilename.trimmingCharacters(in: .whitespacesAndNewlines),
           isSafeFilename(name) {
            let currentExt = (name as NSString).pathExtension
            if !currentExt.isEmpty, renderedType == nil || UTType(filenameExtension: currentExt) == renderedType {
                return name
            }
            let candidate = "\((name as NSString).deletingPathExtension).\(inferredExt)"
            if isSafeFilename(candidate) { return candidate }
        }
        let timestamp = Int((asset.creationDate ?? .now).timeIntervalSince1970)
        return "screenshot-\(timestamp).\(inferredExt)"
    }

    #if os(iOS)
    @MainActor private static func readIOSFileFromPasteboard(_ pasteboard: UIPasteboard, shortID: String) async throws -> URL? {
        guard pasteboard.numberOfItems > 0 else { return nil }
        let itemSet = IndexSet(integer: 0)
        let types = (pasteboard.types(forItemSet: itemSet)?.first ?? []).sorted()

        if types.contains(UTType.fileURL.identifier),
           let data = pasteboard.data(forPasteboardType: UTType.fileURL.identifier, inItemSet: itemSet)?.first,
           let url = URL(dataRepresentation: data, relativeTo: nil),
           url.isFileURL,
           FileManager.default.isReadableFile(atPath: url.path) {
            return try await TemporaryUploadFiles.copy(url, filename: url.lastPathComponent)
        }

        let excluded: [UTType] = [.image, .text, .url, .propertyList, .utf8PlainText, .utf16PlainText, .rtf, .html]
        for identifier in types {
            guard identifier != "com.apple.webarchive",
                  let type = UTType(identifier),
                  type != .data,
                  type.conforms(to: .data),
                  !excluded.contains(where: { type.conforms(to: $0) }),
                  let ext = type.preferredFilenameExtension,
                  isSafeFilename("clipboard-\(shortID).\(ext)"),
                  let data = pasteboard.data(forPasteboardType: identifier, inItemSet: itemSet)?.first,
                  !data.isEmpty else {
                continue
            }
            return try await TemporaryUploadFiles.write(data, filename: "clipboard-\(shortID).\(ext)")
        }
        return nil
    }
    #endif

    private static func extractHTTPURL(from raw: String?) -> URL? {
        guard let trimmed = raw?.trimmingCharacters(in: .whitespacesAndNewlines),
              !trimmed.isEmpty,
              trimmed.rangeOfCharacter(from: .whitespacesAndNewlines) == nil,
              let url = URL(string: trimmed),
              isPublicHTTPURL(url) else {
            return nil
        }
        return url
    }

    private static func isPublicHTTPURL(_ url: URL) -> Bool {
        guard let scheme = url.scheme?.lowercased(),
              scheme == "https" || scheme == "http",
              let host = url.host, !host.isEmpty,
              url.user == nil, url.password == nil else {
            return false
        }
        return true
    }

    private static func isSafeFilename(_ name: String) -> Bool {
        !name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            && name != "." && name != ".."
            && !name.contains("/") && !name.contains("\\")
            && name.rangeOfCharacter(from: .controlCharacters) == nil
            && name.utf8.count <= 255
    }
}

private final class PhotoRequestState: @unchecked Sendable {
    private let lock = NSLock()
    private var continuation: CheckedContinuation<(Data, String?), Error>?
    private var requestID: PHImageRequestID = PHInvalidImageRequestID
    private var finished = false
    private var cancelled = false

    func begin(_ continuation: CheckedContinuation<(Data, String?), Error>) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        if cancelled || finished {
            continuation.resume(throwing: CancellationError())
            return false
        }
        self.continuation = continuation
        return true
    }

    func setRequestID(_ id: PHImageRequestID) {
        let shouldCancel: Bool = lock.withLock {
            requestID = id
            return cancelled && !finished
        }
        if shouldCancel && id != PHInvalidImageRequestID {
            PHImageManager.default().cancelImageRequest(id)
        }
    }

    func finish(_ result: Result<(Data, String?), Error>) {
        let pending: CheckedContinuation<(Data, String?), Error>? = lock.withLock {
            guard !finished else { return nil }
            finished = true
            let cont = continuation
            continuation = nil
            return cont
        }
        pending?.resume(with: result)
    }

    func cancel() {
        let (id, pending): (PHImageRequestID, CheckedContinuation<(Data, String?), Error>?) = lock.withLock {
            cancelled = true
            if finished { return (PHInvalidImageRequestID, nil) }
            finished = true
            let cont = continuation
            continuation = nil
            return (requestID, cont)
        }
        if id != PHInvalidImageRequestID {
            PHImageManager.default().cancelImageRequest(id)
        }
        pending?.resume(throwing: CancellationError())
    }
}
