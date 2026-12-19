import SwiftUI
import Observation
import UPicLocalization
import UPicDomain
import UPicData

/// Shared preferences persistence state for both iOS and macOS settings screens.
/// Keeps generation guards, in-flight save tracking, error recovery, and cache
/// cleanup behavior identical across platforms.
@MainActor @Observable final class PreferencesEditorState {
    var preferences = AppPreferences()
    private(set) var loadedPreferences: AppPreferences?
    private(set) var isLoading = true
    private(set) var loadError: String?
    private(set) var accountGeneration: UUID?
    private(set) var cacheMessage: String?
    private(set) var cacheClearRevision = 0
    private(set) var clearingCache = false
    @ObservationIgnored private var loadRevision = UUID()
    @ObservationIgnored private var pendingSaves = 0

    func isReady(for model: AppModel) -> Bool {
        loadedPreferences != nil && accountGeneration == model.snapshotGeneration && !isLoading
    }

    func load(from model: AppModel) async {
        let revision = UUID()
        loadRevision = revision
        isLoading = true
        loadError = nil
        loadedPreferences = nil
        accountGeneration = nil
        cacheMessage = nil
        defer { if loadRevision == revision { isLoading = false } }
        guard let generation = model.snapshotGeneration else {
            loadError = L10n.tr("资料库尚未就绪，请稍后重试。")
            return
        }
        do {
            let snapshot = try await model.store.snapshot(expectedGeneration: generation)
            guard !Task.isCancelled, loadRevision == revision,
                  generation == model.snapshotGeneration else { return }
            accountGeneration = generation
            loadedPreferences = snapshot.preferences
            preferences = snapshot.preferences
        } catch {
            guard !Task.isCancelled, loadRevision == revision,
                  generation == model.snapshotGeneration else { return }
            loadError = L10n.tr("暂时无法读取设置，请重试。")
        }
    }

    func applyExternalUpdate(_ value: AppPreferences, model: AppModel) {
        guard isReady(for: model), pendingSaves == 0 else { return }
        loadedPreferences = value
        preferences = value
    }

    func saveChanges(from oldValue: AppPreferences, to value: AppPreferences, model: AppModel) {
        guard let loadedPreferences, value != loadedPreferences,
              let generation = accountGeneration, generation == model.snapshotGeneration else { return }
        let changes = PreferenceChange.changes(from: oldValue, to: value)
        guard !changes.isEmpty else { return }
        self.loadedPreferences = value
        pendingSaves += 1
        Task {
            defer {
                pendingSaves -= 1
                if pendingSaves == 0, generation == model.snapshotGeneration, generation == accountGeneration {
                    self.loadedPreferences = model.preferences
                    preferences = model.preferences
                }
            }
            guard generation == model.snapshotGeneration, generation == accountGeneration else { return }
            await model.updatePreferences(changes: changes, expectedGeneration: generation)
        }
    }

    func clearThumbnailCache(model: AppModel, successMessage: String) {
        guard !clearingCache else { return }
        guard let generation = accountGeneration, generation == model.snapshotGeneration else {
            model.error = L10n.tr("资料库尚未就绪，请重新打开设置。")
            return
        }
        clearingCache = true
        Task {
            defer { clearingCache = false }
            do {
                try await model.store.clearLocalThumbnailCache(expectedGeneration: generation)
                ThumbnailImageCache.shared.invalidateAll()
                if generation == model.snapshotGeneration {
                    cacheMessage = successMessage
                    cacheClearRevision &+= 1
                }
            } catch {
                if generation == model.snapshotGeneration { model.error = error.localizedDescription }
            }
        }
    }
}

struct PreferencesView: View {
    let model: AppModel
    @Environment(\.locale) private var locale
    #if os(iOS)
    @Environment(\.openURL) private var openURL
    @Environment(\.scenePhase) private var scenePhase
    @State private var liveActivities = IOSLiveActivitySettings.shared
    #endif
    @State private var state = PreferencesEditorState()
    @State private var importingLegacy = false
    @State private var showingPrivacy = false
    @State private var showingSyncDetails = false

    private var preferencesReady: Bool { state.isReady(for: model) }

    var body: some View {
        #if os(macOS)
        MacPreferencesView(model: model)
        #else
        mobileContent
        #endif
    }

    #if !os(macOS)
    private var syncBadgeColor: Color {
        switch model.syncPhase {
        case .ready: .green
        case .syncing: UPicTheme.brandAzure
        case .error: .orange
        case .waitingForAccount, .localOnly, nil: .cyan
        }
    }

    private var syncBadgeSymbol: String {
        switch model.syncPhase {
        case .ready, .waitingForAccount, .localOnly, nil: "icloud.fill"
        case .syncing: "arrow.triangle.2.circlepath.icloud.fill"
        case .error: "exclamationmark.icloud.fill"
        }
    }

    private var mobileContent: some View {
        Form {
            if state.isLoading {
                Section {
                    HStack(spacing: 12) {
                        ProgressView()
                            .tint(UPicTheme.brandAzure)
                        Text(L10n.tr("正在读取设置…"))
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                    }
                    .padding(.vertical, 4)
                    .accessibilityIdentifier("settings.loading")
                }
            } else if let loadError = state.loadError {
                Section {
                    HStack(alignment: .top, spacing: 12) {
                        IOSTintedSymbolBadge(symbol: "exclamationmark.triangle.fill", color: .orange, size: 36)
                        VStack(alignment: .leading, spacing: 8) {
                            Text(loadError)
                                .font(.subheadline)
                                .foregroundStyle(.secondary)
                                .fixedSize(horizontal: false, vertical: true)
                                .accessibilityElement(children: .ignore).accessibilityLabel(loadError)
                                .accessibilityIdentifier("settings.loadError")
                            Button { Task { await state.load(from: model) } } label: {
                                Text(L10n.tr("重试"))
                                    .font(.subheadline.weight(.medium))
                                    .foregroundStyle(UPicTheme.brandAzure)
                                    .padding(.horizontal, 14)
                                    .padding(.vertical, 6)
                                    .background(UPicTheme.brandAzure.opacity(0.12), in: Capsule())
                            }
                            .buttonStyle(UPicTactileButtonStyle(.compactPill, shape: .capsule, haptic: .lightImpact))
                            .accessibilityIdentifier("settings.retryLoading")
                        }
                    }
                    .padding(.vertical, 4)
                }
            }

            Section {
                Button { model.showPro = true } label: {
                    HStack(spacing: 14) {
                        UPicCloudMark(size: 46)
                        VStack(alignment: .leading, spacing: 3) {
                            ViewThatFits(in: .horizontal) {
                                HStack(spacing: 6) {
                                    Text("uPic Pro")
                                        .font(.headline)
                                        .foregroundStyle(.primary)
                                        .fixedSize()
                                    if model.entitlements.isPro {
                                        IOSMetadataPill(text: L10n.tr("已解锁"), symbol: "checkmark.seal.fill", tint: .green, prominent: true)
                                            .fixedSize()
                                    }
                                }
                                VStack(alignment: .leading, spacing: 4) {
                                    Text("uPic Pro")
                                        .font(.headline)
                                        .foregroundStyle(.primary)
                                        .fixedSize(horizontal: false, vertical: true)
                                    if model.entitlements.isPro {
                                        IOSMetadataPill(text: L10n.tr("已解锁"), symbol: "checkmark.seal.fill", tint: .green, prominent: true)
                                            .fixedSize()
                                    }
                                }
                            }
                            Text(model.entitlements.isPro
                                 ? L10n.tr("已永久解锁全部上传与同步功能")
                                 : model.entitlements.status)
                                .font(.subheadline)
                                .foregroundStyle(.secondary)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                        Spacer(minLength: 8)
                        Image(systemName: "chevron.right")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(.tertiary)
                    }
                    .padding(.vertical, 4)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.automatic)
                .tint(.primary)
                .accessibilityIdentifier("管理购买与体验")
            }

            Section(L10n.tr("通用")) {
                Picker(selection: $state.preferences.outputFormat) {
                    ForEach(OutputFormat.allCases, id: \.self) { Text($0.label).tag($0) }
                } label: {
                    settingsRowLabel(L10n.tr("链接格式"), symbol: "link", color: UPicTheme.brandAzure)
                }
                .disabled(!preferencesReady)
                if state.preferences.outputFormat == .custom {
                    OutputTemplateEditor(
                        model: model,
                        template: state.preferences.outputTemplate,
                        presets: state.preferences.customOutputTemplates,
                        encodeURLPath: state.preferences.encodeURLPath,
                        generation: state.accountGeneration
                    )
                        .id(state.accountGeneration)
                        .disabled(!preferencesReady)
                }
                Toggle(isOn: $state.preferences.encodeURLPath) {
                    settingsRowLabel(L10n.tr("URL 路径编码"), symbol: "percent", color: .teal)
                }
                .disabled(!preferencesReady)
                .accessibilityIdentifier("settings.encodeURLPath")
                NavigationLink {
                    PluginsView(model: model).navigationTitle(L10n.tr("插件")).navigationBarTitleDisplayMode(.inline)
                } label: {
                    HStack(spacing: 8) {
                        settingsRowLabel(L10n.tr("插件"), symbol: "puzzlepiece.extension.fill", color: .indigo)
                        if model.pluginUpdateAttentionCount > 0 {
                            Spacer(minLength: 8)
                            Text(PluginUpdateBadgeCopy.badgeText(for: model.pluginUpdateAttentionCount))
                                .font(.caption2.weight(.bold).monospacedDigit())
                                .foregroundStyle(.white)
                                .padding(.horizontal, model.pluginUpdateAttentionCount > 9 ? 6 : 0)
                                .frame(minWidth: 20, minHeight: 20)
                                .background(Color.red, in: Capsule(style: .continuous))
                                .fixedSize()
                                .accessibilityHidden(true)
                        }
                    }
                }
                .accessibilityIdentifier("settings.plugins")
                .accessibilityValue(PluginUpdateBadgeCopy.attentionSummary(count: model.pluginUpdateAttentionCount))
            }

            #if os(iOS)
            liveActivitiesSection
            #endif

            Section {
                HStack(spacing: 12) {
                    IOSSettingsBadge(symbol: syncBadgeSymbol, color: syncBadgeColor)
                    ConfigurationSummaryRow(title: L10n.tr("同步状态"), value: SyncStatusPresentation.summaryTitle(for: model.syncPhase))
                }
                .accessibilityElement(children: .combine)
                .accessibilityIdentifier("settings.syncStatus")

                Picker(selection: $state.preferences.thumbnailBudgetBytes) {
                    Text(L10n.tr("不保存缩略图")).tag(Int64(0))
                    ForEach([50, 100, 250, 500], id: \.self) { Text("\($0) MB").tag(Int64($0 * 1024 * 1024)) }
                } label: {
                    settingsRowLabel(L10n.tr("缩略图空间"), symbol: "photo.stack.fill", color: .cyan)
                }
                .disabled(!preferencesReady)

                Button {
                    withAnimation(.snappy(duration: 0.2)) { showingSyncDetails.toggle() }
                } label: {
                    HStack(spacing: 12) {
                        IOSSettingsBadge(symbol: "info.circle.fill", color: .blue)
                        Text(L10n.tr("同步详情"))
                            .foregroundStyle(.primary)
                        Spacer(minLength: 8)
                        Image(systemName: showingSyncDetails ? "chevron.down" : "chevron.right")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(.tertiary)
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.automatic)
                .tint(.primary)
                .upicSensoryFeedback(.selection, trigger: showingSyncDetails)
                .accessibilityIdentifier("settings.syncDetails")
                .accessibilityValue(showingSyncDetails ? L10n.tr("已展开") : L10n.tr("已折叠"))

                if showingSyncDetails {
                    if let date = model.lastExport {
                        ConfigurationSummaryRow(title: L10n.tr("最近上传到 iCloud"),
                                                value: date.formatted(.dateTime.year().month().day().hour().minute().locale(locale)))
                    }
                    if let date = model.lastImport {
                        ConfigurationSummaryRow(title: L10n.tr("最近从 iCloud 接收"),
                                                value: date.formatted(.dateTime.year().month().day().hour().minute().locale(locale)))
                    }
                    VStack(alignment: .leading, spacing: 6) {
                        if let message = model.syncMessage {
                            Text(message).fixedSize(horizontal: false, vertical: true)
                        }
                        Text(L10n.tr("同步由系统自动完成，其他设备可能需要一些时间接收。"))
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                }
            } header: { Text("iCloud") } footer: {
                Text(L10n.tr("配置、访问凭据和历史自动同步。原文件不占用 iCloud 空间。"))
            }

            Section {
                Button { importingLegacy = true } label: {
                    HStack(spacing: 12) {
                        IOSSettingsBadge(symbol: "square.and.arrow.down.fill", color: .orange)
                        Text(L10n.tr("导入旧版数据"))
                            .foregroundStyle(.primary)
                        Spacer(minLength: 8)
                        Image(systemName: "chevron.right")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(.tertiary)
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.automatic)
                .tint(.primary)

                Button {
                    state.clearThumbnailCache(model: model, successMessage: L10n.tr("已清理本机缓存，已有历史不受影响。"))
                } label: {
                    HStack(spacing: 12) {
                        IOSSettingsBadge(symbol: "sparkles", color: .teal)
                        Text(L10n.tr("清理本机缩略图缓存"))
                            .foregroundStyle(.primary)
                        Spacer(minLength: 8)
                        if state.clearingCache {
                            ProgressView().controlSize(.small)
                        }
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.automatic)
                .tint(.primary)
                .disabled(!preferencesReady || state.clearingCache)
                .upicSensoryFeedback(trigger: state.cacheClearRevision) { oldValue, newValue in
                    newValue > oldValue && state.cacheMessage != nil ? .success : .none
                }
            } header: { Text(L10n.tr("数据")) } footer: {
                Text(state.cacheMessage ?? L10n.tr("释放本机空间，保留历史链接和远端文件。"))
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityIdentifier("settings.cacheDescription")
            }

            Section(L10n.tr("关于 uPic")) {
                Button { showingPrivacy = true } label: {
                    HStack(spacing: 12) {
                        IOSSettingsBadge(symbol: "hand.raised.fill", color: .green)
                        Text(L10n.tr("隐私与数据"))
                            .foregroundStyle(.primary)
                        Spacer(minLength: 8)
                        Image(systemName: "chevron.right")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(.tertiary)
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.automatic)
                .tint(.primary)
                .accessibilityIdentifier("settings.privacy")

                Link(destination: UPicWebsite.home(for: locale)) {
                    HStack(spacing: 12) {
                        IOSSettingsBadge(symbol: "globe", color: UPicTheme.brandAzure)
                        Text(L10n.tr("官方网站"))
                            .foregroundStyle(.primary)
                        Spacer(minLength: 8)
                        Text(verbatim: "upic.svend.cc")
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                        Image(systemName: "arrow.up.right")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(.tertiary)
                    }
                    .contentShape(Rectangle())
                }
                .tint(.primary)

                Link(destination: UPicWebsite.support(for: locale)) {
                    HStack(spacing: 12) {
                        IOSSettingsBadge(symbol: "questionmark.circle.fill", color: .teal)
                        Text(L10n.tr("使用与支持"))
                            .foregroundStyle(.primary)
                        Spacer(minLength: 8)
                        Image(systemName: "arrow.up.right")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(.tertiary)
                    }
                    .contentShape(Rectangle())
                }
                .tint(.primary)

                HStack(spacing: 12) {
                    IOSSettingsBadge(symbol: "info", color: .gray)
                    LabeledContent(L10n.tr("版本"), value: formattedVersion)
                }
            }
        }.formStyle(.grouped)
        .iosAllowAppDropThroughList()
        .frame(maxWidth: UPicTheme.readableContentMaxWidth)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .background(UPicTheme.canvasBackground)
        .task(id: model.snapshotGeneration) { await state.load(from: model) }
        #if os(iOS)
        .onAppear { liveActivities.refreshSystemAuthorization() }
        .onChange(of: scenePhase) { _, phase in
            if phase == .active {
                liveActivities.refreshSystemAuthorization()
            }
        }
        #endif
        .onChange(of: model.preferences) { _, value in
            state.applyExternalUpdate(value, model: model)
        }
        .onChange(of: state.preferences) { oldValue, value in
            state.saveChanges(from: oldValue, to: value, model: model)
        }
        .sheet(isPresented: $importingLegacy) { LegacyImportView(model: model) }
        .sheet(isPresented: $showingPrivacy) { PrivacyDataView(model: model) }
    }

    private var formattedVersion: String {
        let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String
        let build = Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String
        if let version, let build, !build.isEmpty {
            return "\(version) (\(build))"
        }
        return version ?? build ?? "1.0"
    }

    #if os(iOS)
    private var liveActivitiesSection: some View {
        let isPad = UIDevice.current.userInterfaceIdiom == .pad
        let isDisabled = liveActivities.systemActivitiesEnabled == false
        let rowTitle = isPad ? L10n.tr("锁屏实时活动") : L10n.tr("灵动岛与实时活动")
        let badgeSymbol = isPad ? "rectangle.topthird.inset.filled" : "platter.filled.top.iphone"
        let footerText: String = if isPad {
            isDisabled
                ? L10n.tr("请在系统设置中开启实时活动，离开应用继续上传时即可在锁屏查看进度。")
                : L10n.tr("离开应用继续上传时，在锁屏显示进度与完成状态。可在系统设置中管理。")
        } else {
            isDisabled
                ? L10n.tr("请在系统设置中开启实时活动，离开应用继续上传时即可在灵动岛和锁屏查看进度。")
                : L10n.tr("离开应用继续上传时，在灵动岛和锁屏显示进度与完成状态。可在系统设置中管理。")
        }
        return Section {
            Button {
                if let url = URL(string: UIApplication.openSettingsURLString) {
                    openURL(url)
                }
            } label: {
                HStack(spacing: 12) {
                    IOSSettingsBadge(
                        symbol: badgeSymbol,
                        color: isDisabled ? .orange : UPicTheme.brandAzure
                    )
                    Text(rowTitle)
                        .foregroundStyle(.primary)
                        .fixedSize(horizontal: false, vertical: true)
                    Spacer(minLength: 8)
                    if let enabled = liveActivities.systemActivitiesEnabled {
                        HStack(spacing: 5) {
                            Circle()
                                .fill(enabled ? Color.green : Color.orange)
                                .frame(width: 7, height: 7)
                                .accessibilityHidden(true)
                            Text(enabled ? L10n.tr("已启用") : L10n.tr("未启用"))
                                .font(.subheadline)
                                .foregroundStyle(enabled ? Color.secondary : Color.orange)
                                .fixedSize()
                        }
                    }
                    Image(systemName: "arrow.up.right")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.tertiary)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.automatic)
            .tint(.primary)
            .accessibilityIdentifier("settings.liveActivities")
        } header: {
            Text(L10n.tr("实时活动"))
        } footer: {
            Text(footerText)
                .fixedSize(horizontal: false, vertical: true)
        }
    }
    #endif

    private func settingsRowLabel(_ title: String, symbol: String, color: Color) -> some View {
        HStack(spacing: 12) {
            IOSSettingsBadge(symbol: symbol, color: color)
            Text(title).foregroundStyle(.primary)
        }
    }
    #endif
}
