import UPicLocalization
import SwiftUI
import UniformTypeIdentifiers
import UPicDomain
import UPicPlugins

struct PluginsView: View {
    let model: AppModel
    let isModalSheet: Bool
    let onClose: (() -> Void)?

    init(model: AppModel, isModalSheet: Bool = false, onClose: (() -> Void)? = nil) {
        self.model = model; self.isModalSheet = isModalSheet; self.onClose = onClose
    }

    #if !os(macOS)
    @Environment(\.dynamicTypeSize) var dynamicTypeSize
    #endif
    @State private var viewID = UUID()
    @State var importing = false
    @State var remoteURL = ""
    @State var installing = false
    @State var installationTask: Task<Void, Never>?
    @State var installationRevision = UUID()
    @State var pending: PluginPackage?
    @State var pendingSelection: String?
    @State var repairTarget: PluginRepairTarget?
    @State var installationNotice: String?
    struct UpdateNotice {
        let message: String
        let warning: Bool

        init(_ message: String, warning: Bool = false) {
            self.message = message
            self.warning = warning
        }

        static func batch(installed: Int, approval: Int, failed: Int) -> Self? {
            var messages: [String] = []
            if installed > 0 {
                messages.append(installed == 1 ? L10n.tr("已更新 1 个插件。") : L10n.tr("已更新 \(installed) 个插件。"))
            }
            if approval > 0 {
                messages.append(approval == 1 ? L10n.tr("已下载 1 个插件更新，请确认权限。")
                                : L10n.tr("已下载 \(approval) 个插件更新，请确认权限。"))
            }
            if failed > 0 {
                messages.append(failed == 1 ? L10n.tr("1 个插件更新失败，请稍后重试。")
                                : L10n.tr("\(failed) 个插件更新失败，请稍后重试。"))
            }
            guard !messages.isEmpty else { return nil }
            return Self(messages.joined(separator: "\n"), warning: failed > 0 || approval > 0)
        }
    }

    @State var updateCheckNotice: UpdateNotice?
    @State var optimisticAutomaticUpdates: [String: Bool] = [:]
    @State var busy: Set<String> = []
    @State var authorizationLoadError: String?
    @State var authorizationLoadRevision = UUID()
    let unavailableVersions: Set<String> = []
    var trusted: Set<String> { model.trustedVersionKeys }
    var trustedUpdateSources: [String: PluginUpdateSource] { model.updateSources }
    var trustStateLoaded: Bool { model.hasLoadedPluginInventory && authorizationLoadError == nil }
    var automaticUpdates: [String: Bool] {
        var result: [String: Bool] = Dictionary(
            uniqueKeysWithValues: model.automaticUpdatesEnabledIDs.map { ($0, true) }
        )
        for (id, value) in optimisticAutomaticUpdates {
            result[id] = value
        }
        return result
    }
    @State var batchReview: [PluginPackage] = []
    @State var reviewedVersions: Set<String> = []
    @State var reviewErrors: [String: String] = [:]
    @State var reviewNotices: [String: String] = [:]
    @State var approvingBatch = false
    @State var updatingAllAvailable = false
    @State var deactivating: PluginPackage?
    @State var selectedPlugin: PluginPackage?
    @State var showingURLInstall = false
    @State var sheetError: String?
    @State var urlInstallError: String?

    var isChildSheetPresented: Bool {
        pending != nil || !batchReview.isEmpty || selectedPlugin != nil || showingURLInstall
    }

    enum PermissionMode {
        case loading, inspection, versionApproval, updateSourceApproval
    }

    private var missingDestinations: [Destination] {
        model.destinations.filter { destination in
            !(model.plugins + model.pendingPlugins + model.disabledPlugins).contains { $0.manifest.id == destination.pluginID }
        }
    }

    private var reviewCandidates: [PluginPackage] {
        guard trustStateLoaded else { return [] }
        var seen = Set<String>()
        return PluginDisplayOrder.sorted((model.plugins + model.pendingPlugins).filter {
            !unavailableVersions.contains(versionKey($0)) && !trusted.contains(versionKey($0))
                && seen.insert(versionKey($0)).inserted
        })
    }

    private var availableUpdateEntries: [(plugin: PluginPackage, offer: PluginUpdateOffer)] {
        model.plugins.compactMap { plugin in
            guard let offer = model.availableUpdate(for: plugin) else { return nil }
            return (plugin, offer)
        }
    }

    func latestReviewCandidateKeys(from candidates: [PluginPackage]) -> Set<String> {
        var latestByID: [String: PluginPackage] = [:]
        for plugin in candidates where !unavailableVersions.contains(versionKey(plugin)) {
            let id = plugin.manifest.id
            if let existing = latestByID[id] {
                let isNewer = plugin.manifest.version.compare(existing.manifest.version, options: .numeric) == .orderedDescending
                if isNewer { latestByID[id] = plugin }
            } else {
                latestByID[id] = plugin
            }
        }
        return Set(latestByID.values.map { versionKey($0) })
    }

    var allLatestBatchSelected: Bool {
        let latest = latestReviewCandidateKeys(from: batchReview)
        return !latest.isEmpty && latest.isSubset(of: reviewedVersions)
    }

    func toggleSelectAllBatchReview() {
        let latest = latestReviewCandidateKeys(from: batchReview)
        reviewedVersions = allLatestBatchSelected ? [] : latest
    }

    private func openBatchReview(preselectAll: Bool) {
        reviewErrors = [:]
        batchReview = reviewCandidates
        reviewedVersions = preselectAll ? latestReviewCandidateKeys(from: reviewCandidates) : []
    }

    private func activeVersionBeforeUpgrade(for candidate: PluginPackage) -> String? {
        guard let active = model.plugins.first(where: { $0.manifest.id == candidate.manifest.id }),
              trusted.contains(versionKey(active)),
              active.manifest.version != candidate.manifest.version else {
            return nil
        }
        return active.manifest.version
    }

    private func pendingUpgradeVersion(for plugin: PluginPackage) -> String? {
        if let staged = reviewCandidates.first(where: {
            $0.manifest.id == plugin.manifest.id && $0.manifest.version != plugin.manifest.version
        }) {
            return staged.manifest.version
        }
        return model.availableUpdate(for: plugin)?.version
    }

    var body: some View {
        pageContent
        .fileImporter(
            isPresented: $importing,
            allowedContentTypes: [.upicPlugin],
            allowsMultipleSelection: false,
            onCompletion: { result in
                switch result {
                case .success(let urls):
                    guard let url = urls.first else {
                        repairTarget = nil
                        return
                    }
                    guard AppModel.isPluginPackageFileURL(url) else {
                        model.error = L10n.tr("仅支持安装 .upicplugin 格式的插件包。")
                        repairTarget = nil
                        return
                    }
                    install(url, repair: repairTarget)
                case .failure(let error):
                    let nsError = error as NSError
                    if (error as? CocoaError)?.code != .userCancelled,
                       !(nsError.domain == NSCocoaErrorDomain && nsError.code == NSUserCancelledError) {
                        model.error = error.localizedDescription
                    }
                    repairTarget = nil
                }
            },
            onCancellation: {
                repairTarget = nil
            }
        )
        .sheet(isPresented: Binding(get: { isChildSheetPresented },
            set: { if !$0 { dismissReview(); batchReview = []; selectedPlugin = nil; showingURLInstall = false; repairTarget = nil; sheetError = nil; urlInstallError = nil } })) {
            PluginChildSheetContainer(model: model, error: $sheetError) {
                if let pending { permissionReview(pending) }
                else if !batchReview.isEmpty { batchPermissionReview }
                else if let selectedPlugin { pluginDetails(currentVersion(of: selectedPlugin)) }
                else { urlInstall }
            }
        }
        .task { await loadState() }
        .onAppear {
            model.registerPluginsView(viewID, isModalSheet: isModalSheet)
            consumePendingExternalPluginInstallIfReady()
        }
        .onDisappear {
            model.unregisterPluginsView(viewID)
        }
        .onChange(of: model.pendingExternalPluginInstall) { _, _ in
            consumePendingExternalPluginInstallIfReady()
        }
        #if os(macOS)
        .onChange(of: model.isPluginsTabSelected) { _, _ in
            consumePendingExternalPluginInstallIfReady()
        }
        #endif
        .onChange(of: installing) { _, isInstalling in
            if !isInstalling { consumePendingExternalPluginInstallIfReady() }
        }
        .onChange(of: pending) { _, current in
            if current == nil { consumePendingExternalPluginInstallIfReady() }
        }
        .onChange(of: batchReview.isEmpty) { _, isEmpty in
            if isEmpty { consumePendingExternalPluginInstallIfReady() }
        }
        .confirmationDialog(L10n.tr("停用这个插件？"), isPresented: deactivationBinding(inDetails: false)) {
            deactivationActions
        } message: { Text(L10n.tr("停用后无法发起新上传，已有配置、历史和进行中的任务会保留。")) }
    }

    @ViewBuilder private var pageContent: some View {
        #if os(macOS)
        VStack(alignment: .leading, spacing: 0) {
            HStack(alignment: .center, spacing: 10) {
                MacTintedBadge(symbol: "puzzlepiece.extension.fill", color: .indigo, size: 26)
                Text(L10n.tr("已安装插件")).font(.headline)
                MacMetadataPill(text: L10n.tr("\(model.plugins.count + model.disabledPlugins.count) 个插件"))
                    .fixedSize()
                Spacer()
                Button {
                    checkAllUpdates()
                } label: {
                    if model.isCheckingPluginUpdates {
                        HStack(spacing: 6) {
                            ProgressView().controlSize(.small)
                            Text(L10n.tr("正在检查…"))
                        }
                    } else {
                        Label(L10n.tr("检查更新"), systemImage: "arrow.clockwise")
                    }
                }
                .buttonStyle(.bordered)
                .controlSize(.regular)
                .fixedSize()
                .disabled(model.isCheckingPluginUpdates || updatingAllAvailable || installing)
                .accessibilityIdentifier("plugin.checkAllUpdates")
                installMenu
                    .menuStyle(.button)
                    .buttonStyle(.borderedProminent)
                    .tint(UPicTheme.brandAzure)
                    .controlSize(.regular)
            }
            .padding(.horizontal, MacTheme.pageHorizontalPadding)
            .frame(height: 56)
            .background(Color(nsColor: .windowBackgroundColor))
            Divider()

            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    macPluginSections
                }
                .padding(.horizontal, MacTheme.pageHorizontalPadding)
                .padding(.vertical, 18)
                .frame(maxWidth: 820, alignment: .leading)
                .frame(maxWidth: .infinity, alignment: .center)
            }
            .background(MacCanvasBackground())

            if installing || onClose != nil {
                Divider()
                HStack(spacing: 10) {
                    if installing {
                        ProgressView().controlSize(.small)
                        Text(L10n.tr("正在安装插件…")).font(.callout).foregroundStyle(.secondary)
                        Button(L10n.tr("取消")) { cancelInstallation() }
                            .controlSize(.small)
                            .accessibilityIdentifier("plugin.install.cancel")
                    }
                    Spacer()
                    if let onClose {
                        Button(L10n.tr("完成"), action: onClose).keyboardShortcut(.cancelAction)
                            .accessibilityIdentifier("destination.plugins.done")
                    }
                }
                .padding(.horizontal, MacTheme.pageHorizontalPadding)
                .frame(height: 48)
                .background(Color(nsColor: .windowBackgroundColor))
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        #else
        List { listSections }
            .listStyle(.insetGrouped)
            .iosAllowAppDropThroughList()
            .frame(maxWidth: 760)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
            .background(Color(uiColor: .systemGroupedBackground))
            .navigationTitle(L10n.tr("插件"))
            .toolbar {
                ToolbarItemGroup(placement: .primaryAction) {
                    Button {
                        checkAllUpdates()
                    } label: {
                        if model.isCheckingPluginUpdates {
                            ProgressView()
                        } else {
                            Label(L10n.tr("检查更新"), systemImage: "arrow.clockwise")
                        }
                    }
                    .disabled(model.isCheckingPluginUpdates || updatingAllAvailable || installing)
                    .accessibilityLabel(L10n.tr("检查更新"))
                    .accessibilityIdentifier("plugin.checkAllUpdates")
                    installMenu
                }
            }
            .safeAreaInset(edge: .bottom) {
                if installing {
                    HStack(spacing: 12) {
                        ProgressView()
                            .tint(UPicTheme.brandAzure)
                        Text(L10n.tr("正在安装插件…"))
                            .font(.subheadline.weight(.medium))
                        Spacer()
                        Button { cancelInstallation() } label: {
                            Text(L10n.tr("取消"))
                                .font(.subheadline.weight(.medium))
                                .foregroundStyle(.secondary)
                                .padding(.horizontal, 12)
                                .padding(.vertical, 6)
                                .background(Color.primary.opacity(0.07), in: Capsule())
                        }
                        .buttonStyle(UPicTactileButtonStyle(.compactPill, shape: .capsule, haptic: .warning))
                        .accessibilityIdentifier("plugin.install.cancel")
                    }
                    .padding(.horizontal, 18)
                    .padding(.vertical, 12)
                    .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
                    .overlay {
                        RoundedRectangle(cornerRadius: 18, style: .continuous)
                            .strokeBorder(Color.primary.opacity(0.08), lineWidth: 0.5)
                    }
                    .shadow(color: .black.opacity(0.08), radius: 12, y: 4)
                    .padding(.horizontal, UPicTheme.pageHorizontalPadding)
                    .padding(.bottom, 10)
                }
            }
        #endif
    }

    private var installMenu: some View {
        Menu {
            Button(L10n.tr("从文件安装…"), systemImage: "doc.badge.plus") { beginInstallation(fromURL: false) }
            Button(L10n.tr("从网址安装…"), systemImage: "link") { beginInstallation(fromURL: true) }
        } label: { Label(L10n.tr("安装插件"), systemImage: "plus") }
            .disabled(installing).accessibilityIdentifier("plugin.install")
    }

    #if os(macOS)
    @ViewBuilder private var macPluginSections: some View {
        if let installationNotice {
            DesktopPanelGroup {
                Label {
                    Text(installationNotice)
                        .font(.callout)
                        .fixedSize(horizontal: false, vertical: true)
                } icon: {
                    Image(systemName: "checkmark.circle.fill")
                        .foregroundStyle(.green)
                }
                .accessibilityIdentifier("plugin.install.result")
            }
        }
        if let notice = updateCheckNotice {
            DesktopPanelGroup {
                HStack(spacing: 10) {
                    Image(systemName: notice.warning ? "exclamationmark.triangle.fill" : "checkmark.circle.fill")
                        .foregroundStyle(notice.warning ? Color.orange : Color.green)
                    Text(notice.message)
                        .font(.callout)
                        .fixedSize(horizontal: false, vertical: true)
                    Spacer(minLength: 8)
                    Button { updateCheckNotice = nil } label: {
                        Image(systemName: "xmark")
                            .font(.caption.weight(.semibold))
                    }
                    .buttonStyle(.plain)
                    .foregroundStyle(.secondary)
                    .accessibilityLabel(L10n.tr("关闭提示"))
                }
                .accessibilityIdentifier("plugin.updateCheck.result")
            }
        }
        if !model.pluginIssues.isEmpty {
            VStack(alignment: .leading, spacing: 8) {
                Text(L10n.tr("需要修复")).font(.subheadline.weight(.semibold)).foregroundStyle(.secondary).padding(.horizontal, 4)
                DesktopPanelGroup {
                    ForEach(model.pluginIssues) { issue in
                        if issue.id != model.pluginIssues.first?.id { Divider() }
                        HStack(alignment: .top, spacing: 12) {
                            MacTintedBadge(symbol: "exclamationmark.triangle.fill", color: .orange, size: 32)
                            VStack(alignment: .leading, spacing: 6) {
                                HStack(spacing: 6) {
                                    Text(issue.pluginID ?? issue.bundleName ?? L10n.tr("插件无法读取"))
                                        .font(.callout.weight(.semibold))
                                        .fixedSize(horizontal: false, vertical: true)
                                    if let version = issue.version {
                                        MacMetadataPill(text: "v\(version)", tint: .orange, prominent: true)
                                            .fixedSize()
                                    }
                                }
                                Text(issue.message).font(.callout).foregroundStyle(.secondary)
                                    .fixedSize(horizontal: false, vertical: true)
                                HStack(spacing: 10) {
                                    if let target = repairTarget(for: issue) {
                                        Menu(L10n.tr("重新安装版本 \(target.version)…")) {
                                            Button(L10n.tr("从文件选择原包…")) { beginInstallation(repair: target, fromURL: false) }
                                            Button(L10n.tr("从网址下载原包…")) { beginInstallation(repair: target, fromURL: true) }
                                        }
                                        .controlSize(.small)
                                        .disabled(installing)
                                        .accessibilityIdentifier("plugin.repair.\(target.id)@\(target.version)")
                                    }
                                    if let id = issue.pluginID, !(model.installedPluginVersions[id] ?? []).isEmpty {
                                        repairVersionMenu(id: id).controlSize(.small)
                                    }
                                }
                            }
                        }
                        .accessibilityIdentifier("plugin.issue.\(issue.id)")
                    }
                    if hasRepairTarget {
                        Divider()
                        Text(L10n.tr("请从原发布者重新下载所列版本的原始 .upicplugin 插件包。切换版本只影响新上传，已有任务仍需恢复各自使用的版本。"))
                            .font(.caption).foregroundStyle(.secondary)
                    }
                }
            }
        }
        if authorizationLoadError != nil {
            DesktopPanelGroup { authorizationRecovery }
        }
        if !reviewCandidates.isEmpty {
            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    Text(L10n.tr("待确认")).font(.subheadline.weight(.semibold)).foregroundStyle(.secondary)
                    Spacer()
                    if reviewCandidates.count >= 2 {
                        Button(L10n.tr("全部确认（\(reviewCandidates.count)）"), systemImage: "checkmark.shield") {
                            openBatchReview(preselectAll: true)
                        }
                        .controlSize(.small)
                        .accessibilityIdentifier("plugin.review.all")
                    }
                }.padding(.horizontal, 4)
                VStack(spacing: 0) {
                    ForEach(reviewCandidates, id: \.directory) { plugin in
                        if plugin.directory != reviewCandidates.first?.directory { Divider().padding(.horizontal, 16) }
                        let previousVersion = activeVersionBeforeUpgrade(for: plugin)
                        Button { review(plugin) } label: {
                            HStack(spacing: 10) {
                                pluginRow(plugin, versionOverride: previousVersion.map { "v\($0) → v\(plugin.manifest.version)" })
                                MacMetadataPill(
                                    text: previousVersion != nil ? L10n.tr("待确认更新") : L10n.tr("待确认"),
                                    symbol: previousVersion != nil ? "arrow.up.circle.fill" : "exclamationmark.shield.fill",
                                    tint: .orange,
                                    prominent: true
                                )
                                .fixedSize()
                                Image(systemName: "chevron.right").font(.caption2.weight(.semibold)).foregroundStyle(.tertiary)
                            }
                            .padding(.horizontal, 12)
                            .padding(.vertical, 10)
                        }
                        .buttonStyle(MacRowButtonStyle(cornerRadius: 8))
                        .padding(.horizontal, 4)
                        .padding(.vertical, 2)
                        .accessibilityIdentifier("plugin.review.\(versionKey(plugin))")
                    }
                }
                .macFlagshipCard(radius: MacTheme.cardRadius)
            }
        }
        if !availableUpdateEntries.isEmpty {
            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    Text(L10n.tr("有可用更新")).font(.subheadline.weight(.semibold)).foregroundStyle(.secondary)
                    Spacer()
                    if availableUpdateEntries.count >= 2 {
                        Button {
                            updateAllAvailablePlugins()
                        } label: {
                            HStack(spacing: 5) {
                                if updatingAllAvailable {
                                    ProgressView().controlSize(.mini)
                                } else {
                                    Image(systemName: "arrow.down.circle")
                                }
                                Text(L10n.tr("全部更新（\(availableUpdateEntries.count)）"))
                            }
                        }
                        .controlSize(.small)
                        .disabled(updatingAllAvailable || model.isCheckingPluginUpdates)
                        .accessibilityIdentifier("plugin.availableUpdate.all")
                    }
                }.padding(.horizontal, 4)
                VStack(spacing: 0) {
                    ForEach(availableUpdateEntries, id: \.plugin.manifest.id) { entry in
                        if entry.plugin.manifest.id != availableUpdateEntries.first?.plugin.manifest.id {
                            Divider().padding(.horizontal, 16)
                        }
                        HStack(spacing: 10) {
                            pluginRow(entry.plugin, versionOverride: "v\(entry.plugin.manifest.version) → v\(entry.offer.version)")
                                .padding(.horizontal, 10)
                                .padding(.vertical, 8)
                            Button {
                                checkForUpdate(entry.plugin)
                            } label: {
                                if busy.contains(entry.plugin.manifest.id) {
                                    ProgressView().controlSize(.small)
                                } else {
                                    Text(L10n.tr("更新"))
                                }
                            }
                            .buttonStyle(.borderedProminent)
                            .tint(UPicTheme.brandAzure)
                            .controlSize(.small)
                            .fixedSize()
                            .disabled(updatingAllAvailable || busy.contains(entry.plugin.manifest.id))
                            .accessibilityIdentifier("plugin.availableUpdate.\(entry.plugin.manifest.id)")
                        }
                        .padding(.leading, 4)
                        .padding(.trailing, 14)
                        .padding(.vertical, 2)
                    }
                }
                .macFlagshipCard(radius: MacTheme.cardRadius)
            }
        }
        if !missingDestinations.isEmpty {
            VStack(alignment: .leading, spacing: 8) {
                Text(L10n.tr("尚未安装")).font(.subheadline.weight(.semibold)).foregroundStyle(.secondary).padding(.horizontal, 4)
                DesktopPanelGroup {
                    ForEach(missingDestinations) { destination in
                        if destination.id != missingDestinations.first?.id { Divider() }
                        missingPlugin(destination)
                    }
                }
            }
        }
        let activePlugins = model.plugins.filter { !trustStateLoaded || trusted.contains(versionKey($0)) }
        if !activePlugins.isEmpty {
            VStack(alignment: .leading, spacing: 8) {
                if !reviewCandidates.isEmpty || !availableUpdateEntries.isEmpty || !model.disabledPlugins.isEmpty {
                    Text(L10n.tr("已启用")).font(.subheadline.weight(.semibold)).foregroundStyle(.secondary).padding(.horizontal, 4)
                }
                VStack(spacing: 0) {
                    ForEach(activePlugins, id: \.manifest.id) { plugin in
                        if plugin.manifest.id != activePlugins.first?.manifest.id { Divider().padding(.horizontal, 16) }
                        installedPlugin(plugin)
                            .padding(.horizontal, 6)
                            .padding(.vertical, 4)
                    }
                }
                .macFlagshipCard(radius: MacTheme.cardRadius)
            }
        }
        if !model.disabledPlugins.isEmpty {
            VStack(alignment: .leading, spacing: 8) {
                Text(L10n.tr("已停用")).font(.subheadline.weight(.semibold)).foregroundStyle(.secondary).padding(.horizontal, 4)
                VStack(spacing: 0) {
                    ForEach(model.disabledPlugins, id: \.manifest.id) { plugin in
                        if plugin.manifest.id != model.disabledPlugins.first?.manifest.id { Divider().padding(.horizontal, 16) }
                        HStack(spacing: 10) {
                            Button { selectedPlugin = plugin } label: {
                                HStack(spacing: 10) {
                                    detailRowLabel(plugin, showsDisclosure: false)
                                    MacMetadataPill(text: L10n.tr("已停用"))
                                        .fixedSize()
                                }
                                .padding(.horizontal, 10)
                                .padding(.vertical, 6)
                            }
                            .buttonStyle(MacRowButtonStyle(cornerRadius: 8))
                            Button(L10n.tr("启用")) {
                                Task { _ = await model.setPluginEnabled(id: plugin.manifest.id, enabled: true); await refresh() }
                            }
                            .controlSize(.small)
                            .fixedSize()
                            .disabled(busy.contains(plugin.manifest.id))
                            .accessibilityIdentifier("plugin.enable.\(plugin.manifest.id)")
                        }
                        .padding(.leading, 6)
                        .padding(.trailing, 14)
                        .padding(.vertical, 4)
                    }
                }
                .macFlagshipCard(radius: MacTheme.cardRadius)
            }
        }
    }
    #endif

    #if !os(macOS)
    @ViewBuilder private var listSections: some View {
        if let installationNotice {
            Section {
                Label {
                    Text(installationNotice)
                        .font(.callout)
                        .fixedSize(horizontal: false, vertical: true)
                } icon: {
                    Image(systemName: "checkmark.circle.fill")
                        .foregroundStyle(.green)
                }
                .accessibilityIdentifier("plugin.install.result")
            }
        }
        if let notice = updateCheckNotice {
            Section {
                HStack(spacing: 10) {
                    Image(systemName: notice.warning ? "exclamationmark.triangle.fill" : "checkmark.circle.fill")
                        .foregroundStyle(notice.warning ? Color.orange : Color.green)
                    Text(notice.message)
                        .font(.callout)
                        .fixedSize(horizontal: false, vertical: true)
                    Spacer(minLength: 8)
                    Button { updateCheckNotice = nil } label: {
                        Image(systemName: "xmark.circle.fill")
                            .foregroundStyle(.tertiary)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(L10n.tr("关闭提示"))
                }
                .accessibilityIdentifier("plugin.updateCheck.result")
            }
        }
        if !model.pluginIssues.isEmpty {
            Section {
                ForEach(model.pluginIssues) { issue in
                    HStack(alignment: .top, spacing: 12) {
                        IOSTintedSymbolBadge(symbol: "exclamationmark.triangle.fill", color: .orange, size: 36)
                        VStack(alignment: .leading, spacing: 6) {
                            ViewThatFits(in: .horizontal) {
                                HStack(spacing: 6) {
                                    Text(issue.pluginID ?? issue.bundleName ?? L10n.tr("插件无法读取"))
                                        .font(.subheadline.weight(.semibold))
                                        .fixedSize(horizontal: true, vertical: false)
                                    if let version = issue.version {
                                        IOSMetadataPill(text: "v\(version)", tint: .orange, prominent: true)
                                            .fixedSize()
                                    }
                                }
                                VStack(alignment: .leading, spacing: 4) {
                                    Text(issue.pluginID ?? issue.bundleName ?? L10n.tr("插件无法读取"))
                                        .font(.subheadline.weight(.semibold))
                                        .fixedSize(horizontal: false, vertical: true)
                                    if let version = issue.version {
                                        IOSMetadataPill(text: "v\(version)", tint: .orange, prominent: true)
                                            .fixedSize()
                                    }
                                }
                            }
                            Text(issue.message)
                                .font(.footnote)
                                .foregroundStyle(.secondary)
                                .fixedSize(horizontal: false, vertical: true)
                            if let target = repairTarget(for: issue) {
                                Menu(L10n.tr("重新安装版本 \(target.version)…")) {
                                    Button(L10n.tr("从文件选择原包…")) { beginInstallation(repair: target, fromURL: false) }
                                    Button(L10n.tr("从网址下载原包…")) { beginInstallation(repair: target, fromURL: true) }
                                }
                                .buttonStyle(.bordered)
                                .buttonBorderShape(.capsule)
                                .controlSize(.small)
                                .tint(UPicTheme.brandAzure)
                                .fixedSize()
                                .disabled(installing)
                                .accessibilityIdentifier("plugin.repair.\(target.id)@\(target.version)")
                            }
                            if let id = issue.pluginID, !(model.installedPluginVersions[id] ?? []).isEmpty {
                                repairVersionMenu(id: id)
                            }
                        }
                    }
                    .padding(.vertical, 4)
                    .accessibilityIdentifier("plugin.issue.\(issue.id)")
                }
                if hasRepairTarget {
                    Text(L10n.tr("请从原发布者重新下载所列版本的原始 .upicplugin 插件包。切换版本只影响新上传，已有任务仍需恢复各自使用的版本。"))
                        .font(.caption).foregroundStyle(.secondary)
                }
                installMenu
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                    .fixedSize()
            } header: { Text(L10n.tr("需要修复")) }
        }
        if authorizationLoadError != nil {
            Section { authorizationRecovery }
        }
        if !missingDestinations.isEmpty {
            Section {
                ForEach(missingDestinations) { destination in missingPlugin(destination) }
            } header: { Text(L10n.tr("尚未安装")) }
        }
        if !reviewCandidates.isEmpty {
            Section {
                ForEach(reviewCandidates, id: \.directory) { plugin in
                    let previousVersion = activeVersionBeforeUpgrade(for: plugin)
                    Button { review(plugin) } label: {
                        HStack(spacing: 8) {
                            pluginRow(plugin, versionOverride: previousVersion.map { "v\($0) → v\(plugin.manifest.version)" })
                            IOSMetadataPill(
                                text: previousVersion != nil ? L10n.tr("待确认更新") : L10n.tr("待确认"),
                                symbol: previousVersion != nil ? "arrow.up.circle.fill" : "exclamationmark.shield.fill",
                                tint: .orange,
                                prominent: true
                            )
                            .fixedSize()
                            Image(systemName: "chevron.right").font(.caption2.weight(.semibold)).foregroundStyle(.tertiary)
                        }
                        .frame(minHeight: 44)
                        .contentShape(Rectangle())
                    }
                    .tint(.primary)
                    .accessibilityIdentifier("plugin.review.\(versionKey(plugin))")
                    .listRowInsets(EdgeInsets(top: 8, leading: 16, bottom: 8, trailing: 12))
                }
            } header: {
                HStack {
                    Text(L10n.tr("待确认"))
                    Spacer()
                    if reviewCandidates.count >= 2 {
                        Button(L10n.tr("全部确认（\(reviewCandidates.count)）")) {
                            openBatchReview(preselectAll: true)
                        }
                        .font(.subheadline.weight(.medium))
                        .textCase(nil)
                        .accessibilityIdentifier("plugin.review.all")
                    }
                }
            }
        }
        if !availableUpdateEntries.isEmpty {
            Section {
                ForEach(availableUpdateEntries, id: \.plugin.manifest.id) { entry in
                    HStack(spacing: 10) {
                        pluginRow(entry.plugin, versionOverride: "v\(entry.plugin.manifest.version) → v\(entry.offer.version)")
                        Button {
                            checkForUpdate(entry.plugin)
                        } label: {
                            Group {
                                if busy.contains(entry.plugin.manifest.id) {
                                    ProgressView()
                                        .tint(.white)
                                        .controlSize(.small)
                                } else {
                                    Text(L10n.tr("更新"))
                                        .font(.subheadline.weight(.medium))
                                        .foregroundStyle(.white)
                                }
                            }
                            .padding(.horizontal, 14)
                            .padding(.vertical, 6)
                            .background(UPicTheme.brandAzure, in: Capsule())
                        }
                        .buttonStyle(UPicTactileButtonStyle(.compactPill, shape: .capsule, haptic: .lightImpact))
                        .fixedSize()
                        .disabled(updatingAllAvailable || busy.contains(entry.plugin.manifest.id))
                        .accessibilityIdentifier("plugin.availableUpdate.\(entry.plugin.manifest.id)")
                    }
                    .listRowInsets(EdgeInsets(top: 8, leading: 16, bottom: 8, trailing: 12))
                }
            } header: {
                HStack {
                    Text(L10n.tr("有可用更新"))
                    Spacer()
                    if availableUpdateEntries.count >= 2 {
                        Button {
                            updateAllAvailablePlugins()
                        } label: {
                            HStack(spacing: 5) {
                                if updatingAllAvailable {
                                    ProgressView().controlSize(.mini)
                                }
                                Text(L10n.tr("全部更新（\(availableUpdateEntries.count)）"))
                            }
                        }
                        .font(.subheadline.weight(.medium))
                        .textCase(nil)
                        .disabled(updatingAllAvailable || model.isCheckingPluginUpdates)
                        .accessibilityIdentifier("plugin.availableUpdate.all")
                    }
                }
            }
        }
        Section {
            ForEach(model.plugins.filter { !trustStateLoaded || trusted.contains(versionKey($0)) }, id: \.manifest.id) { plugin in installedPlugin(plugin) }
        } header: {
            Text(L10n.tr("已启用"))
        }
        if !model.disabledPlugins.isEmpty {
            Section {
                ForEach(model.disabledPlugins, id: \.manifest.id) { plugin in
                    HStack(spacing: 12) {
                        Button { selectedPlugin = plugin } label: { detailRowLabel(plugin, showsDisclosure: false) }
                            .buttonStyle(UPicTactileButtonStyle(.listRow, cornerRadius: 10))
                        Button {
                            Task { _ = await model.setPluginEnabled(id: plugin.manifest.id, enabled: true); await refresh() }
                        } label: {
                            Text(L10n.tr("启用"))
                                .font(.subheadline.weight(.medium))
                                .foregroundStyle(UPicTheme.brandAzure)
                                .padding(.horizontal, 12)
                                .padding(.vertical, 6)
                                .background(UPicTheme.brandAzure.opacity(0.12), in: Capsule())
                        }
                        .buttonStyle(UPicTactileButtonStyle(.compactPill, shape: .capsule, haptic: .lightImpact))
                        .fixedSize()
                        .disabled(busy.contains(plugin.manifest.id))
                        .accessibilityIdentifier("plugin.enable.\(plugin.manifest.id)")
                    }
                    .listRowInsets(EdgeInsets(top: 8, leading: 16, bottom: 8, trailing: 12))
                }
            } header: { Text(L10n.tr("已停用")) }
        }
    }
    #endif

    func pluginRow(_ plugin: PluginPackage, versionOverride: String? = nil, showsUpdatePill: Bool = false) -> some View {
        let versionText = versionOverride ?? "v\(plugin.manifest.version)"
        let upgradeVersion = showsUpdatePill ? pendingUpgradeVersion(for: plugin) : nil
        return Group {
        #if os(iOS)
        HStack(spacing: 12) {
            ZStack {
                RoundedRectangle(cornerRadius: 11, style: .continuous)
                    .fill(UPicTheme.elevatedSurface)
                    .frame(width: 42, height: 42)
                StorageServiceIcon(service: .identify(plugin), size: 26)
            }
            VStack(alignment: .leading, spacing: 4) {
                Text(plugin.localizedManifest().name)
                    .font(.body.weight(.semibold))
                    .foregroundStyle(.primary)
                    .fixedSize(horizontal: false, vertical: true)
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: 6) {
                        IOSMetadataPill(
                            text: plugin.isBundled ? L10n.tr("内置") : L10n.tr("第三方"),
                            tint: plugin.isBundled ? UPicTheme.brandAzure : .indigo,
                            prominent: true
                        )
                        .fixedSize()
                        Text(versionText)
                            .font(.caption.monospacedDigit())
                            .foregroundStyle(.secondary)
                            .fixedSize()
                        if let upgradeVersion {
                            IOSMetadataPill(text: L10n.tr("可更新 v\(upgradeVersion)"), tint: .orange, prominent: true)
                                .fixedSize()
                        }
                    }
                    VStack(alignment: .leading, spacing: 4) {
                        HStack(spacing: 6) {
                            IOSMetadataPill(
                                text: plugin.isBundled ? L10n.tr("内置") : L10n.tr("第三方"),
                                tint: plugin.isBundled ? UPicTheme.brandAzure : .indigo,
                                prominent: true
                            )
                            .fixedSize()
                            Text(versionText)
                                .font(.caption.monospacedDigit())
                                .foregroundStyle(.secondary)
                                .fixedSize()
                        }
                        if let upgradeVersion {
                            IOSMetadataPill(text: L10n.tr("可更新 v\(upgradeVersion)"), tint: .orange, prominent: true)
                                .fixedSize()
                        }
                    }
                }
            }
            Spacer(minLength: 8)
        }
        .padding(.vertical, 4)
        .contentShape(Rectangle())
        #else
        HStack(spacing: 14) {
            MacServiceIconTile(service: .identify(plugin), tileSize: 40, iconSize: 24)
            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 7) {
                    Text(plugin.localizedManifest().name)
                        .font(.body.weight(.semibold))
                        .foregroundStyle(.primary)
                        .fixedSize(horizontal: false, vertical: true)
                    MacMetadataPill(
                        text: plugin.isBundled ? L10n.tr("内置") : L10n.tr("第三方"),
                        tint: plugin.isBundled ? UPicTheme.brandAzure : .indigo,
                        prominent: true
                    )
                    .fixedSize()
                    Text(versionText)
                        .font(.caption.monospacedDigit())
                        .foregroundStyle(.secondary)
                        .fixedSize()
                    if let upgradeVersion {
                        MacMetadataPill(text: L10n.tr("可更新 v\(upgradeVersion)"), tint: .orange, prominent: true)
                            .fixedSize()
                    }
                }
                let desc = serviceDescription(plugin)
                if !desc.isEmpty {
                    Text(desc)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
            }
            Spacer(minLength: 8)
        }
        .padding(.vertical, 2)
        .contentShape(Rectangle())
        #endif
        }
    }

    private func installedPlugin(_ plugin: PluginPackage) -> some View {
        HStack(spacing: 4) {
            Button { selectedPlugin = plugin } label: {
                detailRowLabel(plugin, showsDisclosure: false, showsUpdatePill: true)
                    #if os(macOS)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 6)
                    #endif
            }
            #if os(iOS)
            .buttonStyle(UPicTactileButtonStyle(.listRow, cornerRadius: 10))
            #else
            .buttonStyle(MacRowButtonStyle(cornerRadius: 8))
            #endif
            .accessibilityIdentifier("plugin.details.\(plugin.manifest.id)")
            .accessibilityHint(L10n.tr("查看插件详情"))
            Menu {
                Button(L10n.tr("插件详情")) { selectedPlugin = plugin }
                Button(L10n.tr("查看当前版本权限")) { review(plugin) }
                versionMenu(plugin)
                Button(L10n.tr("停用插件"), role: .destructive) { deactivating = plugin }
            } label: {
                #if os(iOS)
                Image(systemName: "ellipsis")
                    .font(.body.weight(.semibold)).foregroundStyle(Color.secondary)
                    .frame(width: 44, height: 44).contentShape(Circle())
                #else
                Image(systemName: "ellipsis.circle")
                    .foregroundStyle(.secondary)
                    .frame(width: 28, height: 28).contentShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
                #endif
            }
            .menuStyle(.button)
            .menuIndicator(.hidden)
            #if os(iOS)
            .buttonStyle(UPicPassivePressButtonStyle(.compactPill, shape: .circle))
            #else
            .buttonStyle(MacMenuPressStyle(cornerRadius: 6, hoverTint: nil))
            #endif
            .fixedSize()
            .accessibilityLabel(L10n.tr("管理插件"))
            .disabled(busy.contains(plugin.manifest.id))
            .accessibilityIdentifier("plugin.manage.\(plugin.manifest.id)")
        }
        #if os(iOS)
        .listRowInsets(EdgeInsets(top: 8, leading: 16, bottom: 8, trailing: 12))
        #endif
    }

    private func detailRowLabel(_ plugin: PluginPackage, showsDisclosure: Bool = true, showsUpdatePill: Bool = false) -> some View {
        HStack(spacing: 8) {
            pluginRow(plugin, showsUpdatePill: showsUpdatePill)
            #if os(iOS)
            if showsDisclosure {
                Image(systemName: "chevron.right").font(.caption2.weight(.semibold)).foregroundStyle(.tertiary)
            }
            #endif
        }
        #if os(iOS)
        .frame(minHeight: 44)
        #endif
        .contentShape(Rectangle())
    }

    private func currentVersion(of plugin: PluginPackage) -> PluginPackage {
        (model.plugins + model.disabledPlugins).first { $0.manifest.id == plugin.manifest.id } ?? plugin
    }

    @ViewBuilder func versionMenu(_ plugin: PluginPackage) -> some View {
        let installed = model.installedPluginVersions[plugin.manifest.id] ?? []
        if installed.count > 1 {
            Menu(L10n.tr("切换已安装版本")) {
                ForEach(installed, id: \.directory) { candidate in
                    if unavailableVersions.contains(versionKey(candidate)) {
                        Button(L10n.tr("\(candidate.manifest.version) · 暂不可用")) { }.disabled(true)
                    } else if trusted.contains(versionKey(candidate)) {
                        Button(candidate.manifest.version + (candidate.manifest.version == plugin.manifest.version ? L10n.tr(" · 当前版本") : "")) {
                            Task {
                                let selected = await model.selectPluginVersion(id: plugin.manifest.id, version: candidate.manifest.version)
                                if !selected { consumeModelErrorIntoChildSheetIfNeeded() }
                                await refresh()
                            }
                        }.disabled(candidate.manifest.version == plugin.manifest.version)
                    } else { Button(L10n.tr("\(candidate.manifest.version) · 先审核权限")) { review(candidate, useAfterApproval: true) } }
                }
            }.disabled(!trustStateLoaded || busy.contains(plugin.manifest.id))
        }
    }

    func deactivationBinding(inDetails: Bool) -> Binding<Bool> {
        Binding(get: { deactivating != nil && (selectedPlugin != nil) == inDetails },
                set: { if !$0 { deactivating = nil } })
    }

    @ViewBuilder var deactivationActions: some View {
        if let plugin = deactivating {
            Button(L10n.tr("停用 \(plugin.localizedManifest().name)"), role: .destructive) {
                Task {
                    let disabled = await model.setPluginEnabled(id: plugin.manifest.id, enabled: false)
                    deactivating = nil
                    if disabled { selectedPlugin = nil }
                    else { consumeModelErrorIntoChildSheetIfNeeded() }
                    await refresh()
                }
            }
        }
    }

    func serviceDescription(_ plugin: PluginPackage) -> String {
        plugin.localizedManifest().description
    }

    private func missingPlugin(_ destination: Destination) -> some View {
        DisclosureGroup {
            LabeledContent(L10n.tr("插件标识"), value: destination.pluginID).textSelection(.enabled)
            if let version = destination.configuredPluginVersion { LabeledContent(L10n.tr("配置版本"), value: version) }
            if let source = destination.pluginSourceURL, let url = packageURL(source) {
                Button(L10n.tr("从已保存的来源安装")) { install(url, expectedID: destination.pluginID) }.disabled(installing)
                Text(url.host ?? "").font(.caption).foregroundStyle(.secondary)
            } else {
                Text(L10n.tr("没有可恢复的 HTTPS 来源，请从 .upicplugin 插件包或发布者提供的地址安装。"))
                    .font(.caption).foregroundStyle(.secondary)
            }
            if let message = model.pluginUpdateMessages[destination.pluginID] {
                Text(message).font(.caption).foregroundStyle(.secondary)
            }
        } label: {
            HStack(spacing: 12) {
                #if os(iOS)
                ZStack {
                    RoundedRectangle(cornerRadius: 11, style: .continuous)
                        .fill(UPicTheme.elevatedSurface)
                        .frame(width: 42, height: 42)
                    StorageServiceIcon(service: .identify(destination), size: 26)
                }
                #else
                MacServiceIconTile(service: .identify(destination), tileSize: 40, iconSize: 24)
                #endif
                VStack(alignment: .leading, spacing: 3) {
                    Text(destination.name).fontWeight(.medium)
                    Text(L10n.tr("此上传目标需要安装插件")).font(.caption).foregroundStyle(.secondary)
                }
            }.padding(.vertical, 3)
        }
    }

    func declaredUpdateSource(_ plugin: PluginPackage) -> PluginUpdateSource? {
        PluginReviewAuthorization.declaredUpdateSource(plugin)
    }

    func hasTrustedUpdateSource(_ plugin: PluginPackage) -> Bool {
        guard let declared = declaredUpdateSource(plugin) else { return false }
        return trustedUpdateSources[plugin.manifest.id] == declared
    }

    func isDisabled(_ plugin: PluginPackage) -> Bool {
        model.disabledPlugins.contains { $0.manifest.id == plugin.manifest.id }
    }

    func updatesUnavailable(_ plugin: PluginPackage) -> Bool {
        !trustStateLoaded || unavailableVersions.contains(versionKey(plugin)) || isDisabled(plugin) || busy.contains(plugin.manifest.id)
    }

    func updateAvailabilityMessage(_ plugin: PluginPackage) -> String? {
        if isDisabled(plugin) { return L10n.tr("重新启用插件后可检查更新。") }
        if !hasTrustedUpdateSource(plugin) {
            return L10n.tr("自动更新需要先核对并信任更新来源。")
        }
        return nil
    }

    func permissionMode(_ plugin: PluginPackage) -> PermissionMode {
        guard trustStateLoaded, !unavailableVersions.contains(versionKey(plugin)) else { return .loading }
        guard trusted.contains(versionKey(plugin)) else { return .versionApproval }
        let selected = (model.plugins + model.disabledPlugins).first { $0.manifest.id == plugin.manifest.id }
        if !isDisabled(plugin), selected?.manifest.version == plugin.manifest.version,
           declaredUpdateSource(plugin) != nil, !hasTrustedUpdateSource(plugin) {
            return .updateSourceApproval
        }
        return .inspection
    }

    func permissionExplanation(_ plugin: PluginPackage) -> String {
        if let notice = reviewNotices[versionKey(plugin)] { return notice }
        if pendingSelection == versionKey(plugin) {
            return L10n.tr("确认后新上传将改用版本 \(plugin.manifest.version) 并关闭自动更新，已有任务不受影响。请核对以下权限。")
        }
        switch permissionMode(plugin) {
        case .loading:
            return authorizationLoadError ?? L10n.tr("正在读取本机授权状态。")
        case .inspection:
            return L10n.tr("此版本已在本机授权，可读取对应目标的凭据并向已声明的地址发送上传请求。")
        case .versionApproval:
            return L10n.tr("发布者名称由插件声明。授权后插件可读取对应目标的凭据并向所列地址发送上传请求，请仅授权你信任的来源。")
        case .updateSourceApproval:
            return L10n.tr("此版本已在本机授权。确认后将信任下方更新来源；新增权限仍需再次审核。")
        }
    }

    @ViewBuilder func permissionConfirmation(_ plugin: PluginPackage) -> some View {
        if pendingSelection == versionKey(plugin), permissionMode(plugin) != .loading {
            Button(trusted.contains(versionKey(plugin)) ? L10n.tr("使用版本 \(plugin.manifest.version)") : L10n.tr("信任并使用 \(plugin.manifest.version)")) {
                trust(plugin)
            }
            #if os(macOS)
            .buttonStyle(.borderedProminent).tint(UPicTheme.brandAzure)
            #endif
            .disabled(busy.contains(plugin.manifest.id))
            .accessibilityIdentifier("plugin.permissions.authorize")
        } else {
            switch permissionMode(plugin) {
            case .loading:
                if authorizationLoadError != nil || unavailableVersions.contains(versionKey(plugin)) { authorizationRetry }
                else { ProgressView().controlSize(.small).accessibilityLabel(L10n.tr("正在读取授权状态")) }
            case .inspection:
                Button(L10n.tr("完成")) { dismissReview() }
                    #if os(macOS)
                    .buttonStyle(.borderedProminent).tint(UPicTheme.brandAzure)
                    #endif
                    .keyboardShortcut(.defaultAction)
                    .accessibilityIdentifier("plugin.permissions.done")
            case .versionApproval, .updateSourceApproval:
                let sourceOnly = permissionMode(plugin) == .updateSourceApproval
                Button(sourceOnly ? L10n.tr("信任此更新来源") : declaredUpdateSource(plugin) == nil ? L10n.tr("信任此版本") : L10n.tr("信任版本与更新来源")) {
                    trust(plugin)
                }
                #if os(macOS)
                .buttonStyle(.borderedProminent).tint(UPicTheme.brandAzure)
                #endif
                .disabled(busy.contains(plugin.manifest.id))
                .accessibilityIdentifier("plugin.permissions.authorize")
            }
        }
    }

    private var authorizationRetry: some View {
        Button(L10n.tr("重试")) { Task { await loadState() } }
            .accessibilityLabel(L10n.tr("重新读取插件授权状态"))
            .accessibilityIdentifier("plugin.authorization.retry")
    }

    @ViewBuilder var authorizationRecovery: some View {
        if let authorizationLoadError {
            #if os(iOS)
            HStack(alignment: .top, spacing: 12) {
                IOSTintedSymbolBadge(symbol: "exclamationmark.shield.fill", color: .orange, size: 36)
                VStack(alignment: .leading, spacing: 8) {
                    Text(authorizationLoadError)
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                        .accessibilityElement(children: .ignore).accessibilityLabel(authorizationLoadError)
                        .accessibilityIdentifier("plugin.authorization.error")
                    Button { Task { await loadState() } } label: {
                        Text(L10n.tr("重试"))
                            .font(.subheadline.weight(.medium))
                            .foregroundStyle(UPicTheme.brandAzure)
                            .padding(.horizontal, 14)
                            .padding(.vertical, 6)
                            .background(UPicTheme.brandAzure.opacity(0.12), in: Capsule())
                    }
                    .buttonStyle(UPicTactileButtonStyle(.compactPill, shape: .capsule, haptic: .lightImpact))
                    .accessibilityLabel(L10n.tr("重新读取插件授权状态"))
                    .accessibilityIdentifier("plugin.authorization.retry")
                }
            }
            .padding(.vertical, 4)
            #else
            HStack(alignment: .center, spacing: 12) {
                MacTintedBadge(symbol: "exclamationmark.shield.fill", color: .orange, size: 30)
                Text(authorizationLoadError)
                    .font(.callout).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityElement(children: .ignore).accessibilityLabel(authorizationLoadError)
                    .accessibilityIdentifier("plugin.authorization.error")
                Spacer(minLength: 8)
                authorizationRetry.controlSize(.small)
            }
            #endif
        }
    }

    func versionKey(_ plugin: PluginPackage) -> String { plugin.manifest.id + "@" + plugin.manifest.version }

    func review(_ plugin: PluginPackage, useAfterApproval: Bool = false) {
        pendingSelection = useAfterApproval ? versionKey(plugin) : nil
        reviewNotices.removeValue(forKey: versionKey(plugin))
        pending = plugin
    }

    func discard(_ plugin: PluginPackage) {
        let id = plugin.manifest.id
        let version = plugin.manifest.version
        guard !busy.contains(id), let generation = model.snapshotGeneration else { return }
        busy.insert(id)
        Task {
            defer { busy.remove(id) }
            do {
                let jobs = try await model.store.jobs(expectedGeneration: generation)
                try await model.catalog.removeUntrustedOrStaged(id: id, version: version, jobs: jobs)
                if model.availablePluginUpdates[id]?.version == version {
                    model.availablePluginUpdates.removeValue(forKey: id)
                }
                model.pluginUpdateMessages.removeValue(forKey: id)
                reviewNotices.removeValue(forKey: versionKey(plugin))
                if selectedPlugin == plugin { selectedPlugin = nil }
                dismissReview()
                await refresh()
            } catch {
                sheetError = error.localizedDescription
            }
        }
    }

    func dismissReview() { pending = nil; pendingSelection = nil }

    private var hasRepairTarget: Bool {
        model.pluginIssues.contains { repairTarget(for: $0) != nil }
    }

    private func repairTarget(for issue: PluginCatalogIssue) -> PluginRepairTarget? {
        guard PluginRepairTarget.canReinstall(for: issue.reason),
              let id = issue.pluginID, let version = issue.version else { return nil }
        let name = model.installedPluginVersions[id]?.first?.localizedManifest().name ?? issue.bundleName ?? id
        return PluginRepairTarget(id: id, version: version, name: name)
    }

    private func beginInstallation(repair: PluginRepairTarget? = nil, fromURL: Bool) {
        guard !installing else { return }
        repairTarget = repair
        installationNotice = nil
        urlInstallError = nil
        if fromURL { remoteURL = ""; showingURLInstall = true }
        else { importing = true }
    }

    private func repairVersionMenu(id: String) -> some View {
        Menu(L10n.tr("选择其他已安装版本")) {
            ForEach(model.installedPluginVersions[id] ?? [], id: \.directory) { candidate in
                Button(candidate.manifest.version + (trusted.contains(versionKey(candidate)) ? "" : L10n.tr(" · 先审核权限"))) {
                    if trusted.contains(versionKey(candidate)) {
                        Task { _ = await model.selectPluginVersion(id: id, version: candidate.manifest.version); await refresh() }
                    } else { review(candidate, useAfterApproval: true) }
                }.disabled(unavailableVersions.contains(versionKey(candidate)))
            }
        }
        #if os(iOS)
        .buttonStyle(.bordered)
        .controlSize(.small)
        .fixedSize()
        #endif
        .disabled(!trustStateLoaded || busy.contains(id))
            .accessibilityIdentifier("plugin.repair.version.\(id)")
    }

    var urlValidationMessage: String? {
        guard !remoteURL.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, packageURL(remoteURL) == nil else { return nil }
        return L10n.tr("请填写完整的 HTTPS .upicplugin 插件包地址，不包含账号、密码或片段。")
    }

    func packageURL(_ value: String) -> URL? {
        PluginPackageFormat.validatedRemotePackageURL(value)
    }

    private func loadState() async {
        let revision = UUID()
        authorizationLoadRevision = revision
        authorizationLoadError = nil
        await model.refresh(includePlugins: true)
        guard !Task.isCancelled, authorizationLoadRevision == revision else { return }
        authorizationLoadError = model.pluginInventoryError != nil
            ? L10n.tr("部分插件的授权状态无法读取，请重试。")
            : nil
    }

    func consumeModelErrorIntoChildSheetIfNeeded() {
        guard isChildSheetPresented, let error = model.error else { return }
        sheetError = error
        model.error = nil
    }

    func refresh() async { await loadState() }

    private func trust(_ plugin: PluginPackage) {
        let mode = permissionMode(plugin)
        let selectAfterReview = pendingSelection == versionKey(plugin)
        guard mode == .versionApproval || mode == .updateSourceApproval || selectAfterReview else { return }
        busy.insert(plugin.manifest.id)
        Task {
            defer { busy.remove(plugin.manifest.id) }
            do {
                if selectAfterReview {
                    let outcome = try await PluginReviewAuthorization.authorizeAndSelectVersion(plugin, catalog: model.catalog)
                    let enabled = try await model.catalog.isEnabled(for: plugin.manifest.id)
                    let message = PluginReviewAuthorization.selectionMessage(version: plugin.manifest.version, enabled: enabled, outcome: outcome)
                    model.pluginUpdateMessages[plugin.manifest.id] = message
                    installationNotice = message
                    reviewNotices.removeValue(forKey: versionKey(plugin))
                    dismissReview()
                } else if mode == .updateSourceApproval {
                    try await PluginReviewAuthorization.authorizeUpdateSource(plugin, catalog: model.catalog)
                    model.pluginUpdateMessages[plugin.manifest.id] = L10n.tr("已信任此更新来源")
                    reviewNotices.removeValue(forKey: versionKey(plugin))
                    dismissReview()
                } else {
                    let outcome = try await PluginReviewAuthorization.authorizeVersion(plugin, catalog: model.catalog)
                    let message = outcome.message(version: plugin.manifest.version)
                    model.pluginUpdateMessages[plugin.manifest.id] = message
                    if outcome == .complete {
                        reviewNotices.removeValue(forKey: versionKey(plugin))
                        dismissReview()
                    } else {
                        reviewNotices[versionKey(plugin)] = message
                    }
                }
            } catch {
                if isChildSheetPresented { sheetError = error.localizedDescription }
                else { model.error = error.localizedDescription }
            }
            await refresh()
        }
    }

    func trustReviewedPlugins() {
        let selected = batchReview.filter {
            reviewedVersions.contains(versionKey($0)) && !unavailableVersions.contains(versionKey($0))
        }
        guard !selected.isEmpty else { return }
        approvingBatch = true
        Task {
            defer { approvingBatch = false }
            var completed = Set<String>()
            for plugin in selected {
                let key = versionKey(plugin)
                busy.insert(plugin.manifest.id)
                do {
                    let outcome = try await PluginReviewAuthorization.authorizeVersion(plugin, catalog: model.catalog)
                    completed.insert(key)
                    reviewErrors.removeValue(forKey: key)
                    let message = outcome.message(version: plugin.manifest.version)
                    model.pluginUpdateMessages[plugin.manifest.id] = message
                    if outcome != .complete { reviewNotices[key] = message }
                } catch { reviewErrors[key] = error.localizedDescription }
                reviewedVersions.remove(key)
                busy.remove(plugin.manifest.id)
            }
            batchReview.removeAll { completed.contains(versionKey($0)) }
            await refresh()
        }
    }

    func setAutomaticUpdates(_ enabled: Bool, for plugin: PluginPackage) {
        guard !updatesUnavailable(plugin) else { return }
        let id = plugin.manifest.id
        busy.insert(id)
        optimisticAutomaticUpdates[id] = enabled
        Task {
            defer {
                busy.remove(id)
                optimisticAutomaticUpdates.removeValue(forKey: id)
            }
            do {
                try await model.catalog.setAutomaticUpdates(for: id, enabled: enabled)
                await refresh()
            } catch {
                model.pluginUpdateMessages[id] = error.localizedDescription
                if selectedPlugin == nil { model.error = error.localizedDescription }
            }
        }
    }

    func checkAllUpdates() {
        guard !model.isCheckingPluginUpdates, !updatingAllAvailable else { return }
        updateCheckNotice = nil
        Task {
            let beforeVersions = Dictionary(uniqueKeysWithValues: model.plugins.map { ($0.manifest.id, $0.manifest.version) })
            await model.checkAutomaticPluginUpdates()
            await refresh()
            let updatedCount = model.plugins.filter { beforeVersions[$0.manifest.id] != nil && beforeVersions[$0.manifest.id] != $0.manifest.version }.count
            var messages: [String] = []
            if updatedCount > 0 {
                messages.append(updatedCount == 1 ? L10n.tr("已自动更新 1 个插件。")
                                : L10n.tr("已自动更新 \(updatedCount) 个插件。"))
            }
            if model.lastAutomaticPluginUpdateHadFailure {
                messages.append(L10n.tr("部分插件检查更新失败，请稍后重试。"))
            } else if updatedCount == 0 && model.pluginUpdateAttentionCount == 0 {
                messages.append(L10n.tr("全部插件已是最新版本。"))
            }
            if !messages.isEmpty {
                updateCheckNotice = UpdateNotice(messages.joined(separator: "\n"), warning: model.lastAutomaticPluginUpdateHadFailure)
            }
        }
    }

    func checkForUpdate(_ plugin: PluginPackage) {
        guard !updatesUnavailable(plugin) else { return }
        let id = plugin.manifest.id
        busy.insert(id)
        model.pluginUpdateMessages[id] = L10n.tr("正在检查更新…")
        Task {
            defer { busy.remove(id) }
            do {
                if trustedUpdateSources[id] != nil {
                    let outcome = try await model.catalog.applyManualVerifiedUpdate(for: id)
                    switch outcome {
                    case .installed(let updated):
                        model.availablePluginUpdates.removeValue(forKey: id)
                        model.pluginUpdateMessages[id] = L10n.tr("已更新至版本 \(updated.manifest.version)")
                        updateCheckNotice = UpdateNotice(L10n.tr("已将 \(updated.localizedManifest().name) 更新至 v\(updated.manifest.version)。"))
                    case .approvalRequired(let staged):
                        model.availablePluginUpdates.removeValue(forKey: id)
                        model.pluginUpdateMessages[id] = L10n.tr("版本 \(staged.manifest.version) 已下载，请确认权限")
                        review(staged)
                    case .upToDate, .available:
                        model.pluginUpdateMessages[id] = L10n.tr("当前已是最新版本")
                    }
                } else if let offer = try await model.catalog.checkForUpdate(for: plugin) {
                    let update = try await model.catalog.install(update: offer)
                    model.pluginUpdateMessages[id] = L10n.tr("版本 \(update.manifest.version) 已下载，请确认权限")
                    review(update)
                } else {
                    model.pluginUpdateMessages[id] = L10n.tr("当前已是最新版本")
                }
                await refresh()
            } catch {
                model.pluginUpdateMessages[id] = error.localizedDescription
                if selectedPlugin == nil { model.error = error.localizedDescription }
            }
        }
    }

    func updateAllAvailablePlugins() {
        let targets = availableUpdateEntries.map(\.plugin)
        guard !targets.isEmpty, !updatingAllAvailable, !model.isCheckingPluginUpdates else { return }
        updatingAllAvailable = true
        updateCheckNotice = nil
        Task {
            defer { updatingAllAvailable = false }
            var installedCount = 0
            var approvalCount = 0
            var failedCount = 0
            for plugin in targets {
                let id = plugin.manifest.id
                guard !updatesUnavailable(plugin) else { continue }
                busy.insert(id)
                defer { busy.remove(id) }
                do {
                    if trustedUpdateSources[id] != nil {
                        let outcome = try await model.catalog.applyManualVerifiedUpdate(for: id)
                        switch outcome {
                        case .installed(let updated):
                            model.availablePluginUpdates.removeValue(forKey: id)
                            model.pluginUpdateMessages[id] = L10n.tr("已更新至版本 \(updated.manifest.version)")
                            installedCount += 1
                        case .approvalRequired(let staged):
                            model.availablePluginUpdates.removeValue(forKey: id)
                            model.pluginUpdateMessages[id] = L10n.tr("版本 \(staged.manifest.version) 已下载，请确认权限后升级")
                            approvalCount += 1
                        case .upToDate, .available:
                            model.availablePluginUpdates.removeValue(forKey: id)
                        }
                    } else if let offer = try await model.catalog.checkForUpdate(for: plugin) {
                        let staged = try await model.catalog.install(update: offer)
                        model.availablePluginUpdates.removeValue(forKey: id)
                        model.pluginUpdateMessages[id] = L10n.tr("版本 \(staged.manifest.version) 已下载，请确认权限")
                        approvalCount += 1
                    }
                } catch {
                    model.pluginUpdateMessages[id] = error.localizedDescription
                    failedCount += 1
                }
            }
            await refresh()
            updateCheckNotice = .batch(installed: installedCount, approval: approvalCount, failed: failedCount)
        }
    }

    private func consumePendingExternalPluginInstallIfReady() {
        guard !installing, pending == nil, batchReview.isEmpty,
              model.canReceiveExternalPluginInstall(in: viewID, isModalSheet: isModalSheet),
              let request = model.pendingExternalPluginInstall,
              let consumed = model.consumeExternalPluginInstall(id: request.id) else {
            return
        }
        selectedPlugin = nil
        showingURLInstall = false
        repairTarget = nil
        installationNotice = nil
        install(consumed.url)
    }

    private static func isIOSInboxCopy(_ url: URL) -> Bool {
        #if os(iOS)
        guard url.isFileURL,
              let documents = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first else {
            return false
        }
        let inbox = documents.appendingPathComponent("Inbox", isDirectory: true).standardizedFileURL.resolvingSymlinksInPath()
        let resolved = url.standardizedFileURL.resolvingSymlinksInPath()
        let prefix = inbox.path.hasSuffix("/") ? inbox.path : inbox.path + "/"
        return resolved.path.hasPrefix(prefix)
        #else
        return false
        #endif
    }

    func install(_ url: URL, expectedID: String? = nil, repair: PluginRepairTarget? = nil) {
        guard !installing else { return }
        urlInstallError = nil
        let revision = UUID()
        installationRevision = revision
        installing = true
        installationTask = Task {
            let scoped = url.isFileURL && url.startAccessingSecurityScopedResource()
            defer {
                if scoped { url.stopAccessingSecurityScopedResource() }
                if Self.isIOSInboxCopy(url) { try? FileManager.default.removeItem(at: url) }
                if installationRevision == revision { installing = false; installationTask = nil }
            }
            do {
                let plugin: PluginPackage
                if let repair { plugin = try await repair.install(from: url, catalog: model.catalog) }
                else { plugin = try await model.catalog.install(from: url, expectedID: expectedID) }
                guard installationRevision == revision, !Task.isCancelled else {
                    // Installation may have committed just before cancellation.
                    // Keep that untrusted package and refresh its actual state.
                    Task { await model.refresh(includePlugins: true) }
                    return
                }
                await refresh()
                guard installationRevision == revision, !Task.isCancelled else { return }
                if let repair {
                    let isTrusted = trusted.contains(versionKey(plugin))
                    let enabled = !isDisabled(plugin)
                    guard installationRevision == revision, !Task.isCancelled else { return }
                    let message = repair.completionMessage(trusted: isTrusted, enabled: enabled)
                    installationNotice = message
                    model.pluginUpdateMessages[plugin.manifest.id] = message
                    if !isTrusted {
                        review(plugin)
                        reviewNotices[versionKey(plugin)] = message
                    }
                } else {
                    review(plugin)
                }
                repairTarget = nil
                showingURLInstall = false
            } catch {
                guard installationRevision == revision, !Task.isCancelled else { return }
                if error is CancellationError { return }
                let message = repair?.failureMessage(error) ?? error.localizedDescription
                if let id = repair?.id ?? expectedID { model.pluginUpdateMessages[id] = message }
                if showingURLInstall {
                    urlInstallError = message
                } else if isChildSheetPresented {
                    sheetError = message
                } else {
                    model.error = message
                }
            }
        }
    }

    func cancelInstallation() {
        let wasInstalling = installing
        installationRevision = UUID()
        installationTask?.cancel()
        installationTask = nil
        installing = false
        showingURLInstall = false
        repairTarget = nil
        urlInstallError = nil
        if wasInstalling { Task { await loadState() } }
    }
}

/// Keeps `AppModel.modalErrorPresenterCount` balanced across the full lifetime
/// of `PluginsView`'s child sheet (including internal transitions such as URL
/// installation opening permission review) and hosts child-sheet error alerts.
private struct PluginChildSheetContainer<Content: View>: View {
    let model: AppModel
    @Binding var error: String?
    @ViewBuilder let content: () -> Content
    @State private var registeredErrorPresenter = false

    var body: some View {
        ZStack {
            content()
        }
        .onAppear {
            guard !registeredErrorPresenter else { return }
            registeredErrorPresenter = true
            model.modalErrorPresenterCount += 1
        }
        .onDisappear {
            guard registeredErrorPresenter else { return }
            registeredErrorPresenter = false
            model.modalErrorPresenterCount = max(0, model.modalErrorPresenterCount - 1)
        }
        .alert(L10n.tr("未能完成插件操作"), isPresented: Binding(
            get: { error != nil },
            set: { if !$0 { error = nil } }
        )) {
            Button(L10n.tr("好"), role: .cancel) { error = nil }
        } message: {
            Text(error ?? "")
        }
    }
}
