import SwiftUI
import UPicLocalization
import UniformTypeIdentifiers
import UPicDomain
import UPicData
import UPicPlugins
#if os(macOS)
import AppKit
#elseif os(iOS)
import UIKit
#endif

struct DestinationEditor: View {
    let model: AppModel
    let existing: Destination?
    let embedded: Bool
    let onCompletion: ((UUID?) -> Void)?
    let onDirtyChange: ((Bool) -> Void)?
    let onSavingChange: ((Bool) -> Void)?
    @Environment(\.dismiss) private var dismiss
    @State private var selectedService: StorageService?
    @State private var serviceSearch = ""
    @State private var name = ""
    @State private var pluginID = ""
    @State private var values: [String: String] = [:]
    @State private var credentialVisibility: [String: Bool] = [:]
    @State private var apiAddress = ""
    @State private var bucketName = ""
    @State private var splitEndpoint = false
    @State private var endpointEdited = false
    @State private var advanced = false
    @State private var resize = false
    @State private var maximumDimension = 2048
    @State private var compress = false
    @State private var quality = 0.85
    @State private var convert = false
    @State private var stripLocation = false
    @State private var outputFormat: ImageOutputFormat = .original
    @State private var urlSuffix = ""
    @State private var fileSaveOptions = FileSaveOptions()
    @State private var saving = false
    @State private var loaded = false
    @State private var accountGeneration: UUID?
    @State private var error: String?
    @State private var validationIssue: FieldValidation?
    @State private var validationAttempt = 0
    @State private var initialDraft: EditorDraft?
    @State private var selectedServiceDraft: EditorDraft?
    @State private var confirmingServiceChange = false
    @State private var pendingDiscardAction: DiscardAction?
    @State private var macTemporaryCredentials = false
    @State private var multilineField: PluginField?
    @State private var showingPluginManager = false
    @State private var testState: TestUploadState = .idle
    @State private var testTask: Task<Void, Never>?
    @State private var testRunID = UUID()
    @State private var copiedTestURL = false
    @State private var copyFeedbackToken = 0
    @State private var saveSuccessToken = 0
    @State private var registeredErrorPresenter = false
    #if os(iOS)
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @State private var credentialInputs = CredentialInputSession()
    @FocusState private var focusedInput: SingleLineInput?
    private enum SingleLineInput: Hashable {
        case name, urlSuffix, apiAddress, bucketName
        case pluginField(String)
    }
    #endif

    init(model: AppModel, existing: Destination?, embedded: Bool = false,
         onCompletion: ((UUID?) -> Void)? = nil, onDirtyChange: ((Bool) -> Void)? = nil,
         onSavingChange: ((Bool) -> Void)? = nil) {
        self.model = model; self.existing = existing; self.embedded = embedded
        self.onCompletion = onCompletion; self.onDirtyChange = onDirtyChange; self.onSavingChange = onSavingChange
        _accountGeneration = State(initialValue: model.snapshotGeneration)
    }

    struct EditorDraft: Equatable {
        let name: String
        let pluginID: String
        let values: [String: String]
        let apiAddress: String
        let bucketName: String
        let splitEndpoint: Bool
        let resize: Bool
        let maximumDimension: Int
        let compress: Bool
        let quality: Double
        let convert: Bool
        let stripLocation: Bool
        var outputFormat: ImageOutputFormat = .original
        var urlSuffix: String = ""
        var fileSaveOptions: FileSaveOptions = .init()

        static func == (lhs: Self, rhs: Self) -> Bool {
            lhs.name == rhs.name && lhs.pluginID == rhs.pluginID
                && lhs.values.count == rhs.values.count
                && lhs.values.allSatisfy { key, value in
                    rhs.values[key].map { value.utf8.elementsEqual($0.utf8) } ?? false
                }
                && lhs.apiAddress.utf8.elementsEqual(rhs.apiAddress.utf8)
                && lhs.bucketName.utf8.elementsEqual(rhs.bucketName.utf8)
                && lhs.splitEndpoint == rhs.splitEndpoint && lhs.resize == rhs.resize
                && lhs.maximumDimension == rhs.maximumDimension && lhs.compress == rhs.compress
                && lhs.quality == rhs.quality && lhs.convert == rhs.convert && lhs.stripLocation == rhs.stripLocation
                && lhs.outputFormat == rhs.outputFormat
                && lhs.urlSuffix.utf8.elementsEqual(rhs.urlSuffix.utf8)
                && lhs.fileSaveOptions == rhs.fileSaveOptions
        }
    }

    private struct FieldValidation: Error {
        let fieldID: String
        let message: String
    }

    private enum DiscardAction { case close, changeService }

    private enum TestUploadState: Equatable {
        case idle
        case running
        case succeeded(DestinationTestOutcome)
        case failed(String)

        var isRunning: Bool { self == .running }
    }

    private var draft: EditorDraft {
        EditorDraft(name: name, pluginID: pluginID, values: values, apiAddress: apiAddress,
                    bucketName: bucketName, splitEndpoint: splitEndpoint, resize: resize,
                    maximumDimension: maximumDimension, compress: compress, quality: quality,
                    convert: convert, stripLocation: stripLocation, outputFormat: outputFormat,
                    urlSuffix: urlSuffix, fileSaveOptions: fileSaveOptions)
    }
    private var hasChanges: Bool { initialDraft.map { $0 != draft } ?? false }
    private var hasUnsavedInput: Bool {
        if existing != nil { return hasChanges }
        guard selectedService != nil else { return false }
        return selectedServiceDraft.map { $0 != draft } ?? false
    }
    private var preventsInteractiveDismiss: Bool {
        #if os(iOS)
        saving || hasUnsavedInput
        #else
        saving || (!embedded && hasUnsavedInput)
        #endif
    }
    private struct ResolvedContext {
        let plugin: PluginPackage?
        let localizedFieldsByID: [String: PluginField]
        let service: StorageService?
        let connectionFields: [PluginField]
        let secretFields: [PluginField]
    }

    private var plugin: PluginPackage? { model.plugins.first { $0.manifest.id == pluginID } }
    private var service: StorageService? { selectedService ?? existing.map { StorageService.identify($0, plugin: plugin) } }

    private func resolveContext() -> ResolvedContext {
        let resolvedPlugin = plugin
        let localizedManifest = resolvedPlugin?.localizedManifest()
        let localizedFields = localizedManifest?.fields ?? []
        let localizedFieldsByID = Dictionary(localizedFields.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        let resolvedService = selectedService ?? existing.map {
            StorageService.identify($0, localizedManifest: localizedManifest)
        }
        let connectionFields = DestinationFieldPolicy.visibleConnectionFields(
            for: localizedFields,
            service: resolvedService,
            values: values
        )
        let secretFields = DestinationFieldPolicy.visibleSecretFields(
            for: localizedFields,
            pluginID: pluginID,
            values: values
        )
        return ResolvedContext(
            plugin: resolvedPlugin,
            localizedFieldsByID: localizedFieldsByID,
            service: resolvedService,
            connectionFields: connectionFields,
            secretFields: secretFields
        )
    }

    var body: some View {
        let context = resolveContext()
        Group {
            #if os(macOS)
            if embedded { embeddedContent(context) }
            else { modalContent(context).frame(width: 600, height: 560) }
            #else
            modalContent(context)
            #endif
        }
        .interactiveDismissDisabled(preventsInteractiveDismiss)
        .onAppear {
            if !embedded, !registeredErrorPresenter {
                registeredErrorPresenter = true
                model.modalErrorPresenterCount += 1
            }
        }
        .onDisappear {
            cancelTestUpload(clearState: false)
            if registeredErrorPresenter {
                registeredErrorPresenter = false
                model.modalErrorPresenterCount = max(0, model.modalErrorPresenterCount - 1)
            }
        }
        .task(id: copyFeedbackToken) {
            guard copiedTestURL else { return }
            try? await Task.sleep(for: .seconds(2))
            guard !Task.isCancelled else { return }
            copiedTestURL = false
        }
        .upicSensoryFeedback(.success, trigger: copyFeedbackToken)
        .upicSensoryFeedback(.success, trigger: saveSuccessToken)
        .upicSensoryFeedback(trigger: testState) { _, newState in
            switch newState {
            case .succeeded: .success
            case .failed: .error
            case .idle, .running: .none
            }
        }
        .task {
            if !loaded {
                if accountGeneration == nil && existing == nil { accountGeneration = model.snapshotGeneration }
                load(); initialDraft = draft; loaded = true
            }
        }
        .onChange(of: draft) { old, new in
            onDirtyChange?(hasChanges)
            if old != new {
                cancelTestUpload(clearState: true)
            }
            if let validationIssue,
               !validationValue(validationIssue.fieldID, in: old).utf8.elementsEqual(validationValue(validationIssue.fieldID, in: new).utf8) {
                self.validationIssue = nil
            }
        }
        .onChange(of: saving) { _, value in onSavingChange?(value) }
        .onChange(of: model.snapshotGeneration) { _, _ in
            multilineField = nil
            cancelTestUpload(clearState: true)
        }
        .sheet(isPresented: $showingPluginManager) { PluginManagementSheet(model: model) }
        .sheet(item: $multilineField) { field in
            let editorPluginID = pluginID
            MultilineConfigurationEditor(
                title: fieldLabel(field, in: context.localizedFieldsByID),
                help: fieldHelp(field, in: context),
                isSecret: field.type == .secret,
                value: values[field.id] ?? ""
            ) { text in
                guard let accountGeneration, accountGeneration == model.snapshotGeneration,
                      pluginID == editorPluginID else {
                    error = L10n.tr("资料库已改变，请重新打开此表单。")
                    return
                }
                values[field.id] = text
            }
        }
        .alert(L10n.tr("未能保存上传目标"), isPresented: Binding(get: { error != nil }, set: { if !$0 { error = nil } })) {
            Button(L10n.tr("好"), role: .cancel) { error = nil }
        } message: { Text(error ?? "") }
        #if os(macOS)
        .confirmationDialog(L10n.tr("更换存储服务？"), isPresented: $confirmingServiceChange) {
            Button(L10n.tr("更换服务"), role: .destructive) { resetSelectedService() }
            Button(L10n.tr("取消"), role: .cancel) {}
        } message: { Text(L10n.tr("当前填写的内容会被清空，文件保存和图片处理设置也会重置。")) }
        .alert(L10n.tr("放弃未保存的修改？"), isPresented: Binding(
            get: { pendingDiscardAction != nil },
            set: { if !$0 { pendingDiscardAction = nil } }
        ), presenting: pendingDiscardAction) { action in
            Button(L10n.tr("放弃修改"), role: .destructive) {
                pendingDiscardAction = nil
                if action == .changeService { resetSelectedService() }
                else { finishCancelling() }
            }.accessibilityIdentifier("destination.discardChanges")
            Button(L10n.tr("继续编辑"), role: .cancel) { pendingDiscardAction = nil }
                .accessibilityIdentifier("destination.continueEditing")
        } message: { _ in Text(L10n.tr("当前填写的内容还未保存。")) }
        #else
        .alert(L10n.tr("放弃未保存的修改？"), isPresented: Binding(
            get: { pendingDiscardAction != nil },
            set: { if !$0 { pendingDiscardAction = nil } }
        ), presenting: pendingDiscardAction) { action in
            Button(L10n.tr("放弃修改"), role: .destructive) {
                pendingDiscardAction = nil
                if action == .changeService { resetSelectedService() }
                else { finishCancelling() }
            }.accessibilityIdentifier("destination.discardChanges")
            Button(L10n.tr("继续编辑"), role: .cancel) { pendingDiscardAction = nil }
                .accessibilityIdentifier("destination.continueEditing")
        } message: { _ in Text(L10n.tr("当前填写的内容还未保存。")) }
        #endif
    }

    private func editorContent(_ context: ResolvedContext) -> some View {
        Group {
            if existing == nil && selectedService == nil { serviceSelection }
            else if !loaded { ProgressView(L10n.tr("正在准备配置…")) }
            else { configurationForm(context) }
        }.disabled(saving)
    }

    private func modalContent(_ context: ResolvedContext) -> some View {
        #if os(macOS)
        VStack(spacing: 0) {
            editorContent(context).frame(maxWidth: .infinity, maxHeight: .infinity)
            if testState != .idle, existing != nil || selectedService != nil {
                Divider()
                macTestUploadBanner
            }
            DesktopPanelFooter {
                if saving {
                    ProgressView().controlSize(.small)
                    Text(L10n.tr("正在保存…")).font(.caption).foregroundStyle(.secondary)
                } else if hasChanges {
                    MacMetadataPill(text: L10n.tr("未保存"), symbol: "circle.fill", tint: .orange, prominent: true)
                        .fixedSize()
                }
                Spacer()
                if existing != nil || selectedService != nil {
                    Button {
                        startTestUpload()
                    } label: {
                        Label(L10n.tr("测试上传"), systemImage: "paperplane")
                    }
                    .fixedSize()
                    .disabled(saving || testState.isRunning || context.plugin == nil || !loaded)
                    .accessibilityIdentifier("destination.testUpload")
                }
                Button(L10n.tr("取消")) { cancel() }
                    .keyboardShortcut(.cancelAction)
                    .fixedSize()
                    .disabled(saving)
                    .accessibilityIdentifier("destination.cancel")
                if existing != nil || selectedService != nil {
                    Button(saving ? L10n.tr("正在保存…") : L10n.tr("保存")) { Task { await save() } }
                        .buttonStyle(.borderedProminent)
                        .tint(UPicTheme.brandAzure)
                        .keyboardShortcut(.defaultAction)
                        .fixedSize()
                        .disabled(saving || context.plugin == nil || accountGeneration == nil)
                }
            }
        }
        .background(Color(nsColor: .windowBackgroundColor))
        #else
        NavigationStack {
            editorContent(context)
                .navigationTitle(existing != nil ? L10n.tr("编辑上传目标") : selectedService == nil ? L10n.tr("选择存储服务") : L10n.tr("添加上传目标"))
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) {
                        Button(L10n.tr("取消")) { cancel() }.disabled(saving)
                            .accessibilityIdentifier("destination.cancel")
                    }
                    ToolbarItem(placement: .confirmationAction) {
                        if existing != nil || selectedService != nil {
                            Button(saving ? L10n.tr("正在保存…") : L10n.tr("保存")) { Task { await save() } }
                                .disabled(saving || context.plugin == nil || accountGeneration == nil)
                        }
                    }
                }
        }
        #endif
    }

    #if os(macOS)
    private func embeddedContent(_ context: ResolvedContext) -> some View {
        VStack(spacing: 0) {
            editorContent(context).frame(maxWidth: .infinity, maxHeight: .infinity)
            if testState != .idle, existing != nil || selectedService != nil {
                Divider()
                macTestUploadBanner
            }
            Divider()
            HStack(spacing: 10) {
                if saving {
                    ProgressView().controlSize(.small)
                    Text(L10n.tr("正在保存…")).font(.caption).foregroundStyle(.secondary)
                } else if hasChanges {
                    MacMetadataPill(text: L10n.tr("未保存"), symbol: "circle.fill", tint: .orange, prominent: true)
                        .fixedSize()
                }
                Spacer()
                if existing != nil || selectedService != nil {
                    Button {
                        startTestUpload()
                    } label: {
                        Label(L10n.tr("测试上传"), systemImage: "paperplane")
                    }
                    .fixedSize()
                    .disabled(saving || testState.isRunning || context.plugin == nil || !loaded)
                    .accessibilityIdentifier("destination.testUpload")
                }
                Button(L10n.tr("取消")) { cancel() }.keyboardShortcut(.cancelAction).fixedSize().disabled(saving)
                    .accessibilityIdentifier("destination.cancel")
                Button(saving ? L10n.tr("正在保存…") : L10n.tr("保存")) { Task { await save() } }
                    .buttonStyle(.borderedProminent)
                    .tint(UPicTheme.brandAzure)
                    .keyboardShortcut(.defaultAction)
                    .fixedSize()
                    .disabled(saving || context.plugin == nil || accountGeneration == nil || (existing != nil && !hasChanges))
            }
            .frame(height: 48)
            .padding(.horizontal, 20)
            .background(Color(nsColor: .windowBackgroundColor))
        }
    }

    @ViewBuilder
    private var macTestUploadBanner: some View {
        switch testState {
        case .idle:
            EmptyView()
        case .running:
            HStack(spacing: 10) {
                ProgressView()
                    .controlSize(.small)
                Text(L10n.tr("正在测试上传…"))
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 8)
                Button(L10n.tr("停止测试")) { cancelTestUpload(clearState: true) }
                    .controlSize(.small)
                    .fixedSize()
                    .accessibilityIdentifier("destination.testUpload.cancel")
            }
            .padding(.horizontal, 20)
            .padding(.vertical, 10)
            .background(UPicTheme.brandAzure.opacity(0.08))
            .accessibilityIdentifier("destination.testUpload.status")
        case .succeeded(let outcome):
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Image(systemName: "checkmark.circle.fill")
                    .foregroundStyle(.green)
                Text(outcome.statusMessage)
                    .font(.callout)
                    .foregroundStyle(.primary)
                    .textSelection(.enabled)
                    .fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 8)
                if outcome.cleanup != .cleanedUp {
                    Button {
                        copyTestURL(outcome.displayURL)
                    } label: {
                        Text(copiedTestURL ? L10n.tr("已复制") : L10n.tr("复制链接"))
                    }
                    .controlSize(.small)
                    .fixedSize()
                    .accessibilityIdentifier("destination.testUpload.copyURL")
                }
                Button {
                    testState = .idle
                    copiedTestURL = false
                } label: {
                    Image(systemName: "xmark")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.secondary)
                }
                .buttonStyle(MacIconButtonStyle(shape: .circle, minSize: 24))
                .accessibilityLabel(L10n.tr("关闭"))
                .accessibilityIdentifier("destination.testUpload.dismiss")
            }
            .padding(.horizontal, 20)
            .padding(.vertical, 10)
            .background(Color.green.opacity(0.10))
            .accessibilityIdentifier("destination.testUpload.status")
        case .failed(let message):
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Image(systemName: "exclamationmark.triangle.fill")
                    .foregroundStyle(.red)
                Text(L10n.tr("测试上传失败：\(message)"))
                    .font(.callout)
                    .foregroundStyle(.red)
                    .textSelection(.enabled)
                    .fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 8)
                Button {
                    testState = .idle
                } label: {
                    Image(systemName: "xmark")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.secondary)
                }
                .buttonStyle(MacIconButtonStyle(shape: .circle, minSize: 24))
                .accessibilityLabel(L10n.tr("关闭"))
                .accessibilityIdentifier("destination.testUpload.dismiss")
            }
            .padding(.horizontal, 20)
            .padding(.vertical, 10)
            .background(Color.red.opacity(0.09))
            .accessibilityIdentifier("destination.testUpload.status")
        }
    }
    #endif

    private func cancel() {
        #if os(iOS)
        if hasUnsavedInput { pendingDiscardAction = .close; return }
        #else
        if !embedded && hasUnsavedInput { pendingDiscardAction = .close; return }
        #endif
        finishCancelling()
    }

    private func finishCancelling() {
        cancelTestUpload(clearState: true)
        #if os(iOS)
        credentialInputs.finish()
        #endif
        if let onCompletion { onCompletion(nil) }
        else { dismiss() }
    }

    private func requestServiceChange() {
        guard hasUnsavedInput else { resetSelectedService(); return }
        #if os(macOS)
        confirmingServiceChange = true
        #else
        pendingDiscardAction = .changeService
        #endif
    }

    private func resetSelectedService() {
        cancelTestUpload(clearState: true)
        selectedService = nil
        selectedServiceDraft = nil
        error = nil
        validationIssue = nil
    }

    private var serviceSelection: some View {
        let services = matchingServices
        #if os(macOS)
        return VStack(alignment: .leading, spacing: 0) {
            VStack(alignment: .leading, spacing: 12) {
                VStack(alignment: .leading, spacing: 4) {
                    Text(L10n.tr("选择存储服务")).font(.title3.weight(.semibold))
                    Text(L10n.tr("选择你要连接的云存储或文件托管服务"))
                        .font(.callout)
                        .foregroundStyle(.secondary)
                }
                MacSearchField(text: $serviceSearch, placeholder: L10n.tr("搜索存储服务"), identifier: "destination.serviceSearch")
                    .frame(height: 28)
            }
            .padding(.horizontal, 22)
            .padding(.top, 20)
            .padding(.bottom, 14)

            ScrollView {
                LazyVGrid(columns: [GridItem(.flexible(), spacing: 12), GridItem(.flexible(), spacing: 12)], spacing: 12) {
                    serviceChoices(services)
                }
                .padding(.horizontal, 22)
                .padding(.bottom, 22)
                .padding(.top, 2)
            }
            .overlay { serviceSearchEmptyState(isEmpty: services.isEmpty) }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(MacCanvasBackground())
        #else
        let useTwoColumns = horizontalSizeClass == .regular && !dynamicTypeSize.isAccessibilitySize
        return ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                if !services.isEmpty && serviceSearch.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    Text(L10n.tr("选择你要连接的云存储或文件托管服务"))
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                        .padding(.horizontal, 4)
                }
                if useTwoColumns {
                    LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 12), count: 2), spacing: 12) {
                        serviceChoices(services)
                    }
                } else {
                    LazyVStack(alignment: .leading, spacing: 10) {
                        serviceChoices(services)
                    }
                }
            }
            .padding(.horizontal, horizontalSizeClass == .regular ? 24 : UPicTheme.pageHorizontalPadding)
            .padding(.top, 12)
            .padding(.bottom, 28)
            .iosCenteredColumn(maxWidth: useTwoColumns ? 820 : UPicTheme.readableContentMaxWidth)
        }
        .background(UPicTheme.canvasBackground.ignoresSafeArea())
        .overlay { serviceSearchEmptyState(isEmpty: services.isEmpty) }
        .searchable(text: $serviceSearch, prompt: L10n.tr("搜索存储服务"))
        #endif
    }

    private var matchingServices: [StorageService] {
        let query = serviceSearch.trimmingCharacters(in: .whitespacesAndNewlines)
        return StorageService.available(in: model.plugins).filter {
            query.isEmpty || $0.name.localizedStandardContains(query) || $0.subtitle.localizedStandardContains(query)
        }
    }

    @ViewBuilder private func serviceSearchEmptyState(isEmpty: Bool) -> some View {
        if isEmpty {
            if serviceSearch.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                ContentUnavailableView {
                    Label(L10n.tr("没有可用的存储服务"), systemImage: "puzzlepiece.extension")
                } description: {
                    Text(L10n.tr("启用或安装插件后，即可添加上传目标。"))
                } actions: { managePluginsButton }
            } else {
                ContentUnavailableView.search(text: serviceSearch)
                    .accessibilityIdentifier("destination.serviceSearch.empty")
            }
        }
    }

    private func serviceChoices(_ services: [StorageService]) -> some View {
        ForEach(services) { service in
            #if os(iOS)
            Button { choose(service) } label: {
                HStack(spacing: 14) {
                    ZStack {
                        RoundedRectangle(cornerRadius: 12, style: .continuous)
                            .fill(UPicTheme.elevatedSurface)
                            .frame(width: 44, height: 44)
                        StorageServiceIcon(service: service, size: 28)
                    }
                    VStack(alignment: .leading, spacing: 2) {
                        Text(service.name)
                            .font(.headline)
                            .foregroundStyle(.primary)
                            .lineLimit(dynamicTypeSize.isAccessibilitySize ? 2 : 1)
                            .fixedSize(horizontal: false, vertical: true)
                        if !service.subtitle.isEmpty {
                            Text(service.subtitle)
                                .font(.caption)
                                .foregroundStyle(.secondary)
                                .lineLimit(dynamicTypeSize.isAccessibilitySize ? 3 : 2)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    }
                    Spacer(minLength: 8)
                    Image(systemName: "chevron.right")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.tertiary)
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 12)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
                .iosFlagshipCard(radius: UPicTheme.tileRadius)
                .contentShape(RoundedRectangle(cornerRadius: UPicTheme.tileRadius, style: .continuous))
            }
            .buttonStyle(UPicTactileButtonStyle(.surfaceBar, cornerRadius: UPicTheme.tileRadius, haptic: .selection))
            .accessibilityIdentifier("destination.service.\(service.id)")
            #else
            Button { choose(service) } label: {
                HStack(spacing: 12) {
                    MacServiceIconTile(service: service, tileSize: 40, iconSize: 24)
                    VStack(alignment: .leading, spacing: 3) {
                        Text(service.name)
                            .font(.callout.weight(.semibold))
                            .foregroundStyle(.primary)
                            .lineLimit(1)
                        if !service.subtitle.isEmpty {
                            Text(service.subtitle)
                                .font(.caption)
                                .foregroundStyle(.secondary)
                                .lineLimit(2)
                        }
                    }
                    Spacer(minLength: 4)
                    Image(systemName: "chevron.right")
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(.tertiary)
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 11)
                .frame(maxWidth: .infinity, minHeight: 62, maxHeight: .infinity, alignment: .leading)
                .macFlagshipCard(radius: MacTheme.cardRadius)
            }
            .buttonStyle(MacCardButtonStyle(.surfaceTile, cornerRadius: MacTheme.cardRadius, hoverTint: UPicTheme.brandAzure))
            .accessibilityIdentifier("destination.service.\(service.id)")
            #endif
        }
    }

    private var managePluginsButton: some View {
        Button(L10n.tr("管理插件…"), systemImage: "puzzlepiece.extension") { showingPluginManager = true }
            #if os(macOS)
            .buttonStyle(.bordered)
            .controlSize(.small)
            #else
            .buttonStyle(.borderless)
            #endif
            .accessibilityIdentifier("destination.managePlugins")
    }

    private var pluginUnavailable: some View {
        #if os(iOS)
        HStack(alignment: .top, spacing: 14) {
            IOSTintedSymbolBadge(symbol: "exclamationmark.triangle.fill", color: .orange, size: 38)
            VStack(alignment: .leading, spacing: 8) {
                Text(L10n.tr("此目标的插件暂不可用"))
                    .font(.subheadline.weight(.semibold))
                Text(L10n.tr("配置已保留。请先启用或恢复插件，再继续编辑。"))
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                managePluginsButton
                    .font(.subheadline.weight(.medium))
            }
        }
        .padding(.vertical, 6)
        #else
        HStack(alignment: .top, spacing: 14) {
            MacTintedBadge(symbol: "exclamationmark.triangle.fill", color: .orange, size: 36)
            VStack(alignment: .leading, spacing: 8) {
                Text(L10n.tr("此目标的插件暂不可用"))
                    .font(.subheadline.weight(.semibold))
                Text(L10n.tr("配置已保留。请先启用或恢复插件，再继续编辑。"))
                    .font(.callout).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                Button(L10n.tr("管理插件…"), systemImage: "puzzlepiece.extension") { showingPluginManager = true }
                    .controlSize(.small)
                    .accessibilityIdentifier("destination.managePlugins")
            }
            Spacer(minLength: 0)
        }.padding(.vertical, 4)
        #endif
    }

    private func configurationForm(_ context: ResolvedContext) -> some View {
        #if os(macOS)
        macConfigurationForm(context)
        #else
        ScrollViewReader { proxy in
            configurationFields(context).formStyle(.grouped)
                .scrollDismissesKeyboard(.interactively)
                .submitLabel(.done)
                .onSubmit { focusedInput = nil }
                .accessibilityIdentifier("destination.form")
                .onChange(of: validationAttempt) { _, _ in
                    if let validationIssue {
                        withAnimation { proxy.scrollTo("destination.row.\(validationIssue.fieldID)", anchor: .center) }
                    }
                }
        }
        #endif
    }

    #if os(macOS)
    private func macConfigurationForm(_ context: ResolvedContext) -> some View {
        VStack(spacing: 0) {
            macServiceHeader(context)
            Divider()
            ScrollViewReader { proxy in
                ScrollView {
                    VStack(alignment: .leading, spacing: 14) {
                        macFieldCard(L10n.tr("基本信息"), symbol: "tag.fill", color: UPicTheme.brandAzure) {
                            ConfigurationFieldRow(L10n.tr("名称")) {
                                TextField(L10n.tr("目标名称"), text: $name, prompt: Text(verbatim: context.service?.name ?? ""))
                                    .accessibilityIdentifier("destination.name")
                            }
                            ConfigurationFieldRow(L10n.tr("链接后缀"),
                                                  help: L10n.tr("可选。自动附加在生成链接末尾，用于 CDN 样式处理（如 ?x-oss-process=... 或 !style）。"),
                                                  longValue: true) {
                                TextField(L10n.tr("链接后缀"), text: $urlSuffix, prompt: Text(verbatim: "?x-oss-process=image/format,webp"))
                                    .autocorrectionDisabled()
                                    .accessibilityIdentifier("destination.urlSuffix")
                            }
                        }
                        if context.plugin != nil && !context.connectionFields.isEmpty {
                            macFieldCard(L10n.tr("连接"), symbol: "network", color: .teal) {
                                ForEach(context.connectionFields) { field in
                                    if field.id == "endpoint" && splitEndpoint { bucketConnection(context) }
                                    else { configurationField(field, context: context) }
                                }
                            }
                        } else if context.plugin == nil {
                            DesktopPanelGroup { pluginUnavailable }
                        }
                        if !context.secretFields.isEmpty {
                            macFieldCard(L10n.tr("访问凭据"), symbol: "key.fill", color: .orange) {
                                ForEach(context.secretFields.filter { $0.id != "sessionToken" }) { configurationField($0, context: context) }
                                if let token = context.secretFields.first(where: { $0.id == "sessionToken" }) {
                                    ConfigurationFieldRow("", showsControlLabel: true) {
                                        macDisclosureButton(L10n.tr("临时凭据（可选）"), isExpanded: $macTemporaryCredentials)
                                            .accessibilityIdentifier("destination.temporaryCredentials")
                                    }
                                    if macTemporaryCredentials { configurationField(token, context: context) }
                                }
                            }
                        }
                        if let plugin = context.plugin {
                            macFieldCard(L10n.tr("文件保存"), symbol: "folder.fill", color: .indigo) {
                                FileSaveOptionsEditor(options: $fileSaveOptions,
                                    capability: plugin.manifest.effectiveFileSaveCapability)
                            }.id("destination.row.fileSave")
                        }
                        VStack(alignment: .leading, spacing: 0) {
                            Button { withAnimation(.easeOut(duration: 0.16)) { advanced.toggle() } } label: {
                                HStack(spacing: 10) {
                                    MacSettingsBadge(symbol: "wand.and.stars", color: .purple, size: 22)
                                    Text(L10n.tr("图片处理"))
                                        .font(.subheadline.weight(.semibold))
                                        .foregroundStyle(.primary)
                                    Spacer(minLength: 8)
                                    if resize || compress || convert || stripLocation || outputFormat != .original {
                                        MacMetadataPill(text: L10n.tr("已开启"), tint: .purple, prominent: true)
                                            .fixedSize()
                                    }
                                    Image(systemName: advanced ? "chevron.down" : "chevron.right")
                                        .font(.system(size: 10, weight: .semibold))
                                        .foregroundStyle(.secondary)
                                }
                                .padding(.horizontal, 16)
                                .padding(.vertical, 13)
                            }
                            .buttonStyle(MacRowButtonStyle(cornerRadius: MacTheme.cardRadius))
                            .accessibilityLabel(L10n.tr("图片处理"))
                            .accessibilityValue(advanced ? L10n.tr("已展开") : L10n.tr("已折叠"))
                            .accessibilityIdentifier("destination.imageProcessing")

                            if advanced {
                                Divider().padding(.horizontal, 16)
                                macImageProcessing
                                    .padding(16)
                            }
                        }
                        .macFlagshipCard(radius: MacTheme.cardRadius)
                    }
                    .textFieldStyle(.roundedBorder).controlSize(.regular)
                    .padding(.horizontal, 20).padding(.vertical, 18)
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                .onChange(of: validationAttempt) { _, _ in
                    guard let validationIssue else { return }
                    withAnimation { proxy.scrollTo("destination.row.\(validationIssue.fieldID)", anchor: .center) }
                }
            }
            .background(MacCanvasBackground())
            .accessibilityIdentifier("destination.form")
        }
    }

    private func macServiceHeader(_ context: ResolvedContext) -> some View {
        HStack(spacing: 12) {
            if let service = context.service {
                MacServiceIconTile(service: service, tileSize: 36, iconSize: 22)
                VStack(alignment: .leading, spacing: 2) {
                    Text(service.name).font(.headline).lineLimit(1)
                    if !service.subtitle.isEmpty {
                        Text(service.subtitle).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                    }
                }
            } else {
                Text(L10n.tr("目标")).font(.headline)
            }
            Spacer(minLength: 8)
            if existing == nil {
                Button(L10n.tr("更换服务")) { requestServiceChange() }
                    .controlSize(.small)
                    .accessibilityIdentifier("destination.changeService")
            }
        }
        .frame(height: 58)
        .padding(.horizontal, 20)
        .background(Color(nsColor: .windowBackgroundColor))
    }

    private func macFieldCard<Content: View>(_ title: String, symbol: String, color: Color, @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 9) {
                MacSettingsBadge(symbol: symbol, color: color, size: 22)
                Text(title).font(.subheadline.weight(.semibold))
            }
            VStack(alignment: .leading, spacing: 12, content: content)
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .macFlagshipCard(radius: MacTheme.cardRadius)
    }

    private func macDisclosureButton(_ title: String, isExpanded: Binding<Bool>, isSection: Bool = false) -> some View {
        Button { withAnimation(.easeOut(duration: 0.16)) { isExpanded.wrappedValue.toggle() } } label: {
            HStack(spacing: 7) {
                Text(title).font(isSection ? .subheadline.weight(.semibold) : .callout)
                Image(systemName: isExpanded.wrappedValue ? "chevron.down" : "chevron.right")
                    .font(.system(size: 9, weight: .semibold)).frame(width: 10)
                Spacer(minLength: 0)
            }
            .foregroundStyle(.secondary)
            .padding(.horizontal, 6)
            .padding(.vertical, 4)
        }
        .buttonStyle(MacRowButtonStyle(cornerRadius: 6))
        .padding(.leading, -6)
        .accessibilityValue(isExpanded.wrappedValue ? L10n.tr("已展开") : L10n.tr("已折叠"))
    }

    private var macImageProcessing: some View {
        MacImageProcessingOptionsEditor(resize: $resize, maximumDimension: $maximumDimension,
                                        compress: $compress, quality: $quality, convert: $convert,
                                        stripLocation: $stripLocation, outputFormat: $outputFormat)
    }
    #endif

    #if !os(macOS)
    private func configurationFields(_ context: ResolvedContext) -> some View {
        Form {
            if let service = context.service {
                Section {
                    HStack(alignment: dynamicTypeSize.isAccessibilitySize ? .top : .center, spacing: 12) {
                        ZStack {
                            RoundedRectangle(cornerRadius: 12, style: .continuous)
                                .fill(UPicTheme.elevatedSurface)
                                .frame(width: 44, height: 44)
                            StorageServiceIcon(service: service, size: 28)
                        }
                        VStack(alignment: .leading, spacing: 2) {
                            Text(service.name)
                                .font(.headline)
                                .lineLimit(dynamicTypeSize.isAccessibilitySize ? 2 : 1)
                                .fixedSize(horizontal: false, vertical: true)
                            if !service.subtitle.isEmpty {
                                Text(service.subtitle)
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                                    .lineLimit(dynamicTypeSize.isAccessibilitySize ? 2 : 1)
                                    .fixedSize(horizontal: false, vertical: true)
                            }
                        }
                        Spacer(minLength: 8)
                        if existing == nil {
                            Button { requestServiceChange() } label: {
                                Text(L10n.tr("更换"))
                                    .font(.subheadline.weight(.medium))
                                    .foregroundStyle(UPicTheme.brandAzure)
                                    .padding(.horizontal, 12)
                                    .padding(.vertical, 6)
                                    .background(UPicTheme.brandAzure.opacity(0.12), in: Capsule())
                            }
                            .buttonStyle(UPicTactileButtonStyle(.compactPill, shape: .capsule, haptic: .selection))
                            .fixedSize()
                            .accessibilityIdentifier("destination.changeService")
                        }
                    }
                    .padding(.vertical, 2)
                    ConfigurationFieldRow(L10n.tr("名称")) {
                        TextField(
                            L10n.tr("目标名称"),
                            text: $name,
                            prompt: Text(verbatim: service.name)
                                .foregroundStyle(Color(uiColor: .placeholderText))
                        )
                            #if os(iOS)
                            .focused($focusedInput, equals: .name)
                            #endif
                            .accessibilityIdentifier("destination.name")
                    }
                    ConfigurationFieldRow(L10n.tr("链接后缀"), longValue: true) {
                        TextField(
                            L10n.tr("链接后缀"),
                            text: $urlSuffix,
                            prompt: Text(verbatim: "?x-oss-process=image/format,webp")
                                .foregroundStyle(Color(uiColor: .placeholderText))
                        )
                            .foregroundStyle(Color.primary)
                            .autocorrectionDisabled()
                            #if os(iOS)
                            .textInputAutocapitalization(.never)
                            .focused($focusedInput, equals: .urlSuffix)
                            #endif
                            .accessibilityIdentifier("destination.urlSuffix")
                    }
                } footer: {
                    Text(L10n.tr("可选。自动附加在生成链接末尾，用于 CDN 样式处理（如 ?x-oss-process=... 或 !style）。"))
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            if context.plugin != nil {
                if !context.connectionFields.isEmpty {
                    Section {
                        ForEach(context.connectionFields) { field in
                            if field.id == "endpoint" && splitEndpoint { bucketConnection(context) }
                            else { configurationField(field, context: context) }
                        }
                    } header: { Text(L10n.tr("连接")) } footer: {
                        configurationNotes(context.connectionFields, context: context)
                    }
                }
                if !context.secretFields.isEmpty {
                    Section {
                        ForEach(context.secretFields.filter { $0.id != "sessionToken" }) { configurationField($0, context: context) }
                        if let token = context.secretFields.first(where: { $0.id == "sessionToken" }) {
                            ConfigurationDisclosureRow(
                                title: L10n.tr("使用临时凭据（可选）"),
                                isExpanded: $macTemporaryCredentials,
                                badgeSymbol: "key.viewfinder",
                                badgeColor: .orange
                            )
                                .accessibilityIdentifier("destination.temporaryCredentials")
                                .accessibilityHint(macTemporaryCredentials ? L10n.tr("收起临时凭据字段") : L10n.tr("显示临时凭据字段"))
                            if macTemporaryCredentials { configurationField(token, context: context) }
                        }
                    } header: { Text(L10n.tr("访问凭据")) } footer: {
                        configurationNotes(context.secretFields.filter { $0.id != "sessionToken" || macTemporaryCredentials }, context: context)
                    }
                }
            } else {
                Section { pluginUnavailable }
            }
            if let plugin = context.plugin {
                FileSaveOptionsEditor(options: $fileSaveOptions,
                    capability: plugin.manifest.effectiveFileSaveCapability)
                    .id("destination.row.fileSave")
            }
            ImageProcessingOptionsSection(isExpanded: $advanced, resize: $resize,
                                          maximumDimension: $maximumDimension, compress: $compress,
                                          quality: $quality, convert: $convert, stripLocation: $stripLocation,
                                          outputFormat: $outputFormat)
            if context.plugin != nil {
                Section {
                    if testState.isRunning {
                        HStack(spacing: 12) {
                            ProgressView()
                                .tint(UPicTheme.brandAzure)
                            Text(L10n.tr("正在测试上传…"))
                                .foregroundStyle(.secondary)
                                .fixedSize(horizontal: false, vertical: true)
                            Spacer(minLength: 8)
                            Button(L10n.tr("停止测试")) {
                                cancelTestUpload(clearState: true)
                            }
                            .buttonStyle(.bordered)
                            .controlSize(.small)
                            .fixedSize()
                            .accessibilityIdentifier("destination.testUpload.cancel")
                        }
                        .accessibilityIdentifier("destination.testUpload.status")
                    } else {
                        Button {
                            #if os(iOS)
                            focusedInput = nil
                            #endif
                            startTestUpload()
                        } label: {
                            HStack(spacing: 12) {
                                IOSSettingsBadge(symbol: "paperplane.fill", color: UPicTheme.brandAzure, size: 28)
                                Text(L10n.tr("测试上传"))
                                    .foregroundStyle(UPicTheme.brandAzure)
                                    .font(.body.weight(.medium))
                                    .fixedSize(horizontal: false, vertical: true)
                                Spacer(minLength: 0)
                            }
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .contentShape(Rectangle())
                        }
                        .disabled(saving || context.plugin == nil || !loaded)
                        .accessibilityIdentifier("destination.testUpload")
                    }

                    switch testState {
                    case .succeeded(let outcome):
                        VStack(alignment: .leading, spacing: 8) {
                            HStack(alignment: .top, spacing: 10) {
                                Image(systemName: "checkmark.circle.fill")
                                    .foregroundStyle(.green)
                                    .padding(.top, 2)
                                Text(outcome.statusMessage)
                                    .font(.footnote)
                                    .foregroundStyle(.primary)
                                    .textSelection(.enabled)
                                    .fixedSize(horizontal: false, vertical: true)
                            }
                            if outcome.cleanup != .cleanedUp {
                                Button {
                                    copyTestURL(outcome.displayURL)
                                } label: {
                                    Label(copiedTestURL ? L10n.tr("已复制") : L10n.tr("复制链接"),
                                          systemImage: copiedTestURL ? "checkmark" : "doc.on.doc")
                                }
                                .buttonStyle(.bordered)
                                .controlSize(.small)
                                .accessibilityIdentifier("destination.testUpload.copyURL")
                            }
                        }
                        .padding(.vertical, 2)
                        .accessibilityIdentifier("destination.testUpload.status")
                    case .failed(let message):
                        HStack(alignment: .top, spacing: 10) {
                            Image(systemName: "exclamationmark.triangle.fill")
                                .foregroundStyle(.red)
                                .padding(.top, 2)
                            Text(L10n.tr("测试上传失败：\(message)"))
                                .font(.footnote)
                                .foregroundStyle(.red)
                                .textSelection(.enabled)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                        .padding(.vertical, 2)
                        .accessibilityIdentifier("destination.testUpload.status")
                    case .idle, .running:
                        EmptyView()
                    }
                } footer: {
                    Text(L10n.tr("上传一张 1×1 测试图片验证当前配置，不会写入上传历史。"))
                        .fixedSize(horizontal: false, vertical: true)
                }
                .id("destination.row.testUpload")
            }
        }
    }
    #endif

    private func bucketConnection(_ context: ResolvedContext) -> some View {
        let isR2 = context.service?.id == "r2"
        return Group {
            validatedField("endpoint") {
                ConfigurationFieldRow(isR2 ? L10n.tr("账户 API 地址") : L10n.tr("服务地址"),
                                      help: inlineBucketHelp(for: context.service), longValue: true) {
                    let endpointPlaceholder = isR2
                        ? "https://account-id.r2.cloudflarestorage.com"
                        : "https://minio.example.com"
                    #if os(iOS)
                    TextField(
                        L10n.tr("HTTPS 地址"),
                        text: Binding(get: { apiAddress }, set: { apiAddress = $0; endpointEdited = true }),
                        prompt: Text(verbatim: endpointPlaceholder)
                            .foregroundStyle(Color(uiColor: .placeholderText))
                    )
                        .foregroundStyle(Color.primary)
                        .textContentType(.URL).autocorrectionDisabled()
                        .textInputAutocapitalization(.never).keyboardType(.URL)
                        .focused($focusedInput, equals: .apiAddress)
                        .accessibilityIdentifier("destination.field.endpoint")
                    #else
                    TextField(
                        L10n.tr("HTTPS 地址"),
                        text: Binding(get: { apiAddress }, set: { apiAddress = $0; endpointEdited = true }),
                        prompt: Text(verbatim: endpointPlaceholder)
                    )
                        .textContentType(.URL).autocorrectionDisabled()
                        .accessibilityIdentifier("destination.field.endpoint")
                    #endif
                }
            }
            validatedField("storageBucket") {
                ConfigurationFieldRow(L10n.tr("存储桶名称")) {
                    TextField(L10n.tr("例如：images"), text: Binding(get: { bucketName }, set: { bucketName = $0; endpointEdited = true }))
                        .autocorrectionDisabled()
                        #if os(iOS)
                        .textInputAutocapitalization(.never)
                        .focused($focusedInput, equals: .bucketName)
                        #endif
                        .accessibilityIdentifier("destination.field.storageBucket")
                }
            }
        }
    }

    private func configurationField(_ field: PluginField, context: ResolvedContext) -> some View {
        validatedField(field.id) { configurationFieldContent(field, context: context) }
    }

    private func validatedField<Content: View>(_ id: String, @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            content()
            if let validationIssue, validationIssue.fieldID == id {
                Label(validationIssue.message, systemImage: "exclamationmark.circle")
                    .font(.footnote).foregroundStyle(.red)
                    .fixedSize(horizontal: false, vertical: true)
                    #if os(macOS)
                    .padding(.leading, 128)
                    #endif
                    .accessibilityElement(children: .ignore)
                    .accessibilityLabel(validationIssue.message)
                    .accessibilityIdentifier("destination.validation.\(id)")
            }
        }.id("destination.row.\(id)")
    }

    @ViewBuilder private func configurationFieldContent(_ field: PluginField, context: ResolvedContext) -> some View {
        if field.multiline == true || (field.type == .secret && (values[field.id] ?? "").contains(where: \.isNewline)) {
            multilineConfigurationField(field, context: context)
        } else {
            let label = fieldLabel(field, in: context.localizedFieldsByID)
            let help = fieldHelp(field, in: context)
            let inlineHelp = inlineFieldHelp(field, in: context)
            switch field.type {
            case .secret:
                let revealed = isCredentialRevealed(field)
                let revealLabel = revealed
                    ? L10n.tr("隐藏“\(label)”")
                    : L10n.tr("显示“\(label)”")
                #if os(macOS)
                ConfigurationFieldRow(label, accessory: AnyView(
                    Button {
                        credentialVisibility[field.id] = !revealed
                    } label: { Image(systemName: revealed ? "eye.slash" : "eye") }
                        .buttonStyle(MacIconButtonStyle(shape: .circle, minSize: 24))
                        .help(help ?? revealLabel)
                        .accessibilityLabel(revealLabel)
                        .accessibilityValue(revealed ? L10n.tr("已显示") : L10n.tr("已隐藏"))
                        .accessibilityIdentifier("destination.reveal.\(field.id)")
                )) {
                    MacCredentialTextField(text: value(field.id), isRevealed: revealed,
                                           label: label, placeholder: fieldPlaceholder(field, service: context.service),
                                           identifier: "destination.field.\(field.id)")
                }
                #else
                ConfigurationFieldRow(label, help: inlineHelp, longValue: true) {
                    HStack(spacing: 8) {
                        CredentialTextField(text: value(field.id), isRevealed: revealed,
                                            isIdentifier: isCredentialIdentifier(field), label: label,
                                            placeholder: fieldPlaceholder(field, service: context.service),
                                            identifier: "destination.field.\(field.id)", session: credentialInputs)
                        if canRevealCredential(field) {
                            Button {
                                credentialVisibility[field.id] = !revealed
                            } label: {
                                Image(systemName: revealed ? "eye.slash" : "eye")
                                    .foregroundStyle(Color.secondary)
                                    .frame(width: 44, height: 44).contentShape(Rectangle())
                            }
                                .buttonStyle(.borderless)
                                .accessibilityLabel(revealLabel)
                                .accessibilityValue(revealed ? L10n.tr("已显示") : L10n.tr("已隐藏"))
                                .accessibilityIdentifier("destination.reveal.\(field.id)")
                        }
                    }
                }
                #endif
            case .text:
                ConfigurationFieldRow(label, help: inlineHelp,
                                      longValue: field.id == "endpoint" || field.id == "publicBaseURL") {
                    #if os(iOS)
                    TextField(
                        label,
                        text: value(field.id),
                        prompt: Text(verbatim: fieldPlaceholder(field, service: context.service))
                            .foregroundStyle(Color(uiColor: .placeholderText))
                    )
                        .foregroundStyle(Color.primary)
                        .autocorrectionDisabled()
                        .textInputAutocapitalization(.never)
                        .keyboardType(field.id == "endpoint" || field.id == "publicBaseURL" ? .URL : .default)
                        .focused($focusedInput, equals: .pluginField(field.id))
                        .accessibilityIdentifier("destination.field.\(field.id)")
                    #else
                    TextField(label, text: value(field.id), prompt: Text(verbatim: fieldPlaceholder(field, service: context.service)))
                        .autocorrectionDisabled()
                        .accessibilityIdentifier("destination.field.\(field.id)")
                    #endif
                }
            case .choice:
                #if os(macOS)
                ConfigurationFieldRow(label, help: help) {
                    Picker(label, selection: value(field.id)) { ForEach(field.options ?? [], id: \.value) { Text($0.label).tag($0.value) } }
                        .accessibilityIdentifier("destination.field.\(field.id)")
                }
                #else
                Picker(label, selection: value(field.id)) { ForEach(field.options ?? [], id: \.value) { Text($0.label).tag($0.value) } }
                    .accessibilityIdentifier("destination.field.\(field.id)")
                #endif
            case .toggle:
                #if os(macOS)
                ConfigurationFieldRow("", help: help, showsControlLabel: true) {
                    Toggle(label, isOn: Binding(get: { values[field.id] == "true" }, set: { values[field.id] = String($0) }))
                        .accessibilityIdentifier("destination.field.\(field.id)")
                }
                #else
                Toggle(label, isOn: Binding(get: { values[field.id] == "true" }, set: { values[field.id] = String($0) }))
                    .accessibilityIdentifier("destination.field.\(field.id)")
                #endif
            }
        }
    }

    private func multilineConfigurationField(_ field: PluginField, context: ResolvedContext) -> some View {
        let label = fieldLabel(field, in: context.localizedFieldsByID)
        return ConfigurationFieldRow(label, help: inlineFieldHelp(field, in: context), longValue: true) {
            HStack(spacing: 12) {
                let text = values[field.id] ?? ""
                Text(text.isEmpty ? fieldPlaceholder(field, service: context.service) : L10n.tr("已设置 · \(max(1, text.split(whereSeparator: \.isNewline).count)) 行"))
                    .foregroundStyle(.secondary)
                    .accessibilityIdentifier("destination.field.\(field.id)")
                Spacer(minLength: 8)
                Button { multilineField = field } label: {
                    #if os(iOS)
                    Text(L10n.tr("编辑…"))
                        .font(.subheadline.weight(.medium))
                        .foregroundStyle(UPicTheme.brandAzure)
                        .padding(.horizontal, 12)
                        .padding(.vertical, 5)
                        .background(UPicTheme.brandAzure.opacity(0.12), in: Capsule())
                    #else
                    Text(L10n.tr("编辑…"))
                    #endif
                }
                    #if os(iOS)
                    .buttonStyle(.borderless)
                    #else
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                    #endif
                    .accessibilityLabel(L10n.tr("编辑\(label)"))
                    .accessibilityIdentifier("destination.multiline.\(field.id)")
            }
        }
    }

    private func fieldIsRequired(_ field: PluginField) -> Bool {
        DestinationFieldPolicy.isFieldRequired(field, pluginID: pluginID, configuration: values)
    }

    private func fieldPlaceholder(_ field: PluginField, service: StorageService?) -> String {
        DestinationFieldPolicy.fieldPlaceholder(for: field, service: service)
            ?? (fieldIsRequired(field) ? L10n.tr("必填") : L10n.tr("可选"))
    }

    private func validationValue(_ id: String, in draft: EditorDraft) -> String {
        if id == "fileSave" {
            return "\(draft.fileSaveOptions.directoryMode)|\(draft.fileSaveOptions.nameMode)|\(draft.fileSaveOptions.directoryTemplate)|\(draft.fileSaveOptions.nameTemplate)"
        }
        if draft.splitEndpoint && id == "endpoint" { return draft.apiAddress }
        if draft.splitEndpoint && id == "storageBucket" { return draft.bucketName }
        return draft.values[id] ?? ""
    }

    private func fieldHelp(_ field: PluginField, in context: ResolvedContext) -> String? {
        let localizedField = context.localizedFieldsByID[field.id] ?? field
        return DestinationFieldPolicy.fieldHelp(for: localizedField, service: context.service, splitEndpoint: splitEndpoint)
    }

    private func inlineFieldHelp(_ field: PluginField, in context: ResolvedContext) -> String? {
        #if os(macOS)
        fieldHelp(field, in: context)
        #else
        nil
        #endif
    }

    private func bucketEndpointHelp(for service: StorageService?) -> String {
        let endpointField = PluginField(id: "endpoint", label: "", type: .text, required: true)
        return DestinationFieldPolicy.fieldHelp(for: endpointField, service: service, splitEndpoint: true)
            ?? L10n.tr("填写 MinIO 的 S3 API 地址（非管理控制台地址）。")
    }

    private func inlineBucketHelp(for service: StorageService?) -> String? {
        #if os(macOS)
        bucketEndpointHelp(for: service)
        #else
        nil
        #endif
    }

    private func configurationNotes(_ fields: [PluginField], context: ResolvedContext) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            ForEach(fields) { field in
                if field.id == "endpoint" && splitEndpoint {
                    Text(bucketEndpointHelp(for: context.service))
                        .accessibilityIdentifier("destination.help.\(field.id)")
                } else if let help = fieldHelp(field, in: context) {
                    Text(help)
                        .accessibilityLabel(L10n.tr("\(fieldLabel(field, in: context.localizedFieldsByID))：\(help)"))
                        .accessibilityIdentifier("destination.help.\(field.id)")
                }
            }
        }.fixedSize(horizontal: false, vertical: true)
    }

    private func fieldLabel(_ field: PluginField, in localizedFieldsByID: [String: PluginField]) -> String {
        localizedFieldsByID[field.id]?.label ?? field.label
    }

    private var isOfficialService: Bool { StorageService.presets.contains { $0.pluginID == pluginID } }

    private func isCredentialIdentifier(_ field: PluginField) -> Bool {
        if let role = field.credentialRole { return role == .identifier }
        // ABI 1 packages predating credentialRole keep their existing behavior.
        return field.id == "accessKey" || field.id == "clientID"
    }

    private func isCredentialRevealed(_ field: PluginField) -> Bool {
        if let override = credentialVisibility[field.id] { return override }
        #if os(iOS)
        return isCredentialIdentifier(field)
        #else
        return false
        #endif
    }

    private func canRevealCredential(_ field: PluginField) -> Bool {
        #if os(iOS)
        return !isCredentialIdentifier(field)
        #else
        return true
        #endif
    }

    private func value(_ key: String) -> Binding<String> { Binding(get: { values[key] ?? "" }, set: { values[key] = $0 }) }

    private func choose(_ service: StorageService) {
        cancelTestUpload(clearState: true)
        selectedService = service; pluginID = service.pluginID; name = ""; error = nil; validationIssue = nil; credentialVisibility = [:]
        values = Dictionary(uniqueKeysWithValues: (plugin?.manifest.fields ?? []).compactMap { field in field.defaultValue.map { (field.id, $0) } })
        if service.id == "r2" { values["region"] = "auto" }
        splitEndpoint = ["r2", "minio"].contains(service.id); apiAddress = ""; bucketName = ""; endpointEdited = false
        resize = false; maximumDimension = 2048; compress = false; quality = 0.85
        convert = false; stripLocation = false; outputFormat = .original; urlSuffix = ""
        advanced = false; macTemporaryCredentials = false
        fileSaveOptions = .init()
        selectedServiceDraft = draft
    }

    private func load() {
        guard let existing else { return }
        name = existing.name; pluginID = existing.pluginID; values = existing.configuration
        if let service, ["r2", "minio"].contains(service.id),
           var components = URLComponents(string: values["endpoint"] ?? ""),
           let url = components.url, url.pathComponents.filter({ $0 != "/" }).count == 1,
           components.query == nil, components.fragment == nil {
            bucketName = url.lastPathComponent; components.path = ""; apiAddress = components.string ?? ""
            splitEndpoint = true
        }
        resize = existing.imageOptions.maximumDimension != nil; maximumDimension = existing.imageOptions.maximumDimension ?? 2048
        compress = existing.imageOptions.jpegQuality != nil; quality = existing.imageOptions.jpegQuality ?? 0.85
        convert = existing.imageOptions.convertHEICToJPEG; stripLocation = existing.imageOptions.removeLocation
        outputFormat = existing.imageOptions.outputFormat
        urlSuffix = existing.urlSuffix
        advanced = resize || compress || convert || stripLocation || outputFormat != .original
        fileSaveOptions = existing.fileSaveOptions
        macTemporaryCredentials = !(values["sessionToken"] ?? "").isEmpty
    }

    private func buildValidatedDestination(
        plugin: PluginPackage,
        service: StorageService
    ) throws -> (destination: Destination, submittedValues: [String: String]) {
        do { try fileSaveOptions.validate(capability: plugin.manifest.effectiveFileSaveCapability) }
        catch { throw FieldValidation(fieldID: "fileSave", message: error.localizedDescription) }
        var submittedValues = values
        var configuration = existing?.configuration ?? [:]
        if splitEndpoint && (existing == nil || endpointEdited) {
            let base = try validatedAddress(apiAddress.trimmingCharacters(in: .whitespacesAndNewlines),
                                            fieldID: "endpoint", label: service.id == "r2" ? L10n.tr("账户 API 地址") : L10n.tr("服务地址"))
            let bucket = bucketName.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !bucket.isEmpty else { throw FieldValidation(fieldID: "storageBucket", message: L10n.tr("请填写存储桶名称。")) }
            guard bucket.range(of: #"^[a-z0-9][a-z0-9.\-]*$"#, options: .regularExpression) != nil else {
                throw FieldValidation(fieldID: "storageBucket", message: L10n.tr("存储桶名称只能包含小写字母、数字、短横线或点。"))
            }
            if service.id == "r2" && !base.path.isEmpty && base.path != "/" {
                throw FieldValidation(fieldID: "endpoint", message: L10n.tr("账户 API 地址不应包含存储桶名称，请将名称填写在下方。"))
            }
            submittedValues["endpoint"] = base.appendingPathComponent(bucket).absoluteString
        }
        let localizedFields = plugin.localizedManifest().fields
        let localizedFieldsByID = Dictionary(localizedFields.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        let activeSecretIDs = Set(
            DestinationFieldPolicy.visibleSecretFields(for: localizedFields, pluginID: pluginID, values: values).map(\.id)
        )
        for field in plugin.manifest.fields {
            if field.type == .secret && !activeSecretIDs.contains(field.id) { continue }
            let raw = submittedValues[field.id] ?? field.defaultValue ?? ""
            let text = field.type == .secret || field.multiline == true ? raw : raw.trimmingCharacters(in: .whitespacesAndNewlines)
            if fieldIsRequired(field) && text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                throw FieldValidation(fieldID: field.id, message: L10n.tr("请填写\(fieldLabel(field, in: localizedFieldsByID))。"))
            }
            // Keep existing addresses byte-for-byte when unrelated fields are edited.
            // Third-party field semantics belong to their own plugin contract.
            if isOfficialService && pluginID != "app.upic.custom-http"
                && submittedValues["allowInsecureHTTP"] != "true"
                && (field.id == "endpoint" || field.id == "publicBaseURL")
                && !text.isEmpty && (existing == nil || raw != existing?.configuration[field.id]) {
                _ = try validatedAddress(text, fieldID: field.id, label: fieldLabel(field, in: localizedFieldsByID))
            }
            configuration[field.id] = existing?.configuration[field.id] == raw ? raw : text
        }
        if existing == nil { configuration[StorageService.presentationKey] = service.id }
        var destination = existing ?? Destination(name: name, pluginID: pluginID)
        destination.name = name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? service.name : name.trimmingCharacters(in: .whitespacesAndNewlines)
        destination.configuration = configuration
        destination.imageOptions = ImageOptions(
            maximumDimension: resize ? maximumDimension : nil,
            jpegQuality: (compress && outputFormat != .png) ? quality : nil,
            convertHEICToJPEG: outputFormat == .original ? convert : false,
            removeLocation: stripLocation,
            outputFormat: outputFormat
        )
        destination.fileSaveOptions = fileSaveOptions
        destination.urlSuffix = urlSuffix.trimmingCharacters(in: .whitespacesAndNewlines)
        return (destination, submittedValues)
    }

    private func startTestUpload() {
        guard loaded, !saving, !testState.isRunning, let plugin, let service else { return }
        validationIssue = nil
        error = nil
        copiedTestURL = false

        let draftDestination: Destination
        do {
            draftDestination = try buildValidatedDestination(plugin: plugin, service: service).destination
        } catch let issue as FieldValidation {
            validationIssue = issue
            if issue.fieldID == "sessionToken" { macTemporaryCredentials = true }
            validationAttempt += 1
            testState = .idle
            return
        } catch {
            testState = .failed(error.localizedDescription)
            return
        }

        cancelTestUpload(clearState: false)
        let runID = UUID()
        testRunID = runID
        testState = .running

        let uploader = DestinationTestUploader(catalog: model.catalog)
        testTask = Task {
            do {
                let outcome = try await uploader.testUpload(destination: draftDestination, plugin: plugin)
                guard testRunID == runID, !Task.isCancelled else { return }
                testTask = nil
                testState = .succeeded(outcome)
            } catch is CancellationError {
                guard testRunID == runID else { return }
                testTask = nil
                testState = .idle
            } catch {
                guard testRunID == runID, !Task.isCancelled else { return }
                testTask = nil
                if let urlError = error as? URLError, urlError.code == .cancelled {
                    testState = .idle
                    return
                }
                testState = .failed(error.localizedDescription)
            }
        }
    }

    private func cancelTestUpload(clearState: Bool) {
        testRunID = UUID()
        testTask?.cancel()
        testTask = nil
        if clearState {
            testState = .idle
            copiedTestURL = false
        }
    }

    private func copyTestURL(_ url: String) {
        #if os(macOS)
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(url, forType: .string)
        #elseif os(iOS)
        UIPasteboard.general.string = url
        #endif
        copiedTestURL = true
        copyFeedbackToken &+= 1
    }

    private func save() async {
        guard !saving, let plugin, let service else { return }
        guard let accountGeneration else { error = L10n.tr("资料库尚未就绪，请重新打开此表单。"); return }
        cancelTestUpload(clearState: true)
        validationIssue = nil; error = nil
        saving = true; defer { saving = false }
        do {
            let (destination, submittedValues) = try buildValidatedDestination(plugin: plugin, service: service)
            let intent: DestinationSaveIntent = existing.map { .update(expectedRevision: $0.revision) } ?? .create
            try await model.saveDestination(destination, intent: intent, expectedGeneration: accountGeneration)
            values = submittedValues
            initialDraft = draft; onDirtyChange?(false)
            saveSuccessToken &+= 1
            #if os(iOS)
            credentialInputs.finish()
            #endif
            if let onCompletion { onCompletion(destination.id) }
            else { dismiss() }
        } catch let issue as FieldValidation {
            validationIssue = issue
            if issue.fieldID == "sessionToken" { macTemporaryCredentials = true }
            validationAttempt += 1
        } catch let issue as LibraryError {
            error = issue.localizedDescription
        } catch let issue as PluginFailure {
            switch issue {
            case .disabled, .notInstalled, .untrusted, .changedPackage: error = issue.localizedDescription
            default: error = L10n.tr("无法读取此存储服务的插件，请在插件设置中检查安装状态后重试。")
            }
        } catch {
            self.error = L10n.tr("暂时无法保存，请稍后重试。已填写的内容仍保留在此表单中。")
        }
    }

    private func validatedAddress(_ text: String, fieldID: String, label: String) throws -> URL {
        guard !text.isEmpty else { throw FieldValidation(fieldID: fieldID, message: L10n.tr("请填写\(label)。")) }
        guard let url = URL(string: text), url.scheme?.lowercased() == "https", url.host?.isEmpty == false,
              url.user == nil, url.password == nil, url.query == nil, url.fragment == nil else {
            throw FieldValidation(fieldID: fieldID, message: L10n.tr("请填写完整的 HTTPS 地址，不包含账号、密码、查询参数或片段。"))
        }
        do { try PluginNetworkPolicy.validateResultURL(text) }
        catch {
            throw FieldValidation(fieldID: fieldID, message: L10n.tr("地址无效。请检查端口是否为 1–65535，并使用存储服务提供的完整地址。"))
        }
        let path = URLComponents(url: url, resolvingAgainstBaseURL: false)?.percentEncodedPath ?? ""
        guard !text.contains("\\"), path.range(of: "%2f|%5c", options: [.regularExpression, .caseInsensitive]) == nil else {
            throw FieldValidation(fieldID: fieldID, message: L10n.tr("地址路径不能包含编码后的斜杠或反斜杠，请使用存储服务提供的原始地址。"))
        }
        return url
    }
}

#if os(iOS)
/// Apply credential traits to UIKit's secure editor and keep the same responder
/// and selection when revealing its contents.
private struct CredentialTextField: UIViewRepresentable {
    @Binding var text: String
    let isRevealed: Bool
    let isIdentifier: Bool
    let label: String
    let placeholder: String
    let identifier: String
    let session: CredentialInputSession

    func makeCoordinator() -> Coordinator { Coordinator(text: $text) }

    func makeUIView(context: Context) -> UITextField {
        let field = UITextField()
        field.borderStyle = .none
        field.font = .preferredFont(forTextStyle: .body)
        field.adjustsFontForContentSizeCategory = true
        field.autocapitalizationType = .none
        field.autocorrectionType = .no
        field.spellCheckingType = .no
        field.smartQuotesType = .no
        field.smartDashesType = .no
        field.keyboardType = .asciiCapable
        field.returnKeyType = .done
        field.clearsOnBeginEditing = false
        field.setContentHuggingPriority(.defaultLow, for: .horizontal)
        field.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        field.delegate = context.coordinator
        field.addTarget(context.coordinator, action: #selector(Coordinator.editingChanged(_:)), for: .editingChanged)
        session.register(field)
        return field
    }

    func updateUIView(_ field: UITextField, context: Context) {
        context.coordinator.text = $text
        field.accessibilityLabel = label
        field.accessibilityIdentifier = identifier
        field.placeholder = placeholder
        // API keys are not login credentials. Advertising a username/password
        // pair makes Password AutoFill offer to save them when the sheet closes.
        // Keep masking independent from the field's semantic content type.
        // nil leaves UIKit free to infer a login form from secure entry. An
        // explicit empty semantic type requests no AutoFill semantics without
        // pretending that API tokens are passwords or one-time codes. UIKit's
        // heuristics can still infer secure entry, so the session also clears
        // native buffers before successful dismissal.
        let noAutoFill = UITextContentType(rawValue: "")
        if field.textContentType != noAutoFill { field.textContentType = noAutoFill }
        if session.isFinished { field.text = ""; return }
        let secure = !isRevealed
        if field.isSecureTextEntry != secure {
            let selection = field.selectedTextRange
            field.isSecureTextEntry = secure
            // UIKit may reset its secure text storage and selection on a trait
            // change. Restore the bound value without replacing the responder.
            field.text = text
            if let selection { field.selectedTextRange = selection }
        } else if !(field.text ?? "").utf8.elementsEqual(text.utf8) {
            field.text = text
        }
    }

    func sizeThatFits(_ proposal: ProposedViewSize, uiView: UITextField, context: Context) -> CGSize? {
        CGSize(width: proposal.width ?? uiView.intrinsicContentSize.width,
               height: max(28, uiView.intrinsicContentSize.height))
    }

    final class Coordinator: NSObject, UITextFieldDelegate {
        var text: Binding<String>
        init(text: Binding<String>) { self.text = text }
        @objc func editingChanged(_ field: UITextField) { text.wrappedValue = field.text ?? "" }
        func textFieldShouldReturn(_ textField: UITextField) -> Bool {
            textField.resignFirstResponder()
            return false
        }
    }
}
#endif
