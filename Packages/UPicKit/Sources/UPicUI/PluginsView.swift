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
    @State var trusted: Set<String> = []
    @State var unavailableVersions: Set<String> = []
    @State var automaticUpdates: [String: Bool] = [:]
    @State var trustedUpdateSources: [String: PluginUpdateSource] = [:]
    @State var busy: Set<String> = []
    @State var trustStateLoaded = false
    @State var authorizationLoadError: String?
    @State var authorizationLoadRevision = UUID()
    @State var batchReview: [PluginPackage] = []
    @State var reviewedVersions: Set<String> = []
    @State var reviewErrors: [String: String] = [:]
    @State var reviewNotices: [String: String] = [:]
    @State var approvingBatch = false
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

    private var versions: [String] {
        (model.plugins + model.pendingPlugins).map(versionKey)
            + model.disabledPlugins.map { "disabled:" + versionKey($0) }
            + model.pluginIssues.map { "issue:" + $0.id }
    }

    private var reviewCandidates: [PluginPackage] {
        guard trustStateLoaded else { return [] }
        var seen = Set<String>()
        return PluginDisplayOrder.sorted((model.plugins + model.pendingPlugins).filter {
            !unavailableVersions.contains(versionKey($0)) && !trusted.contains(versionKey($0))
                && seen.insert(versionKey($0)).inserted
        })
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
        .task(id: versions) { await loadState() }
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
            .frame(maxWidth: 760)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
            .background(Color(uiColor: .systemGroupedBackground))
            .navigationTitle(L10n.tr("插件"))
            .toolbar { ToolbarItem(placement: .primaryAction) { installMenu } }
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
                        .buttonStyle(.plain)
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
                    Divider()
                    Text(L10n.tr("请从原发布者重新下载所列版本的原始 .upicplugin 插件包。切换版本只影响新上传，已有任务仍需恢复各自使用的版本。"))
                        .font(.caption).foregroundStyle(.secondary)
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
                    Button(L10n.tr("审核待确认版本（\(reviewCandidates.count)）"), systemImage: "checklist") {
                        reviewedVersions = []; reviewErrors = [:]; batchReview = reviewCandidates
                    }
                    .controlSize(.small)
                }.padding(.horizontal, 4)
                VStack(spacing: 0) {
                    ForEach(reviewCandidates, id: \.directory) { plugin in
                        if plugin.directory != reviewCandidates.first?.directory { Divider().padding(.horizontal, 16) }
                        Button { review(plugin) } label: {
                            HStack(spacing: 10) {
                                detailRowLabel(plugin)
                                MacMetadataPill(text: L10n.tr("待确认"), symbol: "exclamationmark.shield.fill", tint: .orange, prominent: true)
                                    .fixedSize()
                                Image(systemName: "chevron.right").font(.caption2.weight(.semibold)).foregroundStyle(.tertiary)
                            }
                            .padding(.horizontal, 12)
                            .padding(.vertical, 10)
                            .macRowHover(radius: 8)
                            .padding(.horizontal, 4)
                            .padding(.vertical, 2)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .accessibilityIdentifier("plugin.review.\(versionKey(plugin))")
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
                if !model.pendingPlugins.isEmpty || !model.disabledPlugins.isEmpty {
                    Text(L10n.tr("已启用")).font(.subheadline.weight(.semibold)).foregroundStyle(.secondary).padding(.horizontal, 4)
                }
                VStack(spacing: 0) {
                    ForEach(activePlugins, id: \.manifest.id) { plugin in
                        if plugin.manifest.id != activePlugins.first?.manifest.id { Divider().padding(.horizontal, 16) }
                        installedPlugin(plugin)
                            .padding(.horizontal, 12)
                            .padding(.vertical, 8)
                            .macRowHover(radius: 8)
                            .padding(.horizontal, 4)
                            .padding(.vertical, 2)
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
                            Button { selectedPlugin = plugin } label: { detailRowLabel(plugin, showsDisclosure: false) }.buttonStyle(.plain)
                            MacMetadataPill(text: L10n.tr("已停用"))
                                .fixedSize()
                            Button(L10n.tr("启用")) {
                                Task { _ = await model.setPluginEnabled(id: plugin.manifest.id, enabled: true); await refresh() }
                            }
                            .controlSize(.small)
                            .fixedSize()
                            .disabled(busy.contains(plugin.manifest.id))
                            .accessibilityIdentifier("plugin.enable.\(plugin.manifest.id)")
                        }
                        .padding(.horizontal, 12)
                        .padding(.vertical, 8)
                        .macRowHover(radius: 8)
                        .padding(.horizontal, 4)
                        .padding(.vertical, 2)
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
                                Menu {
                                    Button(L10n.tr("从文件选择原包…")) { beginInstallation(repair: target, fromURL: false) }
                                    Button(L10n.tr("从网址下载原包…")) { beginInstallation(repair: target, fromURL: true) }
                                } label: {
                                    Text(L10n.tr("重新安装版本 \(target.version)…"))
                                        .font(.subheadline.weight(.medium))
                                        .foregroundStyle(UPicTheme.brandAzure)
                                        .padding(.horizontal, 12)
                                        .padding(.vertical, 6)
                                        .background(UPicTheme.brandAzure.opacity(0.12), in: Capsule())
                                }
                                .menuStyle(.button)
                                .buttonStyle(.plain)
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
                Text(L10n.tr("请从原发布者重新下载所列版本的原始 .upicplugin 插件包。切换版本只影响新上传，已有任务仍需恢复各自使用的版本。"))
                    .font(.caption).foregroundStyle(.secondary)
                installMenu
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                    .fixedSize()
            } header: { Text(L10n.tr("需要修复")) }
        }
        if authorizationLoadError != nil {
            Section { authorizationRecovery }
        }
        if !reviewCandidates.isEmpty {
            Section {
                Button {
                    reviewedVersions = []; reviewErrors = [:]; batchReview = reviewCandidates
                } label: {
                    HStack(spacing: 12) {
                        IOSSettingsBadge(symbol: "checklist", color: .orange)
                        Text(L10n.tr("审核待确认版本（\(reviewCandidates.count)）"))
                            .foregroundStyle(.primary)
                        Spacer(minLength: 8)
                        Image(systemName: "chevron.right")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(.tertiary)
                    }
                }
                .tint(.primary)
            }
        }
        if !missingDestinations.isEmpty {
            Section {
                ForEach(missingDestinations) { destination in missingPlugin(destination) }
            } header: { Text(L10n.tr("尚未安装")) }
        }
        if !reviewCandidates.isEmpty {
            Section {
                ForEach(reviewCandidates, id: \.directory) { plugin in
                    Button { review(plugin) } label: {
                        detailRowLabel(plugin)
                    }.buttonStyle(.plain)
                    .accessibilityIdentifier("plugin.review.\(versionKey(plugin))")
                    .listRowInsets(EdgeInsets(top: 8, leading: 16, bottom: 8, trailing: 12))
                }
            } header: { Text(L10n.tr("待确认")) }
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
                        Button { selectedPlugin = plugin } label: { detailRowLabel(plugin, showsDisclosure: false) }.buttonStyle(.plain)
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
                        .buttonStyle(.plain)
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

    func pluginRow(_ plugin: PluginPackage) -> some View {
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
                            text: plugin.isBundled ? L10n.tr("内置") : L10n.tr("外部安装"),
                            tint: plugin.isBundled ? UPicTheme.brandAzure : .indigo,
                            prominent: true
                        )
                        .fixedSize()
                        Text("v\(plugin.manifest.version)")
                            .font(.caption.monospacedDigit())
                            .foregroundStyle(.secondary)
                            .fixedSize()
                    }
                    VStack(alignment: .leading, spacing: 4) {
                        IOSMetadataPill(
                            text: plugin.isBundled ? L10n.tr("内置") : L10n.tr("外部安装"),
                            tint: plugin.isBundled ? UPicTheme.brandAzure : .indigo,
                            prominent: true
                        )
                        .fixedSize()
                        Text("v\(plugin.manifest.version)")
                            .font(.caption.monospacedDigit())
                            .foregroundStyle(.secondary)
                            .fixedSize()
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
                        text: plugin.isBundled ? L10n.tr("内置") : L10n.tr("外部安装"),
                        tint: plugin.isBundled ? UPicTheme.brandAzure : .indigo,
                        prominent: true
                    )
                    .fixedSize()
                    Text("v\(plugin.manifest.version)")
                        .font(.caption.monospacedDigit())
                        .foregroundStyle(.secondary)
                        .fixedSize()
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

    private func installedPlugin(_ plugin: PluginPackage) -> some View {
        HStack(spacing: 4) {
            Button { selectedPlugin = plugin } label: { detailRowLabel(plugin, showsDisclosure: false) }
                .buttonStyle(.plain).accessibilityIdentifier("plugin.details.\(plugin.manifest.id)")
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
                    .frame(width: 44, height: 44).contentShape(Rectangle())
                #else
                Image(systemName: "ellipsis.circle")
                    .frame(width: 28, height: 28).contentShape(Rectangle())
                #endif
            }.menuStyle(.borderlessButton).menuIndicator(.hidden)
                #if os(iOS)
                .buttonStyle(.plain)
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

    private func detailRowLabel(_ plugin: PluginPackage, showsDisclosure: Bool = true) -> some View {
        HStack(spacing: 8) {
            pluginRow(plugin)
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
                    .buttonStyle(.plain)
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

    func dismissReview() { pending = nil; pendingSelection = nil }

    private func repairTarget(for issue: PluginCatalogIssue) -> PluginRepairTarget? {
        guard let id = issue.pluginID, let version = issue.version else { return nil }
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
        trustStateLoaded = false
        authorizationLoadError = nil
        var trusted = Set<String>(), unavailable = Set<String>()
        var sources: [String: PluginUpdateSource] = [:], automatic: [String: Bool] = [:]
        for candidate in model.installedPluginVersions.values.flatMap({ $0 }) {
            do {
                if try await model.catalog.isTrusted(candidate) { trusted.insert(versionKey(candidate)) }
            } catch { unavailable.insert(versionKey(candidate)) }
        }
        for plugin in model.plugins + model.disabledPlugins {
            do {
                if try await model.catalog.isTrusted(plugin) { trusted.insert(versionKey(plugin)) }
                automatic[plugin.manifest.id] = try await model.catalog.automaticUpdatesEnabled(for: plugin.manifest.id)
                if let source = try await model.catalog.updateSource(for: plugin.manifest.id) { sources[plugin.manifest.id] = source }
            } catch {
                unavailable.insert(versionKey(plugin))
                trusted.remove(versionKey(plugin))
                sources.removeValue(forKey: plugin.manifest.id)
                automatic.removeValue(forKey: plugin.manifest.id)
            }
        }
        guard !Task.isCancelled, authorizationLoadRevision == revision else { return }
        self.trusted = trusted.subtracting(unavailable)
        unavailableVersions = unavailable
        automaticUpdates = automatic; trustedUpdateSources = sources; trustStateLoaded = true
        authorizationLoadError = unavailable.isEmpty ? nil : L10n.tr("部分插件的授权状态无法读取，请重试。")
    }

    func consumeModelErrorIntoChildSheetIfNeeded() {
        guard isChildSheetPresented, let error = model.error else { return }
        sheetError = error
        model.error = nil
    }

    func refresh() async { await model.refresh(); await loadState() }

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
        busy.insert(plugin.manifest.id)
        Task {
            defer { busy.remove(plugin.manifest.id) }
            do {
                try await model.catalog.setAutomaticUpdates(for: plugin.manifest.id, enabled: enabled)
                automaticUpdates[plugin.manifest.id] = enabled
                await refresh()
            } catch { model.pluginUpdateMessages[plugin.manifest.id] = error.localizedDescription }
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
                let update: PluginPackage?
                if try await model.catalog.updateSource(for: id) != nil {
                    update = try await model.catalog.downloadVerifiedUpdate(for: id)
                } else if let offer = try await model.catalog.checkForUpdate(for: plugin) {
                    update = try await model.catalog.install(update: offer)
                } else { update = nil }
                if let update {
                    model.pluginUpdateMessages[id] = L10n.tr("版本 \(update.manifest.version) 已下载，请确认权限")
                    review(update)
                } else { model.pluginUpdateMessages[id] = L10n.tr("当前已是最新版本") }
                await refresh()
            } catch { model.pluginUpdateMessages[id] = error.localizedDescription }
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
                    Task { await model.refresh() }
                    return
                }
                await refresh()
                guard installationRevision == revision, !Task.isCancelled else { return }
                if let repair {
                    let isTrusted = try await model.catalog.isTrusted(plugin)
                    let enabled = try await model.catalog.isEnabled(for: plugin.manifest.id)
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
