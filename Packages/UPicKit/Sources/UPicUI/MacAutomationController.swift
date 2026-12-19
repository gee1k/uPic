#if os(macOS)
import AppKit
import Foundation
import Observation
import OSLog
import UPicAutomation
import UPicData
import UPicDomain
import UPicEngine
import UPicLocalization
import UniformTypeIdentifiers

/// Owns the macOS host lifecycle for uPic's built-in loopback MCP & CLI server,
/// bridging incoming AI / CLI requests onto `AppModel` and `UPicEngine`.
@MainActor @Observable public final class MacAutomationController {
    public static let shared = MacAutomationController()

    private let logger = Logger(subsystem: "com.svend.uPic.macos", category: "Automation")
    private let store: AutomationStore
    private let folderAccess = AuthorizedFolderAccess()

    private weak var attachedModel: AppModel?
    private var engine: AutomationEngine?
    private var server: LoopbackHTTPServer?
    @ObservationIgnored private(set) var serverTask: Task<Void, Never>?

    public private(set) var configuration: AutomationConfiguration
    public private(set) var bearerToken: String
    public private(set) var authorizedFolders: [AutomationAuthorizedFolder]
    public private(set) var auditEntries: [AutomationAuditEntry]
    public private(set) var isRunning = false
    public private(set) var boundPort: UInt16?
    public private(set) var lastError: String?
    private(set) var folderError: String?
    public private(set) var isRunningSelfTest = false
    public private(set) var selfTestStatus: (message: String, isError: Bool)?

    public var effectivePort: UInt16 {
        boundPort ?? configuration.port
    }

    public init(store: AutomationStore = .liveDefault()) {
        self.store = store
        self.configuration = store.configuration()
        self.bearerToken = store.bearerToken()
        self.authorizedFolders = store.authorizedFolders()
        self.auditEntries = store.auditEntries()
    }

    public func attach(model: AppModel) {
        if attachedModel === model, server != nil {
            if configuration.enabled && !isRunning && serverTask == nil {
                scheduleServerUpdate(start: true)
            }
            return
        }
        attachedModel = model
        let backend = LiveAppModelAutomationBackend(model: model)
        let newEngine = AutomationEngine(
            store: store,
            backend: backend,
            folderAccess: folderAccess,
            onAuditUpdated: { [weak self] in
                Task { @MainActor [weak self] in
                    self?.reloadAuditLog()
                }
            }
        )
        let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "2.1.0"
        self.engine = newEngine
        let previous = server
        server = LoopbackHTTPServer(engine: newEngine, serverVersion: version)
        scheduleServerUpdate(start: configuration.enabled, replacing: previous)
    }

    public func stopForTermination() {
        scheduleServerUpdate(start: false)
    }

    public func setEnabled(_ enabled: Bool) {
        var updated = configuration
        updated.enabled = enabled
        saveConfiguration(updated)
        scheduleServerUpdate(start: enabled)
    }

    public func updatePort(_ port: UInt16) {
        guard port >= 1024 else {
            lastError = L10n.tr("端口号需在 1024 到 65535 之间。")
            return
        }
        var updated = configuration
        updated.port = port
        saveConfiguration(updated)
        if updated.enabled { scheduleServerUpdate(start: true) }
    }

    public func updatePermissions(_ mutate: (inout AutomationPermissions) -> Void) {
        var updated = configuration
        mutate(&updated.permissions)
        if !updated.permissions.allowHistoryDeletion {
            updated.permissions.allowRemoteDeletion = false
        }
        saveConfiguration(updated)
    }

    public func rotateToken() {
        do {
            let rotated = try store.rotateBearerToken()
            bearerToken = rotated
            if isRunning, let boundPort {
                store.publishLiveConnection(port: boundPort, token: rotated)
            }
            lastError = nil
        } catch {
            lastError = error.localizedDescription
        }
    }

    public func addAuthorizedFolder(url: URL) {
        do {
            let record = try folderAccess.makeFolderRecord(for: url)
            authorizedFolders = try store.addAuthorizedFolder(record)
            folderError = nil
        } catch {
            folderError = error.localizedDescription
        }
    }

    public func removeAuthorizedFolder(id: UUID) {
        do {
            authorizedFolders = try store.removeAuthorizedFolder(id: id)
            folderError = nil
        } catch {
            folderError = error.localizedDescription
        }
    }

    public func clearAuditLog() {
        store.clearAuditEntries()
        auditEntries = []
    }

    public func reloadAuditLog() {
        auditEntries = store.auditEntries()
    }

    public func startServerIfEnabled() async {
        guard configuration.enabled, !Task.isCancelled else { return }
        await scheduleServerUpdate(start: true).value
    }

    public func stopServer() async {
        await scheduleServerUpdate(start: false).value
    }

    /// Queue transitions at the point of user intent. A superseded start must finish
    /// before another task touches the listener, and may never publish its port.
    @discardableResult
    private func scheduleServerUpdate(start: Bool, replacing oldServer: LoopbackHTTPServer? = nil) -> Task<Void, Never> {
        let previous = serverTask
        previous?.cancel()
        store.clearLiveConnection(port: effectivePort)
        isRunning = false
        boundPort = nil
        let task = Task { [weak self, server] in
            await previous?.value
            await oldServer?.stop()
            guard !Task.isCancelled else { return }
            defer { if !Task.isCancelled { self?.serverTask = nil } }
            guard let self, let server, start, configuration.enabled else {
                await server?.stop()
                return
            }
            await self.startServerIfEnabled(server)
        }
        serverTask = task
        return task
    }

    private func startServerIfEnabled(_ server: LoopbackHTTPServer) async {
        let preferred = configuration.port
        do {
            let port: UInt16
            do {
                port = try await server.start(port: preferred)
            } catch {
                guard !(error is CancellationError), !Task.isCancelled, configuration.enabled else { return }
                port = try await server.start(port: 0)
            }
            guard !Task.isCancelled, configuration.enabled else { return }
            if preferred != port {
                var updated = configuration
                updated.port = port
                saveConfiguration(updated)
                if preferred != 0, lastError == nil {
                    lastError = L10n.tr("端口 \(preferred) 不可用，本地服务已改用端口 \(port)。")
                }
            }
            boundPort = port
            isRunning = true
            store.publishLiveConnection(port: port, token: bearerToken)
            logger.info("Local MCP & CLI loopback server listening on 127.0.0.1:\(port, privacy: .public)")
        } catch {
            guard !(error is CancellationError), !Task.isCancelled, configuration.enabled else { return }
            lastError = L10n.tr("无法启动本地服务：\(error.localizedDescription)")
            logger.error("Failed to start local MCP server: \(error.localizedDescription, privacy: .public)")
        }
    }

    /// Runs an end-to-end loopback MCP handshake (`initialize` + `get_status`)
    /// against `127.0.0.1:<port>/mcp` to verify the live server.
    public func runSelfTest() async {
        guard isRunning, let port = boundPort else {
            selfTestStatus = (L10n.tr("请先开启本地服务。"), true)
            return
        }
        guard !isRunningSelfTest else { return }
        isRunningSelfTest = true
        selfTestStatus = nil
        defer { isRunningSelfTest = false }

        do {
            let endpoint = URL(string: "http://127.0.0.1:\(port)/mcp")!
            var request = URLRequest(url: endpoint)
            request.httpMethod = "POST"
            request.timeoutInterval = 8
            request.setValue("Bearer \(bearerToken)", forHTTPHeaderField: "Authorization")
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
            request.setValue("uPic-SelfTest", forHTTPHeaderField: "X-UPic-Client")
            request.httpBody = Data("""
            {"jsonrpc":"2.0","id":1,"method":"tools/call","params":{"name":"get_status","arguments":{}}}
            """.utf8)

            let (data, response) = try await URLSession.shared.data(for: request)
            guard let http = response as? HTTPURLResponse, http.statusCode == 200 else {
                let code = (response as? HTTPURLResponse)?.statusCode ?? 0
                selfTestStatus = (L10n.tr("本地服务返回异常状态码（\(code)）。"), true)
                return
            }
            let decoded = try JSONDecoder().decode(JSONValue.self, from: data)
            let target = decoded.objectValue?["result"]?
                .objectValue?["structuredContent"]?
                .objectValue?["defaultDestinationName"]?.stringValue
            if let target, !target.isEmpty {
                selfTestStatus = (L10n.tr("连接正常（127.0.0.1:\(port) · 默认目标：\(target)）。"), false)
            } else {
                selfTestStatus = (L10n.tr("连接正常（127.0.0.1:\(port)）。"), false)
            }
        } catch {
            selfTestStatus = (L10n.tr("连接测试失败：\(error.localizedDescription)"), true)
        }
    }

    private func saveConfiguration(_ updated: AutomationConfiguration) {
        configuration = updated
        do {
            try store.saveConfiguration(updated)
            lastError = nil
        } catch {
            lastError = error.localizedDescription
        }
    }
}

// MARK: - Live AppModel Backend

private final class LiveAppModelAutomationBackend: AutomationBackend, @unchecked Sendable {
    private weak var model: AppModel?

    init(model: AppModel) {
        self.model = model
    }

    private func requireModel() async throws -> AppModel {
        guard let model else {
            throw AutomationError(.libraryUnavailable, L10n.tr("uPic 资料库暂不可用，请稍后重试。"))
        }
        return model
    }

    @MainActor
    private func prepareLibrary(_ model: AppModel) async throws -> UUID {
        await model.prepareAutomaticSync()
        guard let generation = model.snapshotGeneration else {
            throw AutomationError(.libraryUnavailable, L10n.tr("uPic 资料库尚未就绪，请稍后重试。"))
        }
        return generation
    }

    @MainActor
    private func resolveDestination(hint: String?, in model: AppModel) throws -> Destination {
        if let rawHint = hint?.trimmingCharacters(in: .whitespacesAndNewlines), !rawHint.isEmpty {
            if let targetID = UUID(uuidString: rawHint) {
                return try DestinationSelection.resolve(
                    targetID: targetID,
                    name: nil,
                    defaultID: model.snapshot.preferences.defaultDestinationID,
                    destinations: model.destinations
                )
            }
            return try DestinationSelection.resolve(
                targetID: nil,
                name: rawHint,
                defaultID: model.snapshot.preferences.defaultDestinationID,
                destinations: model.destinations
            )
        }
        return try DestinationSelection.resolve(
            targetID: nil,
            name: nil,
            defaultID: model.snapshot.preferences.defaultDestinationID,
            destinations: model.destinations
        )
    }

    @MainActor
    private func verifyReadyForUpload(destination: Destination, model: AppModel, generation: UUID) async throws {
        let state = model.configurationState(for: destination)
        guard state == .ready else {
            throw AutomationError(.destinationNotReady, state.uploadIssue)
        }
        await model.entitlements.refreshIfNeeded()
        guard try await model.store.accountGeneration() == generation else {
            throw AutomationError(.libraryUnavailable, L10n.tr("资料库正在切换，请稍后重试。"))
        }
        guard model.entitlements.canUpload else {
            throw AutomationError(.proRequired, L10n.tr("请在 uPic 中开启免费体验或解锁 Pro 后再通过 AI 或 CLI 上传。"))
        }
    }

    func statusSnapshot() async throws -> AutomationBackendStatus {
        let model = try await requireModel()
        return await statusSnapshotOnMain(model: model)
    }

    @MainActor
    private func statusSnapshotOnMain(model: AppModel) async -> AutomationBackendStatus {
        await model.prepareAutomaticSync()
        let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "2.1.0"
        let snapshot = model.snapshot
        let defaultDest = snapshot.preferences.defaultDestinationID.flatMap { id in
            snapshot.destinations.first { $0.id == id }
        }
        return AutomationBackendStatus(
            appVersion: version,
            canUpload: model.entitlements.canUpload,
            isPro: model.entitlements.isPro,
            remainingTrialDays: model.entitlements.remainingDays,
            entitlementStatus: model.entitlements.status,
            defaultDestinationID: defaultDest?.id.uuidString.lowercased(),
            defaultDestinationName: defaultDest?.name,
            defaultLinkFormat: snapshot.preferences.outputFormat.rawValue,
            encodeURLPath: snapshot.preferences.encodeURLPath,
            destinationCount: snapshot.destinations.count,
            historyCount: snapshot.records.filter { $0.deletedAt == nil }.count
        )
    }

    func listDestinations() async throws -> [AutomationDestinationSummary] {
        let model = try await requireModel()
        return try await listDestinationsOnMain(model: model)
    }

    @MainActor
    private func listDestinationsOnMain(model: AppModel) async throws -> [AutomationDestinationSummary] {
        _ = try await prepareLibrary(model)
        let snapshot = model.snapshot
        let pluginsByID = Dictionary(grouping: model.plugins, by: \.manifest.id).compactMapValues(\.first)
        let defaultID = snapshot.preferences.defaultDestinationID
        return DestinationSelection.suggested(defaultID: defaultID, destinations: snapshot.destinations).map { destination in
            let plugin = pluginsByID[destination.pluginID]
            let state = model.configurationState(for: destination)
            let serviceName = storageServiceDisplayName(for: destination, plugin: plugin)
            let processingSummary = Self.describeImageOptions(destination.imageOptions)
            return AutomationDestinationSummary(
                id: destination.id.uuidString.lowercased(),
                name: destination.name,
                serviceName: serviceName,
                pluginID: destination.pluginID,
                isDefault: destination.id == defaultID,
                isReady: state == .ready,
                readinessIssue: state == .ready ? nil : state.uploadIssue,
                supportsRemoteDelete: plugin?.manifest.supportsRemoteDelete ?? false,
                supportsCustomNaming: (plugin?.manifest.effectiveFileSaveCapability ?? .serverAssigned) != .serverAssigned,
                urlSuffix: destination.urlSuffix,
                imageProcessingSummary: processingSummary
            )
        }
    }

    func searchHistory(
        query: String?,
        destinationHint: String?,
        fileType: AutomationHistoryFileType,
        order: AutomationHistoryOrder,
        limit: Int,
        offset: Int
    ) async throws -> AutomationHistorySearchResult {
        let model = try await requireModel()
        return try await searchHistoryOnMain(
            model: model,
            query: query,
            destinationHint: destinationHint,
            fileType: fileType,
            order: order,
            limit: limit,
            offset: offset
        )
    }

    @MainActor
    private func searchHistoryOnMain(
        model: AppModel,
        query: String?,
        destinationHint: String?,
        fileType: AutomationHistoryFileType,
        order: AutomationHistoryOrder,
        limit: Int,
        offset: Int
    ) async throws -> AutomationHistorySearchResult {
        _ = try await prepareLibrary(model)
        var historyQuery = HistoryQuery()
        historyQuery.search = query ?? ""
        historyQuery.fileType = switch fileType {
        case .all: .all
        case .images: .images
        case .videos: .videos
        case .files: .files
        }
        historyQuery.order = switch order {
        case .newest: .newest
        case .oldest: .oldest
        case .filename: .filename
        }
        if let destinationHint, !destinationHint.isEmpty {
            if let uuid = UUID(uuidString: destinationHint) {
                historyQuery.destinationID = uuid
            } else if let match = model.destinations.first(where: { $0.name == destinationHint }) {
                historyQuery.destinationID = match.id
            } else if let historical = HistoryQuery.targets(in: model.records).first(where: { $0.name == destinationHint }) {
                historyQuery.destinationID = historical.id
            } else {
                return AutomationHistorySearchResult(total: 0, offset: offset, limit: limit, records: [])
            }
        }

        let allMatches = historyQuery.apply(to: model.records)
        let page = Array(allMatches.dropFirst(offset).prefix(limit))
        let pluginsByID = Dictionary(grouping: model.plugins, by: \.manifest.id).compactMapValues(\.first)
        let summaries = page.map { record in
            let pluginSupportsDelete = pluginsByID[record.pluginID]?.manifest.supportsRemoteDelete ?? false
            let hasRemoteIdentity = (record.remoteKey?.isEmpty == false) || (record.remoteID?.isEmpty == false)
            return AutomationHistoryRecordSummary(
                id: record.id.uuidString.lowercased(),
                filename: record.filename,
                url: record.url,
                formattedLink: model.output(for: record),
                mimeType: record.mimeType,
                byteCount: record.byteCount,
                originalByteCount: record.originalByteCount,
                uploadedByteCount: record.uploadedByteCount,
                destinationID: record.destinationID.uuidString.lowercased(),
                destinationName: record.destinationName,
                pluginID: record.pluginID,
                canDeleteRemote: pluginSupportsDelete && hasRemoteIdentity,
                createdAt: record.createdAt
            )
        }
        return AutomationHistorySearchResult(total: allMatches.count, offset: offset, limit: limit, records: summaries)
    }

    func formatLinks(
        urls: [String],
        filenames: [String],
        recordIDs: [UUID],
        format: AutomationLinkFormatOption,
        customTemplate: String?,
        destinationHint: String?
    ) async throws -> AutomationFormatResult {
        let model = try await requireModel()
        return try await formatLinksOnMain(
            model: model,
            urls: urls,
            filenames: filenames,
            recordIDs: recordIDs,
            format: format,
            customTemplate: customTemplate,
            destinationHint: destinationHint
        )
    }

    @MainActor
    private func formatLinksOnMain(
        model: AppModel,
        urls: [String],
        filenames: [String],
        recordIDs: [UUID],
        format: AutomationLinkFormatOption,
        customTemplate: String?,
        destinationHint: String?
    ) async throws -> AutomationFormatResult {
        _ = try await prepareLibrary(model)
        let prefs = model.snapshot.preferences
        let resolvedFormat = format.resolve(preferences: prefs)
        let template = customTemplate?.isEmpty == false ? customTemplate! : prefs.outputTemplate

        let explicitDestination: Destination? = try destinationHint.flatMap { hint in
            guard !hint.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
            return try resolveDestination(hint: hint, in: model)
        }
        let suffixByDestID = Dictionary(uniqueKeysWithValues: model.destinations.map { ($0.id, $0.urlSuffix) })

        var items: [AutomationFormatItem] = []
        for (index, rawURL) in urls.enumerated() {
            let filename = index < filenames.count && !filenames[index].isEmpty
                ? filenames[index]
                : (URL(string: rawURL)?.lastPathComponent ?? "file")
            let formatted = resolvedFormat.render(
                url: rawURL,
                filename: filename,
                template: template,
                encodeURLPath: prefs.encodeURLPath,
                urlSuffix: explicitDestination?.urlSuffix ?? ""
            )
            items.append(AutomationFormatItem(url: rawURL, filename: filename, formatted: formatted))
        }

        let recordsByID = Dictionary(uniqueKeysWithValues: model.records.filter { $0.deletedAt == nil }.map { ($0.id, $0) })
        for recordID in recordIDs {
            guard let record = recordsByID[recordID] else {
                throw AutomationError(.notFound, L10n.tr("找不到历史记录：\(recordID.uuidString.lowercased())"))
            }
            let suffix = explicitDestination?.urlSuffix ?? suffixByDestID[record.destinationID] ?? ""
            let formatted = resolvedFormat.render(
                url: record.url,
                filename: record.filename,
                template: template,
                encodeURLPath: prefs.encodeURLPath,
                urlSuffix: suffix
            )
            items.append(AutomationFormatItem(
                url: record.url,
                filename: record.filename,
                formatted: formatted,
                recordID: record.id.uuidString.lowercased()
            ))
        }
        return AutomationFormatResult(linkFormat: resolvedFormat.rawValue, items: items)
    }

    @MainActor
    private func prepareUploadContext(
        model: AppModel,
        destinationHint: String?
    ) async throws -> (Destination, UUID, AppPreferences, UploadInvocation) {
        let generation = try await prepareLibrary(model)
        let destination = try resolveDestination(hint: destinationHint, in: model)
        try await verifyReadyForUpload(destination: destination, model: model, generation: generation)
        let invocation = UploadInvocation(
            store: model.store,
            catalog: model.catalog,
            checkpoints: UploadCheckpointStore(privateVault: model.vault)
        )
        return (destination, generation, model.snapshot.preferences, invocation)
    }

    func uploadStagedFiles(
        _ inputs: [AutomationStagedInput],
        destinationHint: String?,
        format: AutomationLinkFormatOption,
        customTemplate: String?,
        copyToClipboard: Bool
    ) async throws -> AutomationUploadBatchResult {
        let model = try await requireModel()
        let (destination, generation, preferences, invocation) = try await prepareUploadContext(
            model: model,
            destinationHint: destinationHint
        )

        let outcomes = try await invocation.uploadBatch(
            files: inputs.map(\.localURL),
            destination: destination,
            expectedGeneration: generation
        )

        await model.refresh()

        let resolvedFormat = format.resolve(preferences: preferences)
        let template = customTemplate?.isEmpty == false ? customTemplate! : preferences.outputTemplate
        let latestRecords = await MainActor.run { model.records.filter { $0.deletedAt == nil } }

        var items: [AutomationUploadItemResult] = []
        items.reserveCapacity(outcomes.count)
        for (input, outcome) in zip(inputs, outcomes) {
            if outcome.succeeded, let rawURL = outcome.url {
                let formatted = resolvedFormat.render(
                    url: rawURL,
                    filename: outcome.uploadFilename,
                    template: template,
                    encodeURLPath: preferences.encodeURLPath,
                    urlSuffix: destination.urlSuffix
                )
                let matchedRecord = latestRecords.first {
                    $0.url == rawURL && $0.destinationID == destination.id
                }
                items.append(
                    AutomationUploadItemResult(
                        input: input.displayPath,
                        filename: input.filename,
                        status: "succeeded",
                        recordID: matchedRecord?.id.uuidString.lowercased(),
                        url: rawURL,
                        formattedLink: formatted,
                        mimeType: matchedRecord?.mimeType,
                        originalByteCount: outcome.originalByteCount,
                        uploadedByteCount: outcome.uploadedByteCount,
                        destinationID: destination.id.uuidString.lowercased(),
                        destinationName: destination.name
                    )
                )
            } else {
                items.append(
                    AutomationUploadItemResult(
                        input: input.displayPath,
                        filename: input.filename,
                        status: "failed",
                        originalByteCount: outcome.originalByteCount,
                        uploadedByteCount: outcome.uploadedByteCount,
                        destinationID: destination.id.uuidString.lowercased(),
                        destinationName: destination.name,
                        errorCode: AutomationErrorCode.uploadFailed.rawValue,
                        errorMessage: outcome.errorMessage ?? L10n.tr("上传未完成，请在 uPic 中检查任务状态。")
                    )
                )
            }
        }

        var didCopy = false
        if copyToClipboard {
            let links = items.compactMap(\.formattedLink).filter { !$0.isEmpty }
            if !links.isEmpty {
                didCopy = await MainActor.run { model.copy(links.joined(separator: "\n")) }
            }
        }

        return AutomationUploadBatchResult(
            destinationID: destination.id.uuidString.lowercased(),
            destinationName: destination.name,
            linkFormat: resolvedFormat.rawValue,
            copiedToClipboard: didCopy,
            items: items
        )
    }

    func uploadRemoteURLs(
        _ urls: [URL],
        destinationHint: String?,
        format: AutomationLinkFormatOption,
        customTemplate: String?,
        copyToClipboard: Bool
    ) async throws -> AutomationUploadBatchResult {
        let model = try await requireModel()
        let (destination, _, preferences, _) = try await prepareUploadContext(
            model: model,
            destinationHint: destinationHint
        )

        let stagingRoot = try TemporaryUploadFiles.makeStagingDirectory()
        defer { try? FileManager.default.removeItem(at: stagingRoot) }

        struct DownloadSlot {
            let sourceURL: URL
            let input: AutomationStagedInput?
            let errorMessage: String?
        }

        var slots: [DownloadSlot] = []
        for (index, url) in urls.enumerated() {
            let itemDir = stagingRoot.appendingPathComponent("item-\(index)", isDirectory: true)
            do {
                try FileManager.default.createDirectory(at: itemDir, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
                let downloaded = try await RemoteURLDownloader.download(from: url, into: itemDir)
                slots.append(DownloadSlot(
                    sourceURL: url,
                    input: AutomationStagedInput(displayPath: url.absoluteString, filename: downloaded.lastPathComponent, localURL: downloaded),
                    errorMessage: nil
                ))
            } catch {
                slots.append(DownloadSlot(sourceURL: url, input: nil, errorMessage: error.localizedDescription))
            }
        }

        let validInputs = slots.compactMap(\.input)
        let uploadedItems: [AutomationUploadItemResult]
        if validInputs.isEmpty {
            uploadedItems = []
        } else {
            let batch = try await uploadStagedFiles(
                validInputs,
                destinationHint: destination.id.uuidString,
                format: format,
                customTemplate: customTemplate,
                copyToClipboard: false
            )
            uploadedItems = batch.items
        }

        var iterator = uploadedItems.makeIterator()
        var merged: [AutomationUploadItemResult] = []
        for slot in slots {
            if slot.input != nil, let item = iterator.next() {
                merged.append(item)
            } else {
                merged.append(
                    AutomationUploadItemResult(
                        input: slot.sourceURL.absoluteString,
                        filename: slot.sourceURL.lastPathComponent.isEmpty ? "remote" : slot.sourceURL.lastPathComponent,
                        status: "failed",
                        destinationID: destination.id.uuidString.lowercased(),
                        destinationName: destination.name,
                        errorCode: AutomationErrorCode.uploadFailed.rawValue,
                        errorMessage: slot.errorMessage ?? L10n.tr("下载网络文件失败。")
                    )
                )
            }
        }

        var didCopy = false
        if copyToClipboard {
            let links = merged.compactMap(\.formattedLink).filter { !$0.isEmpty }
            if !links.isEmpty {
                didCopy = await MainActor.run { model.copy(links.joined(separator: "\n")) }
            }
        }

        let resolvedFormat = format.resolve(preferences: preferences)
        return AutomationUploadBatchResult(
            destinationID: destination.id.uuidString.lowercased(),
            destinationName: destination.name,
            linkFormat: resolvedFormat.rawValue,
            copiedToClipboard: didCopy,
            items: merged
        )
    }

    func uploadClipboard(
        destinationHint: String?,
        format: AutomationLinkFormatOption,
        customTemplate: String?,
        copyToClipboard: Bool
    ) async throws -> AutomationUploadBatchResult {
        let stagedFiles = try await readMacClipboardStagedInputs()
        defer { TemporaryUploadFiles.cleanUp(stagedFiles.map(\.localURL)) }
        return try await uploadStagedFiles(
            stagedFiles,
            destinationHint: destinationHint,
            format: format,
            customTemplate: customTemplate,
            copyToClipboard: copyToClipboard
        )
    }

    func setDefaultDestination(
        destinationHint: String?,
        defaultLinkFormat: AutomationLinkFormatOption?
    ) async throws -> AutomationSetDefaultResult {
        let model = try await requireModel()
        return try await setDefaultDestinationOnMain(
            model: model,
            destinationHint: destinationHint,
            defaultLinkFormat: defaultLinkFormat
        )
    }

    @MainActor
    private func setDefaultDestinationOnMain(
        model: AppModel,
        destinationHint: String?,
        defaultLinkFormat: AutomationLinkFormatOption?
    ) async throws -> AutomationSetDefaultResult {
        let generation = try await prepareLibrary(model)
        var changes: [PreferenceChange] = []
        if let destinationHint, !destinationHint.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            let target = try resolveDestination(hint: destinationHint, in: model)
            changes.append(.defaultDestinationID(target.id))
        }
        if let defaultLinkFormat, defaultLinkFormat != .appDefault {
            let resolved = defaultLinkFormat.resolve(preferences: model.snapshot.preferences)
            changes.append(.outputFormat(resolved))
        }
        guard !changes.isEmpty else {
            throw AutomationError(.invalidArgument, L10n.tr("没有可应用的默认配置更改。"))
        }
        try await model.store.updatePreferences(changes: changes, expectedGeneration: generation)
        await model.refresh()
        let updatedPrefs = model.snapshot.preferences
        let currentDest = updatedPrefs.defaultDestinationID.flatMap { id in
            model.destinations.first { $0.id == id }
        }
        return AutomationSetDefaultResult(
            defaultDestinationID: currentDest?.id.uuidString.lowercased(),
            defaultDestinationName: currentDest?.name,
            defaultLinkFormat: updatedPrefs.outputFormat.rawValue
        )
    }

    func reuploadRecord(
        recordID: UUID,
        destinationHint: String,
        format: AutomationLinkFormatOption,
        customTemplate: String?,
        copyToClipboard: Bool
    ) async throws -> AutomationUploadItemResult {
        let model = try await requireModel()
        let (record, destination) = try await prepareReuploadContext(
            model: model,
            recordID: recordID,
            destinationHint: destinationHint
        )

        guard let remoteURL = URL(string: record.url),
              let scheme = remoteURL.scheme?.lowercased(),
              scheme == "http" || scheme == "https" else {
            throw AutomationError(.invalidArgument, L10n.tr("此历史记录的链接无法重新下载。"))
        }

        let stagingRoot = try TemporaryUploadFiles.makeStagingDirectory()
        defer { try? FileManager.default.removeItem(at: stagingRoot) }
        let downloaded = try await RemoteURLDownloader.download(from: remoteURL, into: stagingRoot)
        let renamed = await MainActor.run { AppModel.applyPreferredFilename(record.filename, to: downloaded) }

        let batch = try await uploadStagedFiles(
            [AutomationStagedInput(displayPath: record.id.uuidString.lowercased(), filename: renamed.lastPathComponent, localURL: renamed)],
            destinationHint: destination.id.uuidString,
            format: format,
            customTemplate: customTemplate,
            copyToClipboard: copyToClipboard
        )
        guard let first = batch.items.first else {
            throw AutomationError(.uploadFailed, L10n.tr("跨目标转存未返回结果。"))
        }
        return first
    }

    @MainActor
    private func prepareReuploadContext(
        model: AppModel,
        recordID: UUID,
        destinationHint: String
    ) async throws -> (UploadRecord, Destination) {
        let generation = try await prepareLibrary(model)
        guard let record = model.records.first(where: { $0.id == recordID && $0.deletedAt == nil }) else {
            throw AutomationError(.notFound, L10n.tr("找不到历史记录：\(recordID.uuidString.lowercased())"))
        }
        let destination = try resolveDestination(hint: destinationHint, in: model)
        try await verifyReadyForUpload(destination: destination, model: model, generation: generation)
        return (record, destination)
    }

    func deleteHistoryRecord(
        recordID: UUID,
        alsoDeleteRemote: Bool,
        requireUserConfirmation: Bool
    ) async throws -> AutomationDeleteResult {
        let model = try await requireModel()
        return try await deleteHistoryRecordOnMain(
            model: model,
            recordID: recordID,
            alsoDeleteRemote: alsoDeleteRemote,
            requireUserConfirmation: requireUserConfirmation
        )
    }

    @MainActor
    private func deleteHistoryRecordOnMain(
        model: AppModel,
        recordID: UUID,
        alsoDeleteRemote: Bool,
        requireUserConfirmation: Bool
    ) async throws -> AutomationDeleteResult {
        let generation = try await prepareLibrary(model)
        guard let record = model.records.first(where: { $0.id == recordID && $0.deletedAt == nil }) else {
            throw AutomationError(.notFound, L10n.tr("找不到历史记录：\(recordID.uuidString.lowercased())"))
        }
        if alsoDeleteRemote {
            let supported = await model.canDeleteRemoteObject(for: record, expectedGeneration: generation)
            guard supported else {
                throw AutomationError(.invalidArgument, L10n.tr("此上传记录对应的存储服务不支持删除远端文件。"))
            }
            if requireUserConfirmation {
                let approved = Self.confirmRemoteDeletionWithAlert(record: record)
                guard approved else {
                    throw AutomationError(.remoteDeleteCancelled, L10n.tr("用户已取消删除远端文件操作。"))
                }
            }
            try await model.uploader.deleteRemoteObject(for: record, expectedGeneration: generation)
        }
        try await model.store.deleteRecord(id: record.id, expectedGeneration: generation)
        await model.refresh()
        return AutomationDeleteResult(
            recordID: record.id.uuidString.lowercased(),
            deletedLocalRecord: true,
            deletedRemoteObject: alsoDeleteRemote
        )
    }

    // MARK: - Helpers

    @MainActor
    private static func confirmRemoteDeletionWithAlert(record: UploadRecord) -> Bool {
        NSApp.activate(ignoringOtherApps: true)
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = L10n.tr("允许 AI 或命令行删除远端文件？")
        alert.informativeText = L10n.tr("即将从“\(record.destinationName)”删除远端文件“\(record.filename)”以及本地历史记录，此操作不可撤销。")
        alert.addButton(withTitle: L10n.tr("删除远端文件"))
        alert.addButton(withTitle: L10n.tr("取消"))
        return alert.runModal() == .alertFirstButtonReturn
    }

    @MainActor
    private func readMacClipboardStagedInputs() async throws -> [AutomationStagedInput] {
        let shortID = String(UUID().uuidString.prefix(8)).lowercased()
        let pasteboard = NSPasteboard.general

        if let fileURLs = pasteboard.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL],
           !fileURLs.isEmpty {
            var inputs: [AutomationStagedInput] = []
            do {
                for source in fileURLs {
                    if let reason = SensitivePathGuard.blockedReason(for: source.path) {
                        throw AutomationError(.sensitivePathBlocked, reason)
                    }
                    let staged = try await TemporaryUploadFiles.copy(source, filename: source.lastPathComponent)
                    inputs.append(AutomationStagedInput(displayPath: source.path, filename: source.lastPathComponent, localURL: staged))
                }
                return inputs
            } catch {
                TemporaryUploadFiles.cleanUp(inputs.map(\.localURL))
                throw error
            }
        }

        if let imagePayload = try await ClipboardImagePayload.readMac(from: pasteboard) {
            let filename = "clipboard-\(shortID).\(imagePayload.fileExtension)"
            let staged = try await TemporaryUploadFiles.write(imagePayload.data, filename: filename)
            return [AutomationStagedInput(displayPath: "clipboard", filename: filename, localURL: staged)]
        }

        if let rawURL = pasteboard.string(forType: .URL) ?? pasteboard.string(forType: .string),
           let candidate = URL(string: rawURL.trimmingCharacters(in: .whitespacesAndNewlines)),
           let scheme = candidate.scheme?.lowercased(),
           (scheme == "http" || scheme == "https"),
           candidate.host?.isEmpty == false {
            let dir = try TemporaryUploadFiles.makeStagingDirectory()
            var staged = false
            defer { if !staged { try? FileManager.default.removeItem(at: dir) } }
            let downloaded = try await RemoteURLDownloader.download(from: candidate, into: dir)
            staged = true
            return [AutomationStagedInput(displayPath: candidate.absoluteString, filename: downloaded.lastPathComponent, localURL: downloaded)]
        }

        if let text = pasteboard.string(forType: .string),
           !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            let filename = "clipboard-\(shortID).txt"
            let staged = try await TemporaryUploadFiles.write(Data(text.utf8), filename: filename)
            return [AutomationStagedInput(displayPath: "clipboard", filename: filename, localURL: staged)]
        }

        throw AutomationError(.invalidArgument, L10n.tr("剪贴板中没有可上传的文件或图片。"))
    }

    private static func describeImageOptions(_ options: ImageOptions) -> String? {
        guard options.isActive else { return nil }
        var parts: [String] = []
        if options.outputFormat != .original {
            parts.append(options.outputFormat.label)
        } else if options.convertHEICToJPEG {
            parts.append("HEIC→JPEG")
        }
        if let quality = options.jpegQuality {
            parts.append("\(Int((quality * 100).rounded()))%")
        }
        if let maxDim = options.maximumDimension {
            parts.append("≤\(maxDim)px")
        }
        if options.removeLocation {
            parts.append("No-EXIF")
        }
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }
}
#endif
