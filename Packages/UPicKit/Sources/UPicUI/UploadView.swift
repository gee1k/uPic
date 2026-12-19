import SwiftUI
import UPicLocalization
import PhotosUI
import UniformTypeIdentifiers
import UPicData
import UPicDomain
import UPicEngine
#if os(macOS)
import AppKit
#else
import UIKit
#endif

struct UploadView: View {
    @Bindable var model: AppModel
    var addDestination: () -> Void
    var managePlugins: () -> Void
    var captureScreenshot: (() -> Void)? = nil
    #if os(iOS)
    var dropCoordinator: IOSAppDropCoordinator? = nil
    #endif
    @State private var photoItems: [PhotosPickerItem] = []
    @State private var photoSelection = PhotoSelectionLifecycle()
    @State private var previewRecord: UploadRecord?
    @State private var detailRecord: UploadRecord?
    @State private var showSlowAuthSpinner = false
    #if os(iOS)
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    @State private var localDropCoordinator = IOSAppDropCoordinator()
    @State private var showPhotoPreparationDock = false
    @State private var showDropPreparationDock = false
    #else
    @State private var targeted = false
    @FocusState private var uploadFocused: Bool
    #endif
    @State private var confirmClearUnfinished = false
    @State private var confirmRetryFailed = false
    @State private var adding = false
    @State private var importingLegacy = false
    @State private var legacyOnDeviceSummary: LegacyOnDeviceSummary?
    @State private var editingDestination: Destination?
    @State private var showingRemoteURLSheet = false
    @State private var resumeProAfterRemoteURLSheet = false
    private var destination: Destination? { model.destinations.first { $0.id == model.selectedDestinationID } }
    private var targetIsReady: Bool { model.canUploadToSelectedDestination }

    var body: some View {
        rootContent
            .confirmationDialog(L10n.tr("清除未完成记录？"), isPresented: $confirmClearUnfinished, titleVisibility: .visible) {
                Button(L10n.tr("清除未完成记录"), role: .destructive) { Task { await model.clearUnfinishedUploads() } }
                Button(L10n.tr("取消"), role: .cancel) {}
            } message: {
                Text(L10n.tr("将移除失败、已取消和结果待确认的本机任务。远端文件不受影响。"))
            }
            .alert(L10n.tr("重试失败任务"), isPresented: $confirmRetryFailed) {
                Button(L10n.tr("使用原配置")) { Task { await model.retryFailedUploads() } }
                Button(L10n.tr("取消"), role: .cancel) {}
            } message: { Text(L10n.tr("这些任务将使用入队时的配置与插件版本。")) }
            .sheet(isPresented: $adding) { DestinationEditor(model: model, existing: nil) }
            .sheet(isPresented: $importingLegacy, onDismiss: {
                Task { legacyOnDeviceSummary = await LegacyOnDeviceReader.detect() }
            }) { LegacyImportView(model: model, autoLoadOnDevice: true) }
            .sheet(item: $editingDestination) { DestinationEditor(model: model, existing: $0) }
            .sheet(isPresented: $showingRemoteURLSheet, onDismiss: {
                if resumeProAfterRemoteURLSheet {
                    resumeProAfterRemoteURLSheet = false
                    model.showPro = true
                }
            }) {
                RemoteURLUploadSheet(model: model, initialDestinationID: model.selectedDestinationID) {
                    resumeProAfterRemoteURLSheet = true
                }
            }
            .sheet(item: $previewRecord) { record in
                HistoryPreviewView(
                    record: record,
                    thumbnailData: historyThumbnailData(model: model, record: record),
                    copy: { model.copy(model.output(for: record)) },
                    copyFormatted: { format, template in
                        model.copy(HistoryCopyFormatting.render(record: record, format: format, customTemplate: template, model: model))
                    },
                    customTemplates: model.preferences.customOutputTemplates
                )
            }
            .sheet(item: $detailRecord) { record in
                HistoryDetailView(model: model, record: record)
            }
            .onChange(of: isAuthPreflightActive) { _, active in
                if !active { showSlowAuthSpinner = false }
            }
            .task(id: isAuthPreflightActive) {
                guard isAuthPreflightActive else {
                    showSlowAuthSpinner = false
                    return
                }
                do { try await Task.sleep(for: UploadPreparationPresentation.slowAuthSpinnerDelay) } catch { return }
                if isAuthPreflightActive { showSlowAuthSpinner = true }
            }
            #if os(iOS)
            .photosPicker(
                isPresented: $photoSelection.showingPhotos,
                selection: $photoItems,
                selectionBehavior: .ordered,
                matching: .any(of: [.images, .videos]),
                preferredItemEncoding: .current
            )
            .onChange(of: photoSelection.showingPhotos) { wasPresented, isPresented in
                if wasPresented && !isPresented {
                    photoSelection.handlePickerDismissed(itemsAreEmpty: { photoItems.isEmpty })
                }
            }
            .onChange(of: uploadInputBusyForDrop, initial: true) { _, busy in
                activeDropCoordinator.isUploadInputBusy = busy
            }
            .onAppear {
                activeDropCoordinator.isUploadInputBusy = uploadInputBusyForDrop
            }
            .onChange(of: photoSelection.isPreparing) { _, preparing in
                if !preparing { showPhotoPreparationDock = false }
            }
            .task(id: photoSelection.isPreparing) {
                guard photoSelection.isPreparing else {
                    showPhotoPreparationDock = false
                    return
                }
                do { try await Task.sleep(for: UploadPreparationPresentation.contentPreparationGraceDelay) } catch { return }
                if photoSelection.isPreparing { showPhotoPreparationDock = true }
            }
            .onChange(of: activeDropCoordinator.isPreparing) { _, preparing in
                if !preparing { showDropPreparationDock = false }
            }
            .task(id: activeDropCoordinator.isPreparing) {
                guard activeDropCoordinator.isPreparing else {
                    showDropPreparationDock = false
                    return
                }
                do { try await Task.sleep(for: UploadPreparationPresentation.contentPreparationGraceDelay) } catch { return }
                if activeDropCoordinator.isPreparing { showDropPreparationDock = true }
            }
            #endif
            .onChange(of: photoItems) { _, items in
                handlePhotoItemsChange(items)
            }
            .onChange(of: model.snapshotGeneration) { _, _ in
                cancelPhotoSelection()
                confirmClearUnfinished = false
                confirmRetryFailed = false
                showingRemoteURLSheet = false
                resumeProAfterRemoteURLSheet = false
                previewRecord = nil
                detailRecord = nil
                #if os(iOS)
                if usesLocalDropTarget { localDropCoordinator.handleSnapshotGenerationChanged() }
                #endif
            }
            .onChange(of: model.destinations) { _, destinations in
                #if os(iOS)
                if usesLocalDropTarget { localDropCoordinator.handleDestinationsChanged(destinations, model: model) }
                #endif
                if photoSelection.handleDestinationsChanged(destinations, model: model) {
                    if !photoSelection.isPreparing { photoItems = [] }
                }
            }
    }

    private var rootContent: some View {
        Group {
            if model.destinations.isEmpty && model.jobs.isEmpty { welcome }
            else {
                #if os(macOS)
                macWorkbench
                #else
                iosWorkbench
                #endif
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("upload.page")
        #if os(iOS)
        .modifier(
            IOSLocalDropTargetModifier(
                enabled: usesLocalDropTarget,
                model: model,
                coordinator: localDropCoordinator,
                hasBlockingModal: { hasLocalBlockingModal }
            )
        )
        .toolbar {
            if !model.destinations.isEmpty || !model.jobs.isEmpty {
                ToolbarItem(placement: .topBarTrailing) {
                    HStack(spacing: 10) {
                        if !model.destinations.isEmpty {
                            iosOutputFormatMenu
                        }
                        if !model.jobs.isEmpty {
                            uploadMenu
                        }
                    }
                }
            }
        }
        #endif
    }

    private func handlePhotoItemsChange(_ items: [PhotosPickerItem]) {
        guard !items.isEmpty else { return }
        // The preparation task owns this value snapshot even when the picker
        // is dismissed early or the captured selection has been invalidated.
        photoItems = []
        photoSelection.beginPreparation(count: items.count) { destination, generation, didPrepareOne in
            var urls: [URL] = []
            defer { TemporaryUploadFiles.cleanUp(urls) }
            do {
                for item in items {
                    try Task.checkCancellation()
                    guard let file = try await item.loadTransferable(type: PickedFile.self) else {
                        throw UPicError.message(L10n.tr("无法读取所选照片，请重新选择。"))
                    }
                    urls.append(file.url)
                    try Task.checkCancellation()
                    didPrepareOne()
                }
                await model.upload(urls, to: destination, expectedGeneration: generation)
            } catch is CancellationError {
                // Cancellation is an intentional action, not an error alert.
            } catch let error as UPicError {
                if !Task.isCancelled { model.error = error.localizedDescription }
            } catch {
                if !Task.isCancelled { model.error = L10n.tr("无法读取所选照片，请稍后重试。") }
            }
        }
    }

    private func cancelPhotoSelection() {
        photoSelection.cancel()
        if !photoSelection.isPreparing {
            photoItems = []
        }
    }

    private func beginPhotoSelection() {
        let dropPreparing: Bool
        #if os(iOS)
        dropPreparing = activeDropCoordinator.isPreparing
        #else
        dropPreparing = false
        #endif
        photoItems = []
        photoSelection.beginSelection(model: model, isDropPreparing: dropPreparing)
    }

    private var isAuthPreflightActive: Bool {
        model.isPreparingFileSelection || photoSelection.isAuthorizing
    }

    private var uploadMenu: some View {
        Menu {
            Button(L10n.tr("重试失败任务"), systemImage: "arrow.clockwise") {
                let changed = model.jobs.contains { job in
                    guard job.state == .failed else { return false }
                    let target = model.destinations.first { $0.id == job.destination.id }
                    let version = model.plugins.first { $0.manifest.id == job.destination.pluginID }?.manifest.version
                    return UploadRetryPolicy.changeReason(for: job, currentTarget: target, activePluginVersion: version) != nil
                }
                if changed { confirmRetryFailed = true }
                else { Task { await model.retryFailedUploads() } }
            }
            .disabled(!model.jobs.contains { $0.state == .failed })
            Button(L10n.tr("取消所有上传"), systemImage: "xmark.circle") { Task { await model.cancelActiveUploads() } }
                .disabled(!model.jobs.contains { !$0.state.isTerminal })
            Button(L10n.tr("清除已完成任务"), systemImage: "checkmark.circle") { Task { await model.clearCompletedUploads() } }
                .disabled(!model.jobs.contains { $0.state == .succeeded })
            Button(L10n.tr("清除未完成记录"), systemImage: "trash", role: .destructive) {
                confirmClearUnfinished = true
            }
            .disabled(!model.jobs.contains { $0.state.isTerminal && $0.state != .succeeded })
        } label: { Label(L10n.tr("任务操作"), systemImage: "ellipsis.circle") }
        .help(L10n.tr("管理本机上传任务")).accessibilityIdentifier("upload.taskActions")
    }

    private var isTargetPickerInteractionBlocked: Bool {
        #if os(iOS)
        isPreparingInput
        #else
        model.isPreparingFileSelection
        #endif
    }

    private func pasteClipboard() {
        guard !isTargetPickerInteractionBlocked else { return }
        let selection = model.captureUploadSelection()
        Task { await model.paste(selection: selection) }
    }

    #if os(iOS)
    private var activeDropCoordinator: IOSAppDropCoordinator {
        dropCoordinator ?? localDropCoordinator
    }

    private var usesLocalDropTarget: Bool {
        dropCoordinator == nil
    }

    private var uploadInputBusyForDrop: Bool {
        photoSelection.isBusyForDrop
    }

    private var isPreparingInput: Bool {
        photoSelection.isPreparing || photoSelection.isAuthorizing || activeDropCoordinator.isPreparing || model.isPreparingFileSelection
    }

    private var hasVisiblePreparationDock: Bool {
        UploadPreparationPresentation.shouldShowBottomDock(
            isPhotoPreparationVisible: photoSelection.isPreparing && showPhotoPreparationDock,
            isDropPreparationVisible: activeDropCoordinator.isPreparing && showDropPreparationDock,
            isDownloadingRemoteURL: model.isDownloadingRemoteURL
        )
    }

    private var hasLocalBlockingModal: Bool {
        adding || importingLegacy || editingDestination != nil || showingRemoteURLSheet
            || previewRecord != nil || detailRecord != nil || photoSelection.showingPhotos
            || model.showPlugins || model.showPro || model.showFilePicker || model.modalErrorPresenterCount > 0
    }

    private var iosOutputFormatMenu: some View {
        let generation = model.snapshotGeneration
        let presets = model.preferences.customOutputTemplates
        let formatBinding = Binding<OutputFormat>(
            get: { model.preferences.outputFormat },
            set: { format in
                guard let generation, generation == model.snapshotGeneration else { return }
                Task { await model.updatePreferences(changes: [.outputFormat(format)], expectedGeneration: generation) }
            }
        )
        return Menu {
            Picker(L10n.tr("链接格式"), selection: formatBinding) {
                ForEach(OutputFormat.allCases, id: \.self) { format in
                    Text(format.label).tag(format)
                }
            }.pickerStyle(.inline)
            if !presets.isEmpty {
                Divider()
                Menu(L10n.tr("模板预设")) {
                    ForEach(presets) { preset in
                        Button {
                            guard let generation, generation == model.snapshotGeneration else { return }
                            Task {
                                await model.updatePreferences(
                                    changes: [.outputFormat(.custom), .outputTemplate(preset.template)],
                                    expectedGeneration: generation
                                )
                            }
                        } label: {
                            if model.preferences.outputFormat == .custom
                                && model.preferences.outputTemplate.utf8.elementsEqual(preset.template.utf8) {
                                Label(preset.name, systemImage: "checkmark")
                            } else {
                                Text(preset.name)
                            }
                        }
                    }
                }
            }
        } label: {
            HStack(spacing: 4) {
                Image(systemName: "link")
                    .font(.caption.weight(.semibold))
                Text(model.preferences.outputFormat.label)
                    .font(.subheadline.weight(.medium))
            }
            .foregroundStyle(Color.primary)
            .padding(.horizontal, 10)
            .padding(.vertical, 6)
        }
        .tint(Color.primary)
        .accessibilityLabel(L10n.tr("链接格式"))
        .accessibilityValue(model.preferences.outputFormat.label)
        .accessibilityIdentifier("upload.outputFormat")
    }

    private var iosWorkbench: some View {
        let visuallyDisableTargetPicker = UploadPreparationPresentation.shouldVisuallyDisableTargetPicker(
            isPhotoPreparationVisible: photoSelection.isPreparing && showPhotoPreparationDock,
            isDropPreparationVisible: activeDropCoordinator.isPreparing && showDropPreparationDock
        )
        return ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                targetPicker
                    .allowsHitTesting(!isPreparingInput)
                    .disabled(visuallyDisableTargetPicker)

                iosHeroDeck

                if let notice = model.uploadNotice {
                    HStack(alignment: .center, spacing: 10) {
                        Image(systemName: "info.circle.fill")
                            .foregroundStyle(UPicTheme.brandAzure)
                        Text(notice)
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                            .accessibilityIdentifier("upload.notice")
                        Spacer(minLength: 8)
                        Button {
                            model.uploadNotice = nil
                        } label: {
                            Image(systemName: "xmark")
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(.secondary)
                                .frame(width: 28, height: 28)
                                .background(Color.primary.opacity(0.06), in: Circle())
                                .frame(minWidth: 44, minHeight: 44)
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(UPicTactileButtonStyle(.compactPill, shape: .circle, haptic: .none))
                        .accessibilityLabel(L10n.tr("关闭"))
                        .accessibilityIdentifier("upload.notice.dismiss")
                    }
                    .padding(.leading, 14)
                    .padding(.trailing, 4)
                    .padding(.vertical, 6)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .iosFlagshipCard(radius: UPicTheme.tileRadius)
                }

                if !model.uploadBatches.isEmpty {
                    iosUploadQueueSection
                } else if !model.records.isEmpty {
                    iosRecentSection
                }
            }
            .padding(.horizontal, horizontalSizeClass == .regular ? 28 : UPicTheme.pageHorizontalPadding)
            .padding(.top, 10)
            .padding(.bottom, 28)
            .iosCenteredColumn(maxWidth: UPicTheme.readableContentMaxWidth)
        }
        .background(UPicTheme.canvasBackground.ignoresSafeArea())
        .safeAreaInset(edge: .bottom) {
            iosPreparationDock
        }
    }

    /// Docked in the bottom safe area inset only while actual content is being
    /// exported, received, or downloaded — never before opening a system picker.
    @ViewBuilder private var iosPreparationDock: some View {
        if hasVisiblePreparationDock {
            VStack(spacing: 10) {
                if photoSelection.isPreparing && showPhotoPreparationDock {
                    UploadPreparationRow(
                        title: L10n.tr("正在准备照片 \(photoSelection.preparedCount)/\(photoSelection.totalCount)"),
                        subtitle: L10n.tr("上传到 \(photoSelection.destination?.name ?? "")"),
                        identifier: "upload.photoPreparation"
                    ) {
                        photoSelection.cancelPreparation()
                    }
                }
                if activeDropCoordinator.isPreparing && showDropPreparationDock {
                    UploadPreparationRow(
                        title: L10n.tr("正在接收文件 \(activeDropCoordinator.preparedCount)/\(activeDropCoordinator.totalCount)"),
                        subtitle: activeDropCoordinator.destinationName,
                        identifier: "upload.dropPreparation"
                    ) {
                        activeDropCoordinator.cancel()
                    }
                }
                if model.isDownloadingRemoteURL {
                    HStack(spacing: 12) {
                        ZStack {
                            RoundedRectangle(cornerRadius: 10, style: .continuous)
                                .fill(UPicTheme.brandAzure.opacity(0.12))
                                .frame(width: 36, height: 36)
                            ProgressView().controlSize(.small).tint(UPicTheme.brandAzure)
                        }
                        .accessibilityHidden(true)
                        Text(L10n.tr("正在下载远端文件…"))
                            .font(.subheadline.weight(.semibold))
                            .fixedSize(horizontal: false, vertical: true)
                        Spacer(minLength: 0)
                        Button(model.cancelDownloadTitle) { model.cancelRemoteDownloads() }
                            .fixedSize()
                    }
                    .accessibilityElement(children: .contain)
                    .accessibilityIdentifier("upload.remoteDownloading")
                }
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 12)
            .frame(maxWidth: UPicTheme.readableContentMaxWidth, alignment: .leading)
            .background(.regularMaterial, in: RoundedRectangle(cornerRadius: UPicTheme.tileRadius, style: .continuous))
            .overlay {
                RoundedRectangle(cornerRadius: UPicTheme.tileRadius, style: .continuous)
                    .strokeBorder(Color.primary.opacity(0.08), lineWidth: 0.5)
            }
            .shadow(color: .black.opacity(0.10), radius: 14, y: 4)
            .padding(.horizontal, horizontalSizeClass == .regular ? 28 : UPicTheme.pageHorizontalPadding)
            .padding(.bottom, 10)
            .frame(maxWidth: .infinity, alignment: .center)
        }
    }

    private var iosHeroDeck: some View {
        let interactionDisabled = isPreparingInput || !targetIsReady
        let visuallyDimmed = UploadPreparationPresentation.shouldDimHeroDeck(
            targetIsReady: targetIsReady,
            isPhotoPreparationVisible: photoSelection.isPreparing && showPhotoPreparationDock,
            isDropPreparationVisible: activeDropCoordinator.isPreparing && showDropPreparationDock
        )
        let showPhotosAuthSpinner = photoSelection.isAuthorizing && showSlowAuthSpinner
        return VStack(spacing: 12) {
            Button {
                beginPhotoSelection()
            } label: {
                HStack(spacing: 16) {
                    ZStack {
                        Circle()
                            .fill(.white.opacity(0.20))
                            .frame(width: 54, height: 54)
                        Image(systemName: "photo.on.rectangle.angled")
                            .font(.system(size: 24, weight: .semibold))
                            .foregroundStyle(.white)
                    }
                    .accessibilityHidden(true)

                    VStack(alignment: .leading, spacing: 4) {
                        Text(L10n.tr("选择照片"))
                            .font(.title3.weight(.semibold))
                            .foregroundStyle(.white)
                        Text(L10n.tr("相册直传，即刻生成链接"))
                            .font(.subheadline)
                            .foregroundStyle(.white.opacity(0.88))
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    Spacer(minLength: 8)
                    ZStack {
                        Circle()
                            .fill(.white.opacity(0.18))
                        if showPhotosAuthSpinner {
                            ProgressView()
                                .controlSize(.small)
                                .tint(.white)
                        } else {
                            Image(systemName: "arrow.up.right")
                                .font(.subheadline.weight(.bold))
                                .foregroundStyle(.white)
                        }
                    }
                    .frame(width: 34, height: 34)
                    .accessibilityHidden(true)
                }
                .padding(.horizontal, 18)
                .padding(.vertical, 20)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(
                    RoundedRectangle(cornerRadius: UPicTheme.cardRadius, style: .continuous)
                        .fill(UPicTheme.brandGradient)
                )
                .overlay {
                    RoundedRectangle(cornerRadius: UPicTheme.cardRadius, style: .continuous)
                        .strokeBorder(.white.opacity(0.24), lineWidth: 1)
                }
                .shadow(color: UPicTheme.brandAzure.opacity(visuallyDimmed ? 0 : 0.24), radius: 14, y: 6)
            }
            .buttonStyle(UPicTactileButtonStyle(.primaryHero, cornerRadius: UPicTheme.cardRadius, haptic: .mediumImpact))
            .accessibilityLabel(L10n.tr("选择照片"))
            .accessibilityHint(L10n.tr("相册直传，即刻生成链接"))
            .accessibilityIdentifier("upload.choosePhotos")

            Group {
                if dynamicTypeSize.isAccessibilitySize {
                    VStack(spacing: 12) {
                        iosFileTile
                        iosPasteTile
                        iosRemoteURLTile
                    }
                } else {
                    VStack(spacing: 12) {
                        HStack(spacing: 12) {
                            iosFileTile
                            iosPasteTile
                        }
                        .fixedSize(horizontal: false, vertical: true)
                        iosRemoteURLBar
                    }
                }
            }

            HStack(spacing: 6) {
                Image(systemName: "hand.draw")
                    .font(.caption)
                Text(L10n.tr("支持从其他 App 直接拖入照片或文件"))
                    .font(.caption)
            }
            .foregroundStyle(.secondary)
            .padding(.top, 2)
        }
        .opacity(visuallyDimmed ? 0.52 : 1.0)
        .allowsHitTesting(!interactionDisabled)
        .disabled(visuallyDimmed)
    }

    private var iosFileTile: some View {
        Button {
            guard !isPreparingInput else { return }
            model.requestFileSelection()
        } label: {
            iosSecondaryActionTile(
                title: L10n.tr("选择文件"),
                subtitle: L10n.tr("文档与任意格式"),
                symbol: "folder.fill",
                tint: .indigo,
                isLoading: model.isPreparingFileSelection && showSlowAuthSpinner
            )
        }
        .buttonStyle(UPicTactileButtonStyle(.surfaceTile, cornerRadius: UPicTheme.tileRadius, haptic: .lightImpact))
        .accessibilityLabel(L10n.tr("选择文件"))
        .accessibilityHint(L10n.tr("文档与任意格式"))
        .accessibilityIdentifier("upload.chooseFiles")
    }

    private var iosPasteTile: some View {
        Button { pasteClipboard() } label: {
            iosSecondaryActionTile(
                title: L10n.tr("粘贴并上传"),
                subtitle: L10n.tr("图片、文件或链接"),
                symbol: "doc.on.clipboard.fill",
                tint: .teal
            )
        }
        .buttonStyle(UPicTactileButtonStyle(.surfaceTile, cornerRadius: UPicTheme.tileRadius, haptic: .lightImpact))
        .accessibilityLabel(L10n.tr("粘贴并上传"))
        .accessibilityHint(L10n.tr("图片、文件或链接"))
        .accessibilityIdentifier("upload.pasteAndUpload")
        .keyboardShortcut("v", modifiers: .command)
        .disabled(hasLocalBlockingModal)
    }

    private var iosRemoteURLTile: some View {
        Button {
            guard !isPreparingInput else { return }
            showingRemoteURLSheet = true
        } label: {
            iosSecondaryActionTile(
                title: L10n.tr("从网址上传"),
                subtitle: L10n.tr("下载并转存网络文件"),
                symbol: "link.badge.plus",
                tint: .orange
            )
        }
        .buttonStyle(UPicTactileButtonStyle(.surfaceTile, cornerRadius: UPicTheme.tileRadius, haptic: .lightImpact))
        .disabled(model.isDownloadingRemoteURL)
        .accessibilityIdentifier("upload.fromURL")
    }

    private var iosRemoteURLBar: some View {
        Button {
            guard !isPreparingInput else { return }
            showingRemoteURLSheet = true
        } label: {
            HStack(spacing: 12) {
                IOSTintedSymbolBadge(symbol: "link.badge.plus", color: .orange, size: 36)
                VStack(alignment: .leading, spacing: 2) {
                    Text(L10n.tr("从网址上传"))
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(.primary)
                    Text(L10n.tr("输入公开链接，下载并转存到所选目标"))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 8)
                Image(systemName: "chevron.right")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.tertiary)
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 12)
            .frame(maxWidth: .infinity, alignment: .leading)
            .iosFlagshipCard(radius: UPicTheme.tileRadius)
        }
        .buttonStyle(UPicTactileButtonStyle(.surfaceBar, cornerRadius: UPicTheme.tileRadius, haptic: .lightImpact))
        .disabled(model.isDownloadingRemoteURL)
        .accessibilityIdentifier("upload.fromURL")
    }

    private func iosSecondaryActionTile(title: String, subtitle: String, symbol: String, tint: Color, isLoading: Bool = false) -> some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(alignment: .top) {
                IOSTintedSymbolBadge(symbol: symbol, color: tint, size: 42)
                Spacer(minLength: 0)
                if isLoading {
                    ProgressView()
                        .controlSize(.small)
                        .tint(tint)
                        .accessibilityHidden(true)
                }
            }
            VStack(alignment: .leading, spacing: 3) {
                Text(title)
                    .font(.headline)
                    .foregroundStyle(.primary)
                    .fixedSize(horizontal: false, vertical: true)
                Text(subtitle)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(16)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .iosFlagshipCard(radius: UPicTheme.tileRadius)
    }

    private var iosUploadQueueSection: some View {
        let currentBatches = model.uploadBatches
        let firstBatchID = currentBatches.first?.id
        return VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text(L10n.tr("上传任务"))
                    .font(.title3.weight(.bold))
                Spacer()
                Text(L10n.tr("\(model.jobs.count) 个文件"))
                    .font(.caption.weight(.medium))
                    .foregroundStyle(.secondary)
            }
            LazyVStack(spacing: 0) {
                ForEach(currentBatches) { batch in
                    if batch.id != firstBatchID { Divider().padding(.horizontal, 16) }
                    UploadBatchView(
                        model: model,
                        batch: batch,
                        onSelectRecord: { record in
                            previewRecord = nil
                            detailRecord = record
                        },
                        onPreviewRecord: { record in
                            detailRecord = nil
                            previewRecord = record
                        }
                    )
                    .padding(.horizontal, 16)
                    .padding(.vertical, 8)
                }
            }
            .iosFlagshipCard()
        }
    }

    private var iosRecentSection: some View {
        let recent = Array(model.records.prefix(6))
        return VStack(alignment: .leading, spacing: 12) {
            Text(L10n.tr("最近上传"))
                .font(.title3.weight(.bold))
            if dynamicTypeSize.isAccessibilitySize {
                VStack(spacing: 12) {
                    ForEach(recent) { record in
                        iosRecentCard(record, fullWidth: true)
                    }
                }
            } else if horizontalSizeClass == .regular {
                LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 14), count: 3), spacing: 14) {
                    ForEach(recent) { record in
                        iosRecentCard(record, fullWidth: true)
                    }
                }
            } else {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 12) {
                        ForEach(recent) { record in
                            iosRecentCard(record, fullWidth: false)
                        }
                    }
                    .padding(.horizontal, UPicTheme.pageHorizontalPadding)
                    .padding(.vertical, 4)
                }
                .padding(.horizontal, -UPicTheme.pageHorizontalPadding)
            }
        }
    }

    private func iosRecentCard(_ record: UploadRecord, fullWidth: Bool) -> some View {
        let supportsPreview = HistoryPreviewRequest.supports(record)
        return VStack(alignment: .leading, spacing: 0) {
            ZStack(alignment: .topTrailing) {
                Button {
                    if supportsPreview { previewRecord = record } else { detailRecord = record }
                } label: {
                    Rectangle()
                        .fill(UPicTheme.elevatedSurface)
                        .frame(height: fullWidth ? 164 : 126)
                        .overlay {
                            ThumbnailView(model: model, record: record, maxPixelSize: 360)
                        }
                        .clipped()
                }
                .buttonStyle(UPicTactileButtonStyle(.media, cornerRadius: 0))
                .accessibilityLabel(supportsPreview ? L10n.tr("预览图片") : L10n.tr("查看详情"))
                .accessibilityHint(record.filename)

                CopyLinkButton(filename: record.filename, elevatedBackdrop: true) {
                    model.copy(model.output(for: record))
                }
                .padding(4)
            }

            Button {
                previewRecord = nil
                detailRecord = record
            } label: {
                VStack(alignment: .leading, spacing: 4) {
                    Text(record.filename)
                        .font(.subheadline.weight(.medium))
                        .foregroundStyle(.primary)
                        .lineLimit(fullWidth ? 2 : 1)
                        .truncationMode(.middle)
                    if !fullWidth || dynamicTypeSize.isAccessibilitySize {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(record.destinationName)
                                .lineLimit(dynamicTypeSize.isAccessibilitySize ? nil : 1)
                                .fixedSize(horizontal: false, vertical: dynamicTypeSize.isAccessibilitySize)
                            Text(record.createdAt, format: .dateTime.month().day().hour().minute())
                                .monospacedDigit()
                                .lineLimit(dynamicTypeSize.isAccessibilitySize ? nil : 1)
                                .fixedSize(horizontal: false, vertical: dynamicTypeSize.isAccessibilitySize)
                        }
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    } else {
                        HStack(spacing: 4) {
                            Text(record.destinationName)
                                .lineLimit(1)
                            Text("·")
                            Text(record.createdAt, format: .dateTime.month().day().hour().minute())
                                .monospacedDigit()
                                .lineLimit(1)
                                .layoutPriority(1)
                        }
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    }
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 10)
                .frame(maxWidth: .infinity, alignment: .leading)
                .contentShape(Rectangle())
            }
            .buttonStyle(UPicTactileButtonStyle(.listRow, cornerRadius: 0))
        }
        .frame(width: fullWidth ? nil : 178)
        .frame(maxHeight: fullWidth ? .infinity : nil, alignment: .top)
        .clipShape(RoundedRectangle(cornerRadius: UPicTheme.tileRadius, style: .continuous))
        .iosFlagshipCard(radius: UPicTheme.tileRadius)
    }
    #endif

    private var welcome: some View {
        #if os(iOS)
        ScrollView {
            VStack(spacing: 24) {
                Spacer(minLength: 40)
                ZStack {
                    Circle()
                        .fill(UPicTheme.brandSky.opacity(0.16))
                        .frame(width: 148, height: 148)
                        .blur(radius: 26)
                    UPicCloudMark(size: 84)
                }
                VStack(spacing: 10) {
                    Text(L10n.tr("连接存储服务"))
                        .font(.title2.weight(.bold))
                        .multilineTextAlignment(.center)
                    Text(L10n.tr("添加上传目标，将文件上传到你的存储空间。"))
                        .font(.body)
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .padding(.horizontal, 12)

                Button { adding = true } label: {
                    HStack(spacing: 8) {
                        Image(systemName: "plus")
                            .font(.body.weight(.semibold))
                        Text(L10n.tr("添加上传目标"))
                            .font(.body.weight(.semibold))
                    }
                    .foregroundStyle(.white)
                    .frame(maxWidth: 280, minHeight: 52)
                    .background(UPicTheme.brandGradient, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
                    .shadow(color: UPicTheme.brandAzure.opacity(0.24), radius: 12, y: 5)
                }
                .buttonStyle(UPicTactileButtonStyle(.primaryHero, cornerRadius: 16, haptic: .mediumImpact))

                if let summary = legacyOnDeviceSummary, summary.hasImportableData {
                    Button { importingLegacy = true } label: {
                        HStack(spacing: 12) {
                            IOSTintedSymbolBadge(symbol: "arrow.down.doc.fill", color: .orange, size: 38)
                            VStack(alignment: .leading, spacing: 2) {
                                Text(L10n.tr("导入本机旧版数据…"))
                                    .font(.subheadline.weight(.semibold))
                                    .foregroundStyle(.primary)
                                Text(Self.welcomeLegacySubtitle(for: summary))
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                            Spacer(minLength: 4)
                            Image(systemName: "chevron.right")
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(.tertiary)
                        }
                        .padding(.horizontal, 14)
                        .padding(.vertical, 12)
                        .frame(maxWidth: 280)
                        .iosFlagshipCard(radius: 16)
                    }
                    .buttonStyle(UPicTactileButtonStyle(.surfaceBar, cornerRadius: 16, haptic: .lightImpact))
                    .accessibilityIdentifier("welcome.importLegacy")
                }
                Spacer(minLength: 40)
            }
            .padding(.horizontal, 28)
            .frame(maxWidth: 520, minHeight: 460)
            .frame(maxWidth: .infinity)
        }
        .background(UPicTheme.canvasBackground.ignoresSafeArea())
        .task { legacyOnDeviceSummary = await LegacyOnDeviceReader.detect() }
        #else
        VStack(spacing: 22) {
            Spacer(minLength: 24)
            UPicCloudMark(size: 74)
                .background {
                    Circle()
                        .fill(
                            RadialGradient(
                                colors: [UPicTheme.brandSky.opacity(0.24), UPicTheme.brandSky.opacity(0.06), .clear],
                                center: .center,
                                startRadius: 16,
                                endRadius: 88
                            )
                        )
                        .frame(width: 176, height: 176)
                }
            VStack(spacing: 8) {
                Text(L10n.tr("连接存储服务"))
                    .font(.title2.weight(.bold))
                Text(L10n.tr("添加上传目标，将文件上传到你的存储空间。"))
                    .font(.body)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                    .frame(maxWidth: 360)
            }
            VStack(spacing: 12) {
                Button { adding = true } label: {
                    HStack(spacing: 7) {
                        Image(systemName: "plus").font(.body.weight(.semibold))
                        Text(L10n.tr("添加上传目标")).font(.body.weight(.semibold))
                    }
                    .foregroundStyle(.white)
                    .frame(width: 220, height: 38)
                    .background(UPicTheme.brandGradient, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                    .overlay {
                        RoundedRectangle(cornerRadius: 10, style: .continuous)
                            .strokeBorder(.white.opacity(0.22), lineWidth: 0.75)
                    }
                    .shadow(color: UPicTheme.brandAzure.opacity(0.24), radius: 8, y: 3)
                }
                .buttonStyle(MacCardButtonStyle(.primaryHero, cornerRadius: 10, hoverTint: .white))

                if let summary = legacyOnDeviceSummary, summary.hasImportableData {
                    Button { importingLegacy = true } label: {
                        HStack(spacing: 10) {
                            MacTintedBadge(symbol: "arrow.down.doc.fill", color: .orange, size: 30)
                            VStack(alignment: .leading, spacing: 2) {
                                Text(L10n.tr("导入本机旧版数据…"))
                                    .font(.callout.weight(.medium))
                                    .foregroundStyle(.primary)
                                Text(Self.welcomeLegacySubtitle(for: summary))
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                            Spacer(minLength: 4)
                            Image(systemName: "chevron.right")
                                .font(.caption2.weight(.semibold))
                                .foregroundStyle(.tertiary)
                        }
                        .padding(.horizontal, 12)
                        .padding(.vertical, 9)
                        .frame(minWidth: 248, maxWidth: 320)
                        .macFlagshipCard(radius: 10)
                    }
                    .buttonStyle(MacCardButtonStyle(.surfaceBar, cornerRadius: 10, hoverTint: .orange))
                    .accessibilityIdentifier("welcome.importLegacy")
                }
            }
            Spacer(minLength: 24)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(MacCanvasBackground())
        .dropDestination(for: URL.self) { urls, _ in
            let plugins = urls.filter { AppModel.isPluginPackageFileURL($0) }
            for plugin in plugins { model.requestExternalPluginInstall(plugin) }
            return !plugins.isEmpty
        }
        .task { legacyOnDeviceSummary = await LegacyOnDeviceReader.detect() }
        #endif
    }

    nonisolated static func welcomeLegacySubtitle(for summary: LegacyOnDeviceSummary) -> String {
        let targets = summary.importableDestinationCount
        let history = summary.historyCount
        if targets > 0 && history > 0 {
            let targetText = targets == 1 ? L10n.tr("1 个上传目标") : L10n.tr("\(targets) 个上传目标")
            let historyText = history == 1 ? L10n.tr("1 条历史记录") : L10n.tr("\(history) 条历史记录")
            return L10n.tr("检测到 \(targetText) 和 \(historyText)")
        }
        if targets > 0 {
            return targets == 1 ? L10n.tr("发现 1 个可导入目标") : L10n.tr("发现 \(targets) 个可导入目标")
        }
        return history == 1 ? L10n.tr("发现 1 条旧版历史记录") : L10n.tr("发现 \(history) 条旧版历史记录")
    }

    private var targetPicker: some View {
        let generation = model.snapshotGeneration
        let selection = Binding<UUID?>(get: { model.selectedDestinationID }, set: { id in
            guard !isTargetPickerInteractionBlocked,
                  let generation, generation == model.snapshotGeneration,
                  id == nil || model.destinations.contains(where: { $0.id == id }) else { return }
            model.selectedDestinationID = id
        })
        return VStack(alignment: .leading, spacing: 10) {
            Menu {
                Picker(L10n.tr("目标"), selection: selection) {
                    Text(L10n.tr("选择上传目标")).tag(nil as UUID?)
                    ForEach(model.destinations) { Text($0.name).tag(Optional($0.id)) }
                }.pickerStyle(.inline)
                Divider()
                Button(L10n.tr("添加上传目标"), systemImage: "plus") {
                    guard !isTargetPickerInteractionBlocked else { return }
                    adding = true
                }
                Button(L10n.tr("管理上传目标"), systemImage: "slider.horizontal.3") {
                    guard !isTargetPickerInteractionBlocked else { return }
                    addDestination()
                }
            } label: {
                HStack(spacing: 12) {
                    if let destination {
                        let plugin = model.plugins.first { $0.manifest.id == destination.pluginID }
                        let service = StorageService.identify(destination, plugin: plugin)
                        let state = model.configurationState(for: destination)
                        let subtitle = service.destinationSubtitle(for: destination, state: state)
                        let showsSubtitle = !subtitle.isEmpty && subtitle != destination.name
                        #if os(macOS)
                        let ready = state == .ready
                        MacServiceIconTile(service: service, tileSize: 34, iconSize: 20)
                        VStack(alignment: .leading, spacing: 2) {
                            HStack(spacing: 6) {
                                Text(destination.name)
                                    .font(.callout.weight(.semibold))
                                    .foregroundStyle(.primary)
                                    .lineLimit(1)
                                Circle()
                                    .fill(ready ? Color.green : Color.orange)
                                    .frame(width: 6, height: 6)
                                    .accessibilityHidden(true)
                            }
                            if showsSubtitle {
                                Text(subtitle)
                                    .font(.caption)
                                    .foregroundStyle(ready ? Color.secondary : Color.orange)
                                    .lineLimit(1)
                            }
                        }
                        .frame(maxWidth: 230, alignment: .leading)
                        .help(showsSubtitle ? "\(destination.name) · \(subtitle)" : destination.name)
                        #else
                        ZStack {
                            RoundedRectangle(cornerRadius: 12, style: .continuous)
                                .fill(UPicTheme.elevatedSurface)
                            StorageServiceIcon(service: service, size: 28)
                        }
                        .frame(width: 44, height: 44)
                        VStack(alignment: .leading, spacing: 3) {
                            HStack(spacing: 6) {
                                Text(destination.name)
                                    .font(.headline)
                                    .foregroundStyle(.primary)
                                    .lineLimit(1)
                                if state == .ready {
                                    Circle()
                                        .fill(.green)
                                        .frame(width: 7, height: 7)
                                        .accessibilityHidden(true)
                                }
                            }
                            if showsSubtitle {
                                Text(subtitle)
                                    .font(.subheadline)
                                    .foregroundStyle(state == .ready ? Color.secondary : Color.orange)
                                    .lineLimit(state == .ready ? 1 : 2)
                                    .fixedSize(horizontal: false, vertical: state != .ready)
                            }
                        }
                        #endif
                    } else {
                        #if os(macOS)
                        MacTintedBadge(symbol: "externaldrive", color: UPicTheme.brandAzure, size: 34)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(L10n.tr("选择上传目标"))
                                .font(.callout.weight(.semibold))
                                .foregroundStyle(.primary)
                            Text(L10n.tr("点击选择存储服务"))
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                        #else
                        Label(L10n.tr("选择上传目标"), systemImage: "externaldrive")
                            .font(.headline)
                            .foregroundStyle(.primary)
                        #endif
                    }
                    #if os(iOS)
                    Spacer(minLength: 8)
                    Image(systemName: "chevron.up.chevron.down")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.secondary)
                        .frame(width: 28, height: 28)
                        .background(UPicTheme.elevatedSurface, in: Circle())
                    #else
                    Image(systemName: "chevron.up.chevron.down")
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundStyle(.secondary)
                        .padding(.leading, 4)
                    #endif
                }
                #if os(macOS)
                .padding(.horizontal, 10)
                .padding(.vertical, 6)
                .macFlagshipCard(radius: MacTheme.controlRadius)
                #else
                .padding(16)
                .frame(maxWidth: .infinity, alignment: .leading)
                .iosFlagshipCard()
                #endif
                .contentShape(Rectangle())
            }
            .menuStyle(.button)
            .menuIndicator(.hidden)
            #if os(macOS)
            .buttonStyle(MacMenuPressStyle(cornerRadius: MacTheme.controlRadius))
            .accessibilityLabel(L10n.tr("上传目标"))
            .accessibilityValue(destination?.name ?? L10n.tr("未选择"))
            #else
            .buttonStyle(UPicPassivePressButtonStyle(.surfaceBar, cornerRadius: UPicTheme.cardRadius))
            .accessibilityLabel(L10n.tr("上传到：\(destination?.name ?? L10n.tr("未选择"))"))
            #endif
            .accessibilityIdentifier("upload.destination")
            if let destination {
                let state = model.configurationState(for: destination)
                if state == .missing || state == .invalidFileSaveRule {
                    Button { editingDestination = destination } label: {
                        #if os(iOS)
                        iosTargetIssueRow(state == .missing ? L10n.tr("补全连接信息") : L10n.tr("调整文件保存规则"))
                        #else
                        macTargetIssuePill(state == .missing ? L10n.tr("补全连接信息") : L10n.tr("调整文件保存规则"))
                        #endif
                    }
                    #if os(iOS)
                    .buttonStyle(UPicTactileButtonStyle(.surfaceBar, cornerRadius: 12, haptic: .none))
                    #else
                    .buttonStyle(MacPillButtonStyle(shape: .capsule, hoverTint: .orange))
                    #endif
                } else if state != .ready {
                    Button {
                        managePlugins()
                    } label: {
                        #if os(iOS)
                        iosTargetIssueRow(state.label)
                        #else
                        macTargetIssuePill(state.label)
                        #endif
                    }
                    #if os(iOS)
                    .buttonStyle(UPicTactileButtonStyle(.surfaceBar, cornerRadius: 12, haptic: .none))
                    #else
                    .buttonStyle(MacPillButtonStyle(shape: .capsule, hoverTint: .orange))
                    #endif
                    .accessibilityHint(L10n.tr("打开插件管理以恢复上传"))
                }
            }
        }
        .upicSensoryFeedback(.selection, trigger: model.selectedDestinationID)
    }

    #if os(iOS)
    private func iosTargetIssueRow(_ title: String) -> some View {
        HStack(spacing: 8) {
            Image(systemName: "exclamationmark.triangle.fill")
                .font(.caption.weight(.semibold))
                .foregroundStyle(.orange)
            Text(title)
                .font(.subheadline.weight(.medium))
                .foregroundStyle(.orange)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 8)
            Image(systemName: "chevron.right")
                .font(.caption2.weight(.semibold))
                .foregroundStyle(.orange.opacity(0.75))
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 9)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color.orange.opacity(0.11), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .strokeBorder(Color.orange.opacity(0.18), lineWidth: 0.5)
                .allowsHitTesting(false)
        }
    }
    #endif

    #if os(macOS)
    private var macWorkbench: some View {
        let visuallyDisableSelectionControls = UploadPreparationPresentation.shouldVisuallyDisableMacSelectionControls(
            isPreparingFileSelection: model.isPreparingFileSelection,
            showSlowAuthSpinner: showSlowAuthSpinner
        )
        return VStack(spacing: 0) {
            HStack(alignment: .top, spacing: 12) {
                targetPicker.fixedSize(horizontal: true, vertical: false)
                    .allowsHitTesting(!model.isPreparingFileSelection)
                    .disabled(visuallyDisableSelectionControls)
                Spacer(minLength: 16)
                HStack(spacing: 8) {
                    if let captureScreenshot {
                        Button {
                            guard !model.isPreparingFileSelection else { return }
                            captureScreenshot()
                        } label: {
                            Label(L10n.tr("截图"), systemImage: "camera.viewfinder")
                        }
                        .help(MacKeyboardShortcuts.shared.displayText(for: .screenshot).map { L10n.tr("截图并上传（\($0)）") } ?? L10n.tr("截图并上传…"))
                        .disabled(!targetIsReady || visuallyDisableSelectionControls)
                    }
                    Button(L10n.tr("粘贴"), systemImage: "doc.on.clipboard") {
                        guard !model.isPreparingFileSelection else { return }
                        pasteClipboard()
                    }
                        .help(MacKeyboardShortcuts.shared.displayText(for: .paste).map { L10n.tr("粘贴并上传（\($0)）") } ?? L10n.tr("粘贴并上传"))
                        .disabled(!targetIsReady || visuallyDisableSelectionControls)
                    Button(L10n.tr("网址"), systemImage: "link.badge.plus") {
                        guard !model.isPreparingFileSelection else { return }
                        showingRemoteURLSheet = true
                    }
                        .help(L10n.tr("从网络链接转存…"))
                        .disabled(!targetIsReady || visuallyDisableSelectionControls || model.isDownloadingRemoteURL)
                        .accessibilityIdentifier("upload.fromURL")
                    Button {
                        guard !model.isPreparingFileSelection else { return }
                        model.requestFileSelection()
                    } label: {
                        if model.isPreparingFileSelection && showSlowAuthSpinner {
                            HStack(spacing: 6) {
                                ProgressView()
                                    .controlSize(.mini)
                                Text(L10n.tr("选择文件…"))
                            }
                        } else {
                            Label(L10n.tr("选择文件…"), systemImage: "folder")
                        }
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(UPicTheme.brandAzure)
                    .disabled(!targetIsReady || visuallyDisableSelectionControls)
                }
                .allowsHitTesting(!model.isPreparingFileSelection)
                .controlSize(.regular)
                .padding(.top, 9)
            }
            .padding(.horizontal, MacTheme.pageHorizontalPadding)
            .padding(.top, 14)
            .padding(.bottom, 12)

            if model.isDownloadingRemoteURL {
                HStack(spacing: 10) {
                    ProgressView().controlSize(.small)
                    Text(L10n.tr("正在下载远端文件…")).font(.callout.weight(.medium))
                    Spacer()
                    Button(model.cancelDownloadTitle) { model.cancelRemoteDownloads() }
                }
                .padding(.horizontal, 14)
                .padding(.vertical, 10)
                .macFlagshipCard(radius: MacTheme.controlRadius)
                .padding(.horizontal, MacTheme.pageHorizontalPadding)
                .padding(.bottom, 12)
                .accessibilityIdentifier("upload.remoteDownloading")
            }

            VStack(spacing: 0) {
                HStack(spacing: 8) {
                    MacTintedBadge(symbol: "arrow.up.circle.fill", color: UPicTheme.brandAzure, size: 22)
                    Text(L10n.tr("上传任务"))
                        .font(.subheadline.weight(.semibold))
                    if !model.jobs.isEmpty {
                        MacMetadataPill(text: L10n.tr("\(model.jobs.count) 个文件"))
                    }
                    Spacer()
                    if !model.jobs.isEmpty {
                        uploadMenu.menuStyle(.borderlessButton).fixedSize()
                    }
                }
                .padding(.horizontal, 16)
                .frame(height: 42)
                Divider()

                ZStack {
                    if model.uploadBatches.isEmpty {
                        macDropzoneEmpty
                    } else {
                        ScrollView {
                            activity
                                .padding(.horizontal, 8)
                                .padding(.vertical, 6)
                        }
                        .background(MacTheme.wellSurface)
                    }

                    if targeted && targetIsReady && !model.uploadBatches.isEmpty {
                        ZStack {
                            UPicTheme.brandAzure.opacity(0.10)
                            VStack(spacing: 10) {
                                UPicCloudMark(size: 50)
                                Text(L10n.tr("松开即可上传"))
                                    .font(.headline)
                            }
                            .padding(.horizontal, 28)
                            .padding(.vertical, 20)
                            .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
                            .overlay {
                                RoundedRectangle(cornerRadius: 16, style: .continuous)
                                    .strokeBorder(UPicTheme.brandAzure.opacity(0.4), lineWidth: 1.5)
                            }
                        }
                        .allowsHitTesting(false)
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
            .clipShape(RoundedRectangle(cornerRadius: MacTheme.cardRadius, style: .continuous))
            .macFlagshipCard(radius: MacTheme.cardRadius)
            .padding(.horizontal, MacTheme.pageHorizontalPadding)

            HStack(spacing: 12) {
                if let notice = model.uploadNotice {
                    HStack(spacing: 6) {
                        Image(systemName: "info.circle.fill")
                            .foregroundStyle(UPicTheme.brandAzure)
                        Text(notice).lineLimit(1).help(notice)
                        Button {
                            model.uploadNotice = nil
                        } label: {
                            Image(systemName: "xmark.circle.fill")
                                .foregroundStyle(.tertiary)
                        }
                        .buttonStyle(MacIconButtonStyle(shape: .circle, minSize: 22))
                        .help(L10n.tr("关闭"))
                        .accessibilityLabel(L10n.tr("关闭"))
                        .accessibilityIdentifier("upload.notice.dismiss")
                    }
                    .accessibilityElement(children: .contain)
                    .accessibilityIdentifier("upload.notice")
                }
                if !model.jobs.isEmpty {
                    let summary = UploadQueueSummary(jobs: model.jobs)
                    if model.uploadNotice == nil || summary.needsAttention {
                        HStack(spacing: 6) {
                            if summary.active > 0 {
                                ProgressView().controlSize(.mini)
                            } else {
                                Circle()
                                    .fill(summary.failed > 0 ? Color.red : (summary.needsAttention ? Color.orange : Color.green))
                                    .frame(width: 6, height: 6)
                            }
                            Text(summary.text)
                                .lineLimit(2)
                                .help(summary.text)
                        }
                        .layoutPriority(1)
                    }
                }
                Spacer()
                if !model.preferences.customOutputTemplates.isEmpty {
                    Menu {
                        ForEach(model.preferences.customOutputTemplates) { preset in
                            Button {
                                guard let generation = model.snapshotGeneration else { return }
                                Task {
                                    await model.updatePreferences(
                                        changes: [.outputFormat(.custom), .outputTemplate(preset.template)],
                                        expectedGeneration: generation
                                    )
                                }
                            } label: {
                                if model.preferences.outputFormat == .custom
                                    && model.preferences.outputTemplate.utf8.elementsEqual(preset.template.utf8) {
                                    Label(preset.name, systemImage: "checkmark")
                                } else {
                                    Text(preset.name)
                                }
                            }
                        }
                    } label: {
                        Label(L10n.tr("模板预设"), systemImage: "text.badge.star")
                    }
                    .menuStyle(.borderlessButton)
                    .fixedSize()
                    .controlSize(.small)
                    .disabled(model.snapshotGeneration == nil)
                }
                Picker(L10n.tr("链接格式"), selection: Binding(
                    get: { model.preferences.outputFormat },
                    set: { format in
                        guard let generation = model.snapshotGeneration else { return }
                        Task { await model.updatePreferences(changes: [.outputFormat(format)], expectedGeneration: generation) }
                    })) {
                        ForEach(OutputFormat.allCases, id: \.self) { Text($0.label).tag($0) }
                    }.fixedSize().controlSize(.small).disabled(model.snapshotGeneration == nil)
            }
            .font(.caption)
            .foregroundStyle(.secondary)
            .padding(.horizontal, MacTheme.pageHorizontalPadding)
            .frame(height: 46)
        }
        .background(MacCanvasBackground())
        .focusable()
        .focusEffectDisabled()
        .focused($uploadFocused)
        .onAppear { uploadFocused = true }
        .onPasteCommand(of: [.fileURL, .image, .url, .plainText]) { _ in
            guard targetIsReady, !showingRemoteURLSheet, model.modalErrorPresenterCount == 0 else { return }
            pasteClipboard()
        }
        .onDrop(of: [.fileURL, .image], isTargeted: $targeted) { providers in
            let selection = model.captureUploadSelection()
            guard !model.isPreparingFileSelection, selection != nil || providers.contains(where: {
                $0.hasItemConformingToTypeIdentifier(UTType.fileURL.identifier)
            }) else { return false }
            Task { await receiveMacDrop(providers, selection: selection) }
            return true
        }
    }

    private func receiveMacDrop(_ providers: [NSItemProvider], selection: UploadSelection?) async {
        var uploads: [URL] = []
        var temporary: [URL] = []
        defer { SharedFiles.cleanUp(temporary) }
        do {
            for provider in providers {
                try Task.checkCancellation()
                if provider.hasItemConformingToTypeIdentifier(UTType.fileURL.identifier) {
                    // Keep the Finder URL alive for plugin installation after this drop returns.
                    let url = try await Self.droppedFileURL(provider)
                    if model.requestExternalPluginInstall(url) == nil { uploads.append(url) }
                } else if provider.hasItemConformingToTypeIdentifier(UTType.image.identifier) {
                    let files = try await SharedFiles.receive(providers: [provider])
                    temporary.append(contentsOf: files)
                    uploads.append(contentsOf: files)
                }
            }
            guard !uploads.isEmpty else { return }
            guard let selection else {
                model.error = L10n.tr("请先选择一个就绪的上传目标。")
                return
            }
            await model.upload(uploads, to: selection.destination, expectedGeneration: selection.generation)
        } catch is CancellationError {
            return
        } catch {
            model.error = L10n.tr("无法读取拖入的文件，请重新拖入或使用选择文件。")
        }
    }

    static func droppedFileURL(_ provider: NSItemProvider) async throws -> URL {
        try await withCheckedThrowingContinuation { continuation in
            provider.loadItem(forTypeIdentifier: UTType.fileURL.identifier) { item, error in
                let url = (item as? URL) ?? (item as? Data).flatMap { URL(dataRepresentation: $0, relativeTo: nil) }
                guard error == nil, let url, url.isFileURL else {
                    continuation.resume(throwing: CocoaError(.fileReadUnknown))
                    return
                }
                continuation.resume(returning: url)
            }
        }
    }

    private var macDropzoneEmpty: some View {
        let activeDrop = targeted && targetIsReady && !model.isPreparingFileSelection
        return VStack(spacing: 14) {
            MacTintedBadge(
                symbol: activeDrop ? "arrow.down.doc.fill" : "icloud.and.arrow.up",
                color: targetIsReady ? UPicTheme.brandAzure : .secondary,
                size: 54
            )
            VStack(spacing: 5) {
                Text(activeDrop ? L10n.tr("松开即可上传") : L10n.tr("将文件拖到这里"))
                    .font(.headline)
                    .foregroundStyle(.primary)
                Text(L10n.tr("支持拖入图片与任意格式文件，也可直接粘贴或截图上传。"))
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)
            }
            HStack(spacing: 8) {
                MacMetadataPill(text: "⌘O", symbol: "folder")
                if let pasteKey = MacKeyboardShortcuts.shared.displayText(for: .paste) {
                    MacMetadataPill(text: pasteKey, symbol: "doc.on.clipboard")
                }
                if let shotKey = MacKeyboardShortcuts.shared.displayText(for: .screenshot) {
                    MacMetadataPill(text: shotKey, symbol: "camera.viewfinder")
                }
            }
            .padding(.top, 2)
        }
        .opacity(targetIsReady ? 1.0 : 0.62)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .padding(24)
        .background(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .fill(activeDrop ? AnyShapeStyle(UPicTheme.subtleBrandTint) : AnyShapeStyle(Color.clear))
        )
        .overlay {
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .strokeBorder(
                    activeDrop ? UPicTheme.brandAzure.opacity(0.6) : Color.primary.opacity(0.11),
                    style: StrokeStyle(lineWidth: activeDrop ? 1.5 : 1, dash: [6, 5])
                )
        }
        .padding(16)
        .background(MacTheme.wellSurface)
        .animation(.easeOut(duration: 0.16), value: activeDrop)
    }

    private func macTargetIssuePill(_ title: String) -> some View {
        HStack(spacing: 5) {
            Image(systemName: "exclamationmark.triangle.fill")
                .font(.caption2.weight(.semibold))
            Text(title)
                .font(.caption.weight(.medium))
        }
        .foregroundStyle(.orange)
        .padding(.horizontal, 10)
        .padding(.vertical, 5)
        .background(Color.orange.opacity(0.12), in: Capsule())
    }

    private var activity: some View {
        let currentBatches = model.uploadBatches
        let lastBatchID = currentBatches.last?.id
        return LazyVStack(alignment: .leading, spacing: 0) {
            ForEach(currentBatches) { batch in
                UploadBatchView(
                    model: model,
                    batch: batch,
                    onSelectRecord: { record in
                        previewRecord = nil
                        detailRecord = record
                    },
                    onPreviewRecord: { record in
                        detailRecord = nil
                        previewRecord = record
                    }
                )
                if batch.id != lastBatchID {
                    Divider()
                        .padding(.horizontal, 8)
                }
            }
        }
    }
    #endif
}

#if os(iOS)
private struct IOSLocalDropTargetModifier: ViewModifier {
    let enabled: Bool
    let model: AppModel
    let coordinator: IOSAppDropCoordinator
    let hasBlockingModal: @MainActor () -> Bool

    func body(content: Content) -> some View {
        if enabled {
            content
                .modifier(
                    IOSNativeDropTargetModifier(
                        enabled: true,
                        model: model,
                        coordinator: coordinator,
                        hasBlockingModal: hasBlockingModal,
                        switchToUpload: {}
                    )
                )
                .onDisappear { coordinator.cancel() }
        } else {
            content
        }
    }
}

/// Keep preparation feedback compact, visible at all text sizes, and cancellation local.
struct UploadPreparationRow: View {
    let title: String
    var subtitle: String? = nil
    let identifier: String
    let cancel: () -> Void
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    var body: some View {
        Group {
            if dynamicTypeSize.isAccessibilitySize {
                VStack(alignment: .leading, spacing: 12) {
                    status
                    cancelButton.frame(maxWidth: .infinity, alignment: .trailing)
                }
            } else {
                HStack(spacing: 12) {
                    status
                    Spacer(minLength: 8)
                    cancelButton
                }
            }
        }.accessibilityElement(children: .contain).accessibilityIdentifier(identifier)
    }

    private var status: some View {
        HStack(alignment: .center, spacing: 12) {
            ZStack {
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .fill(UPicTheme.brandAzure.opacity(0.12))
                    .frame(width: 36, height: 36)
                ProgressView()
                    .controlSize(.small)
                    .tint(UPicTheme.brandAzure)
            }
            .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 3) {
                Text(title)
                    .font(.subheadline.weight(.semibold))
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityIdentifier(identifier + ".status")
                if let subtitle {
                    Text(subtitle)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
    }

    private var cancelButton: some View {
        Button(action: cancel) {
            Text(L10n.tr("取消"))
                .font(.subheadline.weight(.medium))
                .foregroundStyle(Color.secondary)
                .fixedSize()
                .padding(.horizontal, 14)
                .padding(.vertical, 7)
                .background(Color.primary.opacity(0.065), in: Capsule())
                .frame(minWidth: 44, minHeight: 44)
                .contentShape(Rectangle())
        }
        .buttonStyle(UPicTactileButtonStyle(.compactPill, shape: .capsule, haptic: .warning))
        .fixedSize()
        .accessibilityIdentifier(identifier + ".cancel")
    }
}
#endif

@MainActor
enum UploadOutputFormatting {
    static func suffix(for job: UploadJob, model: AppModel) -> String {
        job.destination.urlSuffix.isEmpty
            ? (model.destinations.first(where: { $0.id == job.destination.id })?.urlSuffix ?? "")
            : job.destination.urlSuffix
    }

    static func render(url: String, for job: UploadJob, format: OutputFormat,
                       customTemplate: String? = nil, model: AppModel) -> String {
        let template = customTemplate ?? model.preferences.outputTemplate
        return format.render(
            url: url,
            filename: job.filename,
            template: template,
            encodeURLPath: model.preferences.encodeURLPath,
            urlSuffix: suffix(for: job, model: model)
        )
    }

    static func renderBatch(_ jobs: [UploadJob], format: OutputFormat,
                            customTemplate: String? = nil, model: AppModel) -> String {
        jobs.compactMap { job in
            job.resultURL.map { render(url: $0, for: job, format: format, customTemplate: customTemplate, model: model) }
        }.joined(separator: "\n")
    }
}

private struct UploadCopyFormatMenuItems: View {
    let presets: [OutputTemplatePreset]
    let copyFormat: (OutputFormat, String?) -> Void

    var body: some View {
        Button("URL") { copyFormat(.url, nil) }
        Button("Markdown") { copyFormat(.markdown, nil) }
        Button("HTML") { copyFormat(.html, nil) }
        Button(L10n.tr("自定义模板")) { copyFormat(.custom, nil) }
        if !presets.isEmpty {
            Divider()
            ForEach(presets) { preset in
                Button(preset.name) { copyFormat(.custom, preset.template) }
            }
        }
    }
}

private struct UploadCopyAsMenuButton: View {
    let filename: String
    let identifier: String
    let presets: [OutputTemplatePreset]
    let copyFormat: (OutputFormat, String?) -> Bool
    @State private var copyRevision = 0
    @State private var copySuccessRevision = 0
    @State private var copied = false

    var body: some View {
        Menu {
            UploadCopyFormatMenuItems(presets: presets) { format, customTemplate in
                copyRevision += 1
                let succeeded = copyFormat(format, customTemplate)
                copied = succeeded
                if succeeded { copySuccessRevision += 1 }
            }
        } label: {
            #if os(iOS)
            Image(systemName: copied ? "checkmark" : "chevron.down.circle")
                .font(.body)
                .foregroundStyle(copied ? Color.green : Color.secondary)
                .contentTransition(.symbolEffect(.replace))
                .frame(minWidth: 44, minHeight: 44)
                .contentShape(Rectangle())
            #else
            Image(systemName: copied ? "checkmark" : "chevron.down")
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(copied ? .green : .secondary)
                .contentTransition(.symbolEffect(.replace))
                .frame(width: 22, height: 28)
                .contentShape(Rectangle())
            #endif
        }
        #if os(iOS)
        .tint(copied ? Color.green : Color.secondary)
        .menuStyle(.borderlessButton)
        .menuIndicator(.hidden)
        .upicSensoryFeedback(.success, trigger: copySuccessRevision)
        #else
        .menuStyle(.button)
        .buttonStyle(MacMenuPressStyle(cornerRadius: 6, hoverTint: nil))
        .menuIndicator(.hidden)
        #endif
        .fixedSize()
        .help(copied ? L10n.tr("已复制") : L10n.tr("复制为"))
        .accessibilityLabel(copied ? L10n.tr("已复制") : L10n.tr("复制为"))
        .accessibilityHint(filename)
        .accessibilityIdentifier(identifier)
        .task(id: copyRevision) {
            guard copied else { return }
            do { try await Task.sleep(for: .seconds(2)) } catch { return }
            copied = false
        }
    }
}

struct UploadQueueSummary {
    private(set) var active = 0
    private(set) var succeeded = 0
    private(set) var failed = 0
    private(set) var uncertain = 0
    private(set) var cancelled = 0

    init(jobs: [UploadJob]) {
        for job in jobs {
            switch job.state {
            case .succeeded: succeeded += 1
            case .failed: failed += 1
            case .uncertain: uncertain += 1
            case .cancelled: cancelled += 1
            default: active += 1
            }
        }
    }

    var needsAttention: Bool { failed + uncertain + cancelled > 0 }

    var text: String {
        var parts: [String] = []
        if active > 0 {
            parts.append(active == 1 ? L10n.tr("正在上传 1 个文件…") : L10n.tr("正在上传 \(active) 个文件…"))
        }
        for (state, count) in [(UploadState.failed, failed), (.uncertain, uncertain),
                               (.cancelled, cancelled), (.succeeded, succeeded)] where count > 0 {
            parts.append(state.label + " " + String(count))
        }
        return parts.joined(separator: " · ")
    }
}

struct UploadBatch: Identifiable, Equatable {
    let id: UUID
    let jobs: [UploadJob]
    let createdAt: Date
    let successfulJobs: [UploadJob]

    init(id: UUID, jobs: [UploadJob]) {
        self.id = id
        self.jobs = jobs
        self.createdAt = jobs.map(\.createdAt).min() ?? .distantPast
        self.successfulJobs = jobs.filter { $0.state == .succeeded && $0.resultURL != nil }
    }

    static func group(_ jobs: [UploadJob]) -> [UploadBatch] {
        Dictionary(grouping: jobs, by: \.batchID).map { id, jobs in
            UploadBatch(id: id, jobs: jobs.sorted {
                if $0.position != $1.position { return $0.position < $1.position }
                if $0.createdAt != $1.createdAt { return $0.createdAt < $1.createdAt }
                return $0.id.uuidString < $1.id.uuidString
            })
        }.sorted {
            $0.createdAt == $1.createdAt ? $0.id.uuidString < $1.id.uuidString : $0.createdAt > $1.createdAt
        }
    }
}

private struct UploadBatchView: View {
    let model: AppModel
    let batch: UploadBatch
    let onSelectRecord: (UploadRecord) -> Void
    let onPreviewRecord: (UploadRecord) -> Void
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @State private var copiedBatch = false
    @State private var copyBatchRevision = 0
    @State private var copyBatchSuccessRevision = 0
    private var accessibleLayout: Bool {
        #if os(iOS)
        dynamicTypeSize.isAccessibilitySize
        #else
        false
        #endif
    }
    private var output: String {
        batch.successfulJobs.compactMap { job in
            job.resultURL.map { model.output(url: $0, for: job) }
        }.joined(separator: "\n")
    }

    var body: some View {
        let firstJobID = batch.jobs.first?.id
        LazyVStack(alignment: .leading, spacing: 0) {
            if batch.jobs.count > 1 {
                Group {
                    if accessibleLayout {
                        VStack(alignment: .leading, spacing: 6) {
                            Text(batch.jobs.first?.destination.name ?? L10n.tr("上传"))
                                .fixedSize(horizontal: false, vertical: true)
                            HStack {
                                Text(batch.createdAt, format: .dateTime.hour().minute())
                                    .monospacedDigit()
                                    .foregroundStyle(.secondary)
                                Spacer()
                                batchActions
                            }
                        }
                    } else {
                        HStack(spacing: 6) {
                            Text(batch.jobs.first?.destination.name ?? L10n.tr("上传"))
                                .lineLimit(1)
                            Text(batch.createdAt, format: .dateTime.hour().minute())
                                .monospacedDigit()
                                .fixedSize()
                                .foregroundStyle(.secondary)
                            Spacer(minLength: 8)
                            batchActions
                        }
                    }
                }
                .font(.caption)
                #if os(macOS)
                .padding(.horizontal, 8)
                .padding(.top, 4)
                .padding(.bottom, 6)
                #else
                .padding(.top, 2)
                .padding(.bottom, 6)
                #endif
            }
            ForEach(batch.jobs) { job in
                if job.id != firstJobID {
                    #if os(macOS)
                    Divider()
                        .padding(.leading, 52)
                        .padding(.horizontal, 8)
                    #else
                    Divider()
                        .padding(.leading, accessibleLayout ? 0 : 56)
                    #endif
                }
                JobRow(
                    model: model,
                    job: job,
                    onSelectRecord: onSelectRecord,
                    onPreviewRecord: onPreviewRecord
                )
            }
        }
        .padding(.vertical, 2)
        .task(id: copyBatchRevision) {
            guard copiedBatch else { return }
            do { try await Task.sleep(for: .seconds(2)) } catch { return }
            copiedBatch = false
        }
    }

    @ViewBuilder private var batchActions: some View {
        if batch.successfulJobs.count > 1 {
            Button(copiedBatch ? L10n.tr("已复制") : L10n.tr("复制全部链接"),
                   systemImage: copiedBatch ? "checkmark" : "doc.on.doc") {
                copyBatchRevision += 1
                copiedBatch = model.copy(output)
                if copiedBatch { copyBatchSuccessRevision += 1 }
            }
            .buttonStyle(.bordered)
            .controlSize(.small)
            .fixedSize()
            .accessibilityIdentifier("upload.copyAll")
            Menu {
                Menu {
                    UploadCopyFormatMenuItems(presets: model.preferences.customOutputTemplates) { format, customTemplate in
                        copyBatchRevision += 1
                        let succeeded = model.copy(
                            UploadOutputFormatting.renderBatch(
                                batch.successfulJobs,
                                format: format,
                                customTemplate: customTemplate,
                                model: model
                            )
                        )
                        copiedBatch = succeeded
                        if succeeded { copyBatchSuccessRevision += 1 }
                    }
                } label: {
                    Label(L10n.tr("复制全部为"), systemImage: "doc.on.clipboard")
                }
                ShareLink(item: output) { Label(L10n.tr("分享链接"), systemImage: "square.and.arrow.up") }
            } label: {
                #if os(iOS)
                Image(systemName: "ellipsis.circle")
                    .font(.body)
                    .foregroundStyle(.secondary)
                    .contentTransition(.symbolEffect(.replace))
                    .frame(minWidth: 44, minHeight: 44)
                    .contentShape(Rectangle())
                #else
                Image(systemName: "ellipsis.circle")
                    .foregroundStyle(.secondary)
                    .contentTransition(.symbolEffect(.replace))
                    .frame(width: 24, height: 22)
                    .contentShape(Rectangle())
                #endif
            }
            #if os(iOS)
            .tint(.secondary)
            .menuStyle(.borderlessButton)
            .upicSensoryFeedback(.success, trigger: copyBatchSuccessRevision)
            #else
            .menuStyle(.button)
            .buttonStyle(MacMenuPressStyle(cornerRadius: 6, hoverTint: nil))
            .menuIndicator(.hidden)
            #endif
            .fixedSize()
            .help(L10n.tr("批量操作"))
            .accessibilityLabel(L10n.tr("批量链接操作"))
        }
    }
}

private struct JobRow: View {
    let model: AppModel
    let job: UploadJob
    let onSelectRecord: (UploadRecord) -> Void
    let onPreviewRecord: (UploadRecord) -> Void
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    private var accessibleLayout: Bool {
        #if os(iOS)
        dynamicTypeSize.isAccessibilitySize
        #else
        false
        #endif
    }
    @State private var confirmRetry = false
    @State private var confirmOriginalConfiguration = false
    @State private var errorExpanded = false
    @State private var contextCopySuccessRevision = 0
    private var isFailedExpandableOnIOS: Bool {
        #if os(iOS)
        job.state == .failed && job.errorMessage != nil
        #else
        false
        #endif
    }
    private var currentTarget: Destination? { model.destinations.first { $0.id == job.destination.id } }
    private var currentTargetState: ConfigurationState? {
        currentTarget.map { model.configurationState(for: $0) }
    }
    private var activePluginVersion: String? {
        let pluginID = currentTarget?.pluginID ?? job.destination.pluginID
        return model.plugins.first { $0.manifest.id == pluginID }?.manifest.version
    }
    private var canUseCurrentTarget: Bool {
        UploadRetryPolicy.canRetryWithCurrentTarget(
            for: job,
            currentTarget: currentTarget,
            currentTargetState: currentTargetState,
            activePluginVersion: activePluginVersion
        )
    }
    private var fallbackReselectTarget: Destination? {
        if let selected = model.selectedDestination, model.configurationState(for: selected) == .ready {
            return selected
        }
        if let ready = model.destinations.first(where: { model.configurationState(for: $0) == .ready }) {
            return ready
        }
        return currentTarget ?? model.selectedDestination
    }
    private var retryNotice: String? {
        UploadRetryPolicy.notice(
            for: job,
            currentTarget: currentTarget,
            activePluginVersion: activePluginVersion,
            currentTargetReady: currentTargetState == .ready
        )
    }

    private func handlePrimaryTap(resolvedRecord: UploadRecord?) {
        if let record = resolvedRecord {
            onSelectRecord(record)
        } else if isFailedExpandableOnIOS {
            withAnimation { errorExpanded.toggle() }
        }
    }

    private func requestReselectFiles() {
        #if os(iOS)
        Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(350))
            model.requestFileSelection()
        }
        #else
        model.requestFileSelection()
        #endif
    }

    var body: some View {
        let existingRecord = model.existingRecord(for: job)
        let resolvedRecord = UploadJobRecordResolver.resolvedRecord(for: job, existingRecord: existingRecord)
        let supportsPrimaryRowTap = resolvedRecord != nil || isFailedExpandableOnIOS
        let compressionPresentation = CompressionSavingsFormatter.summary(for: job)
        Group {
            if accessibleLayout {
                VStack(alignment: .leading, spacing: 12) {
                    VStack(alignment: .leading, spacing: 12) {
                        HStack(spacing: 12) {
                            thumbnail(existingRecord: existingRecord)
                            #if os(iOS)
                            iosJobStateBadge
                            #else
                            Text(job.state.label).font(.caption).foregroundStyle(.secondary)
                            #endif
                        }
                        filename
                        #if os(iOS)
                        if let savings = compressionPresentation {
                            VStack(alignment: .leading, spacing: 4) {
                                Text(savings.sizeTransition)
                                    .font(.caption)
                                    .monospacedDigit()
                                    .foregroundStyle(.secondary)
                                    .fixedSize(horizontal: false, vertical: true)
                                iosCompressionBadge(savings)
                            }
                        }
                        #endif
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .contentShape(Rectangle())
                    .modifier(JobRowTapModifier(enabled: supportsPrimaryRowTap) {
                        handlePrimaryTap(resolvedRecord: resolvedRecord)
                    })
                    details
                    action.frame(minWidth: 44, minHeight: 44)
                        .frame(maxWidth: .infinity, alignment: .trailing)
                }
            } else {
                VStack(alignment: .leading, spacing: 4) {
                    HStack(spacing: 12) {
                        HStack(spacing: 12) {
                            thumbnail(existingRecord: existingRecord)
                            VStack(alignment: .leading, spacing: 4) {
                                filename
                                #if os(macOS)
                                HStack(spacing: 6) {
                                    Text(job.destination.name)
                                        .lineLimit(1)
                                    Text("·")
                                    Text(job.createdAt, format: .dateTime.hour().minute())
                                        .monospacedDigit()
                                        .fixedSize()
                                    if let savings = compressionPresentation {
                                        Text("·")
                                        Text(savings.sizeTransition)
                                            .monospacedDigit()
                                            .lineLimit(1)
                                            .fixedSize()
                                        MacMetadataPill(
                                            text: savings.compactPercent,
                                            symbol: "arrow.down.right.and.arrow.up.left",
                                            tint: .green,
                                            prominent: true
                                        )
                                        .monospacedDigit()
                                        .fixedSize()
                                        .accessibilityElement(children: .combine)
                                        .accessibilityLabel(savings.full)
                                        .accessibilityIdentifier("upload.job.savings.\(job.id.uuidString)")
                                    }
                                }.font(.caption).foregroundStyle(.secondary)
                                #else
                                if let savings = compressionPresentation {
                                    ViewThatFits(in: .horizontal) {
                                        HStack(spacing: 6) {
                                            iosJobStateBadge.fixedSize()
                                            iosCompressionBadge(savings)
                                        }
                                        VStack(alignment: .leading, spacing: 4) {
                                            iosJobStateBadge.fixedSize()
                                            iosCompressionBadge(savings)
                                        }
                                    }
                                } else {
                                    iosJobStateBadge
                                }
                                #endif
                            }
                            Spacer(minLength: 12)
                            #if os(macOS)
                            if job.state == .succeeded {
                                MacMetadataPill(text: L10n.tr("已完成"), symbol: "checkmark.circle.fill", tint: .green, prominent: true)
                                    .fixedSize()
                            } else if job.state == .failed {
                                MacMetadataPill(text: job.state.label, symbol: "exclamationmark.circle.fill", tint: .red, prominent: true)
                                    .fixedSize()
                            } else if job.state == .cancelled || job.state == .uncertain {
                                MacMetadataPill(text: job.state.label, symbol: "exclamationmark.triangle.fill", tint: .orange, prominent: true)
                                    .fixedSize()
                            } else {
                                MacMetadataPill(text: job.state.label, tint: UPicTheme.brandAzure, prominent: true)
                                    .fixedSize()
                            }
                            #endif
                        }
                        #if os(macOS)
                        .padding(.trailing, supportsPrimaryRowTap ? 4 : 0)
                        #endif
                        .contentShape(Rectangle())
                        .modifier(JobRowTapModifier(enabled: supportsPrimaryRowTap) {
                            handlePrimaryTap(resolvedRecord: resolvedRecord)
                        })
                        action
                    }
                    // Details follow the file identity without reserving the
                    // action column for the entire expanded paragraph.
                    #if os(iOS)
                    details.padding(.leading, 56)
                    #else
                    details.padding(.leading, 52)
                    #endif
                }
            }
        }.buttonStyle(.borderless)
            .frame(maxWidth: .infinity, alignment: .leading)
            .accessibilityElement(children: .contain)
            .accessibilityIdentifier("upload.job.\(job.id.uuidString)")
            .modifier(JobRowDetailAccessibilityActionModifier(record: resolvedRecord, onSelect: onSelectRecord))
            #if os(macOS)
            .padding(.horizontal, 8)
            .padding(.vertical, 8)
            .frame(maxWidth: .infinity, alignment: .leading)
            .contentShape(Rectangle())
            #else
            .padding(.vertical, 6)
            .frame(maxWidth: .infinity, alignment: .leading)
            .contentShape(Rectangle())
            #endif
            .upicSensoryFeedback(.success, trigger: contextCopySuccessRevision)
        .contextMenu {
            if let record = resolvedRecord {
                if HistoryPreviewRequest.supports(record) {
                    Button(L10n.tr("预览图片"), systemImage: "photo") {
                        onPreviewRecord(record)
                    }
                }
                Button(L10n.tr("查看详情"), systemImage: "info.circle") {
                    onSelectRecord(record)
                }
                if job.resultURL != nil { Divider() }
            }
            if let url = job.resultURL {
                Button(L10n.tr("复制链接"), systemImage: "doc.on.doc") {
                    if model.copy(model.output(url: url, for: job)) {
                        contextCopySuccessRevision += 1
                    }
                }
                Menu {
                    UploadCopyFormatMenuItems(presets: model.preferences.customOutputTemplates) { format, customTemplate in
                        if model.copy(
                            UploadOutputFormatting.render(
                                url: url,
                                for: job,
                                format: format,
                                customTemplate: customTemplate,
                                model: model
                            )
                        ) {
                            contextCopySuccessRevision += 1
                        }
                    }
                } label: {
                    Label(L10n.tr("复制为"), systemImage: "doc.on.clipboard")
                }
                ShareLink(item: model.output(url: url, for: job)) { Label(L10n.tr("分享链接"), systemImage: "square.and.arrow.up") }
            }
            if job.state.isTerminal {
                if job.resultURL != nil || resolvedRecord != nil { Divider() }
                Button(L10n.tr("移除本机任务"), role: .destructive) {
                    guard let generation = model.snapshotGeneration else { return }
                    Task { do { try await model.uploader.discard(job.id, expectedGeneration: generation); await model.refresh() } catch { model.error = error.localizedDescription } }
                }
            }
        }
        .confirmationDialog(L10n.tr("远端可能已经有这个文件。确认重新上传？"), isPresented: $confirmRetry) {
            if canUseCurrentTarget {
                Button(L10n.tr("使用新配置重试")) { retry(true, useCurrentDestination: true) }
                Button(L10n.tr("使用原配置")) { retry(true, useCurrentDestination: false) }
            } else if retryNotice != nil {
                Button(L10n.tr("使用原配置")) { retry(true, useCurrentDestination: false) }
                if let reselectTarget = fallbackReselectTarget {
                    Button(L10n.tr("重新选择文件…")) {
                        model.selectedDestinationID = reselectTarget.id
                        requestReselectFiles()
                    }
                }
            } else {
                Button(L10n.tr("仍然重新上传")) { retry(true, useCurrentDestination: false) }
            }
            Button(L10n.tr("取消"), role: .cancel) { }
        } message: { Text(L10n.tr("请先检查存储服务中的文件。重试可能产生重复文件。") + (retryNotice.map { "\n\n" + $0 } ?? "")) }
        .alert(L10n.tr("重试上传"), isPresented: $confirmOriginalConfiguration) {
            if canUseCurrentTarget {
                Button(L10n.tr("使用新配置重试")) { retry(false, useCurrentDestination: true) }
                Button(L10n.tr("使用原配置")) { retry(false, useCurrentDestination: false) }
            } else {
                Button(L10n.tr("使用原配置")) { retry(false, useCurrentDestination: false) }
                if let reselectTarget = fallbackReselectTarget {
                    Button(L10n.tr("重新选择文件…")) {
                        model.selectedDestinationID = reselectTarget.id
                        requestReselectFiles()
                    }
                }
            }
            Button(L10n.tr("取消"), role: .cancel) { }
        } message: { Text(retryNotice ?? L10n.tr("这项任务会使用入队时的配置与插件版本。")) }
    }

    #if os(iOS)
    private var iosJobStateColor: Color {
        switch job.state {
        case .succeeded: .green
        case .failed: .red
        case .cancelled, .uncertain: .orange
        case .queued, .preparing, .uploading, .finishing: UPicTheme.brandAzure
        }
    }

    private var iosJobStateSymbol: String? {
        switch job.state {
        case .succeeded: "checkmark.circle.fill"
        case .failed: "exclamationmark.circle.fill"
        case .cancelled, .uncertain: "exclamationmark.triangle.fill"
        case .queued, .preparing, .uploading, .finishing: nil
        }
    }

    private var iosJobStateBadge: some View {
        HStack(spacing: 4) {
            if let symbol = iosJobStateSymbol {
                Image(systemName: symbol)
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(iosJobStateColor)
            } else {
                Circle()
                    .fill(iosJobStateColor)
                    .frame(width: 6, height: 6)
            }
            Text(job.state.label)
                .font(.caption.weight(.medium))
                .foregroundStyle(job.state == .failed ? .red : .secondary)
                .lineLimit(1)
        }
    }

    private func iosCompressionBadge(_ savings: CompressionSavingsFormatter.Summary) -> some View {
        IOSMetadataPill(
            text: savings.compactPercent,
            symbol: "arrow.down.right.and.arrow.up.left",
            tint: .green,
            prominent: true
        )
        .monospacedDigit()
        .fixedSize()
        .accessibilityElement(children: .combine)
        .accessibilityLabel(savings.full)
        .accessibilityIdentifier("upload.job.savings.\(job.id.uuidString)")
    }
    #endif

    private func thumbnail(existingRecord: UploadRecord?) -> some View {
        Group {
            if let record = existingRecord {
                ThumbnailView(model: model, record: record, maxPixelSize: 120)
            } else {
                #if os(iOS)
                Image(systemName: job.state == .failed ? "exclamationmark.triangle.fill" : "doc.fill")
                    .font(.system(size: 18, weight: .semibold))
                    .foregroundStyle(job.state == .failed ? .red : UPicTheme.brandAzure)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .background(job.state == .failed ? Color.red.opacity(0.12) : UPicTheme.elevatedSurface)
                #else
                Image(systemName: job.state == .failed ? "exclamationmark.triangle.fill" : "doc.fill")
                    .font(.system(size: 16, weight: .semibold))
                    .foregroundStyle(job.state == .failed ? .red : UPicTheme.brandAzure)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .background(job.state == .failed ? Color.red.opacity(0.11) : UPicTheme.brandAzure.opacity(0.09))
                #endif
            }
        }
        #if os(iOS)
        .frame(width: 44, height: 44)
        .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
        #else
        .frame(width: 40, height: 40)
        .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .strokeBorder(Color.primary.opacity(0.08), lineWidth: 0.5)
        }
        #endif
    }

    private var filename: some View {
        Text(job.filename)
            .foregroundStyle(.primary)
            #if os(iOS)
            .font(.subheadline.weight(.medium))
            #else
            .font(.callout.weight(.medium))
            #endif
            .lineLimit(accessibleLayout ? nil : 1).truncationMode(.middle)
            .fixedSize(horizontal: false, vertical: accessibleLayout)
            .accessibilityIdentifier("upload.job.filename.\(job.id.uuidString)")
    }

    @ViewBuilder private var details: some View {
        if !job.state.isTerminal {
            ProgressView(value: job.progress)
                #if os(iOS)
                .tint(UPicTheme.brandAzure)
                #endif
        }
        if let error = job.errorMessage {
            let title = job.state == .failed ? L10n.tr("错误详情") : L10n.tr("详情")
            DisclosureGroup(title, isExpanded: $errorExpanded) {
                Text(error).textSelection(.enabled)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    #if os(iOS)
                    .padding(10)
                    .background(UPicTheme.elevatedSurface, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                    #else
                    .padding(10)
                    .background(
                        RoundedRectangle(cornerRadius: 8, style: .continuous)
                            .fill(job.state == .failed ? Color.red.opacity(0.065) : Color.primary.opacity(0.045))
                    )
                    #endif
                    .accessibilityIdentifier("upload.job.error.\(job.id.uuidString)")
            }
            .disclosureGroupStyle(ErrorDisclosureStyle(identifier: "upload.job.errorDisclosure.\(job.id.uuidString)", title: title))
            .font(.caption).foregroundStyle(.secondary)
        }
        if let retryNotice {
            Text(retryNotice).font(.caption).foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityIdentifier("upload.retry.configurationNotice")
        }
    }

    @ViewBuilder private var action: some View {
        if let url = job.resultURL {
            #if os(iOS)
            HStack(spacing: 0) {
                CopyLinkButton(filename: job.filename) { model.copy(model.output(url: url, for: job)) }
                UploadCopyAsMenuButton(
                    filename: job.filename,
                    identifier: "upload.job.copyAs.\(job.id.uuidString)",
                    presets: model.preferences.customOutputTemplates
                ) { format, customTemplate in
                    model.copy(
                        UploadOutputFormatting.render(
                            url: url,
                            for: job,
                            format: format,
                            customTemplate: customTemplate,
                            model: model
                        )
                    )
                }
            }
            #else
            HStack(spacing: 2) {
                CopyLinkButton(filename: job.filename) { model.copy(model.output(url: url, for: job)) }
                UploadCopyAsMenuButton(
                    filename: job.filename,
                    identifier: "upload.job.copyAs.\(job.id.uuidString)",
                    presets: model.preferences.customOutputTemplates
                ) { format, customTemplate in
                    model.copy(
                        UploadOutputFormatting.render(
                            url: url,
                            for: job,
                            format: format,
                            customTemplate: customTemplate,
                            model: model
                        )
                    )
                }
            }
            #endif
        } else if !job.state.isTerminal {
            Button {
                guard let generation = model.snapshotGeneration else { return }
                Task {
                    do { try await model.uploader.cancel(job.id, expectedGeneration: generation); await model.refresh() }
                    catch { model.error = error.localizedDescription }
                }
            } label: { actionLabel(L10n.tr("取消"), emphasized: false) }
            #if os(iOS)
            .buttonStyle(UPicTactileButtonStyle(.compactPill, shape: .capsule, haptic: .warning))
            #else
            .buttonStyle(MacPillButtonStyle(shape: .capsule, hoverTint: .secondary))
            #endif
            .accessibilityIdentifier("upload.job.cancel.\(job.id.uuidString)")
        } else {
            Button {
                if job.state == .failed {
                    if retryNotice != nil { confirmOriginalConfiguration = true } else { retry(false) }
                } else { confirmRetry = true }
            } label: { actionLabel(L10n.tr("重试"), emphasized: true) }
            #if os(iOS)
            .buttonStyle(UPicTactileButtonStyle(.compactPill, shape: .capsule, haptic: .lightImpact))
            #else
            .buttonStyle(MacPillButtonStyle(shape: .capsule, hoverTint: UPicTheme.brandAzure))
            #endif
            .accessibilityIdentifier("upload.job.retry.\(job.id.uuidString)")
        }
    }

    private func actionLabel(_ title: String, emphasized: Bool) -> some View {
        #if os(iOS)
        Text(title)
            .font(.subheadline.weight(.medium))
            .foregroundStyle(emphasized ? UPicTheme.brandAzure : Color.secondary)
            .padding(.horizontal, 12)
            .padding(.vertical, 6)
            .background(
                Capsule()
                    .fill(emphasized ? UPicTheme.brandAzure.opacity(0.12) : Color.primary.opacity(0.065))
            )
            .frame(minWidth: 44, minHeight: 44)
            .contentShape(Rectangle())
        #else
        Text(title)
            .font(.caption.weight(.medium))
            .foregroundStyle(emphasized ? UPicTheme.brandAzure : .secondary)
            .padding(.horizontal, 10)
            .padding(.vertical, 4)
            .background(
                Capsule(style: .continuous)
                    .fill(emphasized ? UPicTheme.brandAzure.opacity(0.12) : Color.primary.opacity(0.065))
            )
            .contentShape(Capsule(style: .continuous))
        #endif
    }

    private func retry(_ confirmed: Bool, useCurrentDestination: Bool = false) {
        guard let generation = model.snapshotGeneration else { return }
        Task {
            await model.retryUpload(
                job.id,
                acknowledgePossibleDuplicate: confirmed,
                useCurrentDestination: useCurrentDestination,
                expectedGeneration: generation
            )
        }
    }

    /// Several jobs share one List cell. Give each disclosure its own button
    /// instead of allowing the automatic list-row action to toggle its siblings.
    private struct ErrorDisclosureStyle: DisclosureGroupStyle {
        let identifier: String
        let title: String

        func makeBody(configuration: Configuration) -> some View {
            VStack(alignment: .leading, spacing: 4) {
                Button {
                    withAnimation { configuration.isExpanded.toggle() }
                } label: {
                    HStack(spacing: 8) {
                        configuration.label
                        Spacer(minLength: 8)
                        Image(systemName: configuration.isExpanded ? "chevron.down" : "chevron.forward")
                            .imageScale(.small)
                            .accessibilityHidden(true)
                    }
                    #if os(iOS)
                    .frame(minHeight: 44)
                    #else
                    .padding(.vertical, 3)
                    #endif
                    .contentShape(Rectangle())
                }
                #if os(iOS)
                .buttonStyle(.borderless)
                .upicSensoryFeedback(.selection, trigger: configuration.isExpanded)
                #else
                .buttonStyle(MacRowButtonStyle(cornerRadius: 6))
                #endif
                .accessibilityLabel(title)
                .accessibilityValue(configuration.isExpanded ? L10n.tr("已展开") : L10n.tr("已折叠"))
                .accessibilityIdentifier(identifier)
                if configuration.isExpanded { configuration.content }
            }
        }
    }
}

/// Feedback stays local to the action, so copying never interrupts navigation.
struct CopyLinkButton: View {
    let filename: String
    var showsTitle = false
    var elevatedBackdrop = false
    var prominent = false
    let action: () -> Bool
    @State private var copyRevision = 0
    @State private var copySuccessRevision = 0
    @State private var copied = false

    var body: some View {
        Group {
            #if os(iOS)
            if prominent {
                button.buttonStyle(UPicTactileButtonStyle(.primaryHero, cornerRadius: UPicTheme.tileRadius))
            } else if showsTitle {
                button.buttonStyle(.automatic)
            } else if elevatedBackdrop {
                button.buttonStyle(UPicFloatingGlassIconButtonStyle(diameter: 34, hitTargetSize: 44, tint: copied ? .green : nil))
            } else {
                button.buttonStyle(UPicTactileButtonStyle(.compactPill, shape: .circle))
            }
            #else
            if showsTitle && prominent {
                button.buttonStyle(.borderedProminent)
            } else if showsTitle {
                button.buttonStyle(.automatic)
            } else if elevatedBackdrop {
                button.buttonStyle(MacIconButtonStyle(shape: .circle, minSize: 30, elevated: true))
            } else {
                button.buttonStyle(MacIconButtonStyle(cornerRadius: 6))
            }
            #endif
        }
        .upicSensoryFeedback(.success, trigger: copySuccessRevision)
        .help(copied ? L10n.tr("已复制") : L10n.tr("复制链接"))
        .accessibilityLabel(copied ? L10n.tr("已复制") : L10n.tr("复制链接"))
        .accessibilityHint(filename)
        .task(id: copyRevision) {
            guard copied else { return }
            do { try await Task.sleep(for: .seconds(2)) } catch { return }
            copied = false
        }
    }

    private var button: some View {
        Button {
            copyRevision += 1
            let succeeded = action()
            copied = succeeded
            if succeeded { copySuccessRevision += 1 }
        } label: {
            Group {
                #if os(iOS)
                if prominent {
                    HStack(spacing: 8) {
                        Image(systemName: copied ? "checkmark.circle.fill" : "doc.on.doc.fill")
                            .font(.body.weight(.semibold))
                            .contentTransition(.symbolEffect(.replace))
                        Text(copied ? L10n.tr("已复制") : L10n.tr("复制链接"))
                            .font(.headline)
                    }
                    .foregroundStyle(.white)
                    .frame(maxWidth: .infinity, minHeight: 52)
                    .background(
                        RoundedRectangle(cornerRadius: UPicTheme.tileRadius, style: .continuous)
                            .fill(copied ? AnyShapeStyle(Color.green.gradient) : AnyShapeStyle(UPicTheme.brandGradient))
                    )
                    .overlay {
                        RoundedRectangle(cornerRadius: UPicTheme.tileRadius, style: .continuous)
                            .strokeBorder(.white.opacity(0.24), lineWidth: 1)
                    }
                    .shadow(color: (copied ? Color.green : UPicTheme.brandAzure).opacity(0.24), radius: 12, y: 5)
                    .animation(.snappy(duration: 0.2), value: copied)
                } else if showsTitle {
                    FormActionLabel(title: copied ? L10n.tr("已复制") : L10n.tr("复制链接"), symbol: copied ? "checkmark" : "doc.on.doc")
                } else if elevatedBackdrop {
                    Image(systemName: copied ? "checkmark" : "doc.on.doc")
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundStyle(copied ? .white : .primary)
                        .contentTransition(.symbolEffect(.replace))
                } else {
                    Image(systemName: copied ? "checkmark" : "doc.on.doc")
                        .foregroundStyle(copied ? Color.green : Color.secondary)
                        .contentTransition(.symbolEffect(.replace))
                        .frame(minWidth: 44, minHeight: 44)
                }
                #else
                if showsTitle {
                    Label(copied ? L10n.tr("已复制") : L10n.tr("复制链接"), systemImage: copied ? "checkmark" : "doc.on.doc")
                        .foregroundStyle(copied ? .green : .primary)
                } else if elevatedBackdrop {
                    Image(systemName: copied ? "checkmark" : "doc.on.doc")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(copied ? .green : .primary)
                        .contentTransition(.symbolEffect(.replace))
                        .frame(width: 30, height: 30)
                        .background(.thickMaterial, in: Circle())
                        .overlay { Circle().strokeBorder(.white.opacity(0.35), lineWidth: 0.5) }
                        .shadow(color: .black.opacity(0.14), radius: 3, y: 1)
                } else {
                    Image(systemName: copied ? "checkmark" : "doc.on.doc")
                        .foregroundStyle(copied ? .green : .secondary)
                        .contentTransition(.symbolEffect(.replace))
                        .frame(width: 28, height: 28)
                }
                #endif
            }
                .contentShape(Rectangle())
        }
    }
}

/// Downloads a public HTTP/HTTPS file via `RemoteURLDownloader` and enqueues it
/// for upload to the chosen destination. Never accepts local file paths.
struct RemoteURLUploadSheet: View {
    let model: AppModel
    var onRequirePro: (() -> Void)? = nil
    @Environment(\.dismiss) private var dismiss
    @State private var urlText = ""
    @State private var selectedTargetID: UUID?
    @State private var submitting = false
    @State private var submitTask: Task<Void, Never>?
    @State private var validationError: String?
    @State private var registeredErrorPresenter = false
    @State private var accountGeneration: UUID?
    #if os(iOS)
    @State private var pasteRevision = 0
    #endif

    init(model: AppModel, initialDestinationID: UUID?, onRequirePro: (() -> Void)? = nil) {
        self.model = model
        self.onRequirePro = onRequirePro
        _selectedTargetID = State(initialValue: initialDestinationID)
        _accountGeneration = State(initialValue: model.snapshotGeneration)
    }

    private var readyDestinations: [Destination] {
        model.destinations.filter { model.configurationState(for: $0) == .ready }
    }

    private var chosenDestination: Destination? {
        readyDestinations.first(where: { $0.id == selectedTargetID }) ?? readyDestinations.first
    }

    private var canSubmit: Bool {
        !submitting && !urlText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    var body: some View {
        content
            .onAppear {
                guard !registeredErrorPresenter else { return }
                registeredErrorPresenter = true
                model.modalErrorPresenterCount += 1
            }
            .onDisappear {
                submitTask?.cancel()
                submitTask = nil
                guard registeredErrorPresenter else { return }
                registeredErrorPresenter = false
                model.modalErrorPresenterCount = max(0, model.modalErrorPresenterCount - 1)
            }
            .onChange(of: urlText) { _, _ in validationError = nil }
            .onChange(of: model.snapshotGeneration) { _, _ in
                submitTask?.cancel()
                dismiss()
            }
    }

    private var content: some View {
        #if os(macOS)
        VStack(spacing: 0) {
            DesktopPanelHeader(title: L10n.tr("从网址上传"), symbol: "link.badge.plus")
            VStack(alignment: .leading, spacing: 14) {
                DesktopPanelGroup {
                    VStack(alignment: .leading, spacing: 8) {
                        HStack {
                            Text(L10n.tr("网络链接"))
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(.secondary)
                            Spacer()
                            Button(L10n.tr("粘贴"), systemImage: "doc.on.clipboard") {
                                pasteURLFromClipboard()
                            }
                            .buttonStyle(.bordered)
                            .controlSize(.small)
                            .disabled(submitting)
                            .accessibilityIdentifier("upload.remoteURL.paste")
                        }
                        TextField(L10n.tr("输入公开的 HTTP 或 HTTPS 链接"), text: $urlText,
                                  prompt: Text(verbatim: "https://example.com/image.png"))
                            .textFieldStyle(.roundedBorder)
                            .autocorrectionDisabled()
                            .disabled(submitting)
                            .onSubmit { if canSubmit { submit() } }
                            .accessibilityIdentifier("upload.remoteURL.field")
                        if let validationError {
                            Label(validationError, systemImage: "exclamationmark.circle.fill")
                                .font(.caption)
                                .foregroundStyle(.red)
                                .fixedSize(horizontal: false, vertical: true)
                                .accessibilityIdentifier("upload.remoteURL.error")
                        } else {
                            Text(L10n.tr("支持公开可访问的 HTTP/HTTPS 图片或文件链接，下载后自动上传到所选目标。"))
                                .font(.caption)
                                .foregroundStyle(.secondary)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    }
                }
                if readyDestinations.count > 1 {
                    DesktopPanelGroup {
                        HStack(spacing: 12) {
                            Text(L10n.tr("目标")).foregroundStyle(.secondary)
                            Spacer()
                            Picker(L10n.tr("目标"), selection: Binding(
                                get: { chosenDestination?.id },
                                set: { selectedTargetID = $0 }
                            )) {
                                ForEach(readyDestinations) { Text($0.name).tag(Optional($0.id)) }
                            }
                            .labelsHidden()
                            .frame(maxWidth: 220)
                            .disabled(submitting)
                            .accessibilityIdentifier("upload.remoteURL.destination")
                        }
                    }
                }
            }
            .padding(20)
            .background(MacCanvasBackground())

            DesktopPanelFooter {
                if submitting {
                    ProgressView().controlSize(.small)
                    Text(L10n.tr("正在下载并加入队列…"))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                Spacer(minLength: 0)
                Button(L10n.tr("取消")) {
                    submitTask?.cancel()
                    dismiss()
                }
                    .keyboardShortcut(.cancelAction)
                    .accessibilityIdentifier("upload.remoteURL.cancel")
                Button(L10n.tr("下载并上传")) { submit() }
                    .buttonStyle(.borderedProminent)
                    .tint(UPicTheme.brandAzure)
                    .keyboardShortcut(.defaultAction)
                    .disabled(!canSubmit)
                    .accessibilityIdentifier("upload.remoteURL.submit")
            }
        }
        .frame(width: 460)
        .background(Color(nsColor: .windowBackgroundColor))
        #else
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: IOSFormStyle.sectionSpacing) {
                    IOSFormSection {
                        IOSFormTextField(
                            L10n.tr("网络链接"),
                            text: $urlText,
                            symbol: "link",
                            example: "https://example.com/image.png",
                            keyboardType: .URL,
                            textContentType: .URL,
                            submitLabel: .go,
                            isDisabled: submitting,
                            errorMessage: validationError,
                            errorIdentifier: "upload.remoteURL.error",
                            help: validationError == nil
                                ? L10n.tr("支持公开可访问的 HTTP/HTTPS 图片或文件链接，下载后自动上传到所选目标。")
                                : nil,
                            accessibilityLabel: L10n.tr("输入公开的 HTTP 或 HTTPS 链接"),
                            accessibilityIdentifier: "upload.remoteURL.field",
                            onSubmit: { if canSubmit { submit() } }
                        ) {
                            Button {
                                pasteURLFromClipboard()
                            } label: {
                                Image(systemName: "doc.on.clipboard")
                                    .font(.system(size: 16, weight: .regular))
                                    .foregroundStyle(UPicTheme.brandAzure)
                                    .frame(width: 34, height: 34)
                                    .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            .upicSensoryFeedback(.lightImpact, trigger: pasteRevision)
                            .disabled(submitting)
                            .accessibilityLabel(L10n.tr("粘贴"))
                            .accessibilityIdentifier("upload.remoteURL.paste")
                        }
                    }

                    if readyDestinations.count > 1 {
                        IOSFormMenuPickerRow(
                            title: L10n.tr("目标"),
                            value: chosenDestination?.name ?? "",
                            symbol: "externaldrive",
                            accessibilityID: "upload.remoteURL.destination",
                            isStandalone: true
                        ) {
                            Picker(L10n.tr("目标"), selection: Binding(
                                get: { chosenDestination?.id },
                                set: { selectedTargetID = $0 }
                            )) {
                                ForEach(readyDestinations) { Text($0.name).tag(Optional($0.id)) }
                            }
                        }
                        .disabled(submitting)
                    }

                    if submitting {
                        IOSFormCard(radius: IOSFormStyle.fieldRadius) {
                            HStack(spacing: 12) {
                                ProgressView().tint(UPicTheme.brandAzure)
                                Text(L10n.tr("正在下载并加入队列…"))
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
            .navigationTitle(L10n.tr("从网址上传"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(L10n.tr("取消")) {
                        submitTask?.cancel()
                        dismiss()
                    }
                        .accessibilityIdentifier("upload.remoteURL.cancel")
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button(L10n.tr("上传")) { submit() }
                        .disabled(!canSubmit)
                        .accessibilityIdentifier("upload.remoteURL.submit")
                }
            }
        }
        #endif
    }

    private func pasteURLFromClipboard() {
        guard let value = AppModel.clipboardURLText() else {
            validationError = L10n.tr("剪贴板中没有链接。")
            return
        }
        validationError = nil
        urlText = value
        #if os(iOS)
        pasteRevision += 1
        #endif
    }

    private func submit() {
        guard !submitting else { return }
        guard let url = AppModel.publicUploadURL(urlText) else {
            validationError = L10n.tr("请输入有效的 HTTP 或 HTTPS 链接。")
            return
        }
        guard let destination = chosenDestination,
              let generation = accountGeneration, generation == model.snapshotGeneration else {
            validationError = L10n.tr("请先选择一个就绪的上传目标。")
            return
        }
        submitting = true
        validationError = nil
        submitTask = Task {
            defer {
                submitting = false
                submitTask = nil
            }
            let ids = await model.uploadRemoteURL(url, to: destination, expectedGeneration: generation)
            guard !Task.isCancelled else { return }
            if !ids.isEmpty {
                dismiss()
            } else if model.showPro {
                if let onRequirePro {
                    model.showPro = false
                    onRequirePro()
                }
                dismiss()
            } else if let error = model.error {
                validationError = error
                model.error = nil
            }
        }
    }
}

/// Coordinates PhotosPicker authorization, dismissal cleanup, and item preparation.
/// Keeps captured destination/generation intact across the brief window where iOS
/// flips `isPresented = false` slightly before delivering selected `photoItems`,
/// while clearing stale state on cancellation or failed preflight so later target
/// edits never emit bogus photo-change notices.
@MainActor @Observable
final class PhotoSelectionLifecycle {
    var showingPhotos = false
    private(set) var destination: Destination?
    private(set) var generation: UUID?
    private(set) var isAuthorizing = false
    private(set) var isPreparing = false
    private(set) var preparedCount = 0
    private(set) var totalCount = 0

    @ObservationIgnored private var authorizationTask: Task<Void, Never>?
    @ObservationIgnored private var preparationTask: Task<Void, Never>?
    @ObservationIgnored private var dismissCleanupTask: Task<Void, Never>?
    @ObservationIgnored private var authorizationRevision = UUID()
    @ObservationIgnored var dismissGraceDuration: Duration = .milliseconds(500)

    var isBusyForDrop: Bool {
        isAuthorizing || isPreparing || showingPhotos
    }

    @discardableResult
    func beginSelection(model: AppModel, isDropPreparing: Bool = false) -> Task<Void, Never>? {
        guard !isDropPreparing, !isAuthorizing, !isPreparing, !model.isPreparingFileSelection,
              let selection = model.captureUploadSelection() else { return nil }
        dismissCleanupTask?.cancel()
        dismissCleanupTask = nil
        let revision = UUID()
        authorizationRevision = revision
        destination = selection.destination
        generation = selection.generation
        isAuthorizing = true
        let task = Task { @MainActor [weak self] in
            guard let self else { return }
            var authorized = false
            defer {
                if self.authorizationRevision == revision {
                    self.authorizationTask = nil
                    self.isAuthorizing = false
                    if !authorized {
                        self.destination = nil
                        self.generation = nil
                    }
                }
            }
            guard await model.authorizeFilePreparation(selection), !Task.isCancelled,
                  self.authorizationRevision == revision else { return }
            authorized = true
            self.showingPhotos = true
        }
        authorizationTask = task
        return task
    }

    /// Called when `showingPhotos` transitions `true -> false`.
    /// Waits briefly before clearing `destination`/`generation` so iOS picker
    /// confirmation (which may dismiss before updating `selection`) still receives
    /// its captured target, while a true cancel clears cleanly.
    @discardableResult
    func handlePickerDismissed(itemsAreEmpty: @escaping @MainActor () -> Bool) -> Task<Void, Never>? {
        guard !showingPhotos, !isAuthorizing, !isPreparing, destination != nil else { return nil }
        dismissCleanupTask?.cancel()
        let revision = authorizationRevision
        let grace = dismissGraceDuration
        let task = Task { @MainActor [weak self] in
            do { try await Task.sleep(for: grace) } catch { return }
            guard let self, !Task.isCancelled,
                  self.authorizationRevision == revision,
                  !self.showingPhotos, !self.isAuthorizing, !self.isPreparing,
                  itemsAreEmpty() else { return }
            self.destination = nil
            self.generation = nil
            self.dismissCleanupTask = nil
        }
        dismissCleanupTask = task
        return task
    }

    @discardableResult
    func beginPreparation(
        count: Int,
        onFinish: @escaping @MainActor () -> Void = {},
        work: @escaping @MainActor (Destination, UUID, @escaping @MainActor () -> Void) async -> Void
    ) -> Task<Void, Never>? {
        guard count > 0, !isPreparing,
              let capturedDestination = destination,
              let capturedGeneration = generation else { return nil }
        dismissCleanupTask?.cancel()
        dismissCleanupTask = nil
        preparedCount = 0
        totalCount = count
        isPreparing = true
        let task = Task { @MainActor [weak self] in
            guard let self else { return }
            defer {
                self.preparationTask = nil
                self.isPreparing = false
                self.destination = nil
                self.generation = nil
                onFinish()
            }
            await work(capturedDestination, capturedGeneration) { [weak self] in
                self?.preparedCount += 1
            }
        }
        preparationTask = task
        return task
    }

    func cancelPreparation() {
        preparationTask?.cancel()
    }

    func cancel() {
        showingPhotos = false
        authorizationRevision = UUID()
        authorizationTask?.cancel()
        authorizationTask = nil
        isAuthorizing = false
        dismissCleanupTask?.cancel()
        dismissCleanupTask = nil
        preparationTask?.cancel()
        if !isPreparing {
            destination = nil
            generation = nil
        }
    }

    /// Returns true if an active photo selection was invalidated by a destination change.
    @discardableResult
    func handleDestinationsChanged(_ destinations: [Destination], model: AppModel) -> Bool {
        guard showingPhotos || isAuthorizing || isPreparing,
              let captured = destination,
              !destinations.contains(where: { $0.id == captured.id && $0.revision == captured.revision }) else {
            return false
        }
        cancel()
        model.uploadNotice = L10n.tr("上传目标已更改，请重新选择照片。")
        return true
    }
}

/// Pure presentation rules for Upload preparation feedback so unit tests can
/// enforce that pre-picker authorization never triggers the bottom dock or
/// dims the hero action cards.
enum UploadPreparationPresentation {
    static let contentPreparationGraceDelay: Duration = .milliseconds(200)
    static let slowAuthSpinnerDelay: Duration = .milliseconds(350)

    static func shouldShowBottomDock(
        isPhotoPreparationVisible: Bool,
        isDropPreparationVisible: Bool,
        isDownloadingRemoteURL: Bool
    ) -> Bool {
        isPhotoPreparationVisible || isDropPreparationVisible || isDownloadingRemoteURL
    }

    static func shouldDimHeroDeck(
        targetIsReady: Bool,
        isPhotoPreparationVisible: Bool,
        isDropPreparationVisible: Bool
    ) -> Bool {
        !targetIsReady || isPhotoPreparationVisible || isDropPreparationVisible
    }

    static func shouldVisuallyDisableTargetPicker(
        isPhotoPreparationVisible: Bool,
        isDropPreparationVisible: Bool
    ) -> Bool {
        isPhotoPreparationVisible || isDropPreparationVisible
    }

    static func shouldVisuallyDisableMacSelectionControls(
        isPreparingFileSelection: Bool,
        showSlowAuthSpinner: Bool
    ) -> Bool {
        isPreparingFileSelection && showSlowAuthSpinner
    }
}

/// Resolves an `UploadRecord` for inspecting/previewing a completed `UploadJob`.
/// Prefers the live record in `model.records`, falling back to a synthesized
/// record from the succeeded job's own metadata when the job has a result URL.
enum UploadJobRecordResolver {
    static func existingRecord(for job: UploadJob, in records: [UploadRecord]) -> UploadRecord? {
        if let exact = records.first(where: { $0.id == job.id }) {
            return exact
        }
        guard let url = job.resultURL else { return nil }
        return records.first(where: { $0.url == url && $0.destinationID == job.destination.id })
            ?? records.first(where: { $0.url == url })
    }

    static func resolvedRecord(for job: UploadJob, existingRecord: UploadRecord?) -> UploadRecord? {
        if let existing = existingRecord {
            return existing
        }
        guard job.state == .succeeded, let url = job.resultURL else { return nil }
        let ext = (job.effectiveUploadFilename as NSString).pathExtension.lowercased()
        let mimeType = UTType(filenameExtension: ext)?.preferredMIMEType ?? "application/octet-stream"
        return UploadRecord(
            id: job.id,
            destinationID: job.destination.id,
            destinationName: job.destination.name,
            pluginID: job.destination.pluginID,
            filename: job.filename,
            mimeType: mimeType,
            byteCount: job.uploadedByteCount ?? 0,
            url: url,
            createdAt: job.createdAt,
            updatedAt: job.updatedAt,
            originalByteCount: job.originalByteCount,
            uploadedByteCount: job.uploadedByteCount
        )
    }

    static func resolvedRecord(for job: UploadJob, in records: [UploadRecord]) -> UploadRecord? {
        resolvedRecord(for: job, existingRecord: existingRecord(for: job, in: records))
    }
}

private struct JobRowTapModifier: ViewModifier {
    let enabled: Bool
    let action: () -> Void

    @ViewBuilder
    func body(content: Content) -> some View {
        if enabled {
            Button(action: action) {
                content
            }
            #if os(iOS)
            .buttonStyle(UPicTactileButtonStyle(.listRow, cornerRadius: 10))
            #else
            .buttonStyle(MacRowButtonStyle(cornerRadius: 8))
            #endif
        } else {
            content
        }
    }
}

private struct JobRowDetailAccessibilityActionModifier: ViewModifier {
    let record: UploadRecord?
    let onSelect: (UploadRecord) -> Void

    @ViewBuilder
    func body(content: Content) -> some View {
        if let record {
            content.accessibilityAction(named: L10n.tr("查看详情")) {
                onSelect(record)
            }
        } else {
            content
        }
    }
}
