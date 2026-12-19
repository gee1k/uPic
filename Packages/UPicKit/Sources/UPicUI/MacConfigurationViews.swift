#if os(macOS)
import AppKit
import SwiftUI
import UPicLocalization
import UPicDomain

struct MacDestinationsView: View {
    let model: AppModel
    @State private var selectedID: UUID?
    @State private var selectedSnapshot: Destination?
    @State private var previousSelection: UUID?
    @State private var adding = false
    @State private var editorRevision = UUID()
    @State private var dirty = false
    @State private var saving = false
    @State private var pendingNavigation: Navigation?
    @State private var deleting: DestinationDeletionIntent?
    @State private var search = ""

    private enum Navigation { case select(UUID?), add }

    private var filteredDestinations: [Destination] {
        guard !search.isEmpty else { return model.destinations }
        return model.destinations.filter { destination in
            let service = StorageService.identify(destination, plugin: model.plugins.first { $0.manifest.id == destination.pluginID })
            return destination.name.localizedStandardContains(search)
                || service.name.localizedStandardContains(search)
                || summary(for: destination, service: service).localizedStandardContains(search)
        }
    }

    private var selectedDestinationIsVisible: Bool {
        guard let selectedID else { return false }
        return filteredDestinations.contains { $0.id == selectedID }
    }

    private var selectedDestinationIsDefault: Bool {
        selectedID != nil && selectedID == model.preferences.defaultDestinationID
    }

    var body: some View {
        HSplitView {
            VStack(spacing: 0) {
                if model.destinations.count > 1 {
                    MacSearchField(text: $search, placeholder: L10n.tr("搜索上传目标"), identifier: "destination.search")
                        .frame(height: 28).padding(.horizontal, 10).frame(height: 52).disabled(saving)
                    Divider()
                }
                ScrollView {
                    LazyVStack(spacing: 4) {
                        ForEach(filteredDestinations) { destination in
                            let service = StorageService.identify(destination, plugin: model.plugins.first { $0.manifest.id == destination.pluginID })
                            let state = model.configurationState(for: destination)
                            let subtitle = summary(for: destination, service: service, state: state)
                            let isDefault = destination.id == model.preferences.defaultDestinationID
                            let isSelected = selectedID == destination.id
                            Button {
                                request(.select(destination.id))
                            } label: {
                                HStack(spacing: 10) {
                                    MacServiceIconTile(service: service, tileSize: 34, iconSize: 20)
                                    VStack(alignment: .leading, spacing: 3) {
                                        Text(destination.name)
                                            .font(.callout.weight(isSelected ? .semibold : .medium))
                                            .foregroundStyle(.primary)
                                            .lineLimit(1)
                                            .help(destination.name)
                                        Text(subtitle)
                                            .font(.caption)
                                            .foregroundStyle(state == .ready ? Color.secondary : Color.orange)
                                            .lineLimit(1)
                                            .help(subtitle)
                                    }
                                    Spacer(minLength: 0)
                                    if isDefault {
                                        Image(systemName: "star.fill")
                                            .font(.system(size: 10, weight: .semibold))
                                            .foregroundStyle(.orange)
                                            .padding(4)
                                            .background(Color.orange.opacity(0.14), in: Circle())
                                            .accessibilityLabel(L10n.tr("默认上传目标"))
                                    }
                                }
                                .padding(.horizontal, 10)
                                .padding(.vertical, 8)
                                .frame(maxWidth: .infinity, minHeight: 50, alignment: .leading)
                            }
                            .buttonStyle(MacRowButtonStyle(cornerRadius: 10, isSelected: isSelected))
                            .accessibilityAddTraits(isSelected ? .isSelected : [])
                            .contextMenu {
                                Button(L10n.tr("复制上传目标"), systemImage: "plus.square.on.square") {
                                    guard !saving, let generation = model.snapshotGeneration else { return }
                                    saving = true
                                    Task {
                                        defer { saving = false }
                                        do {
                                            if let duplicatedID = try await DestinationsView.duplicate(destination, model: model, expectedGeneration: generation),
                                               model.snapshotGeneration == generation, !dirty, !adding {
                                                selectedID = duplicatedID
                                            }
                                        } catch {
                                            model.error = error.localizedDescription
                                        }
                                    }
                                }
                                Button(L10n.tr("设为默认"), systemImage: "star.fill") {
                                    guard !saving, let generation = model.snapshotGeneration else { return }
                                    Task { await model.updatePreferences(changes: [.defaultDestinationID(destination.id)], expectedGeneration: generation) }
                                }.disabled(isDefault)
                                Button(L10n.tr("删除上传目标"), systemImage: "trash", role: .destructive) {
                                    guard !saving, let generation = model.snapshotGeneration else { return }
                                    deleting = DestinationDeletionIntent(destination: destination, generation: generation)
                                }
                            }
                        }
                    }
                    .padding(.horizontal, 8)
                    .padding(.vertical, 8)
                }
                .background(Color(nsColor: .controlBackgroundColor))
                .disabled(saving)
                .overlay {
                    if !search.isEmpty && filteredDestinations.isEmpty {
                        VStack(spacing: 10) {
                            Text(L10n.tr("没有匹配的目标")).font(.callout).foregroundStyle(.secondary)
                            Button(L10n.tr("清除搜索")) { search = "" }.buttonStyle(.borderless)
                        }.padding(12)
                    } else if model.destinations.isEmpty {
                        VStack(spacing: 8) {
                            Image(systemName: "externaldrive")
                                .font(.title3)
                                .foregroundStyle(.tertiary)
                            Text(L10n.tr("尚未添加上传目标"))
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                        .padding(12)
                    }
                }
                if !search.isEmpty, let selectedSnapshot, !selectedDestinationIsVisible {
                    Divider()
                    VStack(alignment: .leading, spacing: 6) {
                        Text(L10n.tr("正在编辑“\(selectedSnapshot.name)”"))
                            .font(.caption).foregroundStyle(.secondary).lineLimit(2)
                            .help(selectedSnapshot.name)
                        Button(L10n.tr("在列表中显示")) { search = "" }
                            .buttonStyle(.borderless).font(.caption)
                            .accessibilityIdentifier("destination.revealSelected")
                    }.frame(maxWidth: .infinity, alignment: .leading).padding(12)
                        .background(Color(nsColor: .controlBackgroundColor))
                }
                Divider()
                HStack(spacing: 4) {
                    Button { request(.add) } label: { Image(systemName: "plus") }
                        .help(L10n.tr("添加上传目标")).accessibilityLabel(L10n.tr("添加上传目标"))
                        .accessibilityIdentifier("destination.add")
                    Button {
                        guard let selectedSnapshot, let generation = model.snapshotGeneration else { return }
                        deleting = DestinationDeletionIntent(destination: selectedSnapshot, generation: generation)
                    } label: {
                        Image(systemName: "minus")
                            .opacity(selectedDestinationIsVisible ? 1 : 0.35)
                    }
                        .help(L10n.tr("删除上传目标")).accessibilityLabel(L10n.tr("删除上传目标"))
                        .accessibilityIdentifier("destination.delete")
                        .disabled(!selectedDestinationIsVisible)
                    Spacer()
                    Button { setDefault() } label: {
                        Image(systemName: selectedDestinationIsDefault ? "star.fill" : "star")
                            .foregroundStyle(selectedDestinationIsDefault ? .orange : .secondary)
                            .opacity(selectedDestinationIsVisible ? 1 : 0.35)
                    }
                        .help(selectedDestinationIsDefault ? L10n.tr("默认上传目标") : L10n.tr("设为默认"))
                        .accessibilityLabel(selectedDestinationIsDefault ? L10n.tr("默认上传目标") : L10n.tr("设为默认"))
                        .accessibilityIdentifier("destination.setDefault")
                        .disabled(!selectedDestinationIsVisible || selectedDestinationIsDefault)
                }.buttonStyle(MacIconButtonStyle(cornerRadius: 6, minSize: 26)).controlSize(.small)
                    .padding(.horizontal, 10).frame(height: 46).disabled(saving)
                    .background(Color(nsColor: .controlBackgroundColor))
            }.frame(minWidth: 210, idealWidth: 232, maxWidth: 264)
            Group {
                if adding || selectedSnapshot != nil {
                    let revision = editorRevision
                    DestinationEditor(model: model, existing: selectedSnapshot, embedded: true,
                                      onCompletion: { if revision == editorRevision { completeEditing($0) } },
                                      onDirtyChange: { if revision == editorRevision { dirty = $0 } },
                                      onSavingChange: { if revision == editorRevision { saving = $0 } })
                        .id(editorRevision)
                } else {
                    VStack(spacing: 16) {
                        MacTintedBadge(symbol: "externaldrive.badge.plus", color: UPicTheme.brandAzure, size: 54)
                        VStack(spacing: 6) {
                            Text(model.destinations.isEmpty ? L10n.tr("连接存储服务") : L10n.tr("选择一个上传目标"))
                                .font(.headline)
                            Text(L10n.tr("连接你自己的云存储，随时切换不同的上传目标。"))
                                .font(.callout)
                                .foregroundStyle(.secondary)
                        }
                        if model.destinations.isEmpty {
                            Button(L10n.tr("添加上传目标"), systemImage: "plus") { request(.add) }
                                .buttonStyle(.borderedProminent)
                                .tint(UPicTheme.brandAzure)
                        }
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .background(MacCanvasBackground())
                }
            }.frame(minWidth: 460, maxWidth: .infinity, maxHeight: .infinity)
        }
        .onAppear { selectInitialTarget() }
        .onChange(of: model.destinations) { _, _ in reconcileSelection() }
        .onChange(of: model.destinations.count) { _, count in if count <= 1 { search = "" } }
        .onChange(of: model.snapshotGeneration) { _, _ in
            // An account change must not retain another account's editable fields.
            dirty = false; adding = false; pendingNavigation = nil; deleting = nil; previousSelection = nil; search = ""
            selectInitialTarget(force: true)
        }
        .alert(L10n.tr("放弃未保存的修改？"), isPresented: Binding(get: { pendingNavigation != nil }, set: { if !$0 { pendingNavigation = nil } })) {
            Button(L10n.tr("继续编辑"), role: .cancel) { pendingNavigation = nil }
            if let navigation = pendingNavigation {
                Button(L10n.tr("放弃修改"), role: .destructive) {
                    pendingNavigation = nil; perform(navigation)
                }
            }
        } message: { Text(L10n.tr("当前修改尚未保存。")) }
        .confirmationDialog(L10n.tr("删除上传目标？"), isPresented: Binding(get: { deleting != nil }, set: { if !$0 { deleting = nil } })) {
            if let deleting {
                Button(L10n.tr("删除“\(deleting.name)”"), role: .destructive) {
                    guard !saving else { return }
                    let generation = deleting.generation
                    let revision = editorRevision
                    self.deleting = nil
                    saving = true
                    Task {
                        guard revision == editorRevision, generation == model.snapshotGeneration else { return }
                        await model.deleteDestination(deleting.id, expectedGeneration: generation)
                        guard revision == editorRevision, generation == model.snapshotGeneration else { return }
                        saving = false
                        if selectedID == deleting.id, !model.destinations.contains(where: { $0.id == deleting.id }) {
                            showAvailableTarget(preferred: filteredDestinations.first?.id)
                        }
                    }
                }
            }
        } message: {
            if let deleting, deleting.id == selectedID, dirty {
                Text(L10n.tr("未保存的修改会被放弃。删除会同步到其他设备，已有历史和已上传的文件会保留。"))
            } else {
                Text(L10n.tr("删除会同步到其他设备，已有历史和已上传的文件会保留。"))
            }
        }
    }

    private func summary(for destination: Destination, service: StorageService, state: ConfigurationState? = nil) -> String {
        service.destinationSubtitle(for: destination, state: state ?? model.configurationState(for: destination))
    }

    private func request(_ navigation: Navigation) {
        guard !saving else { return }
        if case let .select(id) = navigation, id == selectedID, !adding { return }
        if dirty { pendingNavigation = navigation }
        else { perform(navigation) }
    }
    private func perform(_ navigation: Navigation) {
        switch navigation {
        case let .select(id): show(id)
        case .add:
            if !adding { previousSelection = selectedID }
            selectedID = nil; selectedSnapshot = nil; adding = true
            dirty = false; editorRevision = UUID()
        }
    }
    private func show(_ id: UUID?) {
        selectedSnapshot = model.destinations.first { $0.id == id }
        selectedID = selectedSnapshot?.id
        adding = false; dirty = false; saving = false; editorRevision = UUID()
    }
    private func completeEditing(_ savedID: UUID?) {
        if let savedID { showAvailableTarget(preferred: savedID) }
        else { showAvailableTarget(preferred: adding ? previousSelection : selectedID) }
    }
    private func selectInitialTarget(force: Bool = false) {
        guard force || (selectedID == nil && !adding) else { return }
        showAvailableTarget(preferred: nil)
    }
    private func showAvailableTarget(preferred: UUID?) {
        let id = model.destinations.first(where: { $0.id == preferred })?.id
            ?? model.destinations.first(where: { $0.id == model.preferences.defaultDestinationID })?.id
            ?? model.destinations.first?.id
        // Keep the current query after saving a matching target. A rename,
        // cancelled draft or deletion may require revealing its replacement.
        if !filteredDestinations.contains(where: { $0.id == id }) { search = "" }
        show(id)
    }
    private func reconcileSelection() {
        guard !dirty, !saving, !adding else { return }
        if let selectedID, let updated = model.destinations.first(where: { $0.id == selectedID }) {
            if updated != selectedSnapshot { show(selectedID) }
        } else { selectInitialTarget(force: true) }
    }
    private func setDefault() {
        guard !saving, selectedDestinationIsVisible, let selectedID, let generation = model.snapshotGeneration else { return }
        Task { await model.updatePreferences(changes: [.defaultDestinationID(selectedID)], expectedGeneration: generation) }
    }
}

struct MacPreferencesView: View {
    let model: AppModel
    @Environment(\.locale) private var locale
    @Environment(\.openURL) private var openURL
    @State private var pane: Pane = .general
    @State private var state = PreferencesEditorState()
    @State private var importingLegacy = false
    @State private var showingPrivacy = false
    @State private var showingSyncDetails = false
    @State private var restoringShortcuts = false
    @State private var loginItem = MacLoginItemController.shared
    @State private var isVisible = false
    private enum Pane: String, CaseIterable { case general = "通用", integrations = "集成", sync = "同步", data = "数据", about = "关于" }
    private var preferencesReady: Bool { state.isReady(for: model) }
    private var needsPreferences: Bool { pane != .about && pane != .integrations }

    var body: some View {
        VStack(spacing: 0) {
            Picker(L10n.tr("设置分类"), selection: $pane) {
                ForEach(Pane.allCases, id: \.self) { Text(L10n.text($0.rawValue)).tag($0) }
            }.pickerStyle(.segmented).labelsHidden().frame(minWidth: 360, maxWidth: 520)
                .padding(.top, 20).padding(.bottom, 16)
            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    if needsPreferences {
                        if state.isLoading {
                            settingsGroup {
                                HStack(spacing: 10) {
                                    ProgressView().controlSize(.small)
                                    Text(L10n.tr("正在读取设置…")).foregroundStyle(.secondary)
                                }.padding(16).accessibilityIdentifier("settings.loading")
                            }
                        } else if let loadError = state.loadError {
                            settingsGroup {
                                HStack(spacing: 12) {
                                    MacTintedBadge(symbol: "exclamationmark.triangle.fill", color: .orange, size: 30)
                                    Text(loadError)
                                        .foregroundStyle(.secondary)
                                        .fixedSize(horizontal: false, vertical: true)
                                        .accessibilityElement(children: .ignore).accessibilityLabel(loadError)
                                        .accessibilityIdentifier("settings.loadError")
                                    Spacer(minLength: 8)
                                    Button(L10n.tr("重试")) { Task { await state.load(from: model) } }
                                        .controlSize(.small)
                                        .accessibilityIdentifier("settings.retryLoading")
                                }.padding(16)
                            }
                        }
                    }
                    switch pane {
                    case .general: general
                    case .integrations: MacIntegrationsView(model: model)
                    case .sync: synchronization
                    case .data: dataManagement
                    case .about: about
                    }
                }.frame(maxWidth: 580, alignment: .leading)
                    .padding(.horizontal, 24).padding(.bottom, 24)
                    .frame(maxWidth: .infinity, alignment: .top)
            }
        }
        .background(MacCanvasBackground())
        .textFieldStyle(.roundedBorder)
        .onAppear {
            isVisible = true
            if pane == .general { loginItem.refresh() }
        }
        .onDisappear { isVisible = false }
        .onChange(of: pane) { _, current in
            if isVisible && current == .general { loginItem.refresh() }
        }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            guard isVisible, pane == .general else { return }
            loginItem.refresh()
        }
        .task(id: model.snapshotGeneration) { await state.load(from: model) }
        .onChange(of: model.preferences) { _, value in
            state.applyExternalUpdate(value, model: model)
        }
        .onChange(of: state.preferences) { oldValue, value in
            state.saveChanges(from: oldValue, to: value, model: model)
        }
        .sheet(isPresented: $importingLegacy) { LegacyImportView(model: model) }
        .sheet(isPresented: $showingPrivacy) { PrivacyDataView(model: model) }
        .confirmationDialog(L10n.tr("恢复默认快捷键？"), isPresented: $restoringShortcuts) {
            Button(L10n.tr("恢复默认")) { MacKeyboardShortcuts.shared.restoreDefaults() }
            Button(L10n.tr("取消"), role: .cancel) {}
        } message: {
            Text(L10n.tr("两项快捷键将恢复为 \(MacKeyboardShortcuts.shared.defaultDescription)。"))
        }
    }
    private var loginApprovalMessage: some View {
        Text(L10n.tr("需要在系统设置中允许登录启动。"))
            .font(.caption).foregroundStyle(.secondary)
            .fixedSize(horizontal: false, vertical: true)
    }

    @ViewBuilder private var loginApprovalActions: some View {
        Button(L10n.tr("取消登录启动")) {
            Task { await loginItem.setEnabled(false) }
        }
        .fixedSize()
        .disabled(!loginItem.canChange)
        .accessibilityIdentifier("settings.cancelPendingLogin")
        Button(L10n.tr("打开系统设置"), action: loginItem.openSystemSettings).fixedSize()
    }

    private var general: some View {
        Group {
            settingsGroup {
                settingsRow(L10n.tr("登录时启动"), symbol: "power", color: .green) {
                    if loginItem.changing { ProgressView().controlSize(.small) }
                    Toggle(L10n.tr("登录时启动"), isOn: Binding(get: { loginItem.isEnabled }, set: { enabled in
                        Task { await loginItem.setEnabled(enabled) }
                    }))
                        .toggleStyle(.switch).controlSize(.small).labelsHidden()
                        .disabled(!loginItem.canChange)
                        .accessibilityIdentifier("settings.launchAtLogin")
                }
                if loginItem.requiresApproval {
                    ViewThatFits(in: .horizontal) {
                        HStack(alignment: .firstTextBaseline, spacing: 12) {
                            loginApprovalMessage
                            Spacer(minLength: 0)
                            loginApprovalActions
                        }
                        VStack(alignment: .leading, spacing: 8) {
                            loginApprovalMessage
                            HStack(spacing: 12) { loginApprovalActions }
                        }
                    }
                    .controlSize(.small)
                    .padding(.horizontal, 16).padding(.bottom, 12)
                }
                if let message = loginItem.errorMessage {
                    Text(message).font(.caption).foregroundStyle(.red)
                        .fixedSize(horizontal: false, vertical: true)
                        .padding(.horizontal, 16).padding(.bottom, 12)
                } else if loginItem.unavailable {
                    Text(L10n.tr("此运行环境不支持登录启动。"))
                        .font(.caption).foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                        .padding(.horizontal, 16).padding(.bottom, 12)
                }
                rowDivider
                settingsRow(L10n.tr("链接格式"), symbol: "link", color: UPicTheme.brandAzure) {
                    Picker(L10n.tr("链接格式"), selection: $state.preferences.outputFormat) {
                        ForEach(OutputFormat.allCases, id: \.self) { Text($0.label).tag($0) }
                    }.labelsHidden().frame(minWidth: 180, maxWidth: 230, alignment: .trailing)
                        .disabled(!preferencesReady)
                }
                if state.preferences.outputFormat == .custom {
                    rowDivider
                    OutputTemplateEditor(
                        model: model,
                        template: state.preferences.outputTemplate,
                        presets: state.preferences.customOutputTemplates,
                        encodeURLPath: state.preferences.encodeURLPath,
                        generation: state.accountGeneration
                    )
                        .id(state.accountGeneration)
                        .disabled(!preferencesReady)
                        .padding(16)
                }
                rowDivider
                settingsRow(L10n.tr("URL 路径编码"), symbol: "percent", color: .indigo) {
                    ConfigurationHelp(
                        L10n.tr("对链接路径中的空格和非 ASCII 字符进行百分号编码，兼容 Markdown 与各类编辑器。"),
                        title: L10n.tr("URL 路径编码")
                    )
                    Toggle(L10n.tr("URL 路径编码"), isOn: $state.preferences.encodeURLPath)
                        .toggleStyle(.switch).controlSize(.small).labelsHidden()
                        .disabled(!preferencesReady)
                        .accessibilityIdentifier("settings.encodeURLPath")
                }
                rowDivider
                settingsRow(L10n.tr("上传完成后自动复制链接"), symbol: "doc.on.clipboard", color: .teal) {
                    Toggle(L10n.tr("上传完成后自动复制链接"), isOn: $state.preferences.copyAfterUpload)
                        .toggleStyle(.switch).controlSize(.small).labelsHidden()
                        .disabled(!preferencesReady)
                }
            }
            settingsGroup(L10n.tr("访达"), symbol: "macwindow", color: UPicTheme.brandAzure,
                          help: L10n.tr("启用后，选中文件即可从右键菜单上传。在系统设置的“文件提供程序”中管理 uPic。")) {
                settingsRow(L10n.tr("右键上传")) { MacFinderExtensionControl() }
            }
            settingsGroup(L10n.tr("通知"), symbol: "bell.badge.fill", color: .red,
                          help: L10n.tr("上传完成或失败时提醒你。通知横幅和声音由系统设置管理。")) {
                settingsRow(L10n.tr("上传结果")) { MacUploadNotificationControl() }
                if let errorMessage = MacUploadNotifications.shared.errorMessage {
                    Text(errorMessage)
                        .font(.caption)
                        .foregroundStyle(.red)
                        .fixedSize(horizontal: false, vertical: true)
                        .padding(.horizontal, 16)
                        .padding(.bottom, 12)
                }
            }
            settingsGroup(L10n.tr("截图"), symbol: "camera.viewfinder", color: .blue,
                          help: MacScreenshotPreferences.shared.tool.setupHint) {
                MacScreenshotSettingsControl()
            }
            settingsGroup(L10n.tr("快捷键"), symbol: "command", color: .indigo,
                          help: L10n.tr("uPic 运行时可在其他 App 中使用。")) {
                settingsRow(L10n.tr("粘贴并上传")) { MacShortcutRecorder(action: .paste) }
                rowDivider
                settingsRow(L10n.tr("截图并上传")) { MacShortcutRecorder(action: .screenshot) }
                rowDivider
                HStack(spacing: 12) {
                    Text(L10n.tr("点击录制，Esc 取消，Delete 清空。"))
                        .font(.caption).foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                    Spacer(minLength: 8)
                    Button(L10n.tr("恢复默认…")) { restoringShortcuts = true }
                        .controlSize(.small).fixedSize().disabled(MacKeyboardShortcuts.shared.usesDefaults)
                        .accessibilityIdentifier("shortcut.restoreDefaults")
                }.padding(.horizontal, 16).padding(.vertical, 12)
            }
            settingsGroup {
                HStack(spacing: 14) {
                    MacSettingsBadge(symbol: "checkmark.seal.fill", color: model.entitlements.isPro ? .green : UPicTheme.brandAzure, size: 32)
                    VStack(alignment: .leading, spacing: 3) {
                        HStack(spacing: 7) {
                            Text("uPic Pro").font(.body.weight(.semibold))
                            if model.entitlements.isPro {
                                MacMetadataPill(text: L10n.tr("已解锁"), tint: .green, prominent: true)
                                    .fixedSize()
                            }
                        }
                        Text(model.entitlements.status).font(.callout).foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    Spacer(minLength: 12)
                    if model.entitlements.isPro {
                        Button(L10n.tr("详情…")) { model.showPro = true }
                            .fixedSize()
                            .accessibilityIdentifier("管理购买与体验")
                    } else {
                        Button(L10n.tr("详情…")) { model.showPro = true }
                            .fixedSize()
                            .buttonStyle(.borderedProminent)
                            .tint(UPicTheme.brandAzure)
                            .accessibilityIdentifier("管理购买与体验")
                    }
                }.padding(16)
            }
        }
    }
    private var synchronization: some View {
        Group {
            settingsGroup {
                HStack(alignment: .center, spacing: 14) {
                    MacSettingsBadge(symbol: "icloud.fill", color: .cyan, size: 34)
                    VStack(alignment: .leading, spacing: 3) {
                        Text("iCloud").font(.headline)
                        Text(SyncStatusPresentation.summaryTitle(for: model.syncPhase)).font(.callout).foregroundStyle(.secondary)
                            .accessibilityIdentifier("settings.syncStatus")
                    }
                    Spacer(minLength: 0)
                }.padding(16)
                rowDivider
                settingsRow(L10n.tr("缩略图空间"), symbol: "photo.stack.fill", color: .purple) {
                    Picker(L10n.tr("缩略图空间"), selection: $state.preferences.thumbnailBudgetBytes) {
                        Text(L10n.tr("不保存缩略图")).tag(Int64(0))
                        ForEach([50, 100, 250, 500], id: \.self) { Text("\($0) MB").tag(Int64($0 * 1024 * 1024)) }
                    }.labelsHidden().frame(minWidth: 180, maxWidth: 230, alignment: .trailing)
                        .disabled(!preferencesReady)
                }
                Text(SyncStatusPresentation.macScopeDescription(for: model.syncPhase)).font(.caption).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.horizontal, 16).padding(.bottom, 16)
            }
            settingsGroup {
                Button { withAnimation(.easeOut(duration: 0.16)) { showingSyncDetails.toggle() } } label: {
                    HStack(spacing: 12) {
                        MacSettingsBadge(symbol: "info.circle.fill", color: .gray, size: 24)
                        Text(L10n.tr("同步详情")).foregroundStyle(.primary)
                        Spacer(minLength: 8)
                        Image(systemName: showingSyncDetails ? "chevron.down" : "chevron.right")
                            .font(.caption.weight(.semibold)).foregroundStyle(.secondary)
                    }.frame(minHeight: 38).padding(.horizontal, 12)
                }
                .buttonStyle(MacRowButtonStyle(cornerRadius: 8))
                .padding(4)
                .accessibilityIdentifier("settings.syncDetails")
                .accessibilityValue(showingSyncDetails ? L10n.tr("已展开") : L10n.tr("已折叠"))
                if showingSyncDetails {
                    rowDivider
                    VStack(alignment: .leading, spacing: 12) {
                        if let message = model.syncMessage, !message.isEmpty {
                            Text(message).font(.callout).foregroundStyle(.secondary)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                        if let date = model.lastExport { syncDate(L10n.tr("最近上传到 iCloud"), date: date) }
                        if let date = model.lastImport { syncDate(L10n.tr("最近从 iCloud 接收"), date: date) }
                        Text(L10n.tr("同步由系统自动完成，其他设备可能需要一些时间接收。"))
                            .font(.caption).foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }.padding(16)
                }
            }
        }
    }
    private var dataManagement: some View {
        Group {
            settingsGroup {
                HStack(alignment: .center, spacing: 14) {
                    MacSettingsBadge(symbol: "square.and.arrow.down.fill", color: .orange, size: 32)
                    VStack(alignment: .leading, spacing: 4) {
                        Text(L10n.tr("导入旧版数据")).font(.body.weight(.semibold))
                        Text(L10n.tr("读取本机旧版数据，或从导出的 JSON 文件恢复配置与历史。"))
                            .font(.callout).foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    Spacer(minLength: 12)
                    Button(L10n.tr("导入…")) { importingLegacy = true }
                        .fixedSize()
                        .accessibilityLabel(L10n.tr("导入旧版数据"))
                }.padding(16)
            }
            settingsGroup {
                HStack(alignment: .center, spacing: 14) {
                    MacSettingsBadge(symbol: "sparkles", color: .teal, size: 32)
                    VStack(alignment: .leading, spacing: 4) {
                        Text(L10n.tr("本机缩略图缓存")).font(.body.weight(.semibold))
                        Text(L10n.tr("释放本机空间，保留历史链接和远端文件。"))
                            .font(.callout).foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    Spacer(minLength: 12)
                    if state.clearingCache { ProgressView().controlSize(.small) }
                    Button(L10n.tr("清理")) {
                        state.clearThumbnailCache(model: model, successMessage: L10n.tr("已清理本机缓存。"))
                    }
                    .fixedSize()
                    .disabled(!preferencesReady || state.clearingCache)
                    .accessibilityIdentifier("清理本机缩略图缓存")
                }.padding(16)
                if let cacheMessage = state.cacheMessage {
                    rowDivider
                    Label(cacheMessage, systemImage: "checkmark.circle.fill")
                        .font(.caption).foregroundStyle(.green)
                        .padding(.horizontal, 16).padding(.vertical, 12)
                }
            }
        }
    }
    private func settingsGroup<Content: View>(_ title: String? = nil, symbol: String? = nil, color: Color = UPicTheme.brandAzure, help: String? = nil, @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            if let title {
                HStack(spacing: 9) {
                    if let symbol {
                        MacSettingsBadge(symbol: symbol, color: color, size: 22)
                    }
                    Text(title).font(.subheadline.weight(.semibold))
                    Spacer(minLength: 0)
                    if let help { ConfigurationHelp(help, title: title) }
                }.padding(.horizontal, 16).padding(.top, 14).padding(.bottom, 6)
            }
            content()
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .macFlagshipCard(radius: MacTheme.cardRadius)
    }
    private func settingsRow<Content: View>(_ title: String, symbol: String? = nil, color: Color = UPicTheme.brandAzure, @ViewBuilder content: () -> Content) -> some View {
        HStack(spacing: 12) {
            if let symbol {
                MacSettingsBadge(symbol: symbol, color: color, size: 24)
            }
            Text(title)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 8)
            content()
        }.frame(minHeight: 44).padding(.horizontal, 16)
    }
    private var rowDivider: some View { Divider().padding(.horizontal, 16) }
    private func syncDate(_ label: String, date: Date) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 12) {
            Text(label).foregroundStyle(.secondary)
            Spacer(minLength: 12)
            Text(date, format: .dateTime.year().month().day().hour().minute().locale(locale))
                .monospacedDigit()
        }.font(.callout)
    }
    private var about: some View {
        Group {
            settingsGroup {
                HStack(spacing: 20) {
                    if let icon = NSApplication.shared.applicationIconImage {
                        Image(nsImage: icon).resizable().scaledToFit().frame(width: 76, height: 76)
                            .accessibilityHidden(true)
                    } else {
                        UPicCloudMark(size: 72)
                    }
                    VStack(alignment: .leading, spacing: 6) {
                        ViewThatFits(in: .horizontal) {
                            HStack(spacing: 8) {
                                Text("uPic").font(.system(size: 24, weight: .bold))
                                    .fixedSize()
                                aboutVersionPill
                            }
                            VStack(alignment: .leading, spacing: 4) {
                                Text("uPic").font(.system(size: 24, weight: .bold))
                                aboutVersionPill
                            }
                        }
                        Text(L10n.tr("上传文件，复制分享链接。")).font(.callout).foregroundStyle(.secondary)
                    }
                    Spacer(minLength: 0)
                }.padding(22)
            }
            settingsGroup {
                Button { showingPrivacy = true } label: {
                    HStack(spacing: 12) {
                        MacSettingsBadge(symbol: "hand.raised.fill", color: .green, size: 28)
                        Text(L10n.tr("隐私与数据")).foregroundStyle(.primary)
                        Spacer(minLength: 12)
                        Image(systemName: "chevron.right").font(.caption.weight(.semibold)).foregroundStyle(.tertiary)
                    }.padding(.horizontal, 12).padding(.vertical, 11)
                }
                .buttonStyle(MacRowButtonStyle(cornerRadius: 8))
                .padding(4)
                .accessibilityIdentifier("settings.privacy")
                rowDivider
                Button { openURL(UPicWebsite.home(for: locale)) } label: {
                    HStack(spacing: 12) {
                        MacSettingsBadge(symbol: "globe", color: UPicTheme.brandAzure, size: 28)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(L10n.tr("官方网站")).foregroundStyle(.primary)
                            Text(verbatim: "upic.svend.cc").font(.caption).foregroundStyle(.secondary)
                        }
                        Spacer(minLength: 12)
                        Image(systemName: "arrow.up.right").font(.caption.weight(.semibold)).foregroundStyle(.tertiary)
                    }.padding(.horizontal, 12).padding(.vertical, 11)
                }
                .buttonStyle(MacRowButtonStyle(cornerRadius: 8))
                .padding(4)
                rowDivider
                Button { openURL(UPicWebsite.support(for: locale)) } label: {
                    HStack(spacing: 12) {
                        MacSettingsBadge(symbol: "questionmark.circle.fill", color: .teal, size: 28)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(L10n.tr("使用与支持")).foregroundStyle(.primary)
                            Text(verbatim: "upic.svend.cc/support").font(.caption).foregroundStyle(.secondary)
                        }
                        Spacer(minLength: 12)
                        Image(systemName: "arrow.up.right").font(.caption.weight(.semibold)).foregroundStyle(.tertiary)
                    }.padding(.horizontal, 12).padding(.vertical, 11)
                }
                .buttonStyle(MacRowButtonStyle(cornerRadius: 8))
                .padding(4)
                rowDivider
                Button { openURL(URL(string: "https://github.com/gee1k/uPic")!) } label: {
                    HStack(spacing: 12) {
                        MacSettingsBadge(symbol: "chevron.left.forwardslash.chevron.right", color: .indigo, size: 28)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(L10n.tr("uPic 项目主页")).foregroundStyle(.primary)
                            Text(verbatim: "GitHub · gee1k/uPic").font(.caption).foregroundStyle(.secondary)
                        }
                        Spacer(minLength: 12)
                        Image(systemName: "arrow.up.right").font(.caption.weight(.semibold)).foregroundStyle(.tertiary)
                    }.padding(.horizontal, 12).padding(.vertical, 11)
                }
                .buttonStyle(MacRowButtonStyle(cornerRadius: 8))
                .padding(4)
            }
            Text(L10n.tr("由 Svend 与社区贡献者共同维护。"))
                .font(.caption).foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.horizontal, 16).padding(.top, 2)
        }
    }

    @ViewBuilder private var aboutVersionPill: some View {
        if let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String {
            let build = Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String
            MacMetadataPill(
                text: build.map { L10n.tr("版本 \(version)（Build \($0)）") } ?? L10n.tr("版本 \(version)"),
                tint: UPicTheme.brandAzure,
                prominent: true
            )
            .fixedSize()
        } else if let build = Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String {
            MacMetadataPill(text: "Build \(build)")
                .fixedSize()
        }
    }
}
#endif
