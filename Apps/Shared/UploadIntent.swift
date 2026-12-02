import UPicLocalization
import AppIntents
import Foundation
import UPicDomain
import UPicEngine

struct UploadToUPic: AppIntent {
    // Static literals let AppIntents extract main-bundle resources at build time.
    // An explicit BundleDescription argument is not accepted by its extractor.
    static let title: LocalizedStringResource = "通过 uPic 上传"
    static let description = IntentDescription("将文件上传到你的存储服务，按输入顺序返回成功链接。")
    static let openAppWhenRun = false
    @Parameter(title: "文件", supportedContentTypes: [.data]) var files: [IntentFile]
    @Parameter(title: "上传目标") var target: DestinationEntity?
    @Parameter(title: "目标名称") var destinationName: String?
    static var parameterSummary: some ParameterSummary {
        // AppIntents localizes parameter-token summaries from the main bundle.
        // Keep key-path tokens instead of converting this to a runtime String.
        Summary("上传 \(\.$files) 到 \(\.$target)") { \.$destinationName }
    }
    @MainActor func perform() async throws -> some IntentResult & ReturnsValue<[String]> {
        guard let model = AppEnvironment.model else { throw UPicError.message(L10n.tr("无法打开 uPic 资料库。")) }
        await model.prepareAutomaticSync()
        let destination = try DestinationSelection.resolve(targetID: target?.id, name: destinationName,
            defaultID: model.snapshot.preferences.defaultDestinationID, destinations: model.destinations)
        guard !files.isEmpty else { throw UPicError.message(L10n.tr("请提供至少一个文件。")) }
        guard let generation = model.snapshotGeneration else { throw UPicError.message(L10n.tr("资料库正在切换，请稍后重试。")) }
        let configuration = model.configurationState(for: destination)
        guard configuration == .ready else {
            throw UPicError.message(configuration.uploadIssue)
        }
        await model.entitlements.refresh()
        try Task.checkCancellation()
        guard try await model.store.accountGeneration() == generation else {
            throw UPicError.message(L10n.tr("资料库正在切换，请稍后重试。"))
        }
        guard model.entitlements.canUpload else { throw UPicError.message(L10n.tr("请在 uPic 中开启免费体验或恢复 Pro。")) }
        var urls: [URL] = []
        defer { TemporaryUploadFiles.cleanUp(urls) }
        for file in files {
            try Task.checkCancellation()
            urls.append(try await Self.prepare(file))
        }
        let invocation = UploadInvocation(store: model.store, catalog: model.catalog,
                                          checkpoints: UploadCheckpointStore(privateVault: model.vault))
        let links = try await invocation.upload(files: urls, destination: destination, expectedGeneration: generation)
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

struct UPicShortcuts: AppShortcutsProvider {
    static var appShortcuts: [AppShortcut] {
        // Siri phrases use AppShortcuts.strings and the system application-name
        // token. The short title uses the ordinary main-bundle strings table.
        AppShortcut(intent: UploadToUPic(), phrases: ["使用 \(.applicationName) 上传文件"],
                    shortTitle: "上传文件", systemImageName: "arrow.up.doc")
    }
}
