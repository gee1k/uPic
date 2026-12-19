import UPicLocalization
import Foundation
import CloudKit
import Observation
import UniformTypeIdentifiers
import UPicDomain
import UPicData
import UPicPlugins
import UPicEngine
#if os(macOS)
import AppKit
#else
import UIKit
#endif

public enum ConfigurationState: Sendable, Equatable {
    case ready, missing, invalidFileSaveRule, pluginDisabled, permissionNeeded, pluginMissing
    public var label: String {
        switch self {
        case .ready: L10n.tr("配置已就绪")
        case .missing: L10n.tr("连接信息尚未填写完整")
        case .invalidFileSaveRule: L10n.tr("文件保存规则需要调整")
        case .pluginDisabled: L10n.tr("插件已停用")
        case .permissionNeeded: L10n.tr("插件需要确认权限")
        case .pluginMissing: L10n.tr("尚未安装所需插件")
        }
    }
    public var uploadIssue: String {
        switch self {
        case .invalidFileSaveRule: L10n.tr("请先在上传目标中调整文件保存规则。")
        case .missing: L10n.tr("请先补全上传目标的连接信息。")
        default: L10n.tr("请先在插件管理中恢复上传目标所需的插件。")
        }
    }
}

/// Maps typed persistence sync phases to localized presentation text so UI
/// screens never reverse-match localized display strings.
enum SyncStatusPresentation {
    static func detailTitle(for phase: LibrarySyncStatus.Phase?) -> String {
        switch phase {
        case nil: L10n.tr("正在准备资料库")
        case .localOnly: L10n.tr("仅保存在此设备")
        case .waitingForAccount: L10n.tr("登录 iCloud 后自动同步")
        case .ready: L10n.tr("本机已保存 · iCloud 自动同步已就绪")
        case .syncing: L10n.tr("本机已保存 · 系统正在同步")
        case .error: L10n.tr("iCloud 暂时不可用")
        }
    }

    static func summaryTitle(for phase: LibrarySyncStatus.Phase?) -> String {
        switch phase {
        case nil: L10n.tr("正在准备")
        case .localOnly: L10n.tr("仅保存在此设备")
        case .waitingForAccount: L10n.tr("尚未登录 iCloud")
        case .ready: L10n.tr("自动同步已开启")
        case .syncing: L10n.tr("正在同步")
        case .error: L10n.tr("iCloud 暂时不可用")
        }
    }

    static func macScopeDescription(for phase: LibrarySyncStatus.Phase?) -> String {
        switch phase {
        case nil: L10n.tr("正在检查 iCloud 与本机资料库。")
        case .localOnly: L10n.tr("当前资料库仅保存在这台 Mac。")
        case .waitingForAccount: L10n.tr("登录 iCloud 后，配置、访问凭据和历史将自动同步。原文件不占用 iCloud 空间。")
        case .ready, .syncing: L10n.tr("配置、访问凭据和历史自动同步。原文件不占用 iCloud 空间。")
        case .error: L10n.tr("请在同步详情中查看当前问题。已有配置和历史会保留在本机。")
        }
    }
}

/// The upload target belongs to the user's selection action, even if account
/// preparation, an external picker, or entitlement checks take time.
public struct UploadSelection: Sendable {
    public let destination: Destination
    public let generation: UUID
}

/// An externally opened `.upicplugin` file queued for PluginsView's install
/// and permission review flow.
public struct ExternalPluginInstallRequest: Equatable, Identifiable, Sendable {
    public let id: UUID
    public let url: URL

    public init(id: UUID = UUID(), url: URL) {
        self.id = id
        self.url = url
    }
}

/// Outcome of routing externally opened local file URLs into plugin installs
/// vs. regular file uploads.
public struct ExternalOpenResult {
    public let pluginInstallRequests: [ExternalPluginInstallRequest]
    public let uploadTask: Task<[UUID], Never>?
}

@MainActor @Observable public final class AppModel {
    public let store: LibraryStore
    public let catalog: PluginCatalog
    public let vault: CredentialVault
    public let uploader: UploadCoordinator
    public let entitlements: Entitlements
    public private(set) var destinations: [Destination] = []
    public private(set) var records: [UploadRecord] = []
    public private(set) var recordsRevision: UInt64 = 0
    @ObservationIgnored public private(set) var recordsByID: [UUID: UploadRecord] = [:]
    @ObservationIgnored public private(set) var recordsByURL: [String: [UploadRecord]] = [:]
    @ObservationIgnored private var destinationURLSuffixByID: [UUID: String] = [:]
    public private(set) var jobs: [UploadJob] = []
    internal private(set) var uploadBatches: [UploadBatch] = []
    public private(set) var preferences: AppPreferences = AppPreferences()
    public var snapshot: LibrarySnapshot {
        LibrarySnapshot(destinations: destinations, records: records, jobs: jobs, preferences: preferences)
    }
    public private(set) var snapshotGeneration: UUID?
    public private(set) var plugins: [PluginPackage] = []
    public private(set) var pendingPlugins: [PluginPackage] = []
    public private(set) var disabledPlugins: [PluginPackage] = []
    public private(set) var installedPluginVersions: [String: [PluginPackage]] = [:]
    public private(set) var untrustedPluginIDs: Set<String> = []
    public private(set) var pluginIssues: [PluginCatalogIssue] = []
    public private(set) var trustedVersionKeys: Set<String> = []
    public private(set) var automaticUpdatesEnabledIDs: Set<String> = []
    public private(set) var updateSources: [String: PluginUpdateSource] = [:]
    public internal(set) var availablePluginUpdates: [String: PluginUpdateOffer] = [:]
    public private(set) var isCheckingPluginUpdates = false
    public private(set) var lastAutomaticPluginUpdateHadFailure = false
    @ObservationIgnored private var activePluginUpdateChecks = 0
    public private(set) var hasLoadedPluginInventory = false
    public private(set) var pluginInventoryError: String?

    /// Returns an un-downloaded update offer for `plugin` when newer than its active
    /// version and not already staged for approval.
    public func availableUpdate(for plugin: PluginPackage) -> PluginUpdateOffer? {
        let id = plugin.manifest.id
        guard let offer = availablePluginUpdates[id],
              offer.version != plugin.manifest.version,
              !disabledPlugins.contains(where: { $0.manifest.id == id }),
              !pendingPlugins.contains(where: { $0.manifest.id == id && $0.manifest.version == offer.version }),
              !(installedPluginVersions[id] ?? []).contains(where: { $0.manifest.version == offer.version }) else {
            return nil
        }
        return offer
    }

    /// Deduplicated count of plugins needing user attention (staged updates/untrusted
    /// versions awaiting approval, or newer versions available while auto-update is off).
    public var pluginUpdateAttentionCount: Int {
        var ids = Set(pendingPlugins.map(\.manifest.id))
        ids.formUnion(untrustedPluginIDs)
        for plugin in plugins where availableUpdate(for: plugin) != nil {
            ids.insert(plugin.manifest.id)
        }
        return ids.count
    }
    public var selectedDestinationID: UUID?
    public var error: String?
    var modalErrorPresenterCount = 0
    public private(set) var syncPhase: LibrarySyncStatus.Phase?
    public var syncStatus: String { SyncStatusPresentation.detailTitle(for: syncPhase) }
    public private(set) var syncMessage: String?
    public private(set) var lastExport: Date?
    public private(set) var lastImport: Date?
    public var showPro = false
    public var showSettings = false
    public var showHistory = false
    public var showPlugins = false
    public var showUploadTasks = false
    public var showHistorySearch = false
    public var showFilePicker = false
    public private(set) var pendingExternalPluginInstalls: [ExternalPluginInstallRequest] = []
    public var pendingExternalPluginInstall: ExternalPluginInstallRequest? { pendingExternalPluginInstalls.first }
    #if os(macOS)
    var isPluginsTabSelected = false
    #endif
    @ObservationIgnored private var visiblePluginsViewIDs: [UUID] = []
    @ObservationIgnored private var modalPluginsViewIDs: Set<UUID> = []
    public private(set) var isPreparingFileSelection = false
    public var isDownloadingRemoteURL: Bool { !remoteDownloads.isEmpty }
    public var isDeletingRemoteObject: Bool { activeRemoteDeletes > 0 }
    private var activeRemoteDeletes = 0
    private var remoteDownloads: [UUID: Task<URL, Error>] = [:]
    private var isPasting = false
    @ObservationIgnored var remoteURLDownloader: @Sendable (URL, URL) async throws -> URL = { url, directory in
        try await RemoteURLDownloader.download(from: url, into: directory)
    }
    private var fileSelection: UploadSelection?
    @ObservationIgnored private var fileSelectionTask: Task<Void, Never>?
    @ObservationIgnored private var filePickerDismissCleanupTask: Task<Void, Never>?
    @ObservationIgnored private var fileSelectionRevision: UUID?
    @ObservationIgnored private var preparationAccessCheck: (@MainActor () async -> Bool)?
    public var uploadNotice: String?
    public var pluginUpdateMessages: [String: String] = [:] {
        didSet {
            // Even A → B → A during a pending check is a newer user-visible
            // decision; comparing only the eventual string would miss it.
            pluginUpdateMessageRevision = UUID()
            for id in Set(oldValue.keys).union(pluginUpdateMessages.keys)
                where oldValue[id] != pluginUpdateMessages[id] {
                automaticPluginUpdateErrors.removeValue(forKey: id)
            }
        }
    }
    @ObservationIgnored private var pluginUpdateMessageRevision = UUID()
    @ObservationIgnored private var automaticPluginUpdateChecks: [String: UUID] = [:]
    @ObservationIgnored private var automaticPluginUpdateErrors: [String: String] = [:]
    public private(set) var lastAdmittedDestination: Destination?
    public var prepareContinuedUpload: (@MainActor ([UUID], UUID) -> Void)?
    public var updateContinuedUpload: (@MainActor ([UploadJob]) -> Void)?
    private struct PendingMonitorEvents {
        var library = false
        var jobs = false
        var account = false
        var syncStatus = false
        var catalog = false
        var foregroundCatchUp = false

        var needsSnapshot: Bool { library || jobs || account || foregroundCatchUp }
        var hasBackgroundEligible: Bool { library || jobs || account }
        var hasAny: Bool { needsSnapshot || syncStatus || catalog }
    }

    @ObservationIgnored private var monitoringTask: Task<Void, Never>?
    @ObservationIgnored private var monitorCoalesceTask: Task<Void, Never>?
    @ObservationIgnored private var monitorCoalesceToken: UUID?
    @ObservationIgnored private var activeMonitorFlushTasks: [UUID: Task<Void, Never>] = [:]
    @ObservationIgnored private var pendingMonitorEvents = PendingMonitorEvents()
    @ObservationIgnored private var accountObservation: (any NSObjectProtocol)?
    @ObservationIgnored private var preparationTask: Task<Void, Never>?
    @ObservationIgnored private var preferenceUpdateTask: Task<Void, Never>?
    @ObservationIgnored private var preferenceUpdateRevision: UUID?
    @ObservationIgnored private var isForegroundActive = true
    @ObservationIgnored private var foregroundWaiters: [UUID: CheckedContinuation<Void, Never>] = [:]
    @ObservationIgnored private var activeRefreshTasks: [UUID: Task<Void, Never>] = [:]
    @ObservationIgnored private var lastCatalogFingerprint: PluginCatalogFingerprint?
    @ObservationIgnored private var lastPluginInventoryRefresh: Date = .distantPast
    @ObservationIgnored private var preparationRequested = false
    @ObservationIgnored private var didPrepareStore = false
    private let usesICloud: Bool
    @ObservationIgnored private var processedAttempts: [UUID: Set<UUID>] = [:]
    @ObservationIgnored var autoCopyHandlerForTesting: ((String) -> Bool)?
    @ObservationIgnored public private(set) var autoCopiedBatchIDs: Set<UUID> = []
    @ObservationIgnored private var clipboardGeneration: UUID?
    @ObservationIgnored internal var monitorCoalesceDelay: Duration = .milliseconds(60)
    @ObservationIgnored internal var monitorEventStreamsForTesting: (@MainActor () async -> (AsyncStream<LibraryChangeKind>, AsyncStream<Void>))?
    @ObservationIgnored internal var shouldRefreshPluginsHookForTesting: (@MainActor () async -> Void)?
    @ObservationIgnored internal private(set) var refreshCountForTesting = 0
    @ObservationIgnored internal private(set) var syncStatusRefreshCountForTesting = 0
    @ObservationIgnored internal private(set) var pluginInventoryRefreshCountForTesting = 0
    @ObservationIgnored internal private(set) var prepareAutomaticSyncExecutionCountForTesting = 0
    internal var copiedBatchIDsForTesting: Set<UUID> { Set(processedAttempts.keys) }
    internal var hasTrackedMonitorCoalesceTaskForTesting: Bool { monitorCoalesceTask != nil }
    internal var activeMonitorFlushCountForTesting: Int { activeMonitorFlushTasks.count }
    public static let groupID = "group.svend.uPic"

    public init(bundle: Bundle = .main, directory: URL? = nil, backgroundIdentifier: String? = nil, allowsCloudSync: Bool = true,
                checkpoints: (any UploadCheckpointing)? = nil, executionScope: UploadExecutionScope = .library,
                entitlementSource: Entitlements.Source = .appStore) throws {
        let root = directory ?? FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: Self.groupID)?
            .appendingPathComponent("Next", isDirectory: true)
            ?? FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
                .appendingPathComponent("uPic-Next", isDirectory: true)
        if let directory {
            vault = CredentialVault(synchronizable: false, service: "com.svend.uPic.next.testing." + directory.lastPathComponent)
        } else { vault = CredentialVault(accessGroup: bundle.object(forInfoDictionaryKey: "UPicKeychainGroup") as? String) }
        usesICloud = directory == nil
        store = try LibraryStore(directory: root, cloudContainerIdentifier: directory == nil ? "iCloud.com.svend.uPic.ios" : nil,
            legacyVault: vault, allowsCloudSync: allowsCloudSync)
        let resources = bundle.resourceURL?.appendingPathComponent("OfficialPlugins", isDirectory: true)
        let bundled = resources.flatMap { try? FileManager.default.contentsOfDirectory(at: $0, includingPropertiesForKeys: nil) } ?? []
        catalog = try PluginCatalog(rootDirectory: root.appendingPathComponent("Plugins"),
            bundledDirectories: bundled.filter { FileManager.default.fileExists(atPath: $0.appendingPathComponent("manifest.json").path) })
        let transfer = try NativeTransfer(directory: root.appendingPathComponent("Receipts"),
            identifier: backgroundIdentifier, sharedContainerIdentifier: directory == nil ? Self.groupID : nil)
        uploader = UploadCoordinator(store: store, catalog: catalog, runtime: QuickJSPluginRuntime(catalog: catalog),
            transfer: transfer, checkpoints: checkpoints ?? UploadCheckpointStore(privateVault: vault), executionScope: executionScope)
        #if os(macOS)
        entitlements = Entitlements(vault: vault, productID: "com.svend.uPic.macos.pro",
            trialProductID: "com.svend.uPic.macos.trial7", source: bundle.object(forInfoDictionaryKey: "NSExtension") == nil ? entitlementSource : .sharedSnapshot)
        #else
        entitlements = Entitlements(vault: vault, productID: "com.svend.uPic.ios.pro",
            trialProductID: "com.svend.uPic.ios.trial7", source: bundle.object(forInfoDictionaryKey: "NSExtension") == nil ? entitlementSource : .sharedSnapshot)
        #endif
    }

    /// Isolated admission dependency for deterministic tests. Actual upload
    /// admission still uses Entitlements; this controls picker preparation only.
    convenience init(directory: URL, preparationAccessCheck: @escaping @MainActor () async -> Bool) throws {
        try self.init(directory: directory)
        self.preparationAccessCheck = preparationAccessCheck
    }

    public var selectedDestination: Destination? { destinations.first { $0.id == selectedDestinationID } }

    /// Resolves an existing history `UploadRecord` matching `job` in O(1) using
    /// the same precedence as `UploadJobRecordResolver.existingRecord(for:in:)`.
    public func existingRecord(for job: UploadJob) -> UploadRecord? {
        _ = recordsRevision
        if let exact = recordsByID[job.id] {
            return exact
        }
        guard let url = job.resultURL, let candidates = recordsByURL[url], !candidates.isEmpty else {
            return nil
        }
        return candidates.first(where: { $0.destinationID == job.destination.id }) ?? candidates.first
    }

    private func rebuildRecordIndexes(from latestRecords: [UploadRecord]) {
        var byID: [UUID: UploadRecord] = [:]
        byID.reserveCapacity(latestRecords.count)
        var byURL: [String: [UploadRecord]] = [:]
        byURL.reserveCapacity(latestRecords.count)
        for record in latestRecords {
            if byID[record.id] == nil {
                byID[record.id] = record
            }
            byURL[record.url, default: []].append(record)
        }
        recordsByID = byID
        recordsByURL = byURL
    }

    private func rebuildDestinationSuffixIndex(from latestDestinations: [Destination]) {
        var suffixes: [UUID: String] = [:]
        suffixes.reserveCapacity(latestDestinations.count)
        for destination in latestDestinations where suffixes[destination.id] == nil {
            suffixes[destination.id] = destination.urlSuffix
        }
        destinationURLSuffixByID = suffixes
    }
    public var canUploadToSelectedDestination: Bool {
        guard snapshotGeneration != nil, let selectedDestination else { return false }
        return configurationState(for: selectedDestination) == .ready
    }
    public func configurationState(for destination: Destination) -> ConfigurationState {
        if untrustedPluginIDs.contains(destination.pluginID) { return .permissionNeeded }
        guard let plugin = plugins.first(where: { $0.manifest.id == destination.pluginID }) else {
            if disabledPlugins.contains(where: { $0.manifest.id == destination.pluginID }) { return .pluginDisabled }
            if pendingPlugins.contains(where: { $0.manifest.id == destination.pluginID }) { return .permissionNeeded }
            return .pluginMissing
        }
        for field in plugin.manifest.fields where DestinationFieldPolicy.isFieldRequired(field, pluginID: destination.pluginID,
                                                                                         configuration: destination.configuration) {
            let value = destination.configuration[field.id] ?? field.defaultValue ?? ""
            if value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { return .missing }
        }
        do { try destination.fileSaveOptions.validate(capability: plugin.manifest.effectiveFileSaveCapability) }
        catch { return .invalidFileSaveRule }
        return .ready
    }
    public func start() async {
        #if DEBUG
        // The opt-in live CloudKit verification controls store preparation explicitly and must
        // not resume the user's upload queue or query StoreKit as a test-host side effect.
        if ProcessInfo.processInfo.environment["UPIC_LIVE_ICLOUD_TEST"] == "1" { return }
        #endif
        guard monitoringTask == nil else { return }
        entitlements.startObservingTransactions()
        if usesICloud {
            accountObservation = NotificationCenter.default.addObserver(forName: .CKAccountChanged, object: nil, queue: .main) { [weak self] _ in
                Task { @MainActor in await self?.accountDidChange() }
            }
        }
        // The main App's queue, clipboard and sync keep working when its last
        // window closes. Share extensions stop this task on view dismissal.
        monitoringTask = Task { [weak self] in await self?.monitorChanges() }
    }
    public func stopMonitoring() {
        monitoringTask?.cancel(); monitoringTask = nil
        cancelPendingMonitorFlushes()
        pendingMonitorEvents = PendingMonitorEvents()
        resumeForegroundWaiters()
        entitlements.cancelTransactionObservation()
        if let accountObservation { NotificationCenter.default.removeObserver(accountObservation) }
        accountObservation = nil
    }

    private func cancelPendingMonitorFlushes() {
        monitorCoalesceTask?.cancel()
        monitorCoalesceTask = nil
        monitorCoalesceToken = nil
        for task in activeMonitorFlushTasks.values {
            task.cancel()
        }
    }

    /// iOS pauses event refreshes while inactive/backgrounded so App Group file
    /// locks (`NativePersistence` / `PluginCatalog`) are never acquired mid-suspension
    /// (`RUNNINGBOARD 0xdead10cc`). macOS and extensions stay active by default.
    public func setForegroundActive(_ active: Bool) {
        guard isForegroundActive != active else { return }
        isForegroundActive = active
        if active {
            resumeForegroundWaiters()
            if monitoringTask != nil && didPrepareStore {
                enqueueMonitorEvent(foregroundCatchUp: true)
            }
        } else if !hasActiveJobs {
            cancelPendingMonitorFlushes()
        }
    }

    /// Waits for any in-flight `prepareAutomaticSync()`, monitor flushes, or
    /// `refresh()` calls to finish and release their file locks before iOS
    /// completes a background transition assertion.
    public func drainActiveRefresh() async {
        while !Task.isCancelled {
            let prep = preparationTask
            let flushes = Array(activeMonitorFlushTasks.values)
            let pending = Array(activeRefreshTasks.values)
            if prep == nil && flushes.isEmpty && pending.isEmpty { break }
            if let prep { await prep.value }
            for task in flushes {
                await task.value
            }
            for task in pending {
                await task.value
            }
        }
    }

    /// Cancels in-flight sync preparation, monitor flushes, and refresh work
    /// when iOS signals background task expiration so locks unwind before
    /// process suspension.
    public func cancelActiveRefresh() {
        preparationTask?.cancel()
        cancelPendingMonitorFlushes()
        for task in activeRefreshTasks.values {
            task.cancel()
        }
    }

    private func resumeForegroundWaiters() {
        let waiters = foregroundWaiters
        foregroundWaiters.removeAll()
        for continuation in waiters.values {
            continuation.resume()
        }
    }

    private func waitUntilForegroundActive() async {
        guard !isForegroundActive, !Task.isCancelled else { return }
        let id = UUID()
        await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                if isForegroundActive || Task.isCancelled {
                    continuation.resume()
                } else {
                    foregroundWaiters[id] = continuation
                }
            }
        } onCancel: {
            Task { @MainActor [weak self] in
                self?.foregroundWaiters.removeValue(forKey: id)?.resume()
            }
        }
    }

    private func accountDidChange() async {
        invalidateFileSelection()
        // Sign-out may make CloudKit unavailable before it can identify a new
        // account. Stop the current batch on the event itself, not only after
        // a successful subsequent sync changes the persistent generation.
        if let generation = try? await store.accountGeneration() {
            try? await uploader.cancelPendingForAccountChange(expectedGeneration: generation)
        }
        await prepareAutomaticSync()
    }
    private var hasActiveJobs: Bool {
        jobs.contains { !$0.state.isTerminal }
    }

    private func monitorChanges() async {
        if !isForegroundActive {
            await waitUntilForegroundActive()
            guard !Task.isCancelled else { return }
        }
        // Subscribe before initial preparation so changes committed during startup are never lost.
        let libraryEvents: AsyncStream<LibraryChangeKind>
        let catalogEvents: AsyncStream<Void>
        if let override = monitorEventStreamsForTesting {
            (libraryEvents, catalogEvents) = await override()
        } else {
            libraryEvents = await store.changeEvents()
            catalogEvents = await catalog.catalogChangeEvents()
        }
        guard !Task.isCancelled else { return }

        let alreadyPrepared = didPrepareStore
        if !alreadyPrepared {
            await prepareAutomaticSync()
            guard !Task.isCancelled else { return }
        } else if snapshotGeneration == nil || !hasLoadedPluginInventory {
            await refresh(includePlugins: true)
            guard !Task.isCancelled else { return }
        }
        if !alreadyPrepared || !entitlements.isExtensionReader {
            await entitlements.refreshIfNeeded()
            guard !Task.isCancelled else { return }
        }
        if uploader.executionScope == .library, hasActiveJobs {
            Task { await uploader.runPending() }
        }
        if uploader.executionScope == .library {
            Task { await checkAutomaticPluginUpdates() }
        }

        await withTaskGroup(of: Void.self) { group in
            group.addTask { [weak self] in
                for await kind in libraryEvents {
                    guard !Task.isCancelled, let self else { break }
                    await self.enqueueMonitorEvent(libraryKind: kind)
                }
            }
            group.addTask { [weak self] in
                for await _ in catalogEvents {
                    guard !Task.isCancelled, let self else { break }
                    await self.enqueueMonitorEvent(catalogChanged: true)
                }
            }
            if !entitlements.isExtensionReader {
                group.addTask { [weak self] in
                    await self?.runPeriodicCommerceLoop()
                }
            }
            if uploader.executionScope == .library {
                group.addTask { [weak self] in
                    await self?.runPeriodicPluginUpdateLoop()
                }
            }
        }
        monitorCoalesceTask?.cancel()
        monitorCoalesceTask = nil
        pendingMonitorEvents = PendingMonitorEvents()
    }

    private func runPeriodicCommerceLoop() async {
        var lastCommerceCheck = Date.now
        while !Task.isCancelled {
            let interval: TimeInterval = entitlements.isPro ? 7 * 24 * 60 * 60 : 12 * 60 * 60
            let remaining = max(1, interval - Date.now.timeIntervalSince(lastCommerceCheck))
            do { try await Task.sleep(for: .seconds(remaining)) } catch { break }
            guard !Task.isCancelled else { break }
            if !isForegroundActive {
                await waitUntilForegroundActive()
                guard !Task.isCancelled else { break }
            }
            let required: TimeInterval = entitlements.isPro ? 7 * 24 * 60 * 60 : 12 * 60 * 60
            if Date.now.timeIntervalSince(lastCommerceCheck) < required { continue }
            await entitlements.refreshIfNeeded()
            lastCommerceCheck = .now
        }
    }

    private func runPeriodicPluginUpdateLoop() async {
        while !Task.isCancelled {
            do { try await Task.sleep(for: .seconds(24 * 60 * 60)) } catch { break }
            guard !Task.isCancelled else { break }
            if !isForegroundActive {
                await waitUntilForegroundActive()
                guard !Task.isCancelled else { break }
            }
            await checkAutomaticPluginUpdates()
        }
    }

    private func enqueueMonitorEvent(
        libraryKind: LibraryChangeKind? = nil,
        catalogChanged: Bool = false,
        foregroundCatchUp: Bool = false
    ) {
        if let libraryKind {
            switch libraryKind {
            case .library: pendingMonitorEvents.library = true
            case .jobs: pendingMonitorEvents.jobs = true
            case .account: pendingMonitorEvents.account = true
            case .syncStatus: pendingMonitorEvents.syncStatus = true
            }
        }
        if catalogChanged {
            pendingMonitorEvents.catalog = true
        }
        if foregroundCatchUp {
            pendingMonitorEvents.foregroundCatchUp = true
        }
        scheduleMonitorFlushIfEligible(immediate: foregroundCatchUp)
    }

    private func canFlushPendingMonitorEvents() -> Bool {
        if isForegroundActive {
            return pendingMonitorEvents.hasAny
        }
        return hasActiveJobs && pendingMonitorEvents.hasBackgroundEligible
    }

    private func scheduleMonitorFlushIfEligible(immediate: Bool = false) {
        guard monitoringTask != nil, canFlushPendingMonitorEvents() else { return }
        if immediate, let existing = monitorCoalesceTask {
            existing.cancel()
            monitorCoalesceTask = nil
            monitorCoalesceToken = nil
        }
        guard monitorCoalesceTask == nil else { return }
        let token = UUID()
        let delay = immediate ? Duration.zero : monitorCoalesceDelay
        let task = Task { @MainActor [weak self] in
            defer {
                if let self {
                    self.activeMonitorFlushTasks.removeValue(forKey: token)
                    if self.monitorCoalesceToken == token {
                        self.monitorCoalesceTask = nil
                        self.monitorCoalesceToken = nil
                    }
                    if !Task.isCancelled, self.canFlushPendingMonitorEvents() {
                        self.scheduleMonitorFlushIfEligible()
                    }
                }
            }
            if delay > .zero {
                do { try await Task.sleep(for: delay) } catch { return }
            }
            guard let self, !Task.isCancelled else { return }
            await self.flushMonitorEvents()
        }
        monitorCoalesceTask = task
        monitorCoalesceToken = token
        activeMonitorFlushTasks[token] = task
    }

    private func flushMonitorEvents() async {
        guard !Task.isCancelled, canFlushPendingMonitorEvents() else { return }

        let events: PendingMonitorEvents
        if isForegroundActive {
            events = pendingMonitorEvents
            pendingMonitorEvents = PendingMonitorEvents()
        } else {
            var backgroundEvents = PendingMonitorEvents()
            backgroundEvents.library = pendingMonitorEvents.library
            backgroundEvents.jobs = pendingMonitorEvents.jobs
            backgroundEvents.account = pendingMonitorEvents.account
            pendingMonitorEvents.library = false
            pendingMonitorEvents.jobs = false
            pendingMonitorEvents.account = false
            events = backgroundEvents
        }

        if !events.needsSnapshot && !events.catalog && events.syncStatus {
            guard !Task.isCancelled, (isForegroundActive || hasActiveJobs) else { return }
            await refreshSyncStatus()
            return
        }

        if !events.needsSnapshot && events.catalog {
            if snapshotGeneration == nil {
                guard !Task.isCancelled, (isForegroundActive || hasActiveJobs) else { return }
                await refresh(includePlugins: true)
            } else if await shouldRefreshPluginsFromCatalogStamp() {
                guard !Task.isCancelled, (isForegroundActive || hasActiveJobs) else { return }
                await refreshPluginsOnly()
            }
            if events.syncStatus && !Task.isCancelled && (isForegroundActive || hasActiveJobs) {
                await refreshSyncStatus()
            }
            return
        }

        let includePlugins: Bool
        if !isForegroundActive {
            includePlugins = false
        } else if events.catalog || events.foregroundCatchUp || !hasLoadedPluginInventory {
            includePlugins = await shouldRefreshPluginsFromCatalogStamp()
        } else {
            includePlugins = false
        }

        guard !Task.isCancelled, (isForegroundActive || hasActiveJobs) else { return }

        let previousActiveIDs = Set(jobs.lazy.filter { !$0.state.isTerminal }.map(\.id))
        await refresh(includePlugins: includePlugins)
        guard !Task.isCancelled else { return }

        if (events.jobs || events.foregroundCatchUp), uploader.executionScope == .library, hasActiveJobs {
            Task { await uploader.runPending() }
        } else if events.jobs, !previousActiveIDs.isEmpty,
                  jobs.contains(where: { previousActiveIDs.contains($0.id) && $0.state == .cancelled }) {
            Task { await uploader.runPending() }
        }
    }

    public func refresh(includePlugins: Bool = false) async {
        guard !Task.isCancelled else { return }
        let token = UUID()
        let task = Task { @MainActor [weak self] in
            guard let self, !Task.isCancelled else { return }
            await self.performRefresh(includePlugins: includePlugins)
        }
        activeRefreshTasks[token] = task
        await withTaskCancellationHandler {
            await task.value
        } onCancel: {
            task.cancel()
        }
        activeRefreshTasks.removeValue(forKey: token)
    }

    private func refreshPluginsOnly() async {
        guard !Task.isCancelled else { return }
        let token = UUID()
        let task = Task { @MainActor [weak self] in
            guard let self, !Task.isCancelled else { return }
            do {
                try await self.refreshPluginInventory()
            } catch is CancellationError {
            } catch {
                self.error = error.localizedDescription
            }
        }
        activeRefreshTasks[token] = task
        await withTaskCancellationHandler {
            await task.value
        } onCancel: {
            task.cancel()
        }
        activeRefreshTasks.removeValue(forKey: token)
    }

    private func shouldRefreshPluginsFromCatalogStamp() async -> Bool {
        if let hook = shouldRefreshPluginsHookForTesting {
            await hook()
        }
        guard !Task.isCancelled else { return false }
        if !hasLoadedPluginInventory { return true }
        return await catalog.catalogFingerprint() != lastCatalogFingerprint
    }

    private func refreshForAdmission() async {
        let catalogChanged = await shouldRefreshPluginsFromCatalogStamp()
        await refresh(includePlugins: catalogChanged)
    }

    private func performRefresh(includePlugins: Bool) async {
        guard !Task.isCancelled else { return }
        refreshCountForTesting += 1
        do {
            let (generation, latestSnapshot) = try await store.snapshotWithGeneration()
            let sortedJobs = latestSnapshot.jobs.sorted { $0.createdAt > $1.createdAt }
            let hadDestinations = !destinations.isEmpty
            if destinations != latestSnapshot.destinations {
                destinations = latestSnapshot.destinations
                rebuildDestinationSuffixIndex(from: latestSnapshot.destinations)
            }
            if records != latestSnapshot.records {
                records = latestSnapshot.records
                recordsRevision &+= 1
                rebuildRecordIndexes(from: latestSnapshot.records)
            }
            let jobsChanged = jobs != sortedJobs
            if jobsChanged {
                jobs = sortedJobs
                uploadBatches = UploadBatch.group(sortedJobs)
            }
            if preferences != latestSnapshot.preferences {
                preferences = latestSnapshot.preferences
            }
            let isInitialSelection = snapshotGeneration != generation
            if snapshotGeneration != nil && snapshotGeneration != generation {
                invalidateFileSelection()
            }
            if snapshotGeneration != generation {
                snapshotGeneration = generation
                lastAdmittedDestination = nil
                ThumbnailImageCache.shared.invalidate(exceptGeneration: generation)
            }
            // Resolve initial/account selections and deleted targets here, so
            // every entry point uses the same visible selection. A nil selection
            // with existing targets is explicit. An empty library may receive
            // its first targets from sync or import after the initial refresh.
            if isInitialSelection || (!hadDestinations && selectedDestinationID == nil)
                || (selectedDestinationID != nil && selectedDestination == nil) {
                let resolvedID = destinations.first(where: { $0.id == preferences.defaultDestinationID })?.id
                    ?? destinations.first?.id
                if selectedDestinationID != resolvedID {
                    selectedDestinationID = resolvedID
                }
            }
            if jobsChanged || isInitialSelection || jobs.contains(where: { !$0.state.isTerminal }) {
                updateContinuedUpload?(jobs)
            }
            #if os(macOS)
            if jobsChanged || clipboardGeneration != generation {
                await updateAutoCopy(generation: generation)
            }
            #endif
            if !Task.isCancelled, (includePlugins || (isInitialSelection && isForegroundActive)) {
                try await refreshPluginInventory()
            }
        } catch is CancellationError {
            // Runtime expiry during iOS background suspension is expected;
            // avoid surfacing a spurious alert when the user returns.
        } catch {
            self.error = error.localizedDescription
        }
        if !Task.isCancelled {
            await refreshSyncStatus()
        }
    }
    #if os(macOS)
    private func updateAutoCopy(generation: UUID) async {
        if clipboardGeneration != generation {
            // Opening a library must never copy results completed before this session.
            clipboardGeneration = generation
            processedAttempts = [:]
            autoCopiedBatchIDs = []
            for batch in uploadBatches where batch.jobs.allSatisfy(\.state.isTerminal) {
                processedAttempts[batch.id] = Set(batch.jobs.map(\.executionAttemptID))
            }
            return
        }
        let currentIDs = Set(uploadBatches.map(\.id))
        processedAttempts = processedAttempts.filter { currentIDs.contains($0.key) }
        autoCopiedBatchIDs.formIntersection(currentIDs)
        let scope = uploader.executionScope
        let needsOwnership = scope == .newJobsOnly && preferences.copyAfterUpload && uploadBatches.contains { batch in
            batch.jobs.allSatisfy(\.state.isTerminal) && batch.successfulJobs.contains {
                processedAttempts[batch.id]?.contains($0.executionAttemptID) != true
            }
        }
        let admittedIDs: Set<UUID> = needsOwnership ? await uploader.ownedResultJobIDs(in: generation) : []
        guard snapshotGeneration == generation else { return }
        for batch in uploadBatches {
            // A retry reuses both IDs and may finish between snapshots.
            // Removing an old row must never copy the remaining results.
            let previous = processedAttempts[batch.id] ?? []
            let attempts = Set(batch.jobs.map(\.executionAttemptID))
            guard !attempts.isSubset(of: previous) else { continue }
            autoCopiedBatchIDs.remove(batch.id)
            guard batch.jobs.allSatisfy(\.state.isTerminal) else { continue }
            processedAttempts[batch.id] = attempts
            guard preferences.copyAfterUpload else { continue }
            let successful = UploadCopyPolicy.successfulJobs(
                in: batch.jobs, executionScope: scope, admittedJobIDs: admittedIDs, processedAttempts: previous
            )
            guard !successful.isEmpty else { continue }
            let text = successful.compactMap { job in job.resultURL.map { output(url: $0, for: job) } }.joined(separator: "\n")
            if autoCopyHandlerForTesting?(text) ?? copy(text) {
                autoCopiedBatchIDs.insert(batch.id)
                uploadNotice = successful.count == 1 ? L10n.tr("已复制 1 个链接") : L10n.tr("已复制 \(successful.count) 个链接")
            }
        }
    }
    #endif

    private func refreshPluginInventory() async throws {
        try Task.checkCancellation()
        pluginInventoryRefreshCountForTesting += 1
        do {
            let overview = try await catalog.overview()
            lastCatalogFingerprint = await catalog.catalogFingerprint()
            lastPluginInventoryRefresh = .now
            let sortedCurrent = PluginDisplayOrder.sorted(overview.current)
            let sortedPending = PluginDisplayOrder.sorted(overview.pending)
            let sortedDisabled = PluginDisplayOrder.sorted(overview.disabled)
            if plugins != sortedCurrent { plugins = sortedCurrent }
            if pendingPlugins != sortedPending { pendingPlugins = sortedPending }
            if disabledPlugins != sortedDisabled { disabledPlugins = sortedDisabled }
            if installedPluginVersions != overview.installedVersions { installedPluginVersions = overview.installedVersions }
            if untrustedPluginIDs != overview.untrustedIDs { untrustedPluginIDs = overview.untrustedIDs }
            if pluginIssues != overview.issues { pluginIssues = overview.issues }
            if trustedVersionKeys != overview.trustedVersionKeys { trustedVersionKeys = overview.trustedVersionKeys }
            if automaticUpdatesEnabledIDs != overview.automaticUpdatesEnabledIDs {
                automaticUpdatesEnabledIDs = overview.automaticUpdatesEnabledIDs
            }
            if updateSources != overview.updateSources { updateSources = overview.updateSources }
            if !availablePluginUpdates.isEmpty {
                let disabledIDs = Set(overview.disabled.map(\.manifest.id))
                let activeVersions = Dictionary(uniqueKeysWithValues: overview.current.map { ($0.manifest.id, $0.manifest.version) })
                availablePluginUpdates = availablePluginUpdates.filter { id, offer in
                    guard !disabledIDs.contains(id), overview.updateSources[id] != nil else { return false }
                    if activeVersions[id] == offer.version { return false }
                    if (overview.installedVersions[id] ?? []).contains(where: { $0.manifest.version == offer.version }) {
                        return false
                    }
                    return true
                }
            }
            if !hasLoadedPluginInventory { hasLoadedPluginInventory = true }
            if pluginInventoryError != nil { pluginInventoryError = nil }
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            pluginInventoryError = error.localizedDescription
            throw error
        }
    }
    /// Checks account identity and prepares the system-managed store. This does
    /// not schedule record uploads or wait for another device to receive data.
    public func prepareAutomaticSync() async {
        preparationRequested = true
        if let preparationTask { await preparationTask.value; return }
        let task = Task { @MainActor [weak self] in
            guard let self else { return }
            defer { preparationTask = nil }
            while preparationRequested && !Task.isCancelled {
                preparationRequested = false
                prepareAutomaticSyncExecutionCountForTesting += 1
                let oldGeneration = try? await store.accountGeneration()
                do { try await store.prepareAutomaticSync(); didPrepareStore = true }
                catch is CancellationError { break }
                catch { self.error = error.localizedDescription }
                guard !Task.isCancelled else { break }
                if oldGeneration != (try? await store.accountGeneration()) { await uploader.stopForAccountChange() }
                guard !Task.isCancelled else { break }
                let shouldRefreshPlugins = await shouldRefreshPluginsFromCatalogStamp()
                guard !Task.isCancelled else { break }
                await refresh(includePlugins: shouldRefreshPlugins)
            }
        }
        preparationTask = task
        await task.value
    }
    private func refreshSyncStatus() async {
        guard !Task.isCancelled else { return }
        syncStatusRefreshCountForTesting += 1
        let status = await store.syncStatus()
        if syncPhase != status.phase { syncPhase = status.phase }
        if syncMessage != status.message { syncMessage = status.message }
        if lastExport != status.lastExport { lastExport = status.lastExport }
        if lastImport != status.lastImport { lastImport = status.lastImport }
    }
    /// Capture synchronously at button press, then authorize before presenting an
    /// external picker. A request remains reserved until its completion consumes it.
    @discardableResult public func requestFileSelection() -> Task<Void, Never>? {
        if filePickerDismissCleanupTask != nil, !showFilePicker {
            // The previous picker already dismissed without delivering completion/cancellation;
            // release the stale reservation immediately so a new tap is never dropped.
            invalidateFileSelection()
        }
        guard fileSelectionRevision == nil, !showFilePicker else { return nil }
        guard let selection = captureUploadSelection() else {
            error = L10n.tr("请先添加并选择一个上传目标。")
            return nil
        }
        let revision = UUID()
        fileSelectionRevision = revision
        isPreparingFileSelection = true
        let task = Task { @MainActor [weak self] in
            guard let self else { return }
            defer {
                if fileSelectionRevision == revision {
                    fileSelectionTask = nil
                    isPreparingFileSelection = false
                    if fileSelection == nil { fileSelectionRevision = nil }
                }
            }
            guard await authorizeFilePreparation(selection), !Task.isCancelled,
                  fileSelectionRevision == revision, selection.generation == snapshotGeneration else { return }
            fileSelection = selection
            showFilePicker = true
        }
        fileSelectionTask = task
        return task
    }

    /// Defensive fallback when SwiftUI dismisses `.fileImporter` (`showFilePicker: true -> false`)
    /// without invoking `onCompletion` or `onCancellation`. Waits briefly so a normal completion
    /// firing right after `isPresented` flips false still consumes the captured selection.
    public func handleFilePickerDismissed(graceDuration: Duration = .milliseconds(500)) {
        guard !showFilePicker, let revision = fileSelectionRevision, fileSelection != nil else { return }
        filePickerDismissCleanupTask?.cancel()
        filePickerDismissCleanupTask = Task { @MainActor [weak self] in
            do { try await Task.sleep(for: graceDuration) } catch { return }
            guard let self, !Task.isCancelled,
                  self.fileSelectionRevision == revision, !self.showFilePicker else { return }
            self.invalidateFileSelection()
        }
    }

    /// Consume synchronously in the picker's completion, before starting a Task.
    /// A dismissed picker cannot borrow a later picker or account's selection.
    public func finishFileSelection() -> UploadSelection? {
        defer { invalidateFileSelection() }
        guard let fileSelection, fileSelection.generation == snapshotGeneration else { return nil }
        return fileSelection
    }

    /// Native picker callbacks belong to the request that presented them. An
    /// account change or a dismissed panel can leave a late AppKit callback.
    var presentedFileSelectionID: UUID? { showFilePicker ? fileSelectionRevision : nil }

    func finishFileSelection(requestID: UUID) -> UploadSelection? {
        guard fileSelectionRevision == requestID, fileSelection != nil else { return nil }
        return finishFileSelection()
    }

    /// Cancel only the pending preflight. An already-presented picker retains
    /// its captured selection until the normal completion callback consumes it.
    public func cancelFileSelectionRequest() {
        guard isPreparingFileSelection else { return }
        invalidateFileSelection()
    }

    private func invalidateFileSelection() {
        fileSelectionRevision = nil
        fileSelectionTask?.cancel(); fileSelectionTask = nil
        filePickerDismissCleanupTask?.cancel(); filePickerDismissCleanupTask = nil
        isPreparingFileSelection = false
        fileSelection = nil
        showFilePicker = false
    }

    public func captureUploadSelection() -> UploadSelection? {
        guard let generation = snapshotGeneration,
              let destination = selectedDestination else { return nil }
        return UploadSelection(destination: destination, generation: generation)
    }

    public static func isPluginPackageFileURL(_ url: URL) -> Bool {
        PluginPackageFormat.isLocalPackageFile(url)
    }

    /// Queues a local `.upicplugin` package for installation in PluginsView
    /// (opening/switching to Plugins management) instead of uploading it.
    @discardableResult public func requestExternalPluginInstall(_ url: URL) -> ExternalPluginInstallRequest? {
        guard Self.isPluginPackageFileURL(url) else { return nil }
        let request = ExternalPluginInstallRequest(url: url)
        pendingExternalPluginInstalls.append(request)
        if modalPluginsViewIDs.isEmpty {
            showPro = false
            #if os(macOS)
            showPlugins = true
            #else
            if visiblePluginsViewIDs.isEmpty {
                showPlugins = true
            }
            #endif
        }
        return request
    }

    /// Routes externally opened local file URLs (Finder double-click / Open With
    /// on macOS, Open In / Files / AirDrop on iOS): `.upicplugin` packages route
    /// to plugin installation and are never enqueued as uploads; other local
    /// files route to external upload.
    @discardableResult public func requestExternalOpen(_ urls: [URL]) -> ExternalOpenResult {
        let localFiles = urls.filter(\.isFileURL)
        var pluginRequests: [ExternalPluginInstallRequest] = []
        var uploadFiles: [URL] = []
        for url in localFiles {
            if let request = requestExternalPluginInstall(url) {
                pluginRequests.append(request)
            } else {
                uploadFiles.append(url)
            }
        }
        let uploadTask = uploadFiles.isEmpty ? nil : requestExternalUpload(uploadFiles)
        return ExternalOpenResult(pluginInstallRequests: pluginRequests, uploadTask: uploadTask)
    }

    func registerPluginsView(_ id: UUID, isModalSheet: Bool) {
        visiblePluginsViewIDs.removeAll { $0 == id }
        visiblePluginsViewIDs.append(id)
        if isModalSheet { modalPluginsViewIDs.insert(id) }
    }

    func unregisterPluginsView(_ id: UUID) {
        visiblePluginsViewIDs.removeAll { $0 == id }
        modalPluginsViewIDs.remove(id)
    }

    func canReceiveExternalPluginInstall(in viewID: UUID, isModalSheet: Bool) -> Bool {
        if !modalPluginsViewIDs.isEmpty {
            return isModalSheet && visiblePluginsViewIDs.last == viewID
        }
        #if os(macOS)
        return isPluginsTabSelected && visiblePluginsViewIDs.last == viewID
        #else
        return visiblePluginsViewIDs.last == viewID
        #endif
    }

    func consumeExternalPluginInstall(id: UUID) -> ExternalPluginInstallRequest? {
        guard let index = pendingExternalPluginInstalls.firstIndex(where: { $0.id == id }) else { return nil }
        return pendingExternalPluginInstalls.remove(at: index)
    }

    /// Capture the system event before scheduling asynchronous admission. A
    /// prepared library with no visible selection must never borrow its default.
    /// Only genuine cold launch resolves a selection during library preparation.
    @discardableResult public func requestExternalUpload(_ files: [URL]) -> Task<[UUID], Never>? {
        let files = files.filter(\.isFileURL)
        guard !files.isEmpty else { return nil }
        let selection = captureUploadSelection()
        guard selection != nil || snapshotGeneration == nil else {
            error = L10n.tr("请先添加并选择一个上传目标。")
            return nil
        }
        return Task {
            await upload(files, to: selection?.destination, expectedGeneration: selection?.generation)
        }
    }

    /// Check before downloading originals from an external picker. This never
    /// admits a job; enqueue still validates the account, target and plugin again.
    public func authorizeFilePreparation(_ selection: UploadSelection) async -> Bool {
        guard !Task.isCancelled else { return false }
        await refreshForAdmission()
        guard !Task.isCancelled, selection.generation == snapshotGeneration else { return false }
        guard destinations.contains(where: { $0.id == selection.destination.id && $0.revision == selection.destination.revision }) else {
            error = L10n.tr("上传目标已更改，请重新选择。")
            return false
        }
        let state = configurationState(for: selection.destination)
        guard state == .ready else {
            error = state.uploadIssue
            return false
        }
        // Fast path: when entitlement state is already hydrated and grants upload
        // access (Pro or active trial, live-observed via StoreKitTransactionHub),
        // avoid blocking picker presentation on a full Transaction.all scan and
        // redundant second refresh. Actual upload admission in `upload(...)`
        // still performs an entitlement check before enqueuing.
        if preparationAccessCheck == nil && entitlements.canUpload {
            return true
        }
        var accessAllowed = false
        let task = Task { @MainActor in
            if let preparationAccessCheck { accessAllowed = await preparationAccessCheck() }
            else { await entitlements.refresh(); accessAllowed = entitlements.canUpload }
        }
        do { try await waitForSharedTask(task) }
        catch { return false }
        guard !Task.isCancelled, selection.generation == snapshotGeneration else { return false }
        // StoreKit may take long enough for another window/device/process to
        // edit the destination or switch accounts. Recheck persisted state even
        // if the event monitor has not observed that change yet.
        await refreshForAdmission()
        guard !Task.isCancelled, selection.generation == snapshotGeneration else { return false }
        guard destinations.contains(where: { $0.id == selection.destination.id && $0.revision == selection.destination.revision }) else {
            error = L10n.tr("上传目标已更改，请重新选择。")
            return false
        }
        let latestState = configurationState(for: selection.destination)
        guard latestState == .ready else {
            error = latestState.uploadIssue
            return false
        }
        guard accessAllowed else { showPro = true; return false }
        return true
    }

    @discardableResult public func upload(_ files: [URL], to capturedDestination: Destination? = nil,
                                         expectedGeneration: UUID? = nil) async -> [UUID] {
        await performUpload(files, to: capturedDestination, expectedGeneration: expectedGeneration, checkEntitlements: true)
    }

    func performUpload(_ files: [URL], to capturedDestination: Destination?,
                       expectedGeneration: UUID?, checkEntitlements: Bool) async -> [UUID] {
        guard !files.isEmpty, !Task.isCancelled else { return [] }
        // Capture before the first suspension. A target changed while opening
        // Files, reading the clipboard or refreshing StoreKit must not silently
        // receive an upload intended for another destination.
        let initialSelection = captureUploadSelection()
        // Only a cold launch may wait for refresh to establish a selection.
        // Do not redirect a prepared, explicitly unselected library to its default.
        guard capturedDestination != nil || initialSelection != nil || snapshotGeneration == nil else {
            error = L10n.tr("请先添加并选择一个上传目标。"); return []
        }
        let requestedDestination = capturedDestination ?? initialSelection?.destination
        let requestedGeneration = expectedGeneration ?? initialSelection?.generation
        if let preparationTask {
            do { try await waitForSharedTask(preparationTask) }
            catch { return [] }
        }
        else if !didPrepareStore {
            let preparation = Task { await prepareAutomaticSync() }
            do { try await waitForSharedTask(preparation) }
            catch { return [] }
        }
        guard !Task.isCancelled else { return [] }
        await refreshForAdmission()
        guard !Task.isCancelled else { return [] }
        guard let generation = snapshotGeneration,
              requestedGeneration == nil || requestedGeneration == generation else {
            error = LibraryError.accountChanged.localizedDescription; return []
        }
        // A photo import may take time to fetch iCloud originals. Its target is
        // captured before opening the picker, never read from a later selection.
        // enqueue also checks this exact target revision before staging files.
        guard let destination = requestedDestination ?? selectedDestination else {
            error = L10n.tr("请先添加并选择一个上传目标。"); return []
        }
        guard destinations.contains(where: { $0.id == destination.id && $0.revision == destination.revision }) else {
            error = L10n.tr("上传目标已更改，请重新选择。"); return []
        }
        let configuration = configurationState(for: destination)
        guard configuration == .ready else {
            error = configuration.uploadIssue
            return []
        }
        if checkEntitlements {
            let entitlementTask = Task { await entitlements.refreshIfNeeded() }
            do { try await waitForSharedTask(entitlementTask) }
            catch { return [] }
            guard !Task.isCancelled else { return [] }
            guard entitlements.canUpload else { showPro = true; return [] }
        }
        uploadNotice = nil
        do {
            let ids = try await uploader.enqueue(files: files, destination: destination, expectedGeneration: generation)
            lastAdmittedDestination = destination
            prepareContinuedUpload?(ids, generation); await refresh()
            if Task.isCancelled {
                if uploader.executionScope == .newJobsOnly {
                    try? await uploader.cancelOwnedAdmissions(Set(ids), expectedGeneration: generation)
                } else {
                    for id in ids { try? await uploader.cancel(id, expectedGeneration: generation) }
                }
                return []
            }
            return ids
        }
        catch is CancellationError { return [] }
        catch let failure as PluginFailure {
            self.error = failure.localizedDescription
            await refresh(includePlugins: true)
            return []
        }
        catch { self.error = error.localizedDescription; return [] }
    }
    public func retryUpload(_ id: UUID, acknowledgePossibleDuplicate: Bool,
                            useCurrentDestination: Bool = false, expectedGeneration generation: UUID,
                            expectedAttemptID: UUID? = nil) async {
        if useCurrentDestination {
            guard await validateCurrentDestinationForRetry(jobID: id, expectedGeneration: generation) else { return }
        }
        await entitlements.refreshIfNeeded()
        guard !Task.isCancelled else { return }
        guard entitlements.canUpload else { showPro = true; return }
        if useCurrentDestination {
            guard await validateCurrentDestinationForRetry(jobID: id, expectedGeneration: generation) else { return }
        }
        do {
            uploadNotice = nil
            try await uploader.retry(id, acknowledgePossibleDuplicate: acknowledgePossibleDuplicate,
                                     useCurrentDestination: useCurrentDestination, expectedGeneration: generation,
                                     expectedAttemptID: expectedAttemptID)
            if let job = jobs.first(where: { $0.id == id }) {
                lastAdmittedDestination = useCurrentDestination
                    ? (destinations.first(where: { $0.id == job.destination.id }) ?? job.destination)
                    : job.destination
            }
            prepareContinuedUpload?([id], generation); await refresh()
        } catch is CancellationError { return }
        catch let failure as PluginFailure {
            self.error = failure.localizedDescription
            await refresh(includePlugins: true)
        }
        catch { self.error = error.localizedDescription }
    }

    private func validateCurrentDestinationForRetry(jobID: UUID, expectedGeneration generation: UUID) async -> Bool {
        await refreshForAdmission()
        guard !Task.isCancelled else { return false }
        guard snapshotGeneration == generation else {
            error = LibraryError.accountChanged.localizedDescription
            return false
        }
        guard let job = jobs.first(where: { $0.id == jobID }) else { return false }
        guard let currentTarget = destinations.first(where: { $0.id == job.destination.id }) else {
            error = L10n.tr("原上传目标已删除，无法使用当前配置重试。")
            return false
        }
        let state = configurationState(for: currentTarget)
        guard state == .ready else {
            error = state.uploadIssue
            return false
        }
        return true
    }

    public func cancelActiveUploads() async {
        guard let generation = snapshotGeneration else { return }
        let ids = jobs.filter { !$0.state.isTerminal }.map(\.id)
        do {
            for id in ids { try await uploader.cancel(id, expectedGeneration: generation) }
            await refresh()
        } catch { self.error = error.localizedDescription; await refresh() }
    }

    func retryFailedUploads() async {
        guard let generation = snapshotGeneration else { return }
        let failed = jobs.filter { $0.state == .failed }
        for job in failed {
            guard !Task.isCancelled, snapshotGeneration == generation else { return }
            await retryUpload(job.id, acknowledgePossibleDuplicate: false, expectedGeneration: generation,
                              expectedAttemptID: job.executionAttemptID)
            if showPro { return }
        }
    }

    func clearUnfinishedUploads() async {
        guard let generation = snapshotGeneration else { return }
        let unfinished = jobs.filter { $0.state.isTerminal && $0.state != .succeeded }
        for job in unfinished {
            guard !Task.isCancelled, snapshotGeneration == generation else { return }
            do {
                try await uploader.discard(job.id, expectedGeneration: generation, expectedAttemptID: job.executionAttemptID)
            } catch { self.error = error.localizedDescription }
        }
        uploadNotice = nil
        await refresh()
    }

    /// Removes only successful local tasks. Failed or uncertain uploads stay
    /// available for review, and cloud history / remote files are untouched.
    public func clearCompletedUploads() async {
        guard let generation = snapshotGeneration else { return }
        let ids = jobs.filter { $0.state == .succeeded }.map(\.id)
        do {
            for id in ids { try await uploader.discard(id, expectedGeneration: generation) }
            await refresh()
            if snapshotGeneration == generation && !ids.isEmpty { uploadNotice = L10n.tr("已清除已完成任务") }
        } catch { self.error = error.localizedDescription; await refresh() }
    }
    public func checkAutomaticPluginUpdates() async {
        await checkAutomaticPluginUpdates(check: { [catalog] id in
            try await catalog.checkAndApplyAutomaticUpdate(for: id)
        })
    }

    /// Legacy test seam forwarding single-package install closures into the
    /// unified automatic update orchestrator.
    func checkAutomaticPluginUpdates(install: @MainActor (String) async throws -> PluginPackage?) async {
        await checkAutomaticPluginUpdates(check: { [catalog] id in
            guard try await catalog.automaticUpdatesEnabled(for: id) else { return .upToDate }
            if let installed = try await install(id) {
                return .installed(installed)
            }
            return .upToDate
        })
    }

    /// Checks every active plugin with a trusted update source. Compatible updates
    /// activate silently when automatic updates are enabled; permission-changing
    /// updates are staged untrusted for review; when automatic updates are off,
    /// available offers are surfaced via `availablePluginUpdates`.
    func checkAutomaticPluginUpdates(check: @MainActor (String) async throws -> PluginAutomaticUpdateOutcome) async {
        activePluginUpdateChecks += 1
        isCheckingPluginUpdates = true
        var hadFailure = false
        defer {
            activePluginUpdateChecks = max(0, activePluginUpdateChecks - 1)
            isCheckingPluginUpdates = activePluginUpdateChecks > 0
            lastAutomaticPluginUpdateHadFailure = hadFailure
        }
        var needsPluginRefresh = false
        for plugin in plugins {
            let id = plugin.manifest.id
            let token = UUID(), messageRevision = pluginUpdateMessageRevision
            automaticPluginUpdateChecks[id] = token
            defer {
                if automaticPluginUpdateChecks[id] == token { automaticPluginUpdateChecks.removeValue(forKey: id) }
            }
            do {
                guard try await catalog.updateSource(for: id) != nil else { continue }
                let outcome = try await check(id)
                switch outcome {
                case .upToDate:
                    guard automaticPluginUpdateChecks[id] == token else { continue }
                    availablePluginUpdates.removeValue(forKey: id)
                    guard pluginUpdateMessageRevision == messageRevision else { continue }
                    if let previousError = automaticPluginUpdateErrors[id], pluginUpdateMessages[id] == previousError {
                        pluginUpdateMessages.removeValue(forKey: id)
                    }
                case .installed:
                    needsPluginRefresh = true
                    guard automaticPluginUpdateChecks[id] == token else { continue }
                    availablePluginUpdates.removeValue(forKey: id)
                    guard pluginUpdateMessageRevision == messageRevision else { continue }
                    if let previousError = automaticPluginUpdateErrors[id], pluginUpdateMessages[id] == previousError {
                        pluginUpdateMessages.removeValue(forKey: id)
                    }
                case .approvalRequired(let staged):
                    needsPluginRefresh = true
                    guard automaticPluginUpdateChecks[id] == token else { continue }
                    availablePluginUpdates.removeValue(forKey: id)
                    guard pluginUpdateMessageRevision == messageRevision else { continue }
                    let notice = L10n.tr("版本 \(staged.manifest.version) 已下载，请确认权限后升级")
                    pluginUpdateMessages[id] = notice
                    automaticPluginUpdateErrors[id] = notice
                case .available(let offer):
                    guard automaticPluginUpdateChecks[id] == token else { continue }
                    availablePluginUpdates[id] = offer
                    guard pluginUpdateMessageRevision == messageRevision else { continue }
                    if let previousError = automaticPluginUpdateErrors[id], pluginUpdateMessages[id] == previousError {
                        pluginUpdateMessages.removeValue(forKey: id)
                    }
                }
            } catch {
                hadFailure = true
                needsPluginRefresh = true
                guard automaticPluginUpdateChecks[id] == token, pluginUpdateMessageRevision == messageRevision else { continue }
                // A failed or expanded-permission update leaves the trusted version usable.
                let message = error.localizedDescription
                pluginUpdateMessages[id] = message
                automaticPluginUpdateErrors[id] = message
            }
        }
        if needsPluginRefresh {
            await refresh(includePlugins: true)
        }
    }

    @discardableResult public func selectPluginVersion(id: String, version: String) async -> Bool {
        do {
            _ = try await catalog.setSelectedVersion(for: id, version: version)
            pluginUpdateMessages[id] = L10n.tr("新上传将使用版本 \(version)，自动更新已关闭。已有任务不受影响。")
            await refresh(includePlugins: true)
            return true
        } catch {
            pluginUpdateMessages[id] = error.localizedDescription
            self.error = error.localizedDescription
            return false
        }
    }

    @discardableResult public func setPluginEnabled(id: String, enabled: Bool) async -> Bool {
        do {
            try await catalog.setEnabled(enabled, for: id)
            pluginUpdateMessages[id] = enabled ? L10n.tr("已启用，可用于新上传。") : L10n.tr("已停用新上传；已排队任务、目标配置和安装包仍然保留。")
            await refresh(includePlugins: true)
            return true
        } catch {
            pluginUpdateMessages[id] = error.localizedDescription
            self.error = error.localizedDescription
            return false
        }
    }
    @discardableResult
    public func saveDestination(_ destination: Destination, intent: DestinationSaveIntent,
                                expectedGeneration: UUID) async throws -> Destination {
        var value = destination
        value.pluginSourceURL = try await catalog.sourceURL(for: destination.pluginID)?.absoluteString
        let package = try await catalog.package(id: destination.pluginID)
        try value.fileSaveOptions.validate(capability: package.manifest.effectiveFileSaveCapability)
        value.configuredPluginVersion = package.manifest.version
        let saved = try await store.saveDestination(value, intent: intent, expectedGeneration: expectedGeneration)
        try await store.updatePreferences(changes: [.defaultDestinationIfUnset(saved.id)], expectedGeneration: expectedGeneration)
        selectedDestinationID = saved.id; await refresh()
        return saved
    }
    public func deleteDestination(_ id: UUID, expectedGeneration: UUID) async {
        do {
            try await store.deleteDestination(id: id, expectedGeneration: expectedGeneration)
            await refresh()
        }
        catch { self.error = error.localizedDescription }
    }
    public func deleteRecord(_ id: UUID, expectedGeneration: UUID) async {
        await deleteRecords([id], expectedGeneration: expectedGeneration)
    }

    @discardableResult
    func deleteRecords(_ ids: Set<UUID>, expectedGeneration: UUID) async -> Bool {
        guard !ids.isEmpty else { return false }
        do {
            try await store.deleteRecords(ids: ids, expectedGeneration: expectedGeneration)
            await refresh()
            return true
        } catch {
            self.error = error.localizedDescription
            await refresh()
            return false
        }
    }

    public func canDeleteRemoteObject(for record: UploadRecord, expectedGeneration: UUID) async -> Bool {
        guard expectedGeneration == snapshotGeneration else { return false }
        return await uploader.canDeleteRemoteObject(for: record, expectedGeneration: expectedGeneration)
    }

    #if os(macOS)
    /// Performs a one-shot test upload for the Shortcuts integration probe
    /// without mutating upload history, queue items, or desktop notifications.
    public func runShortcutTestUpload(for destination: Destination) async throws -> DestinationTestOutcome {
        let plugin = try await catalog.package(id: destination.pluginID)
        let uploader = DestinationTestUploader(catalog: catalog)
        return try await uploader.testUpload(destination: destination, plugin: plugin)
    }
    #endif

    public func deleteRecord(_ record: UploadRecord, alsoDeleteRemote: Bool, expectedGeneration: UUID) async {
        guard expectedGeneration == snapshotGeneration else {
            error = LibraryError.accountChanged.localizedDescription
            return
        }
        if alsoDeleteRemote { activeRemoteDeletes += 1 }
        defer { if alsoDeleteRemote { activeRemoteDeletes -= 1 } }
        do {
            if alsoDeleteRemote {
                try await uploader.deleteRemoteObject(for: record, expectedGeneration: expectedGeneration)
            }
            try await store.deleteRecord(id: record.id, expectedGeneration: expectedGeneration)
            await refresh()
            if alsoDeleteRemote, expectedGeneration == snapshotGeneration {
                uploadNotice = L10n.tr("已删除历史记录与远端文件")
            }
        } catch {
            self.error = error.localizedDescription
            await refresh()
        }
    }
    public func updatePreferences(changes: [PreferenceChange], expectedGeneration: UUID) async {
        guard !changes.isEmpty else { return }
        let previous = preferenceUpdateTask
        let revision = UUID()
        let task = Task { @MainActor [weak self] in
            await previous?.value
            guard let self else { return }
            defer {
                if preferenceUpdateRevision == revision {
                    preferenceUpdateTask = nil; preferenceUpdateRevision = nil
                }
            }
            do {
                try await store.updatePreferences(changes: changes, expectedGeneration: expectedGeneration)
                await refresh()
            } catch { self.error = error.localizedDescription }
        }
        preferenceUpdateRevision = revision; preferenceUpdateTask = task
        await task.value
    }
    public func output(url: String, filename: String, format: OutputFormat? = nil, destinationID: UUID? = nil) -> String {
        let activeFormat = format ?? preferences.outputFormat
        let suffix: String
        if let destinationID {
            _ = destinations
            suffix = destinationURLSuffixByID[destinationID] ?? ""
        } else {
            suffix = ""
        }
        return activeFormat.render(
            url: url,
            filename: filename,
            template: preferences.outputTemplate,
            encodeURLPath: preferences.encodeURLPath,
            urlSuffix: suffix
        )
    }

    public func output(for record: UploadRecord, format: OutputFormat? = nil) -> String {
        output(url: record.url, filename: record.filename, format: format, destinationID: record.destinationID)
    }

    public func output(url: String, for job: UploadJob, format: OutputFormat? = nil) -> String {
        let activeFormat = format ?? preferences.outputFormat
        let suffix: String
        if job.destination.urlSuffix.isEmpty {
            _ = destinations
            suffix = destinationURLSuffixByID[job.destination.id] ?? ""
        } else {
            suffix = job.destination.urlSuffix
        }
        return activeFormat.render(
            url: url,
            filename: job.filename,
            template: preferences.outputTemplate,
            encodeURLPath: preferences.encodeURLPath,
            urlSuffix: suffix
        )
    }

    public func readyReuploadDestinations(excluding destinationID: UUID) -> [Destination] {
        destinations.filter { $0.id != destinationID && configurationState(for: $0) == .ready }
    }

    @discardableResult
    public func requestRemoteURLUpload(_ remoteURL: URL, targetName: String? = nil) -> Task<[UUID], Never>? {
        guard HistoryPreviewRequest.isPublicLink(remoteURL) else {
            error = L10n.tr("请输入有效的 HTTP 或 HTTPS 链接。")
            return nil
        }
        let trimmedTarget = targetName?.trimmingCharacters(in: .whitespacesAndNewlines)
        if let trimmedTarget, !trimmedTarget.isEmpty {
            return Task {
                if let preparationTask {
                    do { try await waitForSharedTask(preparationTask) } catch { return [] }
                } else if !didPrepareStore {
                    let preparation = Task { await prepareAutomaticSync() }
                    do { try await waitForSharedTask(preparation) } catch { return [] }
                }
                guard !Task.isCancelled else { return [] }
                await refresh()
                guard !Task.isCancelled, let generation = snapshotGeneration else { return [] }
                let matched = destinations.first(where: { $0.name == trimmedTarget })
                    ?? destinations.first(where: { $0.name.localizedCaseInsensitiveCompare(trimmedTarget) == .orderedSame })
                guard let destination = matched else {
                    error = L10n.tr("未找到名为“\(trimmedTarget)”的上传目标。")
                    return []
                }
                return await uploadRemoteURL(remoteURL, to: destination, expectedGeneration: generation)
            }
        }
        let selection = captureUploadSelection()
        guard selection != nil || snapshotGeneration == nil else {
            error = L10n.tr("请先添加并选择一个上传目标。")
            return nil
        }
        return Task {
            await uploadRemoteURL(remoteURL, to: selection?.destination, expectedGeneration: selection?.generation)
        }
    }

    @discardableResult
    public func reupload(_ record: UploadRecord, to destination: Destination, expectedGeneration: UUID) async -> [UUID] {
        guard let remoteURL = URL(string: record.url), HistoryPreviewRequest.isPublicLink(remoteURL) else {
            error = L10n.tr("此历史记录的链接无法重新下载。")
            return []
        }
        return await uploadRemoteURL(remoteURL, preferredFilename: record.filename, to: destination, expectedGeneration: expectedGeneration)
    }

    @discardableResult
    public func uploadRemoteURL(_ remoteURL: URL, preferredFilename: String? = nil,
                                to capturedDestination: Destination? = nil,
                                expectedGeneration: UUID? = nil) async -> [UUID] {
        guard !Task.isCancelled else { return [] }
        guard HistoryPreviewRequest.isPublicLink(remoteURL) else {
            error = L10n.tr("请输入有效的 HTTP 或 HTTPS 链接。")
            return []
        }
        let initialSelection = captureUploadSelection()
        guard capturedDestination != nil || initialSelection != nil || snapshotGeneration == nil else {
            error = L10n.tr("请先添加并选择一个上传目标。")
            return []
        }
        let requestedDestination = capturedDestination ?? initialSelection?.destination
        let requestedGeneration = expectedGeneration ?? initialSelection?.generation
        if let preparationTask {
            do { try await waitForSharedTask(preparationTask) } catch { return [] }
        } else if !didPrepareStore {
            let preparation = Task { await prepareAutomaticSync() }
            do { try await waitForSharedTask(preparation) } catch { return [] }
        }
        guard !Task.isCancelled else { return [] }
        await refreshForAdmission()
        guard !Task.isCancelled else { return [] }
        guard let generation = snapshotGeneration,
              requestedGeneration == nil || requestedGeneration == generation else {
            error = LibraryError.accountChanged.localizedDescription
            return []
        }
        guard let destination = requestedDestination ?? selectedDestination else {
            error = L10n.tr("请先添加并选择一个上传目标。")
            return []
        }
        guard destinations.contains(where: { $0.id == destination.id && $0.revision == destination.revision }) else {
            error = L10n.tr("上传目标已更改，请重新选择。")
            return []
        }
        let state = configurationState(for: destination)
        guard state == .ready else {
            error = state.uploadIssue
            return []
        }
        let entitlementTask = Task { await entitlements.refreshIfNeeded() }
        do { try await waitForSharedTask(entitlementTask) } catch { return [] }
        guard !Task.isCancelled else { return [] }
        guard entitlements.canUpload else { showPro = true; return [] }

        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("uPicRemoteDownload-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: tempDir) }
        do {
            try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true,
                                                    attributes: [.posixPermissions: 0o700])
            let downloaded = try await downloadRemoteFile(remoteURL, into: tempDir)
            try Task.checkCancellation()
            let fileToUpload = Self.applyPreferredFilename(preferredFilename, to: downloaded)
            let ids = await performUpload([fileToUpload], to: destination, expectedGeneration: generation, checkEntitlements: false)
            if !ids.isEmpty, snapshotGeneration == generation {
                uploadNotice = L10n.tr("已加入上传队列")
            }
            return ids
        } catch is CancellationError {
            return []
        } catch {
            if snapshotGeneration == generation {
                self.error = error.localizedDescription
            }
            return []
        }
    }

    var cancelDownloadTitle: String {
        remoteDownloads.count > 1 ? L10n.tr("取消所有下载") : L10n.tr("取消")
    }

    func cancelRemoteDownloads() {
        for task in remoteDownloads.values { task.cancel() }
    }

    func downloadRemoteFile(_ url: URL, into directory: URL) async throws -> URL {
        let id = UUID()
        let task = Task { [remoteURLDownloader] in
            try Task.checkCancellation()
            return try await remoteURLDownloader(url, directory)
        }
        remoteDownloads[id] = task
        defer { remoteDownloads[id] = nil }
        let result = await withTaskCancellationHandler {
            await task.result
        } onCancel: { task.cancel() }
        guard !task.isCancelled else { throw CancellationError() }
        return try result.get()
    }

    static func applyPreferredFilename(_ preferredFilename: String?, to downloadedURL: URL) -> URL {
        guard let raw = preferredFilename?.trimmingCharacters(in: .whitespacesAndNewlines), !raw.isEmpty else {
            return downloadedURL
        }
        let cleaned = raw
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "\\", with: "_")
            .replacingOccurrences(of: ":", with: "_")
            .filter { !$0.isNewline && $0 != "\0" }
            .trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleaned.isEmpty, !cleaned.hasPrefix(".") else { return downloadedURL }
        let finalName: String
        let preferredExt = (cleaned as NSString).pathExtension
        let downloadedExt = downloadedURL.pathExtension
        if downloadedExt.isEmpty {
            finalName = cleaned
        } else if preferredExt.isEmpty {
            finalName = cleaned + "." + downloadedExt
        } else {
            let sameType: Bool
            if preferredExt.caseInsensitiveCompare(downloadedExt) == .orderedSame {
                sameType = true
            } else if let preferredType = UTType(filenameExtension: preferredExt.lowercased()),
                      let downloadedType = UTType(filenameExtension: downloadedExt.lowercased()) {
                sameType = preferredType == downloadedType
            } else {
                sameType = false
            }
            if sameType {
                finalName = cleaned
            } else {
                let stem = (cleaned as NSString).deletingPathExtension.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !stem.isEmpty, stem != ".", stem != ".." else { return downloadedURL }
                finalName = stem + "." + downloadedExt
            }
        }
        guard finalName != downloadedURL.lastPathComponent else { return downloadedURL }
        let renamed = downloadedURL.deletingLastPathComponent().appendingPathComponent(finalName)
        guard !FileManager.default.fileExists(atPath: renamed.path) else { return downloadedURL }
        if (try? FileManager.default.moveItem(at: downloadedURL, to: renamed)) != nil {
            return renamed
        }
        return downloadedURL
    }
    @discardableResult public func copy(_ text: String) -> Bool {
        guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            error = L10n.tr("没有可复制的链接，请检查自定义模板。")
            return false
        }
        #if os(macOS)
        NSPasteboard.general.clearContents()
        guard NSPasteboard.general.setString(text, forType: .string) else {
            error = L10n.tr("未能复制链接，请重试。")
            return false
        }
        #else
        UIPasteboard.general.string = text
        #endif
        return true
    }
    public func exportHistory() async throws -> Data {
        guard let snapshotGeneration else { throw LibraryError.accountChanged }
        let current = try await store.snapshot(expectedGeneration: snapshotGeneration)
        let encoder = JSONEncoder(); encoder.outputFormatting = [.prettyPrinted, .sortedKeys]; encoder.dateEncodingStrategy = .iso8601
        return try encoder.encode(current.records)
    }
    static func clipboardURLText() -> String? {
        #if os(macOS)
        let board = NSPasteboard.general
        return clipboardURLText(url: board.string(forType: .URL), text: board.string(forType: .string))
        #else
        let board = UIPasteboard.general
        return clipboardURLText(url: board.url?.absoluteString, text: board.string)
        #endif
    }

    nonisolated static func clipboardURLText(url: String?, text: String?) -> String? {
        let values = [url, text].compactMap { $0?.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
        return values.first { publicUploadURL($0) != nil } ?? values.first
    }

    nonisolated static func publicUploadURL(_ text: String) -> URL? {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.rangeOfCharacter(from: .whitespacesAndNewlines) == nil,
              let url = URL(string: trimmed), HistoryPreviewRequest.isPublicLink(url) else { return nil }
        return url
    }

    public func paste(selection: UploadSelection? = nil) async {
        guard !isPasting else { return }
        isPasting = true
        defer { isPasting = false }
        let selection = selection ?? captureUploadSelection()
        guard selection != nil || snapshotGeneration == nil else {
            error = L10n.tr("请先添加并选择一个上传目标。")
            return
        }
        #if os(macOS)
        if let urls = NSPasteboard.general.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL], !urls.isEmpty {
            await upload(urls, to: selection?.destination, expectedGeneration: selection?.generation); return
        }
        #endif
        do {
            #if os(macOS)
            let payload = try await ClipboardImagePayload.readMac()
            #else
            let providers = UIPasteboard.general.itemProviders
            let files = providers.filter { SharedFiles.isClipboardFile($0) }
            if files.contains(where: { $0.hasItemConformingToTypeIdentifier(UTType.fileURL.identifier) }) {
                let urls = try await SharedFiles.receive(providers: files)
                defer { SharedFiles.cleanUp(urls) }
                await upload(urls, to: selection?.destination, expectedGeneration: selection?.generation)
                return
            }
            let payload = try await ClipboardImagePayload.readIOS()
            #endif
            guard let payload else {
                if let text = Self.clipboardURLText(), let url = Self.publicUploadURL(text) {
                    await uploadRemoteURL(url, to: selection?.destination, expectedGeneration: selection?.generation)
                    return
                }
                #if os(iOS)
                if !files.isEmpty {
                    let urls = try await SharedFiles.receive(providers: files)
                    defer { SharedFiles.cleanUp(urls) }
                    await upload(urls, to: selection?.destination, expectedGeneration: selection?.generation)
                    return
                }
                #endif
                error = L10n.tr("剪贴板中没有可上传的文件、图片或链接。")
                return
            }
            let url = try await TemporaryUploadFiles.write(payload.data,
                filename: L10n.tr("剪贴板-\(Self.captureTimestampTag()).\(payload.fileExtension)"))
            defer { TemporaryUploadFiles.cleanUp([url]) }
            guard !Task.isCancelled else { return }
            await upload([url], to: selection?.destination, expectedGeneration: selection?.generation)
        } catch is CancellationError {
            return
        } catch {
            self.error = error.localizedDescription
        }
    }

    public nonisolated static func captureTimestampTag(for date: Date = .now, timeZone: TimeZone = .current) -> String {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = timeZone
        let c = calendar.dateComponents([.year, .month, .day, .hour, .minute, .second], from: date)
        return String(
            format: "%04d%02d%02d-%02d%02d%02d",
            c.year ?? 0, c.month ?? 0, c.day ?? 0,
            c.hour ?? 0, c.minute ?? 0, c.second ?? 0
        )
    }
}
