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
        selectedID != nil && selectedID == model.snapshot.preferences.defaultDestinationID
    }

    var body: some View {
        HSplitView {
            VStack(spacing: 0) {
                if model.destinations.count > 1 {
                    MacSearchField(text: $search, placeholder: L10n.tr("搜索上传目标"), identifier: "destination.search")
                        .frame(height: 28).padding(.horizontal, 10).frame(height: 52).disabled(saving)
                    Divider()
                }
                List(selection: Binding(get: { selectedID }, set: { id in
                    // Filtering can hide the selected row. Keep its editor and
                    // unsaved draft until the user explicitly selects a target.
                    if let id { request(.select(id)) }
                })) {
                    ForEach(filteredDestinations) { destination in
                        let service = StorageService.identify(destination, plugin: model.plugins.first { $0.manifest.id == destination.pluginID })
                        HStack(spacing: 10) {
                            StorageServiceIcon(service: service, size: 24)
                            VStack(alignment: .leading, spacing: 3) {
                                Text(destination.name).lineLimit(1).help(destination.name)
                                Text(summary(for: destination, service: service))
                                    .font(.caption).foregroundStyle(.secondary).lineLimit(1)
                                    .help(summary(for: destination, service: service))
                            }
                            Spacer(minLength: 0)
                            if destination.id == model.snapshot.preferences.defaultDestinationID {
                                Image(systemName: "star.fill").font(.system(size: 9)).foregroundStyle(.secondary)
                                    .accessibilityLabel(L10n.tr("默认上传目标"))
                            }
                        }.frame(minHeight: 40).padding(.vertical, 3).tag(destination.id)
                    }
                }.listStyle(.inset)
                    .scrollContentBackground(.hidden)
                    .background(Color(nsColor: .controlBackgroundColor))
                    .disabled(saving)
                    .overlay {
                        if !search.isEmpty && filteredDestinations.isEmpty {
                            VStack(spacing: 10) {
                                Text(L10n.tr("没有匹配的目标")).font(.callout).foregroundStyle(.secondary)
                                Button(L10n.tr("清除搜索")) { search = "" }.buttonStyle(.borderless)
                            }.padding(12)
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
                    Button { request(.add) } label: { Image(systemName: "plus").frame(width: 26, height: 26) }
                        .help(L10n.tr("添加上传目标")).accessibilityLabel(L10n.tr("添加上传目标"))
                        .accessibilityIdentifier("destination.add")
                    Button {
                        guard let selectedSnapshot, let generation = model.snapshotGeneration else { return }
                        deleting = DestinationDeletionIntent(destination: selectedSnapshot, generation: generation)
                    } label: { Image(systemName: "minus").frame(width: 26, height: 26) }
                        .help(L10n.tr("删除上传目标")).accessibilityLabel(L10n.tr("删除上传目标"))
                        .accessibilityIdentifier("destination.delete")
                        .disabled(!selectedDestinationIsVisible)
                    Spacer()
                    Button { setDefault() } label: {
                        Image(systemName: selectedDestinationIsDefault ? "star.fill" : "star").frame(width: 26, height: 26)
                    }
                        .help(selectedDestinationIsDefault ? L10n.tr("默认上传目标") : L10n.tr("设为默认"))
                        .accessibilityLabel(selectedDestinationIsDefault ? L10n.tr("默认上传目标") : L10n.tr("设为默认"))
                        .accessibilityIdentifier("destination.setDefault")
                        .disabled(!selectedDestinationIsVisible || selectedDestinationIsDefault)
                }.buttonStyle(.borderless).controlSize(.small)
                    .padding(.horizontal, 8).frame(height: 48).disabled(saving)
                    .background(Color(nsColor: .controlBackgroundColor))
            }.frame(minWidth: 190, idealWidth: 204, maxWidth: 224)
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
                        Text(model.destinations.isEmpty ? L10n.tr("添加上传目标") : L10n.tr("选择一个上传目标")).foregroundStyle(.secondary)
                        if model.destinations.isEmpty {
                            Button(L10n.tr("添加上传目标"), systemImage: "plus") { request(.add) }
                        }
                    }.frame(maxWidth: .infinity, maxHeight: .infinity)
                }
            }.frame(minWidth: 440, maxWidth: .infinity, maxHeight: .infinity)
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
                        if !model.destinations.contains(where: { $0.id == deleting.id }) {
                            showAvailableTarget(preferred: filteredDestinations.first?.id)
                        }
                    }
                }
            }
        } message: {
            Text(dirty ? L10n.tr("未保存的修改会被放弃。删除会同步到其他设备，已有历史和已上传的文件会保留。") : L10n.tr("删除会同步到其他设备，已有历史和已上传的文件会保留。"))
        }
    }

    private func summary(for destination: Destination, service: StorageService) -> String {
        let state = model.configurationState(for: destination)
        if state != .ready {
            return "\(service.name) · \(state.label)"
        }
        if let address = destination.configuration["publicBaseURL"], let host = URL(string: address)?.host {
            return host
        }
        return service.name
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
            ?? model.destinations.first(where: { $0.id == model.snapshot.preferences.defaultDestinationID })?.id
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
    @State private var pane: Pane = .general
    @State private var state = PreferencesEditorState()
    @State private var importingLegacy = false
    @State private var showingPrivacy = false
    @State private var showingSyncDetails = false
    @State private var restoringShortcuts = false
    @State private var loginItem = MacLoginItemController.shared
    private enum Pane: String, CaseIterable { case general = "通用", sync = "同步", data = "数据", about = "关于" }
    private var preferencesReady: Bool { state.isReady(for: model) }

    var body: some View {
        VStack(spacing: 0) {
            Picker(L10n.tr("设置分类"), selection: $pane) {
                ForEach(Pane.allCases, id: \.self) { Text(L10n.text($0.rawValue)).tag($0) }
            }.pickerStyle(.segmented).labelsHidden().frame(width: 320)
                .padding(.top, 20).padding(.bottom, 16)
            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    if pane != .about {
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
                                    Label(loadError, systemImage: "exclamationmark.circle")
                                        .foregroundStyle(.secondary)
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
                    Group {
                        switch pane {
                        case .general: general
                        case .sync: synchronization
                        case .data: dataManagement
                        case .about: about
                        }
                    }
                    .disabled(pane != .about && !preferencesReady)
                }.frame(maxWidth: 540, alignment: .leading)
                    .padding(.horizontal, 24).padding(.bottom, 24)
                    .frame(maxWidth: .infinity, alignment: .top)
            }
        }
        .background {
            Color(nsColor: .windowBackgroundColor).overlay(Color.primary.opacity(0.035))
        }
        .textFieldStyle(.roundedBorder)
        .onAppear { loginItem.refresh() }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            loginItem.refresh()
        }
        .task(id: model.snapshotGeneration) { await state.load(from: model) }
        .onChange(of: model.snapshot.preferences) { _, value in
            state.applyExternalUpdate(value, model: model)
        }
        .onChange(of: state.preferences) { oldValue, value in
            state.saveChanges(from: oldValue, to: value, model: model)
        }
        .sheet(isPresented: $importingLegacy) { LegacyImportView(model: model) }
        .sheet(isPresented: $showingPrivacy) { PrivacyDataView() }
        .confirmationDialog(L10n.tr("恢复默认快捷键？"), isPresented: $restoringShortcuts) {
            Button(L10n.tr("恢复默认")) { MacKeyboardShortcuts.shared.restoreDefaults() }
            Button(L10n.tr("取消"), role: .cancel) {}
        } message: {
            Text(L10n.tr("两项快捷键将恢复为 \(MacKeyboardShortcuts.shared.defaultDescription)。"))
        }
    }
    private var general: some View {
        Group {
            settingsGroup {
                settingsRow(L10n.tr("登录时启动")) {
                    if loginItem.changing { ProgressView().controlSize(.small) }
                    Toggle(L10n.tr("登录时启动"), isOn: Binding(get: { loginItem.isEnabled }, set: { enabled in
                        Task { await loginItem.setEnabled(enabled) }
                    }))
                        .toggleStyle(.switch).controlSize(.small).labelsHidden()
                        .disabled(!loginItem.canChange)
                        .accessibilityIdentifier("settings.launchAtLogin")
                }
                if loginItem.requiresApproval {
                    HStack(alignment: .firstTextBaseline, spacing: 12) {
                        Text(L10n.tr("需要在系统设置中允许登录启动。"))
                            .font(.caption).foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                        Spacer(minLength: 0)
                        Button(L10n.tr("取消登录启动")) {
                            Task { await loginItem.setEnabled(false) }
                        }.controlSize(.small).disabled(!loginItem.canChange)
                            .accessibilityIdentifier("settings.cancelPendingLogin")
                        Button(L10n.tr("打开系统设置"), action: loginItem.openSystemSettings).controlSize(.small)
                    }.padding(.horizontal, 16).padding(.bottom, 12)
                }
                if let message = loginItem.errorMessage {
                    Text(message).font(.caption).foregroundStyle(.red)
                        .fixedSize(horizontal: false, vertical: true)
                        .padding(.horizontal, 16).padding(.bottom, 12)
                } else if loginItem.unavailable {
                    Text(L10n.tr("此运行环境不支持登录启动。"))
                        .font(.caption).foregroundStyle(.secondary)
                        .padding(.horizontal, 16).padding(.bottom, 12)
                }
                rowDivider
                settingsRow(L10n.tr("复制格式")) {
                    Picker(L10n.tr("复制格式"), selection: $state.preferences.outputFormat) {
                        ForEach(OutputFormat.allCases, id: \.self) { Text($0.label).tag($0) }
                    }.labelsHidden().frame(width: 180, alignment: .trailing)
                }
                if state.preferences.outputFormat == .custom {
                    rowDivider
                    OutputTemplateEditor(model: model, template: state.preferences.outputTemplate, generation: state.accountGeneration)
                        .id(state.accountGeneration)
                        .padding(16)
                }
                rowDivider
                settingsRow(L10n.tr("上传完成后自动复制链接")) {
                    Toggle(L10n.tr("上传完成后自动复制链接"), isOn: $state.preferences.copyAfterUpload)
                        .toggleStyle(.switch).controlSize(.small).labelsHidden()
                }
            }
            settingsGroup(L10n.tr("访达"), help: L10n.tr("启用后，选中文件即可从右键菜单上传。在系统设置的“文件提供程序”中管理 uPic。")) {
                settingsRow(L10n.tr("右键上传")) { MacFinderExtensionControl() }
            }
            settingsGroup(L10n.tr("通知"), help: L10n.tr("上传完成或失败时提醒你。通知横幅和声音由系统设置管理。")) {
                settingsRow(L10n.tr("上传结果")) { MacUploadNotificationControl() }
            }
            settingsGroup(L10n.tr("快捷键"), help: L10n.tr("uPic 运行时可在其他 App 中使用。")) {
                settingsRow(L10n.tr("粘贴并上传")) { MacShortcutRecorder(action: .paste) }
                rowDivider
                settingsRow(L10n.tr("截图并上传")) { MacShortcutRecorder(action: .screenshot) }
                rowDivider
                HStack(spacing: 12) {
                    Text(L10n.tr("点击录制，Esc 取消，Delete 清空。"))
                        .font(.caption).foregroundStyle(.secondary)
                    Spacer(minLength: 8)
                    Button(L10n.tr("恢复默认…")) { restoringShortcuts = true }
                        .controlSize(.small).disabled(MacKeyboardShortcuts.shared.usesDefaults)
                        .accessibilityIdentifier("shortcut.restoreDefaults")
                }.padding(.horizontal, 16).padding(.vertical, 12)
            }
            settingsGroup {
                HStack(spacing: 12) {
                    settingsIcon("checkmark.seal")
                    VStack(alignment: .leading, spacing: 4) {
                        Text("uPic Pro").font(.body.weight(.medium))
                        Text(model.entitlements.status).font(.callout).foregroundStyle(.secondary)
                    }
                    Spacer(minLength: 12)
                    Button(L10n.tr("详情…")) { model.showPro = true }.accessibilityIdentifier("管理购买与体验")
                }.padding(16)
            }
        }
    }
    private var synchronization: some View {
        Group {
            settingsGroup {
                HStack(alignment: .top, spacing: 12) {
                    settingsIcon("icloud", accent: true)
                    VStack(alignment: .leading, spacing: 5) {
                        Text("iCloud").font(.headline)
                        Text(SyncStatusPresentation.summaryTitle(for: model.syncPhase)).font(.callout).foregroundStyle(.secondary)
                            .accessibilityIdentifier("settings.syncStatus")
                    }
                    Spacer(minLength: 0)
                }.padding(16)
                rowDivider
                settingsRow(L10n.tr("缩略图空间")) {
                    Picker(L10n.tr("缩略图空间"), selection: $state.preferences.thumbnailBudgetBytes) {
                        Text(L10n.tr("不保存缩略图")).tag(Int64(0))
                        ForEach([50, 100, 250, 500], id: \.self) { Text("\($0) MB").tag(Int64($0 * 1024 * 1024)) }
                    }.labelsHidden().frame(width: 180, alignment: .trailing)
                }
                Text(SyncStatusPresentation.macScopeDescription(for: model.syncPhase)).font(.caption).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.horizontal, 16).padding(.bottom, 16)
            }
            settingsGroup {
                Button { withAnimation { showingSyncDetails.toggle() } } label: {
                    HStack(spacing: 12) {
                        Text(L10n.tr("同步详情")).foregroundStyle(.primary)
                        Spacer(minLength: 8)
                        Image(systemName: showingSyncDetails ? "chevron.down" : "chevron.right")
                            .font(.caption.weight(.semibold)).foregroundStyle(.secondary)
                    }.frame(minHeight: 44).padding(.horizontal, 16).contentShape(Rectangle())
                }.buttonStyle(.plain)
                    .accessibilityIdentifier("settings.syncDetails")
                    .accessibilityValue(showingSyncDetails ? L10n.tr("已展开") : L10n.tr("已折叠"))
                if showingSyncDetails {
                    rowDivider
                    VStack(alignment: .leading, spacing: 14) {
                        if let message = model.syncMessage, !message.isEmpty {
                            Text(message).font(.callout).foregroundStyle(.secondary)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                        if let date = model.lastExport { syncDate(L10n.tr("最近上传到 iCloud"), date: date) }
                        if let date = model.lastImport { syncDate(L10n.tr("最近从 iCloud 接收"), date: date) }
                        Text(L10n.tr("同步由系统自动完成，其他设备可能需要一些时间接收。"))
                            .font(.caption).foregroundStyle(.secondary)
                    }.padding(16)
                }
            }
        }
    }
    private var dataManagement: some View {
        Group {
            settingsGroup {
                HStack(alignment: .center, spacing: 12) {
                    settingsIcon("square.and.arrow.down")
                    VStack(alignment: .leading, spacing: 5) {
                        Text(L10n.tr("导入旧版数据")).font(.body.weight(.medium))
                        Text(L10n.tr("读取本机旧版数据，或从导出的 JSON 文件恢复配置与历史。"))
                            .font(.callout).foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    Spacer(minLength: 12)
                    Button(L10n.tr("导入…")) { importingLegacy = true }
                        .accessibilityLabel(L10n.tr("导入旧版配置"))
                }.padding(16)
            }
            settingsGroup {
                HStack(alignment: .center, spacing: 12) {
                    settingsIcon("photo.on.rectangle")
                    VStack(alignment: .leading, spacing: 5) {
                        Text(L10n.tr("本机缩略图缓存")).font(.body.weight(.medium))
                        Text(L10n.tr("释放本机空间，保留历史链接和远端文件。"))
                            .font(.callout).foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    Spacer(minLength: 12)
                    if state.clearingCache { ProgressView().controlSize(.small) }
                    Button(L10n.tr("清理")) {
                        state.clearThumbnailCache(model: model, successMessage: L10n.tr("已清理本机缓存。"))
                    }.disabled(state.clearingCache)
                        .accessibilityIdentifier("清理本机缩略图缓存")
                }.padding(16)
                if let cacheMessage = state.cacheMessage {
                    rowDivider
                    Label(cacheMessage, systemImage: "checkmark.circle")
                        .font(.caption).foregroundStyle(.secondary)
                        .padding(.horizontal, 16).padding(.vertical, 12)
                }
            }
        }
    }
    private func settingsGroup<Content: View>(_ title: String? = nil, help: String? = nil, @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            if let title {
                HStack(spacing: 8) {
                    Text(title).font(.body.weight(.semibold))
                    Spacer(minLength: 0)
                    if let help { ConfigurationHelp(help, title: title) }
                }.padding(.horizontal, 16).padding(.top, 14).padding(.bottom, 6)
            }
            content()
        }.frame(maxWidth: .infinity, alignment: .leading)
            .background(Color(nsColor: .controlBackgroundColor), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
            .overlay {
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .strokeBorder(Color(nsColor: .separatorColor).opacity(0.5), lineWidth: 0.5)
                    .allowsHitTesting(false)
            }
    }
    private func settingsRow<Content: View>(_ title: String, @ViewBuilder content: () -> Content) -> some View {
        HStack(spacing: 16) {
            Text(title)
            Spacer(minLength: 8)
            content()
        }.frame(minHeight: 44).padding(.horizontal, 16)
    }
    private var rowDivider: some View { Divider().padding(.horizontal, 16) }
    private func settingsIcon(_ symbol: String, accent: Bool = false) -> some View {
        Image(systemName: symbol).font(.system(size: 20, weight: .regular))
            .foregroundStyle(accent ? Color.accentColor : Color.secondary)
            .frame(width: 32, height: 32).accessibilityHidden(true)
    }
    private func syncDate(_ label: String, date: Date) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 12) {
            Text(label).foregroundStyle(.secondary)
            Spacer(minLength: 12)
            Text(date, format: .dateTime.year().month().day().hour().minute().locale(locale))
        }.font(.callout)
    }
    private var about: some View {
        Group {
            settingsGroup {
                HStack(spacing: 18) {
                    if let icon = NSApplication.shared.applicationIconImage {
                        Image(nsImage: icon).resizable().scaledToFit().frame(width: 72, height: 72)
                            .accessibilityHidden(true)
                    }
                    VStack(alignment: .leading, spacing: 6) {
                        Text("uPic").font(.system(size: 23, weight: .semibold))
                        let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String
                        let build = Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String
                        if let version {
                            Text(build.map { L10n.tr("版本 \(version)（Build \($0)）") } ?? L10n.tr("版本 \(version)"))
                                .font(.callout).foregroundStyle(.secondary)
                        } else if let build {
                            Text("Build \(build)").font(.callout).foregroundStyle(.secondary)
                        }
                        Text(L10n.tr("上传文件，复制分享链接。")).font(.callout).foregroundStyle(.secondary)
                    }
                    Spacer(minLength: 0)
                }.padding(24)
            }
            settingsGroup {
                Button { showingPrivacy = true } label: {
                    HStack(spacing: 12) {
                        settingsIcon("hand.raised")
                        Text(L10n.tr("隐私与数据")).foregroundStyle(.primary)
                        Spacer(minLength: 12)
                        Image(systemName: "chevron.right").font(.callout).foregroundStyle(.secondary)
                    }.padding(16).contentShape(Rectangle())
                }.buttonStyle(.plain).accessibilityIdentifier("settings.privacy")
            }
            settingsGroup {
                Link(destination: URL(string: "https://github.com/gee1k/uPic")!) {
                    HStack(spacing: 12) {
                        settingsIcon("chevron.left.forwardslash.chevron.right")
                        VStack(alignment: .leading, spacing: 4) {
                            Text(L10n.tr("uPic 项目主页")).foregroundStyle(.primary)
                            Text("GitHub · gee1k/uPic").font(.callout).foregroundStyle(.secondary)
                        }
                        Spacer(minLength: 12)
                        Image(systemName: "arrow.up.right").font(.callout).foregroundStyle(.secondary)
                    }.padding(16).contentShape(Rectangle())
                }.buttonStyle(.plain)
            }
            Text(L10n.tr("由 Svend 与社区贡献者共同维护。"))
                .font(.caption).foregroundStyle(.secondary).padding(.horizontal, 16).padding(.top, 2)
        }
    }
}
#endif
