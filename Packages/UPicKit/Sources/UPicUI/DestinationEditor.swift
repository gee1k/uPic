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
    @State private var composerPartValues: [String: String] = [:]
    @State private var useEndpointComposer = false
    @State private var customOptionFieldIDs: Set<String> = []
    @State private var endpointEdited = false
    private static let customOptionTag = "__upic_custom__"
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
    @State private var confirmingDeletion = false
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
    @State private var focusedSecretFieldID: String?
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
        var composerPartValues: [String: String] = [:]
        var useEndpointComposer: Bool = false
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
                && lhs.splitEndpoint == rhs.splitEndpoint
                && lhs.composerPartValues.count == rhs.composerPartValues.count
                && lhs.composerPartValues.allSatisfy { key, value in
                    rhs.composerPartValues[key].map { value.utf8.elementsEqual($0.utf8) } ?? false
                }
                && lhs.useEndpointComposer == rhs.useEndpointComposer
                && lhs.resize == rhs.resize
                && lhs.maximumDimension == rhs.maximumDimension && lhs.compress == rhs.compress
                && lhs.quality == rhs.quality && lhs.convert == rhs.convert && lhs.stripLocation == rhs.stripLocation
                && lhs.outputFormat == rhs.outputFormat
                && lhs.urlSuffix.utf8.elementsEqual(rhs.urlSuffix.utf8)
                && lhs.fileSaveOptions == rhs.fileSaveOptions
        }
    }

    struct FieldValidation: Error {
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
                    bucketName: bucketName, splitEndpoint: splitEndpoint,
                    composerPartValues: composerPartValues, useEndpointComposer: useEndpointComposer,
                    resize: resize, maximumDimension: maximumDimension, compress: compress, quality: quality,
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
        let localizedManifest: PluginManifest?
        let localizedFieldsByID: [String: PluginField]
        let service: StorageService?
        let composer: PluginEndpointComposer?
        let composerPlaceholderIDs: Set<String>
        let connectionFields: [PluginField]
        let secretFields: [PluginField]
    }

    private var plugin: PluginPackage? { model.plugins.first { $0.manifest.id == pluginID } }
    private var service: StorageService? { selectedService ?? existing.map { StorageService.identify($0, plugin: plugin) } }

    private func resolveContext() -> ResolvedContext {
        let resolvedPlugin = plugin
        let localizedManifest = resolvedPlugin?.localizedManifest()
        let resolvedService: StorageService?
        if let selectedService {
            if let manifest = localizedManifest,
               let refreshedPreset = manifest.presets?.first(where: { $0.id == selectedService.id }) {
                resolvedService = StorageService(
                    id: refreshedPreset.id,
                    pluginID: manifest.id,
                    name: refreshedPreset.name,
                    subtitle: (refreshedPreset.subtitle?.isEmpty == false ? refreshedPreset.subtitle : nil) ?? manifest.description,
                    brand: refreshedPreset.brand ?? selectedService.brand,
                    preset: refreshedPreset
                )
            } else {
                resolvedService = selectedService
            }
        } else if let existing {
            resolvedService = StorageService.identify(existing, localizedManifest: localizedManifest)
        } else {
            resolvedService = nil
        }
        let localizedFields = localizedManifest.map {
            PluginEndpointComposerEngine.effectiveFields(for: $0, preset: resolvedService?.preset)
        } ?? []
        let localizedFieldsByID = Dictionary(localizedFields.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        let composer = localizedManifest.flatMap {
            PluginEndpointComposerEngine.effectiveComposer(for: $0, preset: resolvedService?.preset)
        }
        let placeholderIDs = Set(composer?.template.flatMap(PluginEndpointComposerEngine.placeholderIDs(in:)) ?? [])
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
            localizedManifest: localizedManifest,
            localizedFieldsByID: localizedFieldsByID,
            service: resolvedService,
            composer: composer,
            composerPlaceholderIDs: placeholderIDs,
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
            onDirtyChange?(hasUnsavedInput)
            if old != new {
                cancelTestUpload(clearState: true)
            }
            if let validationIssue {
                let id = validationIssue.fieldID
                let composerChanged = id == context.composer?.targetField && (
                    old.useEndpointComposer != new.useEndpointComposer ||
                    old.composerPartValues != new.composerPartValues ||
                    context.composerPlaceholderIDs.contains { old.values[$0] != new.values[$0] }
                )
                if composerChanged || (id == "albumMode" && old.values["authMode"] != new.values["authMode"]) ||
                    !validationValue(id, in: old).utf8.elementsEqual(validationValue(id, in: new).utf8) {
                    self.validationIssue = nil
                }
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
                model: model,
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
                } else if hasUnsavedInput {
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
                } else if hasUnsavedInput {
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
                if existing != nil || selectedService != nil {
                    Button(saving ? L10n.tr("正在保存…") : L10n.tr("保存")) { Task { await save() } }
                        .buttonStyle(.borderedProminent)
                        .tint(UPicTheme.brandAzure)
                        .keyboardShortcut(.defaultAction)
                        .fixedSize()
                        .disabled(saving || context.plugin == nil || accountGeneration == nil || (existing != nil && !hasUnsavedInput))
                }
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
        name = ""
        pluginID = ""
        values = [:]
        composerPartValues = [:]
        credentialVisibility = [:]
        customOptionFieldIDs = []
        useEndpointComposer = false
        splitEndpoint = false
        apiAddress = ""
        bucketName = ""
        endpointEdited = false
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
            ScrollView {
                configurationFields(context)
                    .padding(.horizontal, horizontalSizeClass == .regular ? 24 : UPicTheme.pageHorizontalPadding)
                    .padding(.top, 12)
                    .padding(.bottom, 32)
                    .iosCenteredColumn(maxWidth: UPicTheme.sheetContentMaxWidth)
            }
            .background(UPicTheme.canvasBackground.ignoresSafeArea())
            .scrollDismissesKeyboard(.interactively)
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
                        }
                        if context.plugin != nil && !context.connectionFields.isEmpty {
                            macFieldCard(L10n.tr("连接"), symbol: "network", color: .teal) {
                                connectionFieldsView(context)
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
                        if context.plugin != nil || context.service != nil {
                            macFieldCard(L10n.tr("文件保存与链接"), symbol: "folder.fill", color: .indigo) {
                                if let plugin = context.plugin {
                                    FileSaveOptionsEditor(options: $fileSaveOptions,
                                        capability: plugin.manifest.effectiveFileSaveCapability)
                                        .id("destination.row.fileSave")
                                    Divider()
                                }
                                ConfigurationFieldRow(L10n.tr("链接后缀"),
                                                      help: L10n.tr("可选。自动附加在生成链接末尾，用于 CDN 样式处理（如 ?x-oss-process=... 或 !style）。"),
                                                      longValue: true) {
                                    TextField(L10n.tr("链接后缀"), text: $urlSuffix, prompt: Text(verbatim: "?x-oss-process=image/format,webp"))
                                        .autocorrectionDisabled()
                                        .accessibilityLabel(L10n.tr("链接后缀"))
                            .accessibilityIdentifier("destination.urlSuffix")
                                }
                            }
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
            if let existing, let accountGeneration {
                Button(L10n.tr("复制上传目标"), systemImage: "plus.square.on.square") {
                    Task {
                        guard !saving else { return }
                        saving = true
                        defer { saving = false }
                        do {
                            if let id = try await DestinationsView.duplicate(existing, model: model, expectedGeneration: accountGeneration),
                               accountGeneration == model.snapshotGeneration {
                                onCompletion?(id)
                            }
                        } catch { self.error = error.localizedDescription }
                    }
                }
                .controlSize(.small)
                .fixedSize()
                .disabled(saving || hasUnsavedInput)
                .accessibilityIdentifier("destination.duplicate")
            } else if existing == nil {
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
    private enum IOSConnectionEntry {
        case composerPart(PluginEndpointComposer.Part, validationID: String, accessibilityID: String)
        case splitBucket
        case customEndpoint(PluginEndpointComposer)
        case field(PluginField)

        var isCardMergeable: Bool {
            guard case let .field(field) = self else { return false }
            return field.multiline == true || field.type == .choice || field.type == .toggle
        }
    }

    private enum IOSConnectionBlock: Identifiable {
        case standalone(id: String, entry: IOSConnectionEntry)
        case cardGroup(id: String, fields: [PluginField])

        var id: String {
            switch self {
            case .standalone(let id, _): id
            case .cardGroup(let id, _): id
            }
        }
    }

    private func iosConnectionBlocks(for context: ResolvedContext) -> [IOSConnectionBlock] {
        var entries: [IOSConnectionEntry] = []
        let customInsertIndex = customEndpointInsertIndex(for: context)
        for (index, field) in context.connectionFields.enumerated() {
            if let composer = context.composer, field.id == composer.targetField {
                if useEndpointComposer {
                    let parts = composer.parts ?? []
                    for (partIndex, part) in parts.enumerated() {
                        let isAppendBase = composer.mode == .appendPath && partIndex == 0
                        let validationID = isAppendBase ? composer.targetField : part.id
                        let accessibilityID = isAppendBase ? "destination.field.\(composer.targetField)" : "destination.field.\(part.id)"
                        entries.append(.composerPart(part, validationID: validationID, accessibilityID: accessibilityID))
                    }
                } else if composer.mode == .appendPath {
                    entries.append(.field(field))
                }
            } else if field.id == "endpoint" && splitEndpoint {
                entries.append(.splitBucket)
            } else {
                entries.append(.field(field))
            }
            if let composer = context.composer, composer.mode == .template, index == customInsertIndex {
                entries.append(.customEndpoint(composer))
            }
        }
        if let composer = context.composer, composer.mode == .template, customInsertIndex == nil {
            entries.append(.customEndpoint(composer))
        }

        var blocks: [IOSConnectionBlock] = []
        var pendingCardFields: [PluginField] = []

        func flushCardGroup() {
            guard !pendingCardFields.isEmpty else { return }
            let id = "card." + pendingCardFields.map(\.id).joined(separator: "+")
            blocks.append(.cardGroup(id: id, fields: pendingCardFields))
            pendingCardFields = []
        }

        for entry in entries {
            if entry.isCardMergeable, case let .field(field) = entry {
                pendingCardFields.append(field)
            } else {
                flushCardGroup()
                let id: String = switch entry {
                case let .composerPart(part, _, _): "part.\(part.id)"
                case .splitBucket: "splitBucket"
                case let .customEndpoint(composer): "customEndpoint.\(composer.targetField)"
                case let .field(field): "field.\(field.id)"
                }
                blocks.append(.standalone(id: id, entry: entry))
            }
        }
        flushCardGroup()
        return blocks
    }

    private func configurationFields(_ context: ResolvedContext) -> some View {
        VStack(alignment: .leading, spacing: IOSFormStyle.sectionSpacing) {
            if let service = context.service {
                IOSFormSection {
                    iosServiceIdentityCard(service)
                    IOSFormTextField(
                        L10n.tr("目标名称"),
                        text: $name,
                        example: service.name,
                        heroStyle: true,
                        font: .system(size: 18, weight: .regular),
                        autocapitalization: .sentences,
                        autocorrectionDisabled: false,
                        accessibilityIdentifier: "destination.name"
                    )
                }
            }

            if context.plugin != nil {
                if !context.connectionFields.isEmpty {
                    IOSFormSection(L10n.tr("连接")) {
                        iosConnectionSectionBody(context)
                    }
                }
                if !context.secretFields.isEmpty {
                    IOSFormSection(L10n.tr("访问凭据")) {
                        ForEach(context.secretFields.filter { $0.id != "sessionToken" }) { field in
                            iosSecretFieldRow(field, context: context)
                        }
                        if let token = context.secretFields.first(where: { $0.id == "sessionToken" }) {
                            VStack(alignment: .leading, spacing: IOSFormStyle.itemSpacing) {
                                IOSFormDisclosureRow(
                                    title: L10n.tr("临时凭据（可选）"),
                                    isExpanded: $macTemporaryCredentials,
                                    symbol: "key.viewfinder",
                                    accessibilityID: "destination.temporaryCredentials",
                                    accessibilityHintText: macTemporaryCredentials ? L10n.tr("收起临时凭据字段") : L10n.tr("显示临时凭据字段"),
                                    isStandalone: true
                                )
                                if macTemporaryCredentials {
                                    iosSecretFieldRow(token, context: context)
                                }
                            }
                        }
                    }
                }
            } else {
                IOSFormCard(radius: IOSFormStyle.cardRadius) {
                    pluginUnavailable
                        .padding(16)
                }
            }

            if context.plugin != nil || context.service != nil {
                IOSFormSection(L10n.tr("文件保存与链接")) {
                    if let plugin = context.plugin {
                        FileSaveOptionsEditor(
                            options: $fileSaveOptions,
                            capability: plugin.manifest.effectiveFileSaveCapability,
                            showsSectionHeader: false
                        )
                        .id("destination.row.fileSave")
                    }
                    if context.service != nil {
                        IOSFormTextField(
                            L10n.tr("链接后缀"),
                            text: $urlSuffix,
                            symbol: "link.badge.plus",
                            example: "?x-oss-process=image/format,webp",
                            help: L10n.tr("可选。自动附加在生成链接末尾，用于 CDN 样式处理（如 ?x-oss-process=... 或 !style）。"),
                            accessibilityIdentifier: "destination.urlSuffix"
                        )
                        .padding(.top, context.plugin != nil ? 4 : 0)
                    }
                }
            }

            ImageProcessingOptionsSection(
                isExpanded: $advanced,
                resize: $resize,
                maximumDimension: $maximumDimension,
                compress: $compress,
                quality: $quality,
                convert: $convert,
                stripLocation: $stripLocation,
                outputFormat: $outputFormat
            )

            if context.plugin != nil {
                iosTestUploadSection(context)
            }
            if let existing, let accountGeneration {
                destinationActions(existing, generation: accountGeneration)
            }
        }
    }

    private func destinationActions(_ destination: Destination, generation: UUID) -> some View {
        IOSFormSection {
            let isDefault = destination.id == model.preferences.defaultDestinationID
            Button(isDefault ? L10n.tr("默认") : L10n.tr("设为默认"), systemImage: "checkmark.circle") {
                Task {
                    await model.updatePreferences(changes: [.defaultDestinationID(destination.id)], expectedGeneration: generation)
                    if let message = model.error { error = message; model.error = nil }
                }
            }
            .disabled(isDefault || saving)
            .accessibilityIdentifier("destination.setDefault")
            Button(L10n.tr("删除上传目标"), systemImage: "trash", role: .destructive) {
                confirmingDeletion = true
            }
            .disabled(saving)
            .accessibilityIdentifier("destination.delete")
            .confirmationDialog(L10n.tr("删除上传目标？"), isPresented: $confirmingDeletion) {
                Button(L10n.tr("删除“\(destination.name)”"), role: .destructive) {
                    Task {
                        cancelTestUpload(clearState: true)
                        await model.deleteDestination(destination.id, expectedGeneration: generation)
                        if !model.destinations.contains(where: { $0.id == destination.id }) { finishCancelling() }
                        else if let message = model.error { error = message; model.error = nil }
                    }
                }
            } message: { Text(L10n.tr("已有历史和已上传的文件会保留。此目标的删除会同步到其他设备。")) }
        }
        .buttonStyle(.bordered)
        .controlSize(.large)
    }

    private func iosServiceIdentityCard(_ service: StorageService) -> some View {
        IOSFormCard(radius: IOSFormStyle.cardRadius) {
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
            .padding(.horizontal, IOSFormStyle.rowHorizontalPadding)
            .padding(.vertical, 12)
        }
    }

    @ViewBuilder private func iosConnectionSectionBody(_ context: ResolvedContext) -> some View {
        ForEach(iosConnectionBlocks(for: context)) { block in
            switch block {
            case .standalone(_, let entry):
                switch entry {
                case let .composerPart(part, validationID, accessibilityID):
                    iosComposerPartBlock(part, validationID: validationID, accessibilityID: accessibilityID)
                case .splitBucket:
                    iosSplitBucketConnection(context)
                case let .customEndpoint(composer):
                    composerCustomEndpointSection(composer: composer, context: context)
                case let .field(field):
                    iosStandaloneConnectionField(field, context: context)
                }
            case .cardGroup(_, let fields):
                iosGroupedFieldsCard(fields, context: context)
            }
        }
    }

    @ViewBuilder private func iosComposerPartBlock(
        _ part: PluginEndpointComposer.Part,
        validationID: String,
        accessibilityID: String
    ) -> some View {
        let placeholder = part.placeholder ?? L10n.tr("输入 \(part.label)")
        if let options = part.options, !options.isEmpty {
            editableOptionRows(
                fieldID: part.id,
                validationID: validationID,
                accessibilityID: accessibilityID,
                label: part.label,
                options: options,
                placeholder: placeholder,
                help: (part.help?.isEmpty == false) ? part.help : nil,
                text: composerPartBinding(part.id)
            )
            .id("destination.row.\(validationID)")
        } else {
            let isURL = part.pattern == .url
            let help = (part.help?.isEmpty == false) ? part.help : nil
            IOSFormTextField(
                part.label,
                text: composerPartBinding(part.id),
                symbol: iosFieldSymbol(id: part.id, isSecret: false, isURL: isURL, isIdentifier: false),
                example: part.placeholder,
                keyboardType: isURL ? .URL : .default,
                textContentType: isURL ? .URL : nil,
                errorMessage: validationMessage(for: validationID),
                errorIdentifier: "destination.validation.\(validationID)",
                help: help,
                helpIdentifier: "destination.help.\(validationID)",
                helpAccessibilityLabel: help.map { L10n.tr("\(part.label)：\($0)") },
                accessibilityIdentifier: accessibilityID
            )
            .id("destination.row.\(validationID)")
        }
    }

    @ViewBuilder private func iosSplitBucketConnection(_ context: ResolvedContext) -> some View {
        let isR2 = context.service?.id == "r2"
        let endpointTitle = isR2 ? L10n.tr("账户 API 地址") : L10n.tr("服务地址")
        let endpointPlaceholder = isR2
            ? "https://account-id.r2.cloudflarestorage.com"
            : "https://minio.example.com"
        let help = bucketEndpointHelp(for: context.service)
        IOSFormTextField(
            endpointTitle,
            text: Binding(get: { apiAddress }, set: { apiAddress = $0; endpointEdited = true }),
            symbol: "server.rack",
            example: endpointPlaceholder,
            keyboardType: .URL,
            textContentType: .URL,
            errorMessage: validationMessage(for: "endpoint"),
            errorIdentifier: "destination.validation.endpoint",
            help: help,
            helpIdentifier: "destination.help.endpoint",
            helpAccessibilityLabel: L10n.tr("\(endpointTitle)：\(help)"),
            accessibilityIdentifier: "destination.field.endpoint"
        )
        .id("destination.row.endpoint")

        IOSFormTextField(
            L10n.tr("存储桶名称"),
            text: Binding(get: { bucketName }, set: { bucketName = $0; endpointEdited = true }),
            symbol: "cylinder",
            example: "my-bucket",
            errorMessage: validationMessage(for: "storageBucket"),
            errorIdentifier: "destination.validation.storageBucket",
            accessibilityIdentifier: "destination.field.storageBucket"
        )
        .id("destination.row.storageBucket")
    }

    @ViewBuilder private func iosStandaloneConnectionField(_ field: PluginField, context: ResolvedContext) -> some View {
        let label = fieldLabel(field, in: context.localizedFieldsByID)
        let explicitPlaceholder = DestinationFieldPolicy.fieldPlaceholder(for: field, service: context.service)
        let placeholder = fieldPlaceholder(field, label: label, service: context.service)
        let help = fieldHelp(field, in: context)
        if field.type == .text, let options = field.options, !options.isEmpty, field.multiline != true {
            editableOptionRows(
                fieldID: field.id,
                validationID: field.id,
                accessibilityID: "destination.field.\(field.id)",
                label: label,
                options: options,
                placeholder: placeholder,
                help: help,
                text: fieldBinding(field.id, in: context)
            )
            .id("destination.row.\(field.id)")
        } else {
            let isURLField = field.id == "endpoint" || field.id == "publicBaseURL" || field.id == "customBaseURL"
            IOSFormTextField(
                label,
                text: fieldBinding(field.id, in: context),
                symbol: iosFieldSymbol(id: field.id, isSecret: false, isURL: isURLField, isIdentifier: false),
                example: explicitPlaceholder,
                keyboardType: isURLField ? .URL : .default,
                textContentType: isURLField ? .URL : nil,
                errorMessage: validationMessage(for: field.id),
                errorIdentifier: "destination.validation.\(field.id)",
                help: help,
                helpIdentifier: "destination.help.\(field.id)",
                helpAccessibilityLabel: help.map { L10n.tr("\(label)：\($0)") },
                accessibilityIdentifier: "destination.field.\(field.id)"
            )
            .id("destination.row.\(field.id)")
        }
    }

    @ViewBuilder private func iosGroupedFieldsCard(_ fields: [PluginField], context: ResolvedContext) -> some View {
        VStack(alignment: .leading, spacing: IOSFormStyle.surfaceToNoteSpacing) {
            IOSFormCard(radius: fields.count > 1 ? IOSFormStyle.cardRadius : IOSFormStyle.fieldRadius) {
                ForEach(Array(fields.enumerated()), id: \.element.id) { index, field in
                    if index > 0 { IOSFormDivider() }
                    iosCardEmbeddedField(field, context: context)
                        .id("destination.row.\(field.id)")
                }
            }
            ForEach(fields) { field in
                if let error = validationMessage(for: field.id) {
                    Label(error, systemImage: "exclamationmark.circle.fill")
                        .font(.footnote)
                        .foregroundStyle(.red)
                        .fixedSize(horizontal: false, vertical: true)
                        .padding(.horizontal, 6)
                        .accessibilityElement(children: .ignore)
                        .accessibilityLabel(error)
                        .accessibilityIdentifier("destination.validation.\(field.id)")
                }
                if let help = fieldHelp(field, in: context), !help.isEmpty {
                    let label = fieldLabel(field, in: context.localizedFieldsByID)
                    Text(help)
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                        .padding(.horizontal, 6)
                        .accessibilityLabel(L10n.tr("\(label)：\(help)"))
                        .accessibilityIdentifier("destination.help.\(field.id)")
                }
            }
        }
    }

    @ViewBuilder private func iosCardEmbeddedField(_ field: PluginField, context: ResolvedContext) -> some View {
        let label = fieldLabel(field, in: context.localizedFieldsByID)
        if field.multiline == true {
            iosMultilineRow(field, label: label, context: context)
        } else {
            switch field.type {
            case .choice:
                let options = field.options ?? []
                let currentValue = (values[field.id]?.isEmpty == false)
                    ? values[field.id]!
                    : (field.defaultValue ?? options.first?.value ?? "")
                let currentLabel = options.first(where: { $0.value == currentValue })?.label ?? currentValue
                let displayValue = Self.splitOptionDisplay(currentLabel).title
                IOSFormMenuPickerRow(
                    title: label,
                    value: displayValue,
                    symbol: field.id == "acl" ? "lock.shield" : nil,
                    accessibilityID: "destination.field.\(field.id)"
                ) {
                    Picker(label, selection: choiceBinding(for: field)) {
                        ForEach(options, id: \.value) { option in
                            let display = Self.splitOptionDisplay(option.label)
                            if let detail = display.detail {
                                Button {} label: {
                                    Text(display.title)
                                    Text(detail)
                                }
                                .tag(option.value)
                            } else {
                                Text(display.title).tag(option.value)
                            }
                        }
                    }
                }
            case .toggle:
                IOSFormToggleRow(
                    title: label,
                    isOn: Binding(get: { values[field.id] == "true" }, set: { values[field.id] = String($0) }),
                    accessibilityID: "destination.field.\(field.id)"
                )
            case .text, .secret:
                EmptyView()
            }
        }
    }

    @ViewBuilder private func iosSecretFieldRow(_ field: PluginField, context: ResolvedContext) -> some View {
        let label = fieldLabel(field, in: context.localizedFieldsByID)
        let help = fieldHelp(field, in: context)
        if field.multiline == true || (values[field.id] ?? "").contains(where: \.isNewline) {
            VStack(alignment: .leading, spacing: IOSFormStyle.surfaceToNoteSpacing) {
                IOSFormCard(radius: IOSFormStyle.fieldRadius) {
                    iosMultilineRow(field, label: label, context: context)
                }
                if let error = validationMessage(for: field.id) {
                    Label(error, systemImage: "exclamationmark.circle.fill")
                        .font(.footnote)
                        .foregroundStyle(.red)
                        .fixedSize(horizontal: false, vertical: true)
                        .padding(.horizontal, 6)
                        .accessibilityElement(children: .ignore)
                        .accessibilityLabel(error)
                        .accessibilityIdentifier("destination.validation.\(field.id)")
                }
                if let help, !help.isEmpty {
                    Text(help)
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                        .padding(.horizontal, 6)
                        .accessibilityLabel(L10n.tr("\(label)：\(help)"))
                        .accessibilityIdentifier("destination.help.\(field.id)")
                }
            }
            .id("destination.row.\(field.id)")
        } else {
            let revealed = isCredentialRevealed(field)
            let revealLabel = revealed ? L10n.tr("隐藏“\(label)”") : L10n.tr("显示“\(label)”")
            let isFocused = focusedSecretFieldID == field.id
            let isIdentifier = isCredentialIdentifier(field)
            let currentText = values[field.id] ?? ""
            let explicitPlaceholder = DestinationFieldPolicy.fieldPlaceholder(for: field, service: context.service)
            let fieldIdentifier = "destination.field.\(field.id)"
            let credentialPlaceholder = isFocused
                ? (explicitPlaceholder?.isEmpty == false ? (explicitPlaceholder ?? "") : "")
                : label
            IOSFormLabeledField(
                title: label,
                symbol: iosFieldSymbol(id: field.id, isSecret: true, isURL: false, isIdentifier: isIdentifier),
                isEmpty: currentText.isEmpty,
                isFocused: isFocused,
                errorMessage: validationMessage(for: field.id),
                errorIdentifier: "destination.validation.\(field.id)",
                help: help,
                helpIdentifier: "destination.help.\(field.id)",
                helpAccessibilityLabel: help.map { L10n.tr("\(label)：\($0)") },
                onActivate: {
                    focusedSecretFieldID = field.id
                    credentialInputs.focus(identifier: fieldIdentifier)
                }
            ) {
                CredentialTextField(
                    text: value(field.id),
                    isRevealed: revealed,
                    isIdentifier: isIdentifier,
                    label: label,
                    placeholder: credentialPlaceholder,
                    identifier: fieldIdentifier,
                    session: credentialInputs,
                    onFocusChange: { didFocus in
                        if didFocus {
                            focusedSecretFieldID = field.id
                        } else if focusedSecretFieldID == field.id {
                            focusedSecretFieldID = nil
                        }
                    }
                )
            } trailing: {
                if canRevealCredential(field) {
                    Button {
                        credentialVisibility[field.id] = !revealed
                    } label: {
                        Image(systemName: revealed ? "eye.slash" : "eye")
                            .font(.system(size: 16, weight: .regular))
                            .foregroundStyle(.secondary)
                            .frame(width: 34, height: 34)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(revealLabel)
                    .accessibilityValue(revealed ? L10n.tr("已显示") : L10n.tr("已隐藏"))
                    .accessibilityIdentifier("destination.reveal.\(field.id)")
                }
            }
            .id("destination.row.\(field.id)")
        }
    }

    private func iosMultilineRow(_ field: PluginField, label: String, context: ResolvedContext) -> some View {
        let text = values[field.id] ?? ""
        let summary = text.isEmpty
            ? fieldPlaceholder(field, label: label, service: context.service)
            : L10n.tr("已设置 · \(max(1, text.split(whereSeparator: \.isNewline).count)) 行")
        return HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 3) {
                Text(label)
                    .font(.body)
                    .foregroundStyle(.primary)
                    .fixedSize(horizontal: false, vertical: true)
                Text(summary)
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .truncationMode(.tail)
                    .accessibilityIdentifier("destination.field.\(field.id)")
            }
            Spacer(minLength: 8)
            Button { multilineField = field } label: {
                Text(L10n.tr("编辑…"))
                    .font(.subheadline.weight(.medium))
                    .foregroundStyle(UPicTheme.brandAzure)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 6)
                    .background(UPicTheme.brandAzure.opacity(0.12), in: Capsule())
            }
            .buttonStyle(UPicTactileButtonStyle(.compactPill, shape: .capsule, haptic: .selection))
            .fixedSize()
            .accessibilityLabel(L10n.tr("编辑\(label)"))
            .accessibilityIdentifier("destination.multiline.\(field.id)")
        }
        .padding(.horizontal, IOSFormStyle.rowHorizontalPadding)
        .padding(.vertical, IOSFormStyle.rowVerticalPadding)
        .frame(maxWidth: .infinity, minHeight: IOSFormStyle.rowMinHeight, alignment: .leading)
    }

    private func iosTestUploadSection(_ context: ResolvedContext) -> some View {
        let showsStatusDetails: Bool = switch testState {
        case .succeeded, .failed: true
        case .idle, .running: false
        }
        return VStack(alignment: .leading, spacing: IOSFormStyle.surfaceToNoteSpacing) {
            IOSFormCard(radius: showsStatusDetails ? IOSFormStyle.cardRadius : IOSFormStyle.fieldRadius) {
                if testState.isRunning {
                    HStack(spacing: 12) {
                        ProgressView()
                            .tint(UPicTheme.brandAzure)
                        Text(L10n.tr("正在测试上传…"))
                            .font(.body)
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
                    .padding(.horizontal, IOSFormStyle.rowHorizontalPadding)
                    .padding(.vertical, IOSFormStyle.rowVerticalPadding)
                    .frame(maxWidth: .infinity, minHeight: IOSFormStyle.rowMinHeight, alignment: .leading)
                    .accessibilityIdentifier("destination.testUpload.status")
                } else {
                    Button {
                        #if os(iOS)
                        focusedSecretFieldID = nil
                        IOSFormStyle.dismissKeyboard()
                        #endif
                        startTestUpload()
                    } label: {
                        HStack(spacing: IOSFormStyle.iconTextSpacing) {
                            IOSFormRowIcon(symbol: "paperplane", color: UPicTheme.brandAzure)
                            Text(L10n.tr("测试上传"))
                                .font(.body.weight(.medium))
                                .foregroundStyle(UPicTheme.brandAzure)
                                .fixedSize(horizontal: false, vertical: true)
                            Spacer(minLength: 0)
                        }
                        .padding(.horizontal, IOSFormStyle.rowHorizontalPadding)
                        .padding(.vertical, IOSFormStyle.rowVerticalPadding)
                        .frame(maxWidth: .infinity, minHeight: IOSFormStyle.rowMinHeight, alignment: .leading)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(UPicTactileButtonStyle(.surfaceBar, cornerRadius: showsStatusDetails ? IOSFormStyle.cardRadius : IOSFormStyle.fieldRadius, haptic: .lightImpact))
                    .disabled(saving || context.plugin == nil || !loaded)
                    .accessibilityIdentifier("destination.testUpload")
                }

                switch testState {
                case .succeeded(let outcome):
                    IOSFormDivider()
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
                    .padding(.horizontal, IOSFormStyle.rowHorizontalPadding)
                    .padding(.vertical, 12)
                    .accessibilityIdentifier("destination.testUpload.status")
                case .failed(let message):
                    IOSFormDivider()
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
                    .padding(.horizontal, IOSFormStyle.rowHorizontalPadding)
                    .padding(.vertical, 12)
                    .accessibilityIdentifier("destination.testUpload.status")
                case .idle, .running:
                    EmptyView()
                }
            }
            Text(L10n.tr("上传一张 1×1 测试图片验证当前配置，不会写入上传历史。"))
                .font(.footnote)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.horizontal, 6)
        }
        .id("destination.row.testUpload")
    }

    private func validationMessage(for id: String) -> String? {
        guard let validationIssue, validationIssue.fieldID == id else { return nil }
        return validationIssue.message
    }

    private func iosFieldSymbol(id: String, isSecret: Bool, isURL: Bool, isIdentifier: Bool) -> String {
        switch id {
        case "bucket", "storageBucket": return "cylinder"
        case "region": return "globe"
        case "endpoint", "apiAddress", "baseURL": return "server.rack"
        case "publicBaseURL", "customBaseURL", "domain": return "link"
        case "sessionToken": return "key.viewfinder"
        case "owner", "username": return "person"
        case "repo": return "book.closed"
        case "branch": return "arrow.triangle.branch"
        case "commitMessage": return "text.bubble"
        case "fileField": return "doc.text"
        case "responseURLTemplate": return "curlybraces"
        case "strategyId": return "slider.horizontal.3"
        case "album": return "photo.on.rectangle"
        default:
            if isSecret { return isIdentifier ? "key" : "lock" }
            if isURL { return "link" }
            return "pencil.line"
        }
    }
    #endif

    private func customEndpointInsertIndex(for context: ResolvedContext) -> Int? {
        guard let composer = context.composer, composer.mode == .template else { return nil }
        return context.connectionFields.lastIndex { field in
            field.id == composer.targetField || context.composerPlaceholderIDs.contains(field.id)
        }
    }

    #if os(macOS)
    @ViewBuilder private func connectionFieldsView(_ context: ResolvedContext) -> some View {
        let customInsertIndex = customEndpointInsertIndex(for: context)
        ForEach(Array(context.connectionFields.enumerated()), id: \.element.id) { index, field in
            if let composer = context.composer, field.id == composer.targetField {
                if useEndpointComposer {
                    composerPartsView(composer, context: context)
                } else if composer.mode == .appendPath {
                    configurationField(field, context: context)
                }
            } else if field.id == "endpoint" && splitEndpoint {
                bucketConnection(context)
            } else {
                configurationField(field, context: context)
            }
            if let composer = context.composer, composer.mode == .template, index == customInsertIndex {
                composerCustomEndpointSection(composer: composer, context: context)
            }
        }
        if let composer = context.composer, composer.mode == .template, customInsertIndex == nil {
            composerCustomEndpointSection(composer: composer, context: context)
        }
    }

    @ViewBuilder private func composerPartsView(_ composer: PluginEndpointComposer, context: ResolvedContext) -> some View {
        let parts = composer.parts ?? []
        ForEach(parts) { part in
            let isAppendBase = composer.mode == .appendPath && part.id == parts.first?.id
            let validationID = isAppendBase ? composer.targetField : part.id
            let accessibilityID = isAppendBase ? "destination.field.\(composer.targetField)" : "destination.field.\(part.id)"
            if let options = part.options, !options.isEmpty {
                editableOptionRows(
                    fieldID: part.id,
                    validationID: validationID,
                    accessibilityID: accessibilityID,
                    label: part.label,
                    options: options,
                    placeholder: part.placeholder ?? L10n.tr("输入 \(part.label)"),
                    help: (part.help?.isEmpty == false) ? part.help : nil,
                    text: composerPartBinding(part.id)
                )
            } else {
                validatedField(validationID) {
                    composerTextPartControl(part, accessibilityID: accessibilityID)
                }
            }
        }
    }

    @ViewBuilder private func composerTextPartControl(
        _ part: PluginEndpointComposer.Part,
        accessibilityID: String
    ) -> some View {
        let binding = composerPartBinding(part.id)
        let placeholder = part.placeholder ?? L10n.tr("输入 \(part.label)")
        let inlineHelp = (part.help?.isEmpty == false) ? part.help : nil
        let isURL = part.pattern == .url
        ConfigurationFieldRow(part.label, help: inlineHelp, longValue: isURL) {
            TextField(part.label, text: binding, prompt: Text(verbatim: placeholder))
                .autocorrectionDisabled()
                .accessibilityLabel(part.label)
                .accessibilityIdentifier(accessibilityID)
        }
    }
    #endif

    @ViewBuilder private func composerCustomEndpointSection(
        composer: PluginEndpointComposer,
        context: ResolvedContext
    ) -> some View {
        let previewURL = PluginEndpointComposerEngine.previewURL(
            composer: composer,
            partValues: composerPartValues,
            fieldValues: values
        )
        let customBinding = Binding<Bool>(
            get: { !useEndpointComposer },
            set: { enableCustom in
                withAnimation(.snappy(duration: 0.22)) {
                    if enableCustom {
                        switchToManualEndpoint(composer: composer, previewURL: previewURL)
                    } else {
                        switchToComposerEndpoint(composer: composer)
                    }
                }
            }
        )
        #if os(macOS)
        ConfigurationFieldRow("", showsControlLabel: true) {
            VStack(alignment: .leading, spacing: 4) {
                Toggle(L10n.tr("自定义上传地址"), isOn: customBinding)
                    .accessibilityIdentifier("destination.endpoint.customize")
                if useEndpointComposer, let previewURL {
                    let displayURL = Self.wrappablePreviewURL(previewURL)
                    Text(L10n.tr("上传至 \(displayURL)"))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(2)
                        .truncationMode(.middle)
                        .fixedSize(horizontal: false, vertical: true)
                        .contextMenu {
                            Button { _ = model.copy(previewURL) } label: {
                                Label(L10n.tr("复制地址"), systemImage: "doc.on.doc")
                            }
                        }
                        .accessibilityLabel(L10n.tr("上传至 \(previewURL)"))
                        .accessibilityIdentifier("destination.endpoint.preview")
                }
            }
        }
        if !useEndpointComposer,
           let targetField = context.localizedFieldsByID[composer.targetField] {
            configurationField(targetField, context: context)
        }
        #else
        VStack(alignment: .leading, spacing: IOSFormStyle.surfaceToNoteSpacing) {
            IOSFormToggleRow(
                title: L10n.tr("自定义上传地址"),
                isOn: customBinding,
                symbol: "server.rack",
                accessibilityID: "destination.endpoint.customize",
                isStandalone: true
            )
            if useEndpointComposer, let previewURL {
                let displayURL = Self.wrappablePreviewURL(previewURL)
                Text(L10n.tr("上传至 \(displayURL)"))
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .lineLimit(2)
                    .truncationMode(.middle)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.horizontal, 6)
                    .contextMenu {
                        Button { _ = model.copy(previewURL) } label: {
                            Label(L10n.tr("复制地址"), systemImage: "doc.on.doc")
                        }
                    }
                    .accessibilityLabel(L10n.tr("上传至 \(previewURL)"))
                    .accessibilityIdentifier("destination.endpoint.preview")
            }
            if !useEndpointComposer,
               let targetField = context.localizedFieldsByID[composer.targetField] {
                iosStandaloneConnectionField(targetField, context: context)
                    .padding(.top, 4)
            }
        }
        #endif
        if useEndpointComposer, let validationIssue, validationIssue.fieldID == composer.targetField {
            Label(validationIssue.message, systemImage: "exclamationmark.circle")
                .font(.footnote)
                .foregroundStyle(.red)
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityIdentifier("destination.validation.\(composer.targetField)")
                .id("destination.row.\(composer.targetField)")
        }
    }

    /// Formats a preview URL so CoreText keeps `scheme://` attached to the host
    /// and prefers wrapping after domain/path separators (`.` and `/`) without
    /// leaving `https://` stranded on line 1 or a short TLD (like `com`) orphaned on line 2.
    static func wrappablePreviewURL(_ url: String) -> String {
        let wordJoiner = "\u{2060}"
        let breakOpportunity = "\u{200B}"
        let schemeEnd: String.Index
        var result = ""
        if let range = url.range(of: "://") {
            result.append(contentsOf: url[..<range.lowerBound])
            result.append(":/\(wordJoiner)/\(wordJoiner)")
            schemeEnd = range.upperBound
        } else {
            schemeEnd = url.startIndex
        }
        let remainder = url[schemeEnd...]
        let hostEnd = remainder.firstIndex(where: { $0 == "/" || $0 == ":" || $0 == "?" || $0 == "#" }) ?? remainder.endIndex
        for index in remainder.indices {
            let char = remainder[index]
            result.append(char)
            let nextIndex = remainder.index(after: index)
            guard nextIndex < remainder.endIndex else { continue }
            if char == "/" {
                result.append(breakOpportunity)
            } else if char == "." {
                if index < hostEnd {
                    if remainder.distance(from: nextIndex, to: hostEnd) > 6 {
                        result.append(breakOpportunity)
                    }
                } else {
                    result.append(breakOpportunity)
                }
            }
        }
        return result
    }

    private func switchToManualEndpoint(composer: PluginEndpointComposer, previewURL: String?) {
        if let previewURL, !previewURL.isEmpty {
            values[composer.targetField] = previewURL
        }
        useEndpointComposer = false
        endpointEdited = true
    }

    private func switchToComposerEndpoint(composer: PluginEndpointComposer) {
        if let decomposed = PluginEndpointComposerEngine.decompose(
            endpoint: values[composer.targetField] ?? "",
            composer: composer,
            existingFieldValues: values
        ) {
            for (k, v) in decomposed.partValues { composerPartValues[k] = v }
            for (k, v) in decomposed.fieldValues where (values[k] ?? "").isEmpty { values[k] = v }
        } else {
            for part in composer.parts ?? [] where (composerPartValues[part.id] ?? "").isEmpty {
                if let def = part.defaultValue { composerPartValues[part.id] = def }
            }
        }
        useEndpointComposer = true
        endpointEdited = true
    }

    private static func splitOptionDisplay(_ label: String) -> (title: String, detail: String?) {
        let parts = label.split(separator: "·", maxSplits: 1, omittingEmptySubsequences: false)
        if parts.count == 2 {
            let primary = parts[0].trimmingCharacters(in: .whitespacesAndNewlines)
            let secondary = parts[1].trimmingCharacters(in: .whitespacesAndNewlines)
            if !primary.isEmpty && !secondary.isEmpty {
                return (primary, secondary)
            }
        }
        return (label, nil)
    }

    @ViewBuilder private func editableOptionRows(
        fieldID: String,
        validationID: String,
        accessibilityID: String,
        label: String,
        options: [PluginField.Option],
        placeholder: String,
        help: String?,
        text: Binding<String>
    ) -> some View {
        let current = text.wrappedValue
        let matchedOption = options.first { $0.value == current }
        let isKnown = matchedOption != nil
        let isCustom = customOptionFieldIDs.contains(fieldID) || (!current.isEmpty && !isKnown)
        let customLabel = fieldID == "region" ? L10n.tr("区域代码") : L10n.tr("自定义值")
        let selectionBinding = Binding<String>(
            get: {
                if isCustom { return Self.customOptionTag }
                return current
            },
            set: { picked in
                if picked == Self.customOptionTag {
                    customOptionFieldIDs.insert(fieldID)
                } else {
                    customOptionFieldIDs.remove(fieldID)
                    text.wrappedValue = picked
                }
            }
        )
        #if os(macOS)
        validatedField(validationID) {
            VStack(alignment: .leading, spacing: 8) {
                ConfigurationFieldRow(label, help: help) {
                    Picker(label, selection: selectionBinding) {
                        if current.isEmpty && !isKnown { Text(L10n.tr("请选择")).tag("") }
                        ForEach(options, id: \.value) { Text($0.label).tag($0.value) }
                        Divider()
                        Text(L10n.tr("自定义")).tag(Self.customOptionTag)
                    }
                    .accessibilityIdentifier(accessibilityID)
                }
                if isCustom {
                    ConfigurationFieldRow(customLabel, help: nil) {
                        TextField(customLabel, text: text, prompt: Text(verbatim: placeholder))
                            .autocorrectionDisabled()
                            .accessibilityLabel(customLabel)
                            .accessibilityIdentifier("\(accessibilityID).custom")
                    }
                }
            }
        }
        #else
        let selectedDisplayTitle: String = {
            if isCustom { return L10n.tr("自定义") }
            if let matchedOption {
                return Self.splitOptionDisplay(matchedOption.label).title
            }
            return L10n.tr("请选择")
        }()
        VStack(alignment: .leading, spacing: IOSFormStyle.surfaceToNoteSpacing) {
            IOSFormMenuPickerRow(
                title: label,
                value: selectedDisplayTitle,
                symbol: fieldID == "region" ? "globe" : nil,
                accessibilityID: accessibilityID,
                isStandalone: true
            ) {
                Picker(label, selection: selectionBinding) {
                    if current.isEmpty && !isKnown { Text(L10n.tr("请选择")).tag("") }
                    ForEach(options, id: \.value) { option in
                        let display = Self.splitOptionDisplay(option.label)
                        Button {} label: {
                            Text(display.title)
                            if let detail = display.detail {
                                Text(detail)
                            }
                        }
                        .tag(option.value)
                    }
                    Divider()
                    Text(L10n.tr("自定义")).tag(Self.customOptionTag)
                }
            }
            if let help, !help.isEmpty {
                Text(help)
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.horizontal, 6)
                    .accessibilityIdentifier("destination.help.\(fieldID)")
            }
            if isCustom {
                IOSFormTextField(
                    customLabel,
                    text: text,
                    symbol: fieldID == "region" ? "globe" : "pencil.line",
                    example: placeholder,
                    errorMessage: validationMessage(for: validationID),
                    errorIdentifier: "destination.validation.\(validationID)",
                    accessibilityIdentifier: "\(accessibilityID).custom"
                )
                .padding(.top, 4)
            } else if let error = validationMessage(for: validationID) {
                Label(error, systemImage: "exclamationmark.circle.fill")
                    .font(.footnote)
                    .foregroundStyle(.red)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.horizontal, 6)
                    .accessibilityElement(children: .ignore)
                    .accessibilityLabel(error)
                    .accessibilityIdentifier("destination.validation.\(validationID)")
            }
        }
        #endif
    }

    private func composerPartBinding(_ partID: String) -> Binding<String> {
        Binding(
            get: { composerPartValues[partID] ?? "" },
            set: { composerPartValues[partID] = $0; endpointEdited = true }
        )
    }

    private func fieldBinding(_ key: String, in context: ResolvedContext) -> Binding<String> {
        Binding(
            get: { values[key] ?? "" },
            set: { newValue in
                values[key] = newValue
                if context.composerPlaceholderIDs.contains(key) {
                    endpointEdited = true
                }
            }
        )
    }

    #if os(macOS)
    private func bucketConnection(_ context: ResolvedContext) -> some View {
        let isR2 = context.service?.id == "r2"
        return Group {
            validatedField("endpoint") {
                ConfigurationFieldRow(isR2 ? L10n.tr("账户 API 地址") : L10n.tr("服务地址"),
                                      help: inlineBucketHelp(for: context.service), longValue: true) {
                    let endpointPlaceholder = isR2
                        ? "https://account-id.r2.cloudflarestorage.com"
                        : "https://minio.example.com"
                    TextField(
                        L10n.tr("服务地址"),
                        text: Binding(get: { apiAddress }, set: { apiAddress = $0; endpointEdited = true }),
                        prompt: Text(verbatim: endpointPlaceholder)
                    )
                        .textContentType(.URL).autocorrectionDisabled()
                        .accessibilityIdentifier("destination.field.endpoint")
                }
            }
            validatedField("storageBucket") {
                ConfigurationFieldRow(L10n.tr("存储桶名称")) {
                    TextField(L10n.tr("存储桶名称"), text: Binding(get: { bucketName }, set: { bucketName = $0; endpointEdited = true }), prompt: Text(verbatim: "my-bucket"))
                        .autocorrectionDisabled()
                        .accessibilityLabel(L10n.tr("存储桶名称"))
                        .accessibilityIdentifier("destination.field.storageBucket")
                }
            }
        }
    }

    @ViewBuilder private func configurationField(_ field: PluginField, context: ResolvedContext) -> some View {
        if field.type == .text, let options = field.options, !options.isEmpty, field.multiline != true {
            let label = fieldLabel(field, in: context.localizedFieldsByID)
            editableOptionRows(
                fieldID: field.id,
                validationID: field.id,
                accessibilityID: "destination.field.\(field.id)",
                label: label,
                options: options,
                placeholder: fieldPlaceholder(field, label: label, service: context.service),
                help: fieldHelp(field, in: context),
                text: fieldBinding(field.id, in: context)
            )
        } else {
            validatedField(field.id) { configurationFieldContent(field, context: context) }
        }
    }

    private func validatedField<Content: View>(_ id: String, @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            content()
            if let validationIssue, validationIssue.fieldID == id {
                Label(validationIssue.message, systemImage: "exclamationmark.circle")
                    .font(.footnote).foregroundStyle(.red)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.leading, 128)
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
                ConfigurationFieldRow(label, accessory: AnyView(
                    Button {
                        credentialVisibility[field.id] = !revealed
                    } label: { Image(systemName: revealed ? "eye.slash" : "eye") }
                        .buttonStyle(MacIconButtonStyle(shape: .circle, minSize: 24))
                        .help(revealLabel)
                        .accessibilityLabel(revealLabel)
                        .accessibilityValue(revealed ? L10n.tr("已显示") : L10n.tr("已隐藏"))
                        .accessibilityIdentifier("destination.reveal.\(field.id)")
                )) {
                    MacCredentialTextField(text: value(field.id), isRevealed: revealed,
                                           label: label, placeholder: fieldPlaceholder(field, label: label, service: context.service),
                                           identifier: "destination.field.\(field.id)")
                }
                if let help, !help.isEmpty {
                    Text(help)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                        .padding(.leading, 128)
                        .accessibilityIdentifier("destination.help.\(field.id)")
                }
            case .text:
                let textBinding = fieldBinding(field.id, in: context)
                ConfigurationFieldRow(label, help: inlineHelp,
                                      longValue: field.id == "endpoint" || field.id == "publicBaseURL") {
                    TextField(label, text: textBinding, prompt: Text(verbatim: fieldPlaceholder(field, label: label, service: context.service)))
                        .autocorrectionDisabled()
                        .accessibilityLabel(label)
                        .accessibilityIdentifier("destination.field.\(field.id)")
                }
            case .choice:
                ConfigurationFieldRow(label, help: help) {
                    Picker(label, selection: choiceBinding(for: field)) { ForEach(field.options ?? [], id: \.value) { Text($0.label).tag($0.value) } }
                        .accessibilityLabel(label)
                        .accessibilityIdentifier("destination.field.\(field.id)")
                }
            case .toggle:
                ConfigurationFieldRow("", help: help, showsControlLabel: true) {
                    Toggle(label, isOn: Binding(get: { values[field.id] == "true" }, set: { values[field.id] = String($0) }))
                        .accessibilityLabel(label)
                        .accessibilityIdentifier("destination.field.\(field.id)")
                }
            }
        }
    }

    private func multilineConfigurationField(_ field: PluginField, context: ResolvedContext) -> some View {
        let label = fieldLabel(field, in: context.localizedFieldsByID)
        return ConfigurationFieldRow(label, help: inlineFieldHelp(field, in: context), longValue: true) {
            HStack(spacing: 12) {
                let text = values[field.id] ?? ""
                Text(text.isEmpty ? fieldPlaceholder(field, label: label, service: context.service) : L10n.tr("已设置 · \(max(1, text.split(whereSeparator: \.isNewline).count)) 行"))
                    .foregroundStyle(.secondary)
                    .accessibilityIdentifier("destination.field.\(field.id)")
                Spacer(minLength: 8)
                Button { multilineField = field } label: {
                    Text(L10n.tr("编辑…"))
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
                .accessibilityLabel(L10n.tr("编辑\(label)"))
                .accessibilityIdentifier("destination.multiline.\(field.id)")
            }
        }
    }
    #endif

    private func fieldIsRequired(_ field: PluginField) -> Bool {
        DestinationFieldPolicy.isFieldRequired(field, pluginID: pluginID, configuration: values)
    }

    private func fieldPlaceholder(_ field: PluginField, label: String, service: StorageService?) -> String {
        if let explicit = DestinationFieldPolicy.fieldPlaceholder(for: field, service: service),
           !explicit.isEmpty {
            return explicit
        }
        return fieldIsRequired(field) ? L10n.tr("输入 \(label)") : L10n.tr("可选")
    }

    private func validationValue(_ id: String, in draft: EditorDraft) -> String {
        if id == "fileSave" {
            return "\(draft.fileSaveOptions.directoryMode)|\(draft.fileSaveOptions.nameMode)|\(draft.fileSaveOptions.directoryTemplate)|\(draft.fileSaveOptions.nameTemplate)"
        }
        if draft.useEndpointComposer, let partValue = draft.composerPartValues[id] {
            return partValue
        }
        if draft.useEndpointComposer, id == "endpoint",
           let firstPart = draft.composerPartValues["apiAddress"] ?? draft.composerPartValues["baseURL"] {
            return firstPart
        }
        if draft.splitEndpoint && id == "endpoint" { return draft.apiAddress }
        if draft.splitEndpoint && id == "storageBucket" { return draft.bucketName }
        return draft.values[id] ?? ""
    }

    private func fieldHelp(_ field: PluginField, in context: ResolvedContext) -> String? {
        let localizedField = context.localizedFieldsByID[field.id] ?? field
        return DestinationFieldPolicy.fieldHelp(for: localizedField, service: context.service, splitEndpoint: splitEndpoint)
    }

    #if os(macOS)
    private func inlineFieldHelp(_ field: PluginField, in context: ResolvedContext) -> String? {
        fieldHelp(field, in: context)
    }
    #endif

    private func bucketEndpointHelp(for service: StorageService?) -> String {
        let endpointField = PluginField(id: "endpoint", label: "", type: .text, required: true)
        return DestinationFieldPolicy.fieldHelp(for: endpointField, service: service, splitEndpoint: true)
            ?? L10n.tr("填写 MinIO 的 S3 API 地址（非管理控制台地址）。")
    }

    #if os(macOS)
    private func inlineBucketHelp(for service: StorageService?) -> String? {
        bucketEndpointHelp(for: service)
    }
    #endif

    private func fieldLabel(_ field: PluginField, in localizedFieldsByID: [String: PluginField]) -> String {
        localizedFieldsByID[field.id]?.label ?? field.label
    }

    private var isOfficialService: Bool { StorageService.presets.contains { $0.pluginID == pluginID } }

    private func isCredentialIdentifier(_ field: PluginField) -> Bool {
        if let role = field.credentialRole { return role == .identifier }
        // Packages predating credentialRole keep their existing behavior.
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

    private func choiceBinding(for field: PluginField) -> Binding<String> {
        let fallback = field.defaultValue ?? field.options?.first?.value ?? ""
        return Binding(
            get: {
                let stored = values[field.id]
                return (stored?.isEmpty == false) ? stored! : fallback
            },
            set: { values[field.id] = $0 }
        )
    }

    private func choose(_ service: StorageService) {
        cancelTestUpload(clearState: true)
        selectedService = service; pluginID = service.pluginID; name = ""; error = nil; validationIssue = nil; credentialVisibility = [:]
        customOptionFieldIDs = []
        let localizedManifest = plugin?.localizedManifest()
        let effectiveFields = localizedManifest.map {
            PluginEndpointComposerEngine.effectiveFields(for: $0, preset: service.preset)
        } ?? (plugin?.manifest.fields ?? [])
        values = Dictionary(uniqueKeysWithValues: effectiveFields.compactMap { field in field.defaultValue.map { (field.id, $0) } })
        if service.preset == nil && service.id == "r2" { values["region"] = "auto" }
        if let manifest = localizedManifest,
           let composer = PluginEndpointComposerEngine.effectiveComposer(for: manifest, preset: service.preset) {
            useEndpointComposer = true
            composerPartValues = Dictionary(uniqueKeysWithValues: (composer.parts ?? []).compactMap { part in
                part.defaultValue.map { (part.id, $0) }
            })
            splitEndpoint = false; apiAddress = ""; bucketName = ""
        } else {
            useEndpointComposer = false; composerPartValues = [:]
            splitEndpoint = ["r2", "minio"].contains(service.id); apiAddress = ""; bucketName = ""
        }
        endpointEdited = false
        resize = false; maximumDimension = 2048; compress = false; quality = 0.85
        convert = false; stripLocation = false; outputFormat = .original; urlSuffix = ""
        advanced = false; macTemporaryCredentials = false
        fileSaveOptions = .init()
        selectedServiceDraft = draft
    }

    private func load() {
        guard let existing else { return }
        name = existing.name; pluginID = existing.pluginID; values = existing.configuration
        customOptionFieldIDs = []
        let localizedManifest = plugin?.localizedManifest()
        let resolvedService = StorageService.identify(existing, localizedManifest: localizedManifest)
        if let manifest = localizedManifest,
           let composer = PluginEndpointComposerEngine.effectiveComposer(for: manifest, preset: resolvedService.preset) {
            splitEndpoint = false; apiAddress = ""; bucketName = ""
            if let decomposed = PluginEndpointComposerEngine.decompose(
                endpoint: values[composer.targetField] ?? "",
                composer: composer,
                existingFieldValues: values
            ) {
                composerPartValues = decomposed.partValues
                useEndpointComposer = true
            } else {
                // Imported 1.x configurations can carry bucket and region
                // values even when the original upload endpoint is unknown.
                composerPartValues = Dictionary(uniqueKeysWithValues: (composer.parts ?? []).compactMap { part in
                    let imported = values[part.id] ?? (part.pattern == .bucket ? values["bucket"] : nil)
                    return (imported ?? part.defaultValue).map { (part.id, $0) }
                })
                useEndpointComposer = false
            }
        } else {
            useEndpointComposer = false; composerPartValues = [:]
            if ["r2", "minio"].contains(resolvedService.id),
               var components = URLComponents(string: values["endpoint"] ?? ""),
               let url = components.url, url.pathComponents.filter({ $0 != "/" }).count == 1,
               components.query == nil, components.fragment == nil {
                bucketName = url.lastPathComponent; components.path = ""; apiAddress = components.string ?? ""
                splitEndpoint = true
            }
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
        let localizedManifest = plugin.localizedManifest()
        let effectivePreset = service.preset
            ?? localizedManifest.presets?.first(where: { $0.id == service.id })
        let localizedFields = PluginEndpointComposerEngine.effectiveFields(for: localizedManifest, preset: effectivePreset)
        let localizedFieldsByID = Dictionary(localizedFields.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        try Self.validateServiceOptions(pluginID: pluginID, values: submittedValues)
        let composer = PluginEndpointComposerEngine.effectiveComposer(for: localizedManifest, preset: effectivePreset)
        if let composer, useEndpointComposer && (existing == nil || endpointEdited) {
            do {
                let composed = try PluginEndpointComposerEngine.compose(
                    composer: composer,
                    partValues: composerPartValues,
                    fieldValues: submittedValues,
                    fieldLabels: localizedFieldsByID.mapValues(\.label)
                )
                submittedValues[composer.targetField] = composed
            } catch let issue as PluginEndpointComposerEngine.ValidationError {
                let mappedID = (composer.mode == .appendPath && issue.fieldID == composer.parts?.first?.id)
                    ? composer.targetField : issue.fieldID
                throw FieldValidation(fieldID: mappedID, message: issue.message)
            }
        } else if splitEndpoint && (existing == nil || endpointEdited) {
            let base = try Self.validateAddress(
                apiAddress.trimmingCharacters(in: .whitespacesAndNewlines),
                fieldID: "endpoint", label: service.id == "r2" ? L10n.tr("账户 API 地址") : L10n.tr("服务地址")
            )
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
        let activeSecretIDs = Set(
            DestinationFieldPolicy.visibleSecretFields(for: localizedFields, pluginID: pluginID, values: values).map(\.id)
        )
        for field in localizedFields {
            if field.type == .secret && !activeSecretIDs.contains(field.id) { continue }
            let raw = submittedValues[field.id] ?? field.defaultValue ?? ""
            let text = Self.normalizedValue(raw, for: field)
            if fieldIsRequired(field) && text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                throw FieldValidation(fieldID: field.id, message: L10n.tr("请填写\(fieldLabel(field, in: localizedFieldsByID))。"))
            }
            // Keep existing addresses byte-for-byte when unrelated fields are edited.
            // Third-party field semantics belong to their own plugin contract.
            let customHTTP = pluginID == "app.upic.custom-http" && field.id == "endpoint"
            let ossEndpoint = pluginID == "app.upic.oss" && field.id == "endpoint"
            if isOfficialService, !text.isEmpty,
               ["endpoint", "publicBaseURL", "customBaseURL"].contains(field.id),
               customHTTP || ossEndpoint || raw != existing?.configuration[field.id] {
                _ = try Self.validateAddress(text, fieldID: field.id, label: fieldLabel(field, in: localizedFieldsByID),
                                             allowQuery: customHTTP, ossEndpoint: ossEndpoint)
            }
            configuration[field.id] = field.type != .secret && existing?.configuration[field.id] == raw ? raw : text
            if field.type == .secret { submittedValues[field.id] = text }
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
            case .disabled, .notInstalled, .untrusted, .changedPackage, .requiresHostVersion, .unsupportedCapabilities:
                error = issue.localizedDescription
            default: error = L10n.tr("无法读取此存储服务的插件，请在插件设置中检查安装状态后重试。")
            }
        } catch {
            self.error = L10n.tr("暂时无法保存，请稍后重试。已填写的内容仍保留在此表单中。")
        }
    }

    static func normalizedValue(_ raw: String, for field: PluginField) -> String {
        if field.multiline == true { return raw }
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        // Older plugins may store PEM data without declaring the multiline hint.
        if field.type == .secret && trimmed.contains(where: \.isNewline) { return raw }
        return trimmed
    }

    static func validateServiceOptions(pluginID: String, values: [String: String]) throws {
        if pluginID == "app.upic.imgur", (values["authMode"] ?? "clientID") == "clientID", values["albumMode"] == "title" {
            throw FieldValidation(fieldID: "albumMode", message: L10n.tr("按名称查找或创建相册需要使用 Access Token 或 Refresh Token。"))
        }
        if pluginID == "app.upic.oss", let bucket = values["bucket"]?.trimmingCharacters(in: .whitespacesAndNewlines),
           !bucket.isEmpty, bucket.range(of: "^[a-z0-9][a-z0-9-]{1,61}[a-z0-9]$", options: .regularExpression) == nil {
            throw FieldValidation(fieldID: "bucket", message: L10n.tr("OSS 存储桶名称须为 3–63 个小写字母、数字或短横线，且不能以短横线开头或结尾。"))
        }
    }

    static func validateAddress(_ text: String, fieldID: String, label: String,
                                allowQuery: Bool = false, ossEndpoint: Bool = false) throws -> URL {
        guard !text.isEmpty else { throw FieldValidation(fieldID: fieldID, message: L10n.tr("请填写\(label)。")) }
        guard let url = URL(string: text), let scheme = url.scheme?.lowercased(), scheme == "https" || scheme == "http",
              url.host?.isEmpty == false,
              url.user == nil, url.password == nil, allowQuery || url.query == nil, url.fragment == nil,
              text.range(of: #"^https?://[^/?#]*:(?:[/?#]|$)"#, options: [.regularExpression, .caseInsensitive]) == nil else {
            let message = allowQuery ? L10n.tr("请填写完整的 HTTP 或 HTTPS 地址，不包含账号、密码或片段。")
                : L10n.tr("请填写完整的 HTTP 或 HTTPS 地址，不包含账号、密码、查询参数或片段。")
            throw FieldValidation(fieldID: fieldID, message: message)
        }
        do { try PluginNetworkPolicy.validateResultURL(text) }
        catch {
            throw FieldValidation(fieldID: fieldID, message: L10n.tr("地址无效。请检查端口是否为 1–65535，并使用存储服务提供的完整地址。"))
        }
        let path = URLComponents(url: url, resolvingAgainstBaseURL: false)?.percentEncodedPath ?? ""
        guard !text.contains("\\"), path.range(of: "%2f|%5c", options: [.regularExpression, .caseInsensitive]) == nil else {
            throw FieldValidation(fieldID: fieldID, message: L10n.tr("地址路径不能包含编码后的斜杠或反斜杠，请使用存储服务提供的原始地址。"))
        }
        if ossEndpoint && !path.isEmpty && path != "/" {
            throw FieldValidation(fieldID: fieldID, message: L10n.tr("OSS 上传地址不能包含路径。"))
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
    var onFocusChange: ((Bool) -> Void)? = nil

    func makeCoordinator() -> Coordinator { Coordinator(text: $text, onFocusChange: onFocusChange) }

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
        context.coordinator.onFocusChange = onFocusChange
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
               height: max(22, uiView.intrinsicContentSize.height))
    }

    final class Coordinator: NSObject, UITextFieldDelegate {
        var text: Binding<String>
        var onFocusChange: ((Bool) -> Void)?
        init(text: Binding<String>, onFocusChange: ((Bool) -> Void)?) {
            self.text = text
            self.onFocusChange = onFocusChange
        }
        @objc func editingChanged(_ field: UITextField) { text.wrappedValue = field.text ?? "" }
        func textFieldDidBeginEditing(_ textField: UITextField) { onFocusChange?(true) }
        func textFieldDidEndEditing(_ textField: UITextField) { onFocusChange?(false) }
        func textFieldShouldReturn(_ textField: UITextField) -> Bool {
            textField.resignFirstResponder()
            return false
        }
    }
}
#endif
