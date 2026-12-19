import UPicLocalization
import SwiftUI
import UPicDomain
import UPicPlugins

extension PluginsView {
    @ViewBuilder func pluginDetails(_ plugin: PluginPackage) -> some View {
        #if os(macOS)
        desktopPluginDetails(plugin)
        #else
        NavigationStack {
            Form {
                Section {
                    VStack(alignment: .leading, spacing: 12) {
                        HStack(spacing: 14) {
                            ZStack {
                                RoundedRectangle(cornerRadius: 14, style: .continuous)
                                    .fill(UPicTheme.elevatedSurface)
                                    .frame(width: 54, height: 54)
                                StorageServiceIcon(service: .identify(plugin), size: 34)
                            }
                            VStack(alignment: .leading, spacing: 6) {
                                Text(plugin.localizedManifest().name)
                                    .font(.title3.weight(.semibold))
                                    .fixedSize(horizontal: false, vertical: true)
                                ViewThatFits(in: .horizontal) {
                                    HStack(spacing: 6) {
                                        IOSMetadataPill(
                                            text: plugin.isBundled ? L10n.tr("内置") : L10n.tr("第三方"),
                                            tint: plugin.isBundled ? UPicTheme.brandAzure : .indigo,
                                            prominent: true
                                        )
                                        .fixedSize()
                                        IOSMetadataPill(
                                            text: isDisabled(plugin) ? L10n.tr("已停用") : L10n.tr("已启用"),
                                            tint: isDisabled(plugin) ? .secondary : .green,
                                            prominent: !isDisabled(plugin)
                                        )
                                        .fixedSize()
                                        Text("v\(plugin.manifest.version)")
                                            .font(.caption.monospacedDigit())
                                            .foregroundStyle(.secondary)
                                            .fixedSize()
                                    }
                                    VStack(alignment: .leading, spacing: 6) {
                                        HStack(spacing: 6) {
                                            IOSMetadataPill(
                                                text: plugin.isBundled ? L10n.tr("内置") : L10n.tr("第三方"),
                                                tint: plugin.isBundled ? UPicTheme.brandAzure : .indigo,
                                                prominent: true
                                            )
                                            .fixedSize()
                                            IOSMetadataPill(
                                                text: isDisabled(plugin) ? L10n.tr("已停用") : L10n.tr("已启用"),
                                                tint: isDisabled(plugin) ? .secondary : .green,
                                                prominent: !isDisabled(plugin)
                                            )
                                            .fixedSize()
                                        }
                                        Text("v\(plugin.manifest.version)")
                                            .font(.caption.monospacedDigit())
                                            .foregroundStyle(.secondary)
                                            .fixedSize()
                                    }
                                    VStack(alignment: .leading, spacing: 6) {
                                        IOSMetadataPill(
                                            text: plugin.isBundled ? L10n.tr("内置") : L10n.tr("第三方"),
                                            tint: plugin.isBundled ? UPicTheme.brandAzure : .indigo,
                                            prominent: true
                                        )
                                        .fixedSize()
                                        IOSMetadataPill(
                                            text: isDisabled(plugin) ? L10n.tr("已停用") : L10n.tr("已启用"),
                                            tint: isDisabled(plugin) ? .secondary : .green,
                                            prominent: !isDisabled(plugin)
                                        )
                                        .fixedSize()
                                        Text("v\(plugin.manifest.version)")
                                            .font(.caption.monospacedDigit())
                                            .foregroundStyle(.secondary)
                                            .fixedSize()
                                    }
                                }
                            }
                            Spacer(minLength: 0)
                        }
                        if !serviceDescription(plugin).isEmpty {
                            Text(serviceDescription(plugin))
                                .font(.subheadline)
                                .foregroundStyle(.secondary)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    }
                    .padding(.vertical, 4)
                }

                Section {
                    LabeledContent {
                        Text(plugin.manifest.publisher)
                            .foregroundStyle(.secondary)
                    } label: {
                        HStack(spacing: 12) {
                            IOSSettingsBadge(symbol: "person.crop.circle.fill", color: .blue)
                            Text(L10n.tr("发布者"))
                        }
                    }

                    LabeledContent {
                        Text(plugin.manifest.id)
                            .font(.footnote.monospaced())
                            .foregroundStyle(.secondary)
                            .textSelection(.enabled)
                            .accessibilityIdentifier("plugin.identifier")
                    } label: {
                        HStack(spacing: 12) {
                            IOSSettingsBadge(symbol: "tag.fill", color: .gray)
                            Text(L10n.tr("插件标识"))
                        }
                    }
                    .accessibilityElement(children: .contain)

                    Button { review(plugin) } label: {
                        HStack(spacing: 12) {
                            let isTrustedVersion = trusted.contains(versionKey(plugin))
                            IOSSettingsBadge(
                                symbol: isTrustedVersion ? "checkmark.shield.fill" : "exclamationmark.shield.fill",
                                color: isTrustedVersion ? .green : .orange
                            )
                            Text(isTrustedVersion ? L10n.tr("查看访问权限") : L10n.tr("审核权限并信任"))
                                .foregroundStyle(.primary)
                            Spacer(minLength: 8)
                            Image(systemName: "chevron.right")
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(.tertiary)
                        }
                    }
                    .tint(.primary)
                    authorizationRecovery
                }

                if plugin.manifest.updateURL != nil {
                    Section {
                        Button { checkForUpdate(plugin) } label: {
                            HStack(spacing: 12) {
                                IOSSettingsBadge(symbol: "arrow.triangle.2.circlepath", color: UPicTheme.brandAzure)
                                Text(L10n.tr("检查更新"))
                                    .foregroundStyle(.primary)
                                Spacer(minLength: 8)
                                if busy.contains(plugin.manifest.id) {
                                    ProgressView().controlSize(.small)
                                }
                            }
                        }
                        .tint(.primary)
                        .disabled(updatesUnavailable(plugin) || !trusted.contains(versionKey(plugin)))
                        .accessibilityIdentifier("plugin.update.check")

                        Toggle(isOn: Binding(
                            get: { automaticUpdates[plugin.manifest.id] ?? false },
                            set: { setAutomaticUpdates($0, for: plugin) }
                        )) {
                            HStack(spacing: 12) {
                                IOSSettingsBadge(symbol: "sparkles", color: .indigo)
                                Text(L10n.tr("自动更新"))
                            }
                        }
                        .disabled(updatesUnavailable(plugin) || (!hasTrustedUpdateSource(plugin) && automaticUpdates[plugin.manifest.id] != true))
                        .accessibilityIdentifier("plugin.update.automatic")

                        if let message = model.pluginUpdateMessages[plugin.manifest.id] {
                            Text(message).font(.footnote).foregroundStyle(.secondary)
                        }
                    } header: { Text(L10n.tr("更新")) }
                    footer: {
                        if let message = updateAvailabilityMessage(plugin) {
                            Text(message).accessibilityIdentifier("plugin.update.availability")
                        }
                    }
                }

                if (model.installedPluginVersions[plugin.manifest.id]?.count ?? 0) > 1 {
                    Section(L10n.tr("已安装版本")) {
                        HStack(spacing: 12) {
                            IOSSettingsBadge(symbol: "square.stack.3d.up.fill", color: .teal)
                            versionMenu(plugin)
                                .buttonStyle(.bordered)
                                .controlSize(.small)
                                .fixedSize()
                        }
                    }
                }

                Section {
                    if model.disabledPlugins.contains(where: { $0.manifest.id == plugin.manifest.id }) {
                        Button {
                            Task {
                                let enabled = await model.setPluginEnabled(id: plugin.manifest.id, enabled: true)
                                if !enabled { consumeModelErrorIntoChildSheetIfNeeded() }
                                await refresh()
                            }
                        } label: {
                            Text(L10n.tr("重新启用插件"))
                                .font(.body.weight(.medium))
                                .frame(maxWidth: .infinity)
                        }
                    } else {
                        Button(role: .destructive) { deactivating = plugin } label: {
                            Text(L10n.tr("停用插件"))
                                .font(.body.weight(.medium))
                                .frame(maxWidth: .infinity)
                        }
                    }
                }
                .disabled(busy.contains(plugin.manifest.id))
            }
            .formStyle(.grouped)
            .navigationTitle(L10n.tr("插件详情"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button(L10n.tr("完成")) { selectedPlugin = nil } } }
            .confirmationDialog(L10n.tr("停用这个插件？"), isPresented: deactivationBinding(inDetails: true)) {
                deactivationActions
            } message: { Text(L10n.tr("停用后无法发起新上传，已有配置、历史和进行中的任务会保留。")) }
        }
        #endif
    }

    @ViewBuilder var urlInstall: some View {
        #if os(macOS)
        desktopURLInstall
        #else
        IOSPluginURLInstallSheet(
            remoteURL: $remoteURL,
            installing: installing,
            repairTarget: repairTarget,
            validationMessage: urlValidationMessage,
            installError: urlInstallError,
            canInstall: !installing && packageURL(remoteURL) != nil,
            onClearError: { urlInstallError = nil },
            onCancel: { cancelInstallation(); showingURLInstall = false },
            onInstall: {
                if let url = packageURL(remoteURL) {
                    install(url, repair: repairTarget)
                }
            }
        )
        #endif
    }

    @ViewBuilder private func discardButton(_ plugin: PluginPackage) -> some View {
        if !plugin.isBundled, permissionMode(plugin) == .versionApproval {
            let staged = model.pendingPlugins.contains { versionKey($0) == versionKey(plugin) }
            Button(staged ? L10n.tr("丢弃此更新") : L10n.tr("移除此版本"), role: .destructive) {
                discard(plugin)
            }
            .disabled(busy.contains(plugin.manifest.id) || model.snapshotGeneration == nil)
            .accessibilityIdentifier("plugin.permissions.discard")
        }
    }

    @ViewBuilder func permissionReview(_ plugin: PluginPackage) -> some View {
        #if os(macOS)
        desktopPermissionReview(plugin)
        #else
        NavigationStack {
            Form {
                Section {
                    if dynamicTypeSize.isAccessibilitySize {
                        VStack(alignment: .leading, spacing: 8) {
                            pluginRow(plugin)
                            iosPermissionStatusPill(plugin)
                        }
                    } else {
                        HStack(spacing: 10) {
                            pluginRow(plugin)
                            iosPermissionStatusPill(plugin)
                        }
                    }
                }
                Section { permissionDetails(plugin) }
                footer: { Text(permissionExplanation(plugin)) }
                Section { discardButton(plugin) }
            }
            .formStyle(.grouped)
            .navigationTitle(L10n.tr("插件权限"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                if permissionMode(plugin) != .inspection || pendingSelection == versionKey(plugin) {
                    ToolbarItem(placement: .cancellationAction) {
                        Button(L10n.tr("取消")) { dismissReview() }.disabled(busy.contains(plugin.manifest.id))
                    }
                }
                ToolbarItem(placement: .confirmationAction) {
                    permissionConfirmation(plugin)
                }
            }
        }
        .interactiveDismissDisabled(busy.contains(plugin.manifest.id))
        #endif
    }

    #if !os(macOS)
    @ViewBuilder private func iosPermissionStatusPill(_ plugin: PluginPackage) -> some View {
        if permissionMode(plugin) == .inspection {
            IOSMetadataPill(
                text: L10n.tr("已授权"),
                symbol: "checkmark.shield.fill",
                tint: .green,
                prominent: true
            )
            .fixedSize()
        } else if permissionMode(plugin) == .versionApproval || permissionMode(plugin) == .updateSourceApproval {
            IOSMetadataPill(
                text: L10n.tr("待确认"),
                symbol: "exclamationmark.shield.fill",
                tint: .orange,
                prominent: true
            )
            .fixedSize()
        }
    }
    #endif

    @ViewBuilder var batchPermissionReview: some View {
        #if os(macOS)
        desktopBatchPermissionReview
        #else
        NavigationStack {
            Form {
                Section {
                    HStack(alignment: .top, spacing: 14) {
                        IOSTintedSymbolBadge(symbol: "exclamationmark.shield.fill", color: .orange, size: 44)
                        VStack(alignment: .leading, spacing: 4) {
                            Text(L10n.tr("核对权限与更新来源后点击信任即可启用。"))
                                .font(.subheadline)
                                .fixedSize(horizontal: false, vertical: true)
                            Text(L10n.tr("同一插件一次选择一个版本，未勾选的版本保持待确认。"))
                                .font(.caption)
                                .foregroundStyle(.secondary)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    }
                    .padding(.vertical, 4)
                    if batchReview.count >= 2 {
                        Button(allLatestBatchSelected ? L10n.tr("取消全选") : L10n.tr("全选")) {
                            toggleSelectAllBatchReview()
                        }
                        .disabled(approvingBatch)
                        .accessibilityIdentifier("plugin.batchReview.toggleAll")
                    }
                }
                ForEach(batchReview, id: \.directory) { plugin in
                    Section {
                        pluginRow(plugin)
                        permissionDetails(plugin)
                        if let error = reviewErrors[versionKey(plugin)] {
                            Label(error, systemImage: "exclamationmark.circle.fill")
                                .font(.footnote)
                                .foregroundStyle(.red)
                        }
                        Toggle(isOn: Binding(
                            get: { reviewedVersions.contains(versionKey(plugin)) },
                            set: { approved in
                                if approved {
                                    for other in batchReview where other.manifest.id == plugin.manifest.id {
                                        reviewedVersions.remove(versionKey(other))
                                    }
                                    reviewedVersions.insert(versionKey(plugin))
                                } else { reviewedVersions.remove(versionKey(plugin)) }
                            }
                        )) {
                            HStack(spacing: 12) {
                                IOSSettingsBadge(symbol: "checkmark.seal.fill", color: .green, size: 28)
                                Text(L10n.tr("已核对权限与更新来源"))
                            }
                        }
                        .disabled(approvingBatch || unavailableVersions.contains(versionKey(plugin)))
                    } header: {
                        Text(plugin.localizedManifest().name)
                    }
                }
                Section {
                    Text(L10n.tr("发布者名称由插件声明。已授权插件可读取对应目标的凭据，并向所列地址发送上传请求。"))
                        .font(.caption).foregroundStyle(.secondary)
                    if approvingBatch {
                        HStack(spacing: 10) {
                            ProgressView().controlSize(.small)
                            Text(L10n.tr("正在保存本机授权…")).font(.callout).foregroundStyle(.secondary)
                        }
                    }
                }
            }
            .formStyle(.grouped)
            .navigationTitle(L10n.tr("批量审核插件"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(L10n.tr("关闭")) { batchReview = [] }.disabled(approvingBatch)
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button(
                        allLatestBatchSelected && reviewedVersions.count >= 2
                            ? L10n.tr("全部信任（\(reviewedVersions.count)）")
                            : L10n.tr("信任已核对的 \(reviewedVersions.count) 项")
                    ) { trustReviewedPlugins() }
                        .disabled(reviewedVersions.isEmpty || approvingBatch)
                        .accessibilityIdentifier("plugin.batchReview.confirm")
                }
            }
        }
        .interactiveDismissDisabled(approvingBatch)
        #endif
    }

    #if os(macOS)
    private func desktopPluginDetails(_ plugin: PluginPackage) -> some View {
        VStack(spacing: 0) {
            DesktopPanelHeader(title: L10n.tr("插件详情"), symbol: "puzzlepiece.extension.fill", tint: .indigo)
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    DesktopPanelGroup {
                        DesktopPluginIdentity(plugin: plugin, description: serviceDescription(plugin), isDisabled: isDisabled(plugin))
                    }
                    DesktopPanelGroup {
                        LabeledContent(L10n.tr("发布者"), value: plugin.manifest.publisher)
                        Divider()
                        LabeledContent(L10n.tr("插件标识")) {
                            Text(plugin.manifest.id).font(.callout.monospaced())
                                .textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
                                .accessibilityIdentifier("plugin.identifier")
                        }.accessibilityElement(children: .contain)
                        Divider()
                        if (model.installedPluginVersions[plugin.manifest.id]?.count ?? 0) > 1 {
                            desktopVersionPicker(plugin)
                        } else {
                            LabeledContent(L10n.tr("使用版本"), value: plugin.manifest.version)
                        }
                        Divider()
                        LabeledContent(L10n.tr("访问权限")) {
                            Button(trusted.contains(versionKey(plugin)) ? L10n.tr("查看权限…") : L10n.tr("审核权限并信任…")) { review(plugin) }
                                .controlSize(.small)
                                .accessibilityIdentifier("plugin.permissions.open")
                        }
                        authorizationRecovery
                    }
                    if plugin.manifest.updateURL != nil {
                        VStack(alignment: .leading, spacing: 8) {
                            Text(L10n.tr("更新")).font(.caption.weight(.semibold)).foregroundStyle(.secondary).padding(.horizontal, 4)
                            DesktopPanelGroup {
                                HStack {
                                    Text(L10n.tr("自动更新"))
                                    Spacer()
                                    Toggle(L10n.tr("自动更新"), isOn: Binding(
                                        get: { automaticUpdates[plugin.manifest.id] ?? false },
                                        set: { setAutomaticUpdates($0, for: plugin) }
                                    ))
                                        .toggleStyle(.switch).controlSize(.small).labelsHidden()
                                        .disabled(updatesUnavailable(plugin) || (!hasTrustedUpdateSource(plugin) && automaticUpdates[plugin.manifest.id] != true))
                                        .accessibilityIdentifier("plugin.update.automatic")
                                }
                                Divider()
                                HStack {
                                    if let message = updateAvailabilityMessage(plugin) {
                                        Text(message)
                                            .font(.caption).foregroundStyle(.secondary)
                                            .fixedSize(horizontal: false, vertical: true)
                                            .accessibilityIdentifier("plugin.update.availability")
                                    } else {
                                        Text(L10n.tr("已信任更新来源")).font(.caption).foregroundStyle(.secondary)
                                    }
                                    Spacer(minLength: 10)
                                    if busy.contains(plugin.manifest.id) { ProgressView().controlSize(.small) }
                                    Button(L10n.tr("检查更新")) { checkForUpdate(plugin) }
                                        .controlSize(.small)
                                        .disabled(updatesUnavailable(plugin) || !trusted.contains(versionKey(plugin)))
                                        .accessibilityIdentifier("plugin.update.check")
                                }
                                if let message = model.pluginUpdateMessages[plugin.manifest.id] {
                                    Text(message).font(.callout).foregroundStyle(.secondary)
                                        .fixedSize(horizontal: false, vertical: true)
                                }
                            }
                        }
                    }
                }.padding(20)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            .background(MacCanvasBackground())
            .accessibilityIdentifier("plugin.details.content")
            DesktopPanelFooter {
                if model.disabledPlugins.contains(where: { $0.manifest.id == plugin.manifest.id }) {
                    Button(L10n.tr("重新启用")) {
                        Task {
                            let enabled = await model.setPluginEnabled(id: plugin.manifest.id, enabled: true)
                            if !enabled { consumeModelErrorIntoChildSheetIfNeeded() }
                            await refresh()
                        }
                    }.disabled(busy.contains(plugin.manifest.id))
                } else {
                    Button(L10n.tr("停用插件"), role: .destructive) { deactivating = plugin }
                        .disabled(busy.contains(plugin.manifest.id))
                }
                Spacer()
                Button(L10n.tr("完成")) { selectedPlugin = nil }
                    .buttonStyle(.borderedProminent)
                    .tint(UPicTheme.brandAzure)
                    .keyboardShortcut(.defaultAction)
                    .accessibilityIdentifier("plugin.details.done")
            }
        }
        .background(Color(nsColor: .windowBackgroundColor))
        .frame(width: 500, height: plugin.manifest.updateURL == nil ? 450 : 540)
        .font(.callout)
        .labeledContentStyle(DesktopPluginDetailRowStyle())
        .confirmationDialog(L10n.tr("停用这个插件？"), isPresented: deactivationBinding(inDetails: true)) {
            deactivationActions
        } message: { Text(L10n.tr("停用后无法发起新上传，已有配置、历史和进行中的任务会保留。")) }
    }

    private func desktopVersionPicker(_ plugin: PluginPackage) -> some View {
        LabeledContent(L10n.tr("使用版本")) {
            Picker(L10n.tr("使用版本"), selection: Binding(get: { plugin.manifest.version }, set: { version in
                guard let candidate = model.installedPluginVersions[plugin.manifest.id]?.first(where: { $0.manifest.version == version }),
                      !unavailableVersions.contains(versionKey(candidate)) else { return }
                if trusted.contains(versionKey(candidate)) {
                    Task {
                        let selected = await model.selectPluginVersion(id: plugin.manifest.id, version: version)
                        if !selected { consumeModelErrorIntoChildSheetIfNeeded() }
                        await refresh()
                    }
                } else { review(candidate, useAfterApproval: true) }
            })) {
                ForEach(model.installedPluginVersions[plugin.manifest.id] ?? [], id: \.directory) { candidate in
                    Text(candidate.manifest.version + (trusted.contains(versionKey(candidate)) ? "" : L10n.tr(" · 待审核")))
                        .tag(candidate.manifest.version)
                        .disabled(unavailableVersions.contains(versionKey(candidate)))
                }
            }.labelsHidden().frame(minWidth: 160, maxWidth: 220, alignment: .trailing).disabled(!trustStateLoaded || busy.contains(plugin.manifest.id))
                .accessibilityIdentifier("plugin.version.selection")
        }
    }

    private var desktopURLInstall: some View {
        VStack(spacing: 0) {
            DesktopPanelHeader(title: repairTarget.map { L10n.tr("恢复版本 \($0.version)") } ?? L10n.tr("从网址安装"), symbol: "link.badge.plus")
            VStack(alignment: .leading, spacing: 12) {
                DesktopPanelGroup {
                    Text(L10n.tr("插件包地址")).font(.callout.weight(.medium))
                    TextField(L10n.tr("HTTPS 插件包地址"), text: $remoteURL, prompt: Text(verbatim: "https://example.com/plugin.upicplugin"))
                        .font(.callout.monospaced())
                        .textFieldStyle(.roundedBorder)
                        .accessibilityLabel(L10n.tr("HTTPS 插件包地址")).accessibilityIdentifier("plugin.install.url")
                        .disabled(installing)
                    if let urlValidationMessage {
                        Text(urlValidationMessage)
                            .font(.caption).foregroundStyle(.red)
                            .fixedSize(horizontal: false, vertical: true)
                            .accessibilityIdentifier("plugin.install.url.validation")
                    } else if let urlInstallError {
                        Label(urlInstallError, systemImage: "exclamationmark.circle.fill")
                            .font(.caption).foregroundStyle(.red)
                            .fixedSize(horizontal: false, vertical: true)
                            .accessibilityIdentifier("plugin.install.error")
                    } else {
                        Text(repairTarget?.instruction ?? L10n.tr("从发布者提供的 HTTPS .upicplugin 地址安装，随后核对来源和访问权限。"))
                            .font(.caption).foregroundStyle(Color.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                            .accessibilityIdentifier("plugin.install.url.validation")
                    }
                }
                if installing {
                    HStack(spacing: 8) {
                        ProgressView().controlSize(.small)
                        Text(L10n.tr("正在安装…")).font(.callout).foregroundStyle(.secondary)
                    }
                    .padding(.horizontal, 4)
                }
            }.padding(20)
            Spacer(minLength: 0)
            DesktopPanelFooter {
                Spacer()
                Button(L10n.tr("取消")) { cancelInstallation(); showingURLInstall = false }
                    .keyboardShortcut(.cancelAction).accessibilityIdentifier("plugin.install.cancel")
                Button(repairTarget == nil ? L10n.tr("安装") : L10n.tr("恢复此版本")) { if let url = packageURL(remoteURL) { install(url, repair: repairTarget) } }
                    .buttonStyle(.borderedProminent).tint(UPicTheme.brandAzure)
                    .keyboardShortcut(.defaultAction).disabled(installing || packageURL(remoteURL) == nil)
            }
        }.background(MacCanvasBackground())
            .frame(width: 480)
            .frame(minHeight: 292)
            .onChange(of: remoteURL) { _, _ in urlInstallError = nil }
            .interactiveDismissDisabled(installing)
    }

    private func desktopPermissionReview(_ plugin: PluginPackage) -> some View {
        VStack(spacing: 0) {
            DesktopPanelHeader(title: L10n.tr("插件权限"), symbol: "checkmark.shield.fill", tint: .indigo)
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    DesktopPanelGroup {
                        HStack(alignment: .top, spacing: 12) {
                            MacServiceIconTile(service: .identify(plugin), tileSize: 42, iconSize: 26)
                            VStack(alignment: .leading, spacing: 4) {
                                HStack(spacing: 7) {
                                    Text(plugin.localizedManifest().name).font(.headline)
                                        .fixedSize(horizontal: false, vertical: true)
                                    if permissionMode(plugin) == .inspection {
                                        MacMetadataPill(text: L10n.tr("已授权"), symbol: "checkmark.shield.fill", tint: .green, prominent: true)
                                            .fixedSize()
                                    } else if permissionMode(plugin) == .versionApproval || permissionMode(plugin) == .updateSourceApproval {
                                        MacMetadataPill(text: L10n.tr("待确认"), symbol: "exclamationmark.shield.fill", tint: .orange, prominent: true)
                                            .fixedSize()
                                    }
                                }
                                Text(L10n.tr("\(plugin.isBundled ? L10n.tr("内置") : L10n.tr("第三方")) · \(plugin.manifest.version) · 发布者：\(plugin.manifest.publisher)"))
                                    .font(.caption).foregroundStyle(.secondary)
                                    .fixedSize(horizontal: false, vertical: true)
                                    .accessibilityLabel(L10n.tr("来源：\(plugin.isBundled ? L10n.tr("内置") : L10n.tr("第三方"))，版本：\(plugin.manifest.version)，发布者：\(plugin.manifest.publisher)"))
                                Text(plugin.manifest.id).font(.caption.monospaced()).foregroundStyle(.secondary)
                                    .textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
                                    .accessibilityLabel(L10n.tr("插件标识")).accessibilityValue(plugin.manifest.id)
                                    .accessibilityIdentifier("plugin.identifier")
                            }
                            Spacer(minLength: 0)
                        }
                    }
                    DesktopPanelGroup { permissionDetails(plugin, showsIdentity: false) }
                    Text(permissionExplanation(plugin))
                        .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                }.padding(20)
            }
            DesktopPanelFooter {
                discardButton(plugin)
                Spacer()
                if permissionMode(plugin) != .inspection || pendingSelection == versionKey(plugin) {
                    Button(L10n.tr("取消")) { dismissReview() }.keyboardShortcut(.cancelAction)
                        .disabled(busy.contains(plugin.manifest.id))
                }
                permissionConfirmation(plugin)
            }
        }.background(MacCanvasBackground()).frame(width: 540, height: 470)
            .interactiveDismissDisabled(busy.contains(plugin.manifest.id))
    }

    private var desktopBatchPermissionReview: some View {
        VStack(spacing: 0) {
            DesktopPanelHeader(title: L10n.tr("批量审核插件"), symbol: "checkmark.shield.fill", tint: .orange)
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    Text(L10n.tr("核对权限与更新来源后点击信任即可启用。同一插件一次选择一个版本，未勾选的版本保持待确认。"))
                        .font(.callout).foregroundStyle(.secondary)
                    ForEach(batchReview, id: \.directory) { plugin in
                        DesktopPanelGroup {
                            pluginRow(plugin)
                            Divider()
                            permissionDetails(plugin)
                            if let error = reviewErrors[versionKey(plugin)] {
                                Label(error, systemImage: "exclamationmark.circle").foregroundStyle(.red)
                            }
                            Divider()
                            Toggle(L10n.tr("已核对权限与更新来源"), isOn: Binding(
                                get: { reviewedVersions.contains(versionKey(plugin)) },
                                set: { approved in
                                    if approved {
                                        for other in batchReview where other.manifest.id == plugin.manifest.id {
                                            reviewedVersions.remove(versionKey(other))
                                        }
                                        reviewedVersions.insert(versionKey(plugin))
                                    } else { reviewedVersions.remove(versionKey(plugin)) }
                                }
                            )).toggleStyle(.checkbox).disabled(approvingBatch || unavailableVersions.contains(versionKey(plugin)))
                        }
                    }
                    Text(L10n.tr("发布者名称由插件声明。已授权插件可读取对应目标的凭据，并向所列地址发送上传请求。"))
                        .font(.caption).foregroundStyle(.secondary)
                    if approvingBatch {
                        HStack(spacing: 8) {
                            ProgressView().controlSize(.small)
                            Text(L10n.tr("正在保存本机授权…")).font(.callout).foregroundStyle(.secondary)
                        }
                    }
                }.padding(20)
            }
            DesktopPanelFooter {
                Button(L10n.tr("关闭")) { batchReview = [] }.keyboardShortcut(.cancelAction).disabled(approvingBatch)
                if batchReview.count >= 2 {
                    Button(allLatestBatchSelected ? L10n.tr("取消全选") : L10n.tr("全选")) {
                        toggleSelectAllBatchReview()
                    }
                    .disabled(approvingBatch)
                    .accessibilityIdentifier("plugin.batchReview.toggleAll")
                }
                Spacer()
                Button(
                    allLatestBatchSelected && reviewedVersions.count >= 2
                        ? L10n.tr("全部信任（\(reviewedVersions.count)）")
                        : L10n.tr("信任已核对的 \(reviewedVersions.count) 项")
                ) { trustReviewedPlugins() }
                    .buttonStyle(.borderedProminent).tint(UPicTheme.brandAzure)
                    .disabled(reviewedVersions.isEmpty || approvingBatch)
                    .accessibilityIdentifier("plugin.batchReview.confirm")
            }
        }.background(MacCanvasBackground()).frame(width: 560, height: 480)
            .interactiveDismissDisabled(approvingBatch)
    }
    #endif

    private func permissionDetails(_ plugin: PluginPackage, showsIdentity: Bool = true) -> some View {
        PluginPermissionDetails(plugin: plugin, previous: model.plugins.first {
            $0.manifest.id == plugin.manifest.id && $0.manifest.version != plugin.manifest.version
        }, updateSourceTrusted: hasTrustedUpdateSource(plugin), showsIdentity: showsIdentity)
        #if os(macOS)
        .labeledContentStyle(DesktopPluginDetailRowStyle())
        #endif
    }
}

/// Shared by individual and batch review so neither path omits requested capabilities.
private struct PluginPermissionDetails: View {
    let plugin: PluginPackage
    let previous: PluginPackage?
    let updateSourceTrusted: Bool
    var showsIdentity = true

    var body: some View {
        Group {
            if showsIdentity {
                LabeledContent(L10n.tr("插件标识")) {
                    Text(plugin.manifest.id)
                        #if os(iOS)
                        .font(.footnote.monospaced())
                        #endif
                        .foregroundStyle(.secondary)
                        .textSelection(.enabled)
                }
                LabeledContent(L10n.tr("发布者"), value: plugin.manifest.publisher)
                LabeledContent(L10n.tr("版本"), value: plugin.manifest.version)
            }
            if let previous {
                LabeledContent(L10n.tr("当前版本"), value: previous.manifest.version)
                if PluginCatalog.requiresUpgradeApproval(from: previous.manifest, to: plugin.manifest) {
                    Label {
                        Text(L10n.tr("权限、配置或更新来源有变化，请重新核对。"))
                            .font(.footnote.weight(.medium))
                    } icon: {
                        Image(systemName: "exclamationmark.shield.fill")
                            .foregroundStyle(.orange)
                    }
                }
            }
            #if os(iOS)
            iosNetworkSection
            iosCredentialsSection
            iosUpdateSourceSection
            #else
            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 8) {
                    MacSettingsBadge(symbol: "network", color: UPicTheme.brandAzure, size: 22)
                    Text(L10n.tr("允许的网络地址")).font(.subheadline.weight(.semibold))
                }
                if plugin.manifest.allowedHosts.isEmpty && plugin.manifest.endpointFields.isEmpty {
                    Text(L10n.tr("未声明上传地址")).font(.callout).foregroundStyle(.secondary)
                } else {
                    VStack(alignment: .leading, spacing: 5) {
                        ForEach(plugin.manifest.allowedHosts, id: \.self) {
                            Text($0).font(.caption.monospaced()).textSelection(.enabled)
                        }
                        ForEach(plugin.manifest.endpointFields, id: \.self) { id in
                            HStack(spacing: 6) {
                                Image(systemName: "slider.horizontal.3").font(.caption2).foregroundStyle(.secondary)
                                Text(L10n.tr("配置中的“\(plugin.localizedManifest().fields.first { $0.id == id }?.label ?? id)”"))
                                    .font(.callout)
                            }
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(10)
                    .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(Color.primary.opacity(0.045)))
                }
            }.padding(.vertical, 2)
            Divider()
            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 8) {
                    MacSettingsBadge(symbol: "key.fill", color: .orange, size: 22)
                    Text(L10n.tr("可读取的目标凭据")).font(.subheadline.weight(.semibold))
                }
                let fields = plugin.localizedManifest().fields.filter { $0.type == .secret }
                if fields.isEmpty { Text(L10n.tr("未声明凭据字段")).font(.callout).foregroundStyle(.secondary) }
                else {
                    VStack(alignment: .leading, spacing: 5) {
                        ForEach(fields) { field in
                            HStack(spacing: 7) {
                                Circle().fill(Color.orange.opacity(0.75)).frame(width: 5, height: 5)
                                Text(field.label).font(.callout)
                            }
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(10)
                    .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(Color.primary.opacity(0.045)))
                }
            }.padding(.vertical, 2)
            Divider()
            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 8) {
                    MacSettingsBadge(symbol: "checkmark.shield.fill", color: .green, size: 22)
                    Text(L10n.tr("更新来源")).font(.subheadline.weight(.semibold))
                }
                if let source = plugin.manifest.updateURL {
                    Text(source).font(.caption.monospaced()).textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(9)
                        .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(Color.primary.opacity(0.045)))
                    Text(updateSourceTrusted ? L10n.tr("已在本机授权此更新来源。新增权限仍需再次确认。") : L10n.tr("此更新来源尚未授权。确认后在本机授权，新增权限仍需再次确认。"))
                        .font(.caption).foregroundStyle(.secondary)
                } else { Text(L10n.tr("未提供更新来源")).font(.callout).foregroundStyle(.secondary) }
            }.padding(.vertical, 2)
            #endif
        }
    }

    #if os(iOS)
    private var iosNetworkSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            iosPermissionHeader(title: L10n.tr("允许的网络地址"), symbol: "network", color: UPicTheme.brandAzure)
            if plugin.manifest.allowedHosts.isEmpty && plugin.manifest.endpointFields.isEmpty {
                Text(L10n.tr("未声明上传地址"))
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            } else {
                VStack(alignment: .leading, spacing: 6) {
                    ForEach(plugin.manifest.allowedHosts, id: \.self) { host in
                        Text(host)
                            .font(.footnote.monospaced())
                            .textSelection(.enabled)
                    }
                    ForEach(plugin.manifest.endpointFields, id: \.self) { id in
                        HStack(spacing: 6) {
                            Image(systemName: "slider.horizontal.3")
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                            Text(L10n.tr("配置中的“\(plugin.localizedManifest().fields.first { $0.id == id }?.label ?? id)”"))
                                .font(.subheadline)
                        }
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(12)
                .background(
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .fill(UPicTheme.elevatedSurface)
                )
            }
        }
        .padding(.vertical, 4)
    }

    private var iosCredentialsSection: some View {
        let fields = plugin.localizedManifest().fields.filter { $0.type == .secret }
        return VStack(alignment: .leading, spacing: 10) {
            iosPermissionHeader(title: L10n.tr("可读取的目标凭据"), symbol: "key.fill", color: .orange)
            if fields.isEmpty {
                Text(L10n.tr("未声明凭据字段"))
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            } else {
                VStack(alignment: .leading, spacing: 6) {
                    ForEach(fields) { field in
                        HStack(spacing: 8) {
                            Circle()
                                .fill(Color.orange.opacity(0.75))
                                .frame(width: 6, height: 6)
                            Text(field.label)
                                .font(.subheadline)
                        }
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(12)
                .background(
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .fill(UPicTheme.elevatedSurface)
                )
            }
        }
        .padding(.vertical, 4)
    }

    private var iosUpdateSourceSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            iosPermissionHeader(title: L10n.tr("更新来源"), symbol: "checkmark.shield.fill", color: .green)
            if let source = plugin.manifest.updateURL {
                Text(source)
                    .font(.footnote.monospaced())
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(10)
                    .background(
                        RoundedRectangle(cornerRadius: 10, style: .continuous)
                            .fill(UPicTheme.elevatedSurface)
                    )
                Text(updateSourceTrusted ? L10n.tr("已在本机授权此更新来源。新增权限仍需再次确认。") : L10n.tr("此更新来源尚未授权。确认后在本机授权，新增权限仍需再次确认。"))
                    .font(.caption).foregroundStyle(.secondary)
            } else {
                Text(L10n.tr("未提供更新来源"))
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            }
        }
        .padding(.vertical, 4)
    }

    private func iosPermissionHeader(title: String, symbol: String, color: Color) -> some View {
        HStack(spacing: 8) {
            Image(systemName: symbol)
                .font(.caption.weight(.bold))
                .foregroundStyle(color)
                .frame(width: 24, height: 24)
                .background(color.opacity(0.13), in: RoundedRectangle(cornerRadius: 7, style: .continuous))
            Text(title)
                .font(.subheadline.weight(.semibold))
        }
    }
    #endif
}

#if os(macOS)
/// Service identity stays independent of catalog actions so previews use the
/// same content, wrapping, and status hierarchy as the installed-plugin panel.
struct DesktopPluginIdentity: View {
    let plugin: PluginPackage
    let description: String
    let isDisabled: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .center, spacing: 14) {
                MacServiceIconTile(service: .identify(plugin), tileSize: 48, iconSize: 30)
                VStack(alignment: .leading, spacing: 5) {
                    Text(plugin.localizedManifest().name)
                        .font(.title3.weight(.semibold))
                        .fixedSize(horizontal: false, vertical: true)
                    ViewThatFits(in: .horizontal) {
                        HStack(spacing: 6) {
                            MacMetadataPill(
                                text: plugin.isBundled ? L10n.tr("内置") : L10n.tr("第三方"),
                                tint: plugin.isBundled ? UPicTheme.brandAzure : .indigo,
                                prominent: true
                            )
                            .fixedSize()
                            MacMetadataPill(
                                text: isDisabled ? L10n.tr("已停用") : L10n.tr("已启用"),
                                symbol: isDisabled ? "pause.circle.fill" : "checkmark.circle.fill",
                                tint: isDisabled ? .secondary : .green,
                                prominent: !isDisabled
                            )
                            .fixedSize()
                            Text("v\(plugin.manifest.version)")
                                .font(.caption.monospacedDigit())
                                .foregroundStyle(.secondary)
                                .fixedSize()
                        }
                        VStack(alignment: .leading, spacing: 5) {
                            HStack(spacing: 6) {
                                MacMetadataPill(
                                    text: plugin.isBundled ? L10n.tr("内置") : L10n.tr("第三方"),
                                    tint: plugin.isBundled ? UPicTheme.brandAzure : .indigo,
                                    prominent: true
                                )
                                .fixedSize()
                                MacMetadataPill(
                                    text: isDisabled ? L10n.tr("已停用") : L10n.tr("已启用"),
                                    symbol: isDisabled ? "pause.circle.fill" : "checkmark.circle.fill",
                                    tint: isDisabled ? .secondary : .green,
                                    prominent: !isDisabled
                                )
                                .fixedSize()
                            }
                            Text("v\(plugin.manifest.version)")
                                .font(.caption.monospacedDigit())
                                .foregroundStyle(.secondary)
                                .fixedSize()
                        }
                    }
                }
                Spacer(minLength: 8)
            }
            if !description.isEmpty {
                Text(description).font(.callout).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }.frame(maxWidth: .infinity, alignment: .leading)
    }
}

private struct DesktopPluginDetailRowStyle: LabeledContentStyle {
    func makeBody(configuration: Configuration) -> some View {
        ViewThatFits(in: .horizontal) {
            HStack(alignment: .firstTextBaseline, spacing: 16) {
                configuration.label.foregroundStyle(.secondary).fixedSize()
                Spacer(minLength: 12)
                configuration.content.fixedSize()
            }
            VStack(alignment: .leading, spacing: 6) {
                configuration.label.foregroundStyle(.secondary)
                configuration.content.fixedSize(horizontal: false, vertical: true)
            }
        }.frame(minHeight: 24)
    }
}
#endif

#if !os(macOS)
private struct IOSPluginURLInstallSheet: View {
    @Binding var remoteURL: String
    let installing: Bool
    let repairTarget: PluginRepairTarget?
    let validationMessage: String?
    let installError: String?
    let canInstall: Bool
    let onClearError: () -> Void
    let onCancel: () -> Void
    let onInstall: () -> Void

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: IOSFormStyle.sectionSpacing) {
                    IOSFormSection {
                        IOSFormCard(radius: IOSFormStyle.cardRadius) {
                            HStack(alignment: .top, spacing: 14) {
                                IOSTintedSymbolBadge(
                                    symbol: repairTarget == nil ? "link.badge.plus" : "arrow.clockwise.circle.fill",
                                    color: UPicTheme.brandAzure,
                                    size: 44
                                )
                                VStack(alignment: .leading, spacing: 3) {
                                    Text(repairTarget == nil ? L10n.tr("通过 HTTPS 安装插件") : L10n.tr("恢复指定版本插件"))
                                        .font(.headline)
                                    Text(L10n.tr("下载 .upicplugin 插件包后需核对来源与访问权限，确认后才会启用。"))
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                        .fixedSize(horizontal: false, vertical: true)
                                }
                            }
                            .padding(.horizontal, IOSFormStyle.rowHorizontalPadding)
                            .padding(.vertical, 14)
                        }

                        IOSFormTextField(
                            L10n.tr("HTTPS 插件包地址"),
                            text: $remoteURL,
                            symbol: "link",
                            example: "https://example.com/plugin.upicplugin",
                            font: .callout.monospaced(),
                            keyboardType: .URL,
                            textContentType: .URL,
                            submitLabel: .go,
                            isDisabled: installing,
                            errorMessage: validationMessage ?? installError,
                            errorIdentifier: validationMessage != nil ? "plugin.install.url.validation" : "plugin.install.error",
                            help: repairTarget?.instruction,
                            accessibilityIdentifier: "plugin.install.url",
                            onSubmit: {
                                if canInstall { onInstall() }
                            }
                        )
                    }

                    if installing {
                        IOSFormCard(radius: IOSFormStyle.fieldRadius) {
                            HStack(spacing: 12) {
                                ProgressView().tint(UPicTheme.brandAzure)
                                Text(L10n.tr("正在安装…"))
                                    .font(.body)
                                    .foregroundStyle(.secondary)
                            }
                            .padding(.horizontal, IOSFormStyle.rowHorizontalPadding)
                            .padding(.vertical, IOSFormStyle.rowVerticalPadding)
                            .frame(maxWidth: .infinity, minHeight: IOSFormStyle.rowMinHeight, alignment: .leading)
                        }
                    }
                }
                .padding(.horizontal, UPicTheme.pageHorizontalPadding)
                .padding(.top, 12)
                .padding(.bottom, 28)
                .iosCenteredColumn(maxWidth: UPicTheme.sheetContentMaxWidth)
            }
            .background(UPicTheme.canvasBackground.ignoresSafeArea())
            .scrollDismissesKeyboard(.interactively)
            .onChange(of: remoteURL) { _, _ in onClearError() }
            .navigationTitle(repairTarget.map { L10n.tr("恢复版本 \($0.version)") } ?? L10n.tr("从网址安装"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(L10n.tr("取消")) { onCancel() }
                        .accessibilityIdentifier("plugin.install.cancel")
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button(repairTarget == nil ? L10n.tr("安装") : L10n.tr("恢复此版本")) { onInstall() }
                        .disabled(!canInstall)
                }
            }
        }
        .interactiveDismissDisabled(installing)
    }
}
#endif
