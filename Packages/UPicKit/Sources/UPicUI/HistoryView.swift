import SwiftUI
import UPicLocalization
import UniformTypeIdentifiers
import UPicDomain
#if os(macOS)
import AppKit
#endif

/// One presentation state avoids competing detail and preview sheets. Metadata
/// remains separately accessible even when a thumbnail opens the image directly.
private enum HistoryPresentation: Identifiable {
    case details(UploadRecord), preview(UploadRecord)
    var id: String {
        switch self {
        case .details(let record): "details/\(record.id)"
        case .preview(let record): "preview/\(record.id)"
        }
    }
}

#if os(macOS)
private enum MacHistoryFocus: Hashable {
    case grid
    case table
}
#endif

struct HistoryView: View {
    let model: AppModel
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    #if os(iOS)
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    @AppStorage("upic.ios.historyLayout") private var historyLayoutMode = "grid"
    #endif
    private var accessibleLayout: Bool {
        #if os(iOS)
        dynamicTypeSize.isAccessibilitySize
        #else
        false
        #endif
    }
    #if os(macOS)
    @Environment(\.layoutDirection) private var layoutDirection
    @Binding var searchRequest: Int
    @FocusState private var historyFocus: MacHistoryFocus?
    @State private var macGridColumnCount = 4
    @State private var handledSearchRequest = 0
    @AppStorage("upic.macos.historyLayout") private var macHistoryLayoutMode = "grid"
    #endif
    @State private var search = ""
    @State private var historyDestinationID: UUID?
    @State private var historyFileType: HistoryQuery.FileTypeFilter = .all
    @State private var historyOrder: HistoryQuery.Order = .newest
    @State private var queryCache = HistoryQueryCache()
    @State private var presentation: HistoryPresentation?
    @State private var pendingDetails: UploadRecord?
    @State private var resumeProAfterDetail = false
    @State private var isVisible = false
    @State private var noticePending = false
    @State private var selectedRecordID: UUID?
    @State private var batchSelection = HistoryBatchSelection()
    @State private var recordToDelete: HistoryRecordDeletionIntent?
    @State private var batchToDelete: HistoryBatchDeletionIntent?
    @State private var deletingBatch = false
    @State private var exportDocument: HistoryExportDocument?
    @State private var exporting = false
    @State private var copyToast: String?
    @State private var copyToastTask: Task<Void, Never>?
    #if os(iOS)
    @State private var outputFormatSelectionRevision = 0
    @State private var batchCopyAsRevision = 0
    @State private var selectionFeedbackRevision = 0
    @State private var menuCopySuccessRevision = 0
    @State private var deleteConfirmedRevision = 0
    #endif
    private var query: HistoryQuery {
        HistoryQuery(search: search, destinationID: historyDestinationID, fileType: historyFileType, order: historyOrder)
    }
    var filtered: [UploadRecord] {
        queryCache.apply(query, to: model.records, revision: model.recordsRevision)
    }

    private func resolveSelectedHistoryRecord(for activeQuery: HistoryQuery) -> UploadRecord? {
        guard let selectedRecordID,
              let record = model.recordsByID[selectedRecordID],
              activeQuery.matches(record) else {
            return nil
        }
        return record
    }

    private func formatBatchOutput(from visibleRecords: [UploadRecord]) -> String {
        let suffixes = Dictionary(model.destinations.map { ($0.id, $0.urlSuffix) }, uniquingKeysWith: { first, _ in first })
        let prefs = model.preferences
        return batchSelection.orderedRecords(from: visibleRecords).map { record in
            prefs.outputFormat.render(
                url: record.url,
                filename: record.filename,
                template: prefs.outputTemplate,
                encodeURLPath: prefs.encodeURLPath,
                urlSuffix: suffixes[record.destinationID] ?? ""
            )
        }.joined(separator: "\n")
    }

    private func lazyBatchTransferable(visibleRecords: [UploadRecord]) -> LazyBatchLinksTransferable {
        let prefs = model.preferences
        return LazyBatchLinksTransferable(
            visibleRecords: visibleRecords,
            selectedIDs: batchSelection.selectedIDs,
            format: prefs.outputFormat,
            template: prefs.outputTemplate,
            encodeURLPath: prefs.encodeURLPath,
            destinations: model.destinations
        )
    }

    var body: some View {
        let activeQuery = query
        let visibleRecords = queryCache.apply(activeQuery, to: model.records, revision: model.recordsRevision)
        let targets = queryCache.targets(in: model.records, revision: model.recordsRevision)
        let presentedGeneration = model.snapshotGeneration
        #if os(macOS)
        let selectedRecord = resolveSelectedHistoryRecord(for: activeQuery)
        #endif
        return VStack(spacing: 0) {
            #if os(macOS)
            macHistoryContent(visibleRecords: visibleRecords, targets: targets, generation: presentedGeneration)
            #else
            iosHistoryContent(visibleRecords: visibleRecords, targets: targets, generation: presentedGeneration)
            #endif
        }
        .overlay(alignment: .bottom) { copyToastOverlay }
        #if os(macOS)
        .safeAreaInset(edge: .bottom, spacing: 0) {
            VStack(spacing: 0) {
                Divider()
                if batchSelection.isActive {
                    macBatchSelectionBar(visibleRecords: visibleRecords, generation: presentedGeneration)
                } else {
                    HStack(spacing: 10) {
                        Text(activeQuery.isFiltering ? L10n.tr("\(visibleRecords.count) / \(model.records.count) 个文件") : L10n.tr("\(visibleRecords.count) 个文件"))
                            .font(.caption).foregroundStyle(.secondary)
                        Menu {
                            outputFormatMenuContent
                        } label: {
                            MacMetadataPill(text: model.preferences.outputFormat.label, symbol: "link")
                        }
                        .menuStyle(.button)
                        .buttonStyle(MacMenuPressStyle(shape: .capsule, hoverTint: UPicTheme.brandAzure))
                        .fixedSize()
                        .disabled(model.snapshotGeneration == nil)
                        .help(L10n.tr("链接格式"))
                        .accessibilityLabel(L10n.tr("链接格式"))
                        .accessibilityValue(model.preferences.outputFormat.label)
                        .accessibilityIdentifier("history.outputFormat")
                        if model.isDownloadingRemoteURL {
                            HStack(spacing: 5) {
                                ProgressView().controlSize(.mini)
                                Text(L10n.tr("正在转存…")).font(.caption).foregroundStyle(.secondary)
                            }
                        } else if model.isDeletingRemoteObject {
                            HStack(spacing: 5) {
                                ProgressView().controlSize(.mini)
                                Text(L10n.tr("正在删除远端文件…")).font(.caption).foregroundStyle(.secondary)
                            }
                        }
                        Spacer()
                        if let selected = selectedRecord {
                            CopyLinkButton(filename: selected.filename, showsTitle: true) {
                                model.copy(model.output(for: selected))
                            }
                            .controlSize(.small)
                            Menu {
                                CopyAsMenuItems(customTemplates: model.preferences.customOutputTemplates) { format, template, label in
                                    copyRecord(selected, format: format, customTemplate: template, label: label)
                                }
                            } label: {
                                Label(L10n.tr("复制为"), systemImage: "doc.on.clipboard")
                            }
                            .menuStyle(.borderedButton)
                            .controlSize(.small)
                            .fixedSize()
                            .accessibilityLabel(L10n.tr("复制为"))
                            .accessibilityIdentifier("history.selected.copyAs")
                            if HistoryPreviewRequest.supports(selected) {
                                Button(L10n.tr("预览"), systemImage: "photo") {
                                    presentation = .preview(selected)
                                }
                                .controlSize(.small)
                            }
                        }
                        Button(L10n.tr("详情"), systemImage: "info.circle") {
                            if let record = selectedRecord { presentation = .details(record) }
                        }
                            .disabled(selectedRecord == nil).controlSize(.small)
                            .accessibilityIdentifier("history.openSelected")
                    }
                    .padding(.horizontal, MacTheme.pageHorizontalPadding)
                    .frame(height: 46)
                    .background(Color(nsColor: .windowBackgroundColor))
                }
            }
        }
        .background(MacCanvasBackground())
        .onChange(of: searchRequest) { _, newValue in
            handledSearchRequest = newValue
        }
        .onChange(of: macHistoryLayoutMode) { _, _ in
            if presentation == nil {
                scheduleHistoryFocus(activeHistoryFocus, preserveTextEditing: false)
            }
        }
        .onChange(of: recordToDelete != nil || batchToDelete != nil || deletingBatch) { _, busy in
            if !busy { scheduleHistoryFocus(activeHistoryFocus, preserveTextEditing: true) }
        }
        .onChange(of: batchSelection.isActive) { _, _ in
            scheduleHistoryFocus(activeHistoryFocus, preserveTextEditing: false)
        }
        #endif
        #if os(iOS)
        .safeAreaInset(edge: .bottom, spacing: 0) {
            if batchSelection.isActive {
                iosBatchSelectionBar(visibleRecords: visibleRecords, generation: presentedGeneration)
            }
        }
        .searchable(text: $search, prompt: L10n.tr("搜索文件、目标或链接"))
        .toolbar {
            ToolbarItemGroup(placement: .topBarTrailing) {
                if !model.records.isEmpty || batchSelection.isActive {
                    Button(batchSelection.isActive ? L10n.tr("完成") : L10n.tr("选择")) {
                        selectionFeedbackRevision &+= 1
                        withAnimation(.snappy(duration: 0.2)) {
                            if batchSelection.isActive { batchSelection.exit() }
                            else { batchSelection.enter() }
                        }
                    }
                    .disabled(visibleRecords.isEmpty && !batchSelection.isActive)
                    .accessibilityIdentifier("history.multiSelectToggle")
                }
                if !model.records.isEmpty && !batchSelection.isActive {
                    Button {
                        selectionFeedbackRevision &+= 1
                        withAnimation(.snappy(duration: 0.2)) {
                            historyLayoutMode = historyLayoutMode == "grid" ? "list" : "grid"
                        }
                    } label: {
                        Image(systemName: historyLayoutMode == "grid" ? "list.bullet" : "square.grid.2x2")
                    }
                    .accessibilityLabel(historyLayoutMode == "grid" ? L10n.tr("切换为列表视图") : L10n.tr("切换为画廊视图"))
                    .accessibilityIdentifier("history.layoutToggle")
                }
                if !batchSelection.isActive {
                    historyMenu(records: visibleRecords, targets: targets)
                }
            }
        }
        .upicSensoryFeedback(.selection, trigger: selectionFeedbackRevision)
        .upicSensoryFeedback(.success, trigger: menuCopySuccessRevision)
        .upicSensoryFeedback(.warning, trigger: deleteConfirmedRevision)
        #endif
        .disabled(deletingBatch)
        .sheet(item: $presentation, onDismiss: historySheetDismissed) { item in
            switch item {
            case .details(let record):
                HistoryDetailView(model: model, record: record, visibleRecords: visibleRecords,
                                  onRequirePro: { resumeProAfterDetail = true })
            case .preview(let record):
                HistoryPreviewGallery(model: model, initial: record, visibleRecords: visibleRecords) { current in
                    pendingDetails = current
                    presentation = nil
                } onNavigate: { current in
                    if !batchSelection.isActive { selectedRecordID = current.id }
                }
            }
        }
        .historyDeletionAlert($recordToDelete) { intent, remote in
            #if os(iOS)
            deleteConfirmedRevision &+= 1
            #endif
            Task { await intent.confirm(in: model, alsoDeleteRemote: remote) }
        }
        .alert(batchToDelete?.alertTitle ?? "", isPresented: Binding(
            get: { batchToDelete != nil },
            set: { if !$0 { batchToDelete = nil } }
        ), presenting: batchToDelete) { intent in
            Button(L10n.tr("取消"), role: .cancel) {}
            Button(intent.confirmButtonTitle, role: .destructive) {
                confirmBatchDeletion(intent)
            }
            .accessibilityIdentifier("history.batch.confirmDelete")
        } message: { intent in
            Text(intent.alertMessage)
        }
        .fileExporter(isPresented: $exporting, document: exportDocument, contentTypes: [.json], defaultFilename: "uPic-history") { result in
            switch result {
            case .success:
                showCopyToast(L10n.tr("已导出上传历史"))
            case .failure(let error):
                let cocoaError = error as NSError
                if !(cocoaError.domain == NSCocoaErrorDomain && cocoaError.code == NSUserCancelledError) {
                    model.error = error.localizedDescription
                }
            }
            exportDocument = nil
        } onCancellation: {
            exportDocument = nil
        }
        .onAppear { isVisible = true }
        .onChange(of: model.uploadNotice) { _, _ in
            guard isVisible || presentation != nil else { return }
            noticePending = model.uploadNotice != nil
            if presentation == nil { displayUploadNotice() }
        }
        .onDisappear {
            isVisible = false
            copyToastTask?.cancel()
            copyToastTask = nil
            copyToast = nil
        }
        .onChange(of: model.snapshotGeneration) { _, _ in
            copyToastTask?.cancel(); copyToastTask = nil; copyToast = nil
            exporting = false; exportDocument = nil; presentation = nil; selectedRecordID = nil; recordToDelete = nil
            batchToDelete = nil
            pendingDetails = nil
            resumeProAfterDetail = false
            noticePending = false
            deletingBatch = false
            batchSelection.exit()
            Task { await HistoryPreviewLoader.shared.clear() }
            queryCache.reset()
            resetHistoryFilters()
        }
        .onChange(of: search) { _, _ in
            if resolveSelectedHistoryRecord(for: query) == nil { selectedRecordID = nil }
            batchSelection.reconcile(with: filtered)
        }
        .onChange(of: historyDestinationID) { _, _ in
            if resolveSelectedHistoryRecord(for: query) == nil { selectedRecordID = nil }
            batchSelection.reconcile(with: filtered)
        }
        .onChange(of: historyFileType) { _, _ in
            if resolveSelectedHistoryRecord(for: query) == nil { selectedRecordID = nil }
            batchSelection.reconcile(with: filtered)
        }
        .onChange(of: model.records) { oldRecords, newRecords in
            if let id = selectedRecordID, model.recordsByID[id] == nil {
                selectedRecordID = HistoryKeyboardNavigation.selectionAfterRemoval(
                    of: id, from: query.apply(to: oldRecords).map(\.id), remaining: Set(filtered.map(\.id))
                )
            }
            if !oldRecords.isEmpty && newRecords.isEmpty {
                resetHistoryFilters()
                batchSelection.exit()
            } else if let target = historyDestinationID, !newRecords.contains(where: { $0.destinationID == target }) {
                historyDestinationID = nil
            }
            if resolveSelectedHistoryRecord(for: query) == nil { selectedRecordID = nil }
            batchSelection.reconcile(with: filtered)
        }
    }

    private func historySheetDismissed() {
        if let record = pendingDetails {
            pendingDetails = nil
            if let current = model.recordsByID[record.id] {
                presentation = .details(current)
                return
            }
        }
        if resumeProAfterDetail {
            resumeProAfterDetail = false
            model.showPro = true
            return
        }
        displayUploadNotice()
        #if os(macOS)
        scheduleHistoryFocus(activeHistoryFocus, preserveTextEditing: true)
        #endif
    }

    private func displayUploadNotice() {
        guard noticePending, let notice = model.uploadNotice else { return }
        noticePending = false
        showCopyToast(notice)
        model.uploadNotice = nil
    }

    @ViewBuilder
    private var copyToastOverlay: some View {
        if let copyToast {
            HStack(spacing: 6) {
                Image(systemName: "checkmark.circle.fill")
                    .foregroundStyle(.green)
                Text(copyToast)
                    .font(.callout.weight(.medium))
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 8)
            .background(.regularMaterial, in: Capsule(style: .continuous))
            .overlay {
                Capsule(style: .continuous)
                    .strokeBorder(Color.primary.opacity(0.08), lineWidth: 0.5)
            }
            .shadow(color: .black.opacity(0.08), radius: 8, y: 3)
            .padding(.bottom, 14)
            .allowsHitTesting(false)
            .transition(.move(edge: .bottom).combined(with: .opacity))
            .accessibilityIdentifier("history.copyToast")
        }
    }

    private func showCopyToast(_ message: String) {
        copyToastTask?.cancel()
        withAnimation(.snappy(duration: 0.2)) {
            copyToast = message
        }
        copyToastTask = Task {
            try? await Task.sleep(for: .seconds(2.2))
            guard !Task.isCancelled else { return }
            withAnimation(.easeOut(duration: 0.2)) {
                copyToast = nil
            }
        }
    }

    @discardableResult
    private func copyRecord(_ record: UploadRecord, format: OutputFormat, customTemplate: String?, label: String) -> Bool {
        let text = HistoryCopyFormatting.render(record: record, format: format, customTemplate: customTemplate, model: model)
        let ok = model.copy(text)
        if ok {
            showCopyToast(L10n.tr("已复制 \(label)"))
        }
        return ok
    }

    @discardableResult
    private func copyRecords(_ records: [UploadRecord], format: OutputFormat, customTemplate: String?, label: String) -> Bool {
        guard !records.isEmpty else { return false }
        let text = HistoryCopyFormatting.render(records: records, format: format, customTemplate: customTemplate, model: model)
        guard !text.isEmpty else { return false }
        let ok = model.copy(text)
        if ok {
            showCopyToast(records.count == 1
                          ? L10n.tr("已复制 1 个链接（\(label)）")
                          : L10n.tr("已复制 \(records.count) 个链接（\(label)）"))
        }
        return ok
    }

    @ViewBuilder
    private var outputFormatMenuContent: some View {
        let generation = model.snapshotGeneration
        let presets = model.preferences.customOutputTemplates
        let formatBinding = Binding<OutputFormat>(
            get: { model.preferences.outputFormat },
            set: { format in
                guard let generation, generation == model.snapshotGeneration else { return }
                #if os(iOS)
                if format != model.preferences.outputFormat {
                    outputFormatSelectionRevision &+= 1
                }
                #endif
                Task { await model.updatePreferences(changes: [.outputFormat(format)], expectedGeneration: generation) }
            }
        )
        Picker(L10n.tr("链接格式"), selection: formatBinding) {
            ForEach(OutputFormat.allCases, id: \.self) { format in
                Text(format.label).tag(format)
            }
        }
        .pickerStyle(.inline)
        if !presets.isEmpty {
            Divider()
            Menu(L10n.tr("模板预设")) {
                ForEach(presets) { preset in
                    Button {
                        guard let generation, generation == model.snapshotGeneration else { return }
                        #if os(iOS)
                        outputFormatSelectionRevision &+= 1
                        #endif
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
    }

    private func requestBatchDeletion(_ ids: Set<UUID>, generation: UUID?) {
        guard let generation, generation == model.snapshotGeneration, batchSelection.isActive,
              !deletingBatch, recordToDelete == nil, batchToDelete == nil, presentation == nil else { return }
        batchToDelete = HistoryBatchDeletionIntent(selectedIDs: ids, visibleRecords: filtered, generation: generation)
    }

    private func confirmBatchDeletion(_ intent: HistoryBatchDeletionIntent) {
        guard intent.generation == model.snapshotGeneration, !deletingBatch else { return }
        #if os(iOS)
        deleteConfirmedRevision &+= 1
        #endif
        deletingBatch = true
        Task {
            let deleted = await model.deleteRecords(intent.ids, expectedGeneration: intent.generation)
            guard intent.generation == model.snapshotGeneration else { return }
            deletingBatch = false
            if deleted { batchSelection.exit() }
        }
    }

    private func batchDeleteButton(generation: UUID?, selectedCount: Int) -> some View {
        Button(role: .destructive) {
            requestBatchDeletion(batchSelection.selectedIDs, generation: generation)
        } label: {
            Label(L10n.tr("删除所选记录"), systemImage: "trash")
                .labelStyle(.iconOnly)
                #if os(iOS)
                .frame(minWidth: 44, minHeight: 44)
                #endif
        }
        #if os(macOS)
        .buttonStyle(.bordered)
        .controlSize(.small)
        .help(L10n.tr("删除所选记录"))
        #endif
        .disabled(selectedCount == 0 || generation == nil)
        .accessibilityIdentifier("history.batch.delete")
    }

    @ViewBuilder
    private func recordContextMenu(_ record: UploadRecord, generation: UUID?) -> some View {
        if batchSelection.usesBatchMenu(for: record.id) {
            batchContextMenu(batchSelection.orderedRecords(from: filtered), generation: generation)
        } else {
            if HistoryPreviewRequest.supports(record) {
                Button(L10n.tr("预览图片"), systemImage: "photo") {
                    if !batchSelection.isActive { selectedRecordID = record.id }
                    presentation = .preview(record)
                }
            }
            Button(L10n.tr("查看详情"), systemImage: "info.circle") {
                if !batchSelection.isActive { selectedRecordID = record.id }
                presentation = .details(record)
            }
            Button(L10n.tr("复制链接"), systemImage: "doc.on.doc") {
                if model.copy(model.output(for: record)) {
                    menuCopyFeedback()
                    showCopyToast(L10n.tr("已复制 \(model.preferences.outputFormat.label)"))
                }
            }
            Menu {
                CopyAsMenuItems(customTemplates: model.preferences.customOutputTemplates) { format, template, label in
                    if copyRecord(record, format: format, customTemplate: template, label: label) { menuCopyFeedback() }
                }
            } label: {
                Label(L10n.tr("复制为"), systemImage: "doc.on.clipboard")
            }
            ShareLink(item: model.output(for: record)) { Label(L10n.tr("分享链接"), systemImage: "square.and.arrow.up") }
            if let url = URL(string: record.url), HistoryPreviewRequest.isPublicLink(url) {
                Link(destination: url) { Label(L10n.tr("在浏览器中打开"), systemImage: "safari") }
            }
            reuploadMenu(for: record, generation: generation)
            if !batchSelection.isActive {
                Button(L10n.tr("选择多项"), systemImage: "checkmark.circle") {
                    #if os(iOS)
                    selectionFeedbackRevision &+= 1
                    #endif
                    batchSelection.enter(selecting: record.id)
                }
            }
            Divider()
            Button(L10n.tr("删除历史记录"), systemImage: "trash", role: .destructive) {
                requestRecordDeletion(record, generation: generation)
            }
        }
    }

    private func menuCopyFeedback() {
        #if os(iOS)
        menuCopySuccessRevision &+= 1
        #endif
    }

    @ViewBuilder private func batchContextMenu(_ selected: [UploadRecord], generation: UUID?) -> some View {
        if !selected.isEmpty {
            let links = selected.map { model.output(for: $0) }.joined(separator: "\n")
            Button(selected.count == 1 ? L10n.tr("复制 1 个链接") : L10n.tr("复制 \(selected.count) 个链接"),
                   systemImage: "doc.on.doc") {
                if model.copy(links) {
                    menuCopyFeedback()
                    showCopyToast(selected.count == 1 ? L10n.tr("已复制 1 个链接") : L10n.tr("已复制 \(selected.count) 个链接"))
                }
            }
            Menu {
                CopyAsMenuItems(customTemplates: model.preferences.customOutputTemplates) { format, template, label in
                    if copyRecords(selected, format: format, customTemplate: template, label: label) { menuCopyFeedback() }
                }
            } label: {
                Label(L10n.tr("复制为"), systemImage: "doc.on.clipboard")
            }
            ShareLink(item: links) { Label(L10n.tr("分享链接"), systemImage: "square.and.arrow.up") }
            Divider()
            Button(L10n.tr("删除所选记录"), systemImage: "trash", role: .destructive) {
                requestBatchDeletion(Set(selected.map(\.id)), generation: generation)
            }
        }
    }

    private func requestRecordDeletion(_ record: UploadRecord, generation: UUID?) {
        guard let generation, generation == model.snapshotGeneration, canPresentRecordDeletion else { return }
        Task {
            guard let intent = await HistoryRecordDeletionIntent.prepare(record: record, generation: generation, model: model),
                  canPresentRecordDeletion else { return }
            recordToDelete = intent
        }
    }

    private var canPresentRecordDeletion: Bool {
        recordToDelete == nil && batchToDelete == nil && presentation == nil && !deletingBatch
    }

    private func triggerReupload(_ record: UploadRecord, to destination: Destination, generation: UUID?) {
        guard let generation, generation == model.snapshotGeneration else { return }
        Task { await model.reupload(record, to: destination, expectedGeneration: generation) }
    }

    @ViewBuilder
    private func reuploadMenu(for record: UploadRecord, generation: UUID?) -> some View {
        let targets = model.readyReuploadDestinations(excluding: record.destinationID)
        if !targets.isEmpty, let url = URL(string: record.url), HistoryPreviewRequest.isPublicLink(url) {
            Menu {
                ForEach(targets) { destination in
                    Button(destination.name) {
                        triggerReupload(record, to: destination, generation: generation)
                    }
                }
            } label: {
                Label(L10n.tr("转存到其他目标"), systemImage: "arrow.triangle.2.circlepath")
            }
        }
    }

    #if os(iOS)
    private var iosGridColumns: [GridItem] {
        if accessibleLayout {
            return [GridItem(.flexible())]
        }
        if horizontalSizeClass == .regular {
            return [GridItem(.adaptive(minimum: 205, maximum: 280), spacing: 14)]
        }
        return Array(repeating: GridItem(.flexible(), spacing: 12), count: 2)
    }

    @ViewBuilder private func iosHistoryContent(
        visibleRecords: [UploadRecord],
        targets: [(id: UUID, name: String)],
        generation: UUID?
    ) -> some View {
        if model.records.isEmpty {
            ScrollView {
                VStack(spacing: 18) {
                    Spacer(minLength: 60)
                    IOSTintedSymbolBadge(
                        symbol: "photo.stack.fill",
                        color: UPicTheme.brandAzure,
                        size: 68
                    )
                    VStack(spacing: 8) {
                        Text(L10n.tr("还没有上传记录"))
                            .font(.title3.weight(.semibold))
                            .multilineTextAlignment(.center)
                            .fixedSize(horizontal: false, vertical: true)
                        Text(L10n.tr("上传完成的照片和文件会在这里汇集，随时回看和复制链接。"))
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                            .multilineTextAlignment(.center)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    .padding(.horizontal, 24)
                    Spacer(minLength: 60)
                }
                .frame(maxWidth: 520, minHeight: 420)
                .frame(maxWidth: .infinity)
                .accessibilityElement(children: .contain)
                .accessibilityIdentifier("history.empty")
            }
            .background(UPicTheme.canvasBackground.ignoresSafeArea())
        } else {
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    iosFilterBar(targets: targets)
                    if historyOrder != .newest || (query.isFiltering && !visibleRecords.isEmpty) {
                        HStack(spacing: 12) { filterActions(hasResults: !visibleRecords.isEmpty) }
                    }
                    if accessibleLayout {
                        VStack(alignment: .leading, spacing: 8) {
                            iosHistoryCountLabel(visibleCount: visibleRecords.count)
                            iosHistoryTrailingStatus
                        }
                    } else {
                        HStack(spacing: 8) {
                            iosHistoryCountLabel(visibleCount: visibleRecords.count)
                            Spacer(minLength: 8)
                            iosHistoryTrailingStatus
                                .fixedSize()
                        }
                    }

                    if visibleRecords.isEmpty {
                        iosFilteredEmptyState
                    } else if historyLayoutMode == "grid" {
                        LazyVGrid(columns: iosGridColumns, spacing: 12) {
                            ForEach(visibleRecords) { record in
                                iosGridCard(record, generation: generation)
                            }
                        }
                    } else {
                        LazyVStack(spacing: 10) {
                            ForEach(visibleRecords) { record in
                                let isSelected = batchSelection.isActive && batchSelection.selectedIDs.contains(record.id)
                                historyRow(record, generation: generation)
                                    .padding(.horizontal, 14)
                                    .padding(.vertical, 12)
                                    .frame(maxWidth: .infinity, alignment: .leading)
                                    .iosFlagshipCard(radius: UPicTheme.tileRadius)
                                    .overlay {
                                        if isSelected {
                                            RoundedRectangle(cornerRadius: UPicTheme.tileRadius, style: .continuous)
                                                .strokeBorder(UPicTheme.brandAzure, lineWidth: 2)
                                                .allowsHitTesting(false)
                                        }
                                    }
                                    .contentShape(Rectangle())
                                    .contentShape(.contextMenuPreview, RoundedRectangle(cornerRadius: UPicTheme.tileRadius, style: .continuous))
                                    .accessibilityElement(children: .contain)
                                    .accessibilityIdentifier("history.record.\(record.id.uuidString)")
                                    .contextMenu { recordContextMenu(record, generation: generation) }
                            }
                        }
                    }
                }
                .padding(.horizontal, horizontalSizeClass == .regular ? 28 : UPicTheme.pageHorizontalPadding)
                .padding(.top, 8)
                .padding(.bottom, 28)
                .iosCenteredColumn(maxWidth: historyLayoutMode == "grid" ? UPicTheme.wideGridMaxWidth : UPicTheme.readableContentMaxWidth)
            }
            .background(UPicTheme.canvasBackground.ignoresSafeArea())
        }
    }

    private func iosHistoryCountLabel(visibleCount: Int) -> some View {
        Text(query.isFiltering
             ? L10n.tr("\(visibleCount) / \(model.records.count) 个文件")
             : L10n.tr("\(visibleCount) 个文件"))
            .font(.caption.weight(.medium))
            .foregroundStyle(.secondary)
            .fixedSize(horizontal: false, vertical: true)
    }

    @ViewBuilder private var iosHistoryTrailingStatus: some View {
        if model.isDownloadingRemoteURL {
            HStack(spacing: 5) {
                ProgressView().controlSize(.mini)
                Text(L10n.tr("正在转存…"))
                    .font(.caption.weight(.medium))
                    .foregroundStyle(.secondary)
            }
        } else if model.isDeletingRemoteObject {
            HStack(spacing: 5) {
                ProgressView().controlSize(.mini)
                Text(L10n.tr("正在删除远端文件…"))
                    .font(.caption.weight(.medium))
                    .foregroundStyle(.secondary)
            }
        } else {
            Menu {
                outputFormatMenuContent
            } label: {
                HStack(spacing: 4) {
                    Image(systemName: "link")
                        .font(.caption2.weight(.semibold))
                    Text(model.preferences.outputFormat.label)
                        .font(.caption.weight(.medium))
                        .lineLimit(1)
                    Image(systemName: "chevron.up.chevron.down")
                        .font(.system(size: 9, weight: .semibold))
                }
                .foregroundStyle(Color.secondary)
                .padding(.horizontal, 10)
                .padding(.vertical, 6)
                .frame(minHeight: 36)
                .background(
                    Capsule(style: .continuous)
                        .fill(Color.primary.opacity(0.055))
                )
                .contentShape(Capsule(style: .continuous))
            }
            .menuStyle(.button)
            .buttonStyle(UPicPassivePressButtonStyle(.compactPill, shape: .capsule))
            .tint(Color.secondary)
            .disabled(model.snapshotGeneration == nil)
            .upicSensoryFeedback(.selection, trigger: outputFormatSelectionRevision)
            .accessibilityLabel(L10n.tr("链接格式"))
            .accessibilityValue(model.preferences.outputFormat.label)
            .accessibilityIdentifier("history.outputFormat")
        }
    }

    private var iosFilteredEmptyState: some View {
        VStack(spacing: 18) {
            IOSTintedSymbolBadge(
                symbol: "magnifyingglass",
                color: UPicTheme.brandAzure,
                size: 62
            )
            VStack(spacing: 8) {
                Text(L10n.tr("没有匹配的记录"))
                    .font(.title3.weight(.semibold))
                    .multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)
                Text(L10n.tr("试试其他文件名或上传目标。"))
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .padding(.horizontal, 12)
            Button {
                resetHistoryFilters()
            } label: {
                Text(historyDestinationID == nil && historyFileType == .all ? L10n.tr("清除搜索") : L10n.tr("重置筛选"))
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(.white)
                    .padding(.horizontal, 22)
                    .padding(.vertical, 12)
                    .background(UPicTheme.brandGradient, in: Capsule())
                    .shadow(color: UPicTheme.brandAzure.opacity(0.22), radius: 10, y: 4)
            }
            .buttonStyle(UPicTactileButtonStyle(.primaryHero, shape: .capsule, haptic: .lightImpact))
            .accessibilityIdentifier("history.empty.reset")
        }
        .padding(.vertical, 36)
        .frame(maxWidth: 520)
        .frame(maxWidth: .infinity)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("history.empty")
    }

    private func iosFilterBar(targets: [(id: UUID, name: String)]) -> some View {
        let inset: CGFloat = horizontalSizeClass == .regular ? 28 : UPicTheme.pageHorizontalPadding
        return VStack(alignment: .leading, spacing: 8) {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 8) {
                    ForEach(HistoryQuery.FileTypeFilter.allCases) { type in
                        iosFilterChip(title: type.label, symbol: type.symbol, selected: historyFileType == type) {
                            historyFileType = type
                        }
                        .accessibilityIdentifier("history.filter.type.\(type.rawValue)")
                    }
                }
                .padding(.horizontal, inset)
            }
            .padding(.horizontal, -inset)

            if targets.count > 1 || historyDestinationID != nil {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 8) {
                        iosFilterChip(title: L10n.tr("全部目标"), selected: historyDestinationID == nil) {
                            historyDestinationID = nil
                        }
                        .accessibilityIdentifier("history.filter.target.all")
                        ForEach(targets, id: \.id) { target in
                            iosFilterChip(title: target.name, selected: historyDestinationID == target.id) {
                                historyDestinationID = target.id
                            }
                            .accessibilityIdentifier("history.filter.target.\(target.id.uuidString)")
                        }
                    }
                    .padding(.horizontal, inset)
                }
                .padding(.horizontal, -inset)
            }
        }
    }

    private func iosFilterChip(title: String, symbol: String? = nil, selected: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 5) {
                if let symbol {
                    Image(systemName: symbol)
                        .font(.caption.weight(.semibold))
                }
                Text(title)
                    .font(.subheadline.weight(selected ? .semibold : .medium))
                    .lineLimit(1)
            }
            .fixedSize()
            .foregroundStyle(selected ? .white : .primary)
            .padding(.horizontal, 14)
            .padding(.vertical, 7)
            .background(
                Capsule(style: .continuous)
                    .fill(selected ? AnyShapeStyle(UPicTheme.brandGradient) : AnyShapeStyle(UPicTheme.surface))
            )
            .overlay {
                if !selected {
                    Capsule(style: .continuous)
                        .strokeBorder(Color.primary.opacity(0.07), lineWidth: 0.5)
                }
            }
        }
        .buttonStyle(UPicTactileButtonStyle(.compactPill, shape: .capsule, haptic: .selection))
        .accessibilityAddTraits(selected ? .isSelected : [])
    }

    private func iosBatchSelectionBar(visibleRecords: [UploadRecord], generation: UUID?) -> some View {
        let selectedCount = visibleRecords.reduce(0) { $0 + (batchSelection.selectedIDs.contains($1.id) ? 1 : 0) }
        let allSelected = !visibleRecords.isEmpty && selectedCount == visibleRecords.count
        let shareProxy = lazyBatchTransferable(visibleRecords: visibleRecords)
        return VStack(spacing: 0) {
            Divider()
            VStack(spacing: 10) {
                let countLabel = Text(L10n.tr("已选择 \(selectedCount) 项"))
                    .font(.subheadline.weight(.semibold))
                    .accessibilityIdentifier("history.batch.count")
                let actions = HStack(spacing: 12) {
                    Button(L10n.tr("全选")) {
                        selectionFeedbackRevision &+= 1
                        batchSelection.selectAll(in: visibleRecords)
                    }
                    .disabled(visibleRecords.isEmpty || allSelected)
                    .accessibilityIdentifier("history.batch.selectAll")
                    Button(L10n.tr("取消全选")) {
                        selectionFeedbackRevision &+= 1
                        batchSelection.clear()
                    }
                    .disabled(selectedCount == 0)
                    .accessibilityIdentifier("history.batch.clear")
                    batchDeleteButton(generation: generation, selectedCount: selectedCount)
                }
                .font(.subheadline.weight(.medium))
                ViewThatFits(in: .horizontal) {
                    HStack { countLabel; Spacer(minLength: 8); actions }
                    VStack(spacing: 4) { countLabel; actions }
                }

                let copyButton = ShareCopyButton(
                    title: selectedCount == 0
                        ? L10n.tr("复制链接")
                        : selectedCount == 1
                            ? L10n.tr("复制 1 个链接")
                            : L10n.tr("复制 \(selectedCount) 个链接"),
                    hint: model.preferences.outputFormat.label,
                    identifier: "history.batch.copy",
                    prominent: true
                ) {
                    let batchOutput = formatBatchOutput(from: visibleRecords)
                    guard !batchOutput.isEmpty else { return false }
                    let ok = model.copy(batchOutput)
                    if ok {
                        showCopyToast(selectedCount == 1 ? L10n.tr("已复制 1 个链接") : L10n.tr("已复制 \(selectedCount) 个链接"))
                    }
                    return ok
                }
                .disabled(selectedCount == 0)

                let copyAsMenu = Menu {
                    CopyAsMenuItems(customTemplates: model.preferences.customOutputTemplates) { format, template, label in
                        let selectedRecords = batchSelection.orderedRecords(from: visibleRecords)
                        if copyRecords(selectedRecords, format: format, customTemplate: template, label: label) {
                            batchCopyAsRevision &+= 1
                        }
                    }
                } label: {
                    HStack(spacing: 5) {
                        Text(L10n.tr("复制为"))
                            .font(.subheadline.weight(.semibold))
                            .lineLimit(1)
                        Image(systemName: "chevron.up.chevron.down")
                            .font(.caption2.weight(.semibold))
                    }
                    .frame(maxWidth: accessibleLayout ? .infinity : nil, minHeight: 44)
                }
                .buttonStyle(.bordered)
                .fixedSize(horizontal: !accessibleLayout, vertical: false)
                .disabled(selectedCount == 0)
                .upicSensoryFeedback(.success, trigger: batchCopyAsRevision)
                .accessibilityLabel(L10n.tr("复制为"))
                .accessibilityIdentifier("history.batch.copyAs")

                if accessibleLayout {
                    VStack(spacing: 8) {
                        copyButton
                        HStack(spacing: 10) {
                            copyAsMenu
                            ShareLink(item: shareProxy, preview: SharePreview(L10n.tr("分享链接"))) {
                                Image(systemName: "square.and.arrow.up")
                                    .font(.body.weight(.semibold))
                                    .frame(width: 40, height: 44)
                            }
                            .buttonStyle(.bordered)
                            .accessibilityLabel(L10n.tr("分享链接"))
                            .accessibilityIdentifier("history.batch.share")
                            .disabled(selectedCount == 0)
                        }
                    }
                } else {
                    HStack(spacing: 10) {
                        copyButton
                        copyAsMenu
                        ShareLink(item: shareProxy, preview: SharePreview(L10n.tr("分享链接"))) {
                            Image(systemName: "square.and.arrow.up")
                                .font(.body.weight(.semibold))
                                .frame(width: 40, height: 44)
                        }
                        .buttonStyle(.bordered)
                        .accessibilityLabel(L10n.tr("分享链接"))
                        .accessibilityIdentifier("history.batch.share")
                        .disabled(selectedCount == 0)
                    }
                }
            }
            .padding(.horizontal, UPicTheme.pageHorizontalPadding)
            .padding(.vertical, 12)
            .background(.regularMaterial)
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("history.batchBar")
    }

    private func iosGridCard(_ record: UploadRecord, generation: UUID?) -> some View {
        let supportsPreview = HistoryPreviewRequest.supports(record)
        let isSelecting = batchSelection.isActive
        let isBatchSelected = isSelecting && batchSelection.selectedIDs.contains(record.id)
        return VStack(alignment: .leading, spacing: 0) {
            ZStack(alignment: .topTrailing) {
                Button {
                    if batchSelection.isActive {
                        batchSelection.toggle(record.id)
                    } else {
                        presentation = supportsPreview ? .preview(record) : .details(record)
                    }
                } label: {
                    Rectangle()
                        .fill(UPicTheme.elevatedSurface)
                        .frame(height: accessibleLayout ? 184 : 142)
                        .overlay {
                            ThumbnailView(model: model, record: record, maxPixelSize: 360)
                        }
                        .clipped()
                }
                .buttonStyle(UPicTactileButtonStyle(.media, cornerRadius: 0, haptic: isSelecting ? .selection : .none))
                .accessibilityLabel(batchSelection.isActive
                                    ? (isBatchSelected ? L10n.tr("取消选择") : L10n.tr("选择"))
                                    : (supportsPreview ? L10n.tr("预览图片") : L10n.tr("查看详情")))
                .accessibilityHint(record.filename)
                .accessibilityIdentifier("history.preview.\(record.id.uuidString)")

                if batchSelection.isActive {
                    selectionBadge(selected: isBatchSelected, onMedia: true)
                        .padding(8)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .allowsHitTesting(false)
                } else {
                    CopyLinkButton(filename: record.filename, elevatedBackdrop: true) {
                        model.copy(model.output(for: record))
                    }
                    .padding(4)
                }
            }
            .overlay(alignment: .bottomLeading) {
                if !accessibleLayout, let percent = CompressionSavingsFormatter.savedPercent(for: record) {
                    CompressionPercentBadge(text: "-\(percent)%", style: .overlay)
                        .padding(8)
                        .allowsHitTesting(false)
                        .accessibilityElement(children: .ignore)
                        .accessibilityLabel(CompressionSavingsFormatter.format(for: record) ?? "-\(percent)%")
                        .accessibilityIdentifier("history.savings.\(record.id.uuidString)")
                }
            }

            Button {
                if batchSelection.isActive {
                    batchSelection.toggle(record.id)
                } else {
                    presentation = .details(record)
                }
            } label: {
                VStack(alignment: .leading, spacing: 4) {
                    historyFilename(record)
                        .font(.subheadline.weight(.medium))
                    if accessibleLayout || horizontalSizeClass != .regular {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(record.destinationName)
                                .lineLimit(accessibleLayout ? nil : 1)
                                .fixedSize(horizontal: false, vertical: accessibleLayout)
                            Text(record.createdAt, format: HistoryQuery.timestampStyle(for: record.createdAt))
                                .monospacedDigit()
                                .lineLimit(accessibleLayout ? nil : 1)
                                .fixedSize(horizontal: false, vertical: accessibleLayout)
                        }
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        if accessibleLayout, let savings = CompressionSavingsFormatter.summary(for: record) {
                            CompressionSavingsInlineRow(summary: savings, allowsWrapping: true)
                                .accessibilityIdentifier("history.savings.\(record.id.uuidString)")
                        }
                    } else {
                        HStack(spacing: 4) {
                            Text(record.destinationName).lineLimit(1)
                            Text("·")
                            Text(record.createdAt, format: HistoryQuery.timestampStyle(for: record.createdAt))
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
            .buttonStyle(UPicTactileButtonStyle(.listRow, cornerRadius: 0, haptic: isSelecting ? .selection : .none))
            .accessibilityIdentifier("history.details.\(record.id.uuidString)")
        }
        .clipShape(RoundedRectangle(cornerRadius: UPicTheme.tileRadius, style: .continuous))
        .iosFlagshipCard(radius: UPicTheme.tileRadius)
        .overlay {
            if isBatchSelected {
                RoundedRectangle(cornerRadius: UPicTheme.tileRadius, style: .continuous)
                    .strokeBorder(UPicTheme.brandAzure, lineWidth: 2.5)
                    .allowsHitTesting(false)
            }
        }
        .contentShape(Rectangle())
        .contentShape(.contextMenuPreview, RoundedRectangle(cornerRadius: UPicTheme.tileRadius, style: .continuous))
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("history.record.\(record.id.uuidString)")
        .contextMenu { recordContextMenu(record, generation: generation) }
    }

    private func iosRowActions(_ record: UploadRecord, generation: UUID?) -> some View {
        HStack(spacing: 0) {
            CopyLinkButton(filename: record.filename) { model.copy(model.output(for: record)) }
            Button(role: .destructive) {
                requestRecordDeletion(record, generation: generation)
            } label: {
                Image(systemName: "trash")
                    .frame(width: 44, height: 44)
                    .contentShape(Rectangle())
            }
            .accessibilityLabel(L10n.tr("删除历史记录"))
            .accessibilityHint(record.filename)
            .accessibilityIdentifier("history.delete.\(record.id.uuidString)")
        }
    }

    @ViewBuilder private func historyRow(_ record: UploadRecord, generation: UUID?) -> some View {
        let isSelecting = batchSelection.isActive
        let isBatchSelected = isSelecting && batchSelection.selectedIDs.contains(record.id)
        if accessibleLayout {
            VStack(alignment: .leading, spacing: 12) {
                HStack(spacing: 12) {
                    if isSelecting {
                        Button { batchSelection.toggle(record.id) } label: {
                            selectionBadge(selected: isBatchSelected)
                        }
                        .buttonStyle(UPicTactileButtonStyle(.compactPill, shape: .circle, haptic: .selection))
                        .accessibilityLabel(isBatchSelected ? L10n.tr("取消选择") : L10n.tr("选择"))
                    }
                    historyThumbnailButton(record)
                }
                Button {
                    if batchSelection.isActive { batchSelection.toggle(record.id) }
                    else { presentation = .details(record) }
                } label: {
                    VStack(alignment: .leading, spacing: 10) {
                        historyFilename(record)
                        VStack(alignment: .leading, spacing: 4) {
                            Text(record.destinationName).fixedSize(horizontal: false, vertical: true)
                            Text(record.createdAt, format: HistoryQuery.timestampStyle(for: record.createdAt))
                                .monospacedDigit()
                                .fixedSize(horizontal: false, vertical: true)
                        }.font(.caption).foregroundStyle(.secondary)
                        if let savings = CompressionSavingsFormatter.summary(for: record) {
                            CompressionSavingsInlineRow(summary: savings, allowsWrapping: true)
                                .accessibilityIdentifier("history.savings.\(record.id.uuidString)")
                        }
                    }.frame(maxWidth: .infinity, alignment: .leading).contentShape(Rectangle())
                }
                .buttonStyle(UPicTactileButtonStyle(.listRow, cornerRadius: 10, haptic: isSelecting ? .selection : .none))
                .accessibilityIdentifier("history.details.\(record.id.uuidString)")
                if !isSelecting {
                    iosRowActions(record, generation: generation)
                        .frame(maxWidth: .infinity, alignment: .trailing)
                }
            }
        } else {
            HStack(spacing: 12) {
                if isSelecting {
                    Button { batchSelection.toggle(record.id) } label: {
                        selectionBadge(selected: isBatchSelected)
                    }
                    .buttonStyle(UPicTactileButtonStyle(.compactPill, shape: .circle, haptic: .selection))
                    .accessibilityLabel(isBatchSelected ? L10n.tr("取消选择") : L10n.tr("选择"))
                }
                historyThumbnailButton(record)
                Button {
                    if batchSelection.isActive { batchSelection.toggle(record.id) }
                    else { presentation = .details(record) }
                } label: {
                    HStack(spacing: 12) {
                        VStack(alignment: .leading, spacing: 4) {
                            historyFilename(record)
                            HStack(spacing: 6) {
                                Text(record.destinationName).lineLimit(1)
                                Text("·")
                                Text(record.createdAt, format: HistoryQuery.timestampStyle(for: record.createdAt))
                                    .monospacedDigit()
                                    .lineLimit(1)
                                    .layoutPriority(1)
                            }.font(.caption).foregroundStyle(.secondary)
                            if let savings = CompressionSavingsFormatter.summary(for: record) {
                                CompressionSavingsInlineRow(summary: savings, allowsWrapping: true)
                                    .accessibilityIdentifier("history.savings.\(record.id.uuidString)")
                            }
                        }
                        Spacer(minLength: 0)
                    }.contentShape(Rectangle())
                }
                .buttonStyle(UPicTactileButtonStyle(.listRow, cornerRadius: 10, haptic: isSelecting ? .selection : .none))
                .accessibilityIdentifier("history.details.\(record.id.uuidString)")
                if !isSelecting {
                    iosRowActions(record, generation: generation)
                }
            }
        }
    }

    private func historyFilename(_ record: UploadRecord) -> some View {
        Text(record.filename).foregroundStyle(.primary).lineLimit(accessibleLayout ? nil : 1)
            .truncationMode(.middle).fixedSize(horizontal: false, vertical: accessibleLayout)
            .accessibilityIdentifier("history.filename.\(record.id.uuidString)")
    }
    #endif

    private func selectionBadge(selected: Bool, onMedia: Bool = false) -> some View {
        Image(systemName: selected ? "checkmark.circle.fill" : "circle")
            .font(.system(size: 20, weight: .semibold))
            .symbolRenderingMode(.palette)
            .foregroundStyle(selected || onMedia ? Color.white : Color.secondary, UPicTheme.brandAzure)
            .background { if onMedia { Circle().fill(.black.opacity(0.52)) } }
            .shadow(color: .black.opacity(onMedia ? 0.22 : 0), radius: 3, y: 1)
            .accessibilityHidden(true)
    }

    private func historyThumbnailButton(_ record: UploadRecord) -> some View {
        let supportsPreview = HistoryPreviewRequest.supports(record)
        return Button {
            if batchSelection.isActive {
                batchSelection.toggle(record.id)
            } else {
                presentation = supportsPreview ? .preview(record) : .details(record)
            }
        } label: {
            ThumbnailView(model: model, record: record, maxPixelSize: 120)
                #if os(macOS)
                .frame(width: 36, height: 36)
                .clipShape(RoundedRectangle(cornerRadius: 7, style: .continuous))
                .overlay {
                    RoundedRectangle(cornerRadius: 7, style: .continuous)
                        .strokeBorder(Color.primary.opacity(0.08), lineWidth: 0.5)
                }
                #else
                .frame(width: 56, height: 56).clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                #endif
        }
        #if os(macOS)
        .buttonStyle(MacCardButtonStyle(.media, cornerRadius: 7))
        #else
        .buttonStyle(UPicTactileButtonStyle(.media, cornerRadius: 10, haptic: batchSelection.isActive ? .selection : .none))
        #endif
            .accessibilityLabel(batchSelection.isActive
                                ? (batchSelection.selectedIDs.contains(record.id) ? L10n.tr("取消选择") : L10n.tr("选择"))
                                : (supportsPreview ? L10n.tr("预览图片") : L10n.tr("查看详情")))
            .accessibilityHint(record.filename)
            .accessibilityIdentifier("history.preview.\(record.id.uuidString)")
    }

    #if os(macOS)
    private var selectedHistoryRecord: UploadRecord? { resolveSelectedHistoryRecord(for: query) }
    private var activeHistoryFocus: MacHistoryFocus { macHistoryLayoutMode == "grid" ? .grid : .table }
    private var isEditingTextInWindow: Bool { NSApp.keyWindow?.firstResponder is NSTextView }

    private func focusHistoryIfIdle(_ target: MacHistoryFocus) {
        if searchRequest != handledSearchRequest {
            handledSearchRequest = searchRequest
            return
        }
        guard !isEditingTextInWindow else { return }
        historyFocus = target
    }

    private func scheduleHistoryFocus(_ target: MacHistoryFocus, preserveTextEditing: Bool) {
        let capturedSearch = searchRequest
        historyFocus = nil
        DispatchQueue.main.async {
            guard presentation == nil,
                  searchRequest == capturedSearch,
                  activeHistoryFocus == target,
                  !preserveTextEditing || !isEditingTextInWindow else { return }
            historyFocus = target
        }
    }

    private func handleDeleteCommand(generation: UUID?) {
        if batchSelection.isActive {
            requestBatchDeletion(batchSelection.selectedIDs, generation: generation)
        } else if let record = selectedHistoryRecord {
            requestRecordDeletion(record, generation: generation)
        }
    }

    private func historyCopyProviders(in records: [UploadRecord]) -> [NSItemProvider] {
        guard presentation == nil, recordToDelete == nil, batchToDelete == nil else { return [] }
        let selected = batchSelection.isActive
            ? batchSelection.orderedRecords(from: records)
            : selectedHistoryRecord.map { [$0] } ?? []
        let text = selected.map { model.output(for: $0) }.joined(separator: "\n")
        guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return [] }
        showCopyToast(selected.count == 1 ? L10n.tr("已复制 1 个链接") : L10n.tr("已复制 \(selected.count) 个链接"))
        return [NSItemProvider(object: text as NSString)]
    }

    private func toggleMacRecord(_ id: UUID) {
        if NSEvent.modifierFlags.contains(.shift) {
            batchSelection.extend(to: id, in: filtered)
        } else {
            batchSelection.toggle(id)
        }
        historyFocus = activeHistoryFocus
    }

    private func handleMacKeyPress(
        _ press: KeyPress,
        in records: [UploadRecord],
        allowsHorizontal: Bool,
        columns: Int
    ) -> KeyPress.Result {
        guard presentation == nil, recordToDelete == nil, batchToDelete == nil,
              !deletingBatch, !isEditingTextInWindow else { return .ignored }
        let modifiers = press.modifiers.intersection([.command, .option, .control, .shift])
        if batchSelection.isActive {
            if modifiers == .command && press.characters.lowercased() == "a" {
                batchSelection.selectAll(in: records)
                return .handled
            }
            guard modifiers.isEmpty else { return .ignored }
            switch press.key {
            case .escape:
                batchSelection.exit()
                return .handled
            case .return, .space, .upArrow, .downArrow, .leftArrow, .rightArrow, .home, .end:
                return .handled
            default: return .ignored
            }
        }
        guard modifiers.isEmpty else { return .ignored }
        if press.key == .return || press.key == .space {
            guard press.phase == .down, let record = selectedHistoryRecord else { return .ignored }
            presentation = HistoryPreviewRequest.supports(record) ? .preview(record) : .details(record)
            return .handled
        }

        let action: HistoryNavigationAction?
        switch press.key {
        case .leftArrow: action = allowsHorizontal ? .left : nil
        case .rightArrow: action = allowsHorizontal ? .right : nil
        case .upArrow: action = .up
        case .downArrow: action = .down
        case .home: action = .first
        case .end: action = .last
        default: action = nil
        }
        guard let action,
              let nextID = HistoryKeyboardNavigation.nextSelection(
                  in: records.map(\.id),
                  current: selectedRecordID,
                  action: action,
                  columns: columns,
                  isRightToLeft: layoutDirection == .rightToLeft
              ) else {
            return .ignored
        }
        selectedRecordID = nextID
        return .handled
    }

    @ViewBuilder
    private func macHistoryContent(
        visibleRecords: [UploadRecord],
        targets: [(id: UUID, name: String)],
        generation: UUID?
    ) -> some View {
        HStack(spacing: 10) {
            MacTintedBadge(symbol: "clock.fill", color: .teal, size: 24)
            Text(L10n.tr("上传历史")).font(.headline)
            filterActions(hasResults: !visibleRecords.isEmpty)
            Spacer(minLength: 0)
            if !model.records.isEmpty || batchSelection.isActive {
                Button {
                    withAnimation(.easeOut(duration: 0.16)) {
                        if batchSelection.isActive {
                            batchSelection.exit()
                        } else {
                            batchSelection.enter(selecting: selectedRecordID)
                            historyFocus = activeHistoryFocus
                        }
                    }
                } label: {
                    Label(batchSelection.isActive ? L10n.tr("完成多选") : L10n.tr("多选"),
                          systemImage: batchSelection.isActive ? "checkmark.circle.fill" : "checklist")
                }
                .controlSize(.small)
                .buttonStyle(.bordered)
                .tint(batchSelection.isActive ? UPicTheme.brandAzure : nil)
                .disabled(visibleRecords.isEmpty && !batchSelection.isActive)
                .accessibilityIdentifier("history.multiSelectToggle")
            }
            if !model.records.isEmpty {
                Picker(L10n.tr("视图模式"), selection: $macHistoryLayoutMode) {
                    Image(systemName: "square.grid.2x2").tag("grid")
                        .accessibilityLabel(L10n.tr("切换为画廊视图"))
                    Image(systemName: "list.bullet").tag("list")
                        .accessibilityLabel(L10n.tr("切换为列表视图"))
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .frame(width: 68)
                .accessibilityIdentifier("history.layoutToggle")
            }
            MacSearchField(text: $search, placeholder: L10n.tr("搜索文件、目标或链接"), identifier: "history.search", focusRequest: searchRequest)
                .frame(minWidth: 146, idealWidth: 224, maxWidth: 224, minHeight: 28, maxHeight: 28)
            historyMenu(records: visibleRecords, targets: targets).labelStyle(.iconOnly).menuStyle(.borderlessButton).fixedSize()
        }
        .padding(.horizontal, MacTheme.pageHorizontalPadding)
        .frame(minHeight: 54)

        if !model.records.isEmpty {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 7) {
                    ForEach(HistoryQuery.FileTypeFilter.allCases) { type in
                        macFilterChip(title: type.label, symbol: type.symbol, selected: historyFileType == type) {
                            historyFileType = type
                            historyFocus = activeHistoryFocus
                        }
                        .accessibilityIdentifier("history.filter.type.\(type.rawValue)")
                    }
                    if targets.count > 1 || historyDestinationID != nil {
                        Divider()
                            .frame(height: 16)
                            .padding(.horizontal, 3)
                        macFilterChip(title: L10n.tr("全部目标"), selected: historyDestinationID == nil) {
                            historyDestinationID = nil
                            historyFocus = activeHistoryFocus
                        }
                        .accessibilityIdentifier("history.filter.target.all")
                        ForEach(targets, id: \.id) { target in
                            macFilterChip(title: target.name, selected: historyDestinationID == target.id) {
                                historyDestinationID = target.id
                                historyFocus = activeHistoryFocus
                            }
                            .accessibilityIdentifier("history.filter.target.\(target.id.uuidString)")
                        }
                    }
                }
                .padding(.horizontal, MacTheme.pageHorizontalPadding)
            }
            .padding(.bottom, 10)
        }

        Group {
            if visibleRecords.isEmpty {
                macHistoryEmptyState
            } else if macHistoryLayoutMode == "grid" {
                macGrid(records: visibleRecords, generation: generation)
            } else {
                macTable(records: visibleRecords, generation: generation)
                    .clipShape(RoundedRectangle(cornerRadius: MacTheme.cardRadius, style: .continuous))
                    .macFlagshipCard(radius: MacTheme.cardRadius)
                    .padding(.horizontal, MacTheme.pageHorizontalPadding)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func macBatchSelectionBar(visibleRecords: [UploadRecord], generation: UUID?) -> some View {
        let selectedCount = visibleRecords.reduce(0) { $0 + (batchSelection.selectedIDs.contains($1.id) ? 1 : 0) }
        let allSelected = !visibleRecords.isEmpty && selectedCount == visibleRecords.count
        let shareProxy = lazyBatchTransferable(visibleRecords: visibleRecords)
        return HStack(spacing: 8) {
            MacMetadataPill(
                text: L10n.tr("已选择 \(selectedCount) 项"),
                symbol: "checkmark.circle.fill",
                tint: UPicTheme.brandAzure,
                prominent: true
            )
            .fixedSize()
            .accessibilityIdentifier("history.batch.count")
            Button(L10n.tr("全选")) {
                batchSelection.selectAll(in: visibleRecords)
                historyFocus = activeHistoryFocus
            }
            .controlSize(.small)
            .fixedSize()
            .disabled(visibleRecords.isEmpty || allSelected)
            .accessibilityIdentifier("history.batch.selectAll")
            Button(L10n.tr("取消全选")) {
                batchSelection.clear()
                scheduleHistoryFocus(activeHistoryFocus, preserveTextEditing: false)
            }
            .controlSize(.small)
            .fixedSize()
            .disabled(selectedCount == 0)
            .accessibilityIdentifier("history.batch.clear")
            batchDeleteButton(generation: generation, selectedCount: selectedCount)
                .fixedSize()
            Spacer(minLength: 4)
            ShareLink(item: shareProxy, preview: SharePreview(L10n.tr("分享链接"))) {
                Image(systemName: "square.and.arrow.up")
            }
            .buttonStyle(.bordered)
            .controlSize(.small)
            .help(L10n.tr("分享链接"))
            .accessibilityLabel(L10n.tr("分享链接"))
            .accessibilityIdentifier("history.batch.share")
            .disabled(selectedCount == 0)
            ShareCopyButton(
                title: selectedCount == 0
                    ? L10n.tr("复制链接")
                    : selectedCount == 1
                        ? L10n.tr("复制 1 个链接")
                        : L10n.tr("复制 \(selectedCount) 个链接"),
                hint: model.preferences.outputFormat.label,
                identifier: "history.batch.copy",
                prominent: true
            ) {
                let batchOutput = formatBatchOutput(from: visibleRecords)
                guard !batchOutput.isEmpty else { return false }
                let ok = model.copy(batchOutput)
                if ok {
                    showCopyToast(selectedCount == 1 ? L10n.tr("已复制 1 个链接") : L10n.tr("已复制 \(selectedCount) 个链接"))
                }
                return ok
            }
            .controlSize(.small)
            .disabled(selectedCount == 0)
            Menu {
                CopyAsMenuItems(customTemplates: model.preferences.customOutputTemplates) { format, template, label in
                    let selectedRecords = batchSelection.orderedRecords(from: visibleRecords)
                    copyRecords(selectedRecords, format: format, customTemplate: template, label: label)
                }
            } label: {
                Label(L10n.tr("复制为"), systemImage: "doc.on.clipboard")
            }
            .menuStyle(.borderedButton)
            .controlSize(.small)
            .fixedSize()
            .disabled(selectedCount == 0)
            .accessibilityLabel(L10n.tr("复制为"))
            .accessibilityIdentifier("history.batch.copyAs")
            Button(L10n.tr("完成")) {
                batchSelection.exit()
            }
            .controlSize(.small)
            .fixedSize()
            .accessibilityIdentifier("history.batch.done")
        }
        .padding(.horizontal, MacTheme.pageHorizontalPadding)
        .frame(height: 46)
        .background(Color(nsColor: .windowBackgroundColor))
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("history.batchBar")
    }

    private func macFilterChip(title: String, symbol: String? = nil, selected: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 4) {
                if let symbol {
                    Image(systemName: symbol)
                        .font(.system(size: 10, weight: .semibold))
                }
                Text(title)
                    .font(.caption.weight(selected ? .semibold : .medium))
                    .lineLimit(1)
            }
            .fixedSize()
            .foregroundStyle(selected ? .white : .primary)
            .padding(.horizontal, 11)
            .padding(.vertical, 5)
            .background(
                Capsule(style: .continuous)
                    .fill(selected ? AnyShapeStyle(UPicTheme.brandGradient) : AnyShapeStyle(MacTheme.cardSurface))
            )
            .overlay {
                if !selected {
                    Capsule(style: .continuous)
                        .strokeBorder(Color.primary.opacity(0.09), lineWidth: 0.5)
                }
            }
        }
        .buttonStyle(MacPillButtonStyle(shape: .capsule, hoverTint: UPicTheme.brandAzure))
        .accessibilityAddTraits(selected ? .isSelected : [])
    }

    private var macHistoryEmptyState: some View {
        let isFilteredEmpty = !model.records.isEmpty && query.isFiltering
        return VStack(spacing: 14) {
            MacTintedBadge(
                symbol: isFilteredEmpty ? "magnifyingglass" : "photo.stack.fill",
                color: UPicTheme.brandAzure,
                size: 54
            )
            VStack(spacing: 6) {
                Text(isFilteredEmpty ? L10n.tr("没有匹配的记录") : L10n.tr("还没有上传记录"))
                    .font(.headline)
                Text(isFilteredEmpty ? L10n.tr("试试其他文件名或上传目标。") : L10n.tr("上传完成后，可以在这里复制和分享链接。"))
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if isFilteredEmpty {
                Button(historyDestinationID == nil && historyFileType == .all ? L10n.tr("清除搜索") : L10n.tr("重置筛选")) {
                    resetHistoryFilters()
                    historyFocus = activeHistoryFocus
                }
                .buttonStyle(.borderedProminent)
                .tint(UPicTheme.brandAzure)
                .controlSize(.small)
                .accessibilityIdentifier("history.empty.reset")
            }
        }
        .padding(24)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .macFlagshipCard(radius: MacTheme.cardRadius)
        .padding(.horizontal, MacTheme.pageHorizontalPadding)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("history.empty")
    }

    private func macGrid(records: [UploadRecord], generation: UUID?) -> some View {
        let columns = Array(
            repeating: GridItem(.flexible(), spacing: HistoryKeyboardNavigation.gridSpacing),
            count: macGridColumnCount
        )
        return ScrollViewReader { proxy in
            ScrollView {
                LazyVGrid(columns: columns, spacing: HistoryKeyboardNavigation.gridSpacing) {
                    ForEach(records) { record in
                        macGridCard(record, generation: generation)
                            .id(record.id)
                    }
                }
                .padding(.horizontal, MacTheme.pageHorizontalPadding)
                .padding(.vertical, 4)
            }
            .onGeometryChange(for: Int.self) { geometry in
                HistoryKeyboardNavigation.gridColumnCount(
                    availableWidth: max(0, geometry.size.width - MacTheme.pageHorizontalPadding * 2)
                )
            } action: { newCount in
                macGridColumnCount = newCount
            }
            .focusable()
            .focusEffectDisabled()
            .focused($historyFocus, equals: .grid)
            .onAppear {
                if let selectedRecordID { proxy.scrollTo(selectedRecordID) }
                focusHistoryIfIdle(.grid)
            }
            .onChange(of: selectedRecordID) { _, newValue in
                if let newValue { proxy.scrollTo(newValue) }
            }
            .onKeyPress(phases: [.down, .repeat]) { press in
                handleMacKeyPress(press, in: records, allowsHorizontal: true, columns: macGridColumnCount)
            }
            .onDeleteCommand { handleDeleteCommand(generation: generation) }
            .onCopyCommand { historyCopyProviders(in: records) }
        }
    }

    private func macGridCard(_ record: UploadRecord, generation: UUID?) -> some View {
        let supportsPreview = HistoryPreviewRequest.supports(record)
        let isBatchSelected = batchSelection.isActive && batchSelection.selectedIDs.contains(record.id)
        let isSelected = batchSelection.isActive ? isBatchSelected : (selectedRecordID == record.id)
        return VStack(alignment: .leading, spacing: 0) {
            ZStack(alignment: .topTrailing) {
                Button {
                    if batchSelection.isActive {
                        toggleMacRecord(record.id)
                    } else {
                        selectedRecordID = record.id
                        presentation = supportsPreview ? .preview(record) : .details(record)
                    }
                } label: {
                    Rectangle()
                        .fill(Color.primary.opacity(0.04))
                        .frame(height: 132)
                        .overlay {
                            ThumbnailView(model: model, record: record, maxPixelSize: 360)
                        }
                        .clipped()
                }
                .buttonStyle(MacCardButtonStyle(.media, cornerRadius: 0))
                .accessibilityLabel(batchSelection.isActive
                                    ? (isBatchSelected ? L10n.tr("取消选择") : L10n.tr("选择"))
                                    : (supportsPreview ? L10n.tr("预览图片") : L10n.tr("查看详情")))
                .accessibilityHint(record.filename)
                .accessibilityIdentifier("history.preview.\(record.id.uuidString)")

                if batchSelection.isActive {
                    selectionBadge(selected: isBatchSelected, onMedia: true)
                        .padding(8)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .allowsHitTesting(false)
                } else {
                    CopyLinkButton(filename: record.filename, elevatedBackdrop: true) {
                        model.copy(model.output(for: record))
                    }
                    .padding(8)
                }
            }
            .overlay(alignment: .bottomLeading) {
                if let percent = CompressionSavingsFormatter.savedPercent(for: record) {
                    let full = CompressionSavingsFormatter.format(for: record) ?? "-\(percent)%"
                    CompressionPercentBadge(text: "-\(percent)%", style: .overlay)
                        .padding(8)
                        .allowsHitTesting(false)
                        .help(full)
                        .accessibilityElement(children: .ignore)
                        .accessibilityLabel(full)
                        .accessibilityIdentifier("history.savings.\(record.id.uuidString)")
                }
            }

            MacGridCardMetadataRegion(
                onSingleClick: {
                    if batchSelection.isActive {
                        toggleMacRecord(record.id)
                    } else {
                        selectedRecordID = record.id
                        historyFocus = .grid
                    }
                },
                onDoubleClick: {
                    if batchSelection.isActive {
                        toggleMacRecord(record.id)
                    } else {
                        selectedRecordID = record.id
                        historyFocus = .grid
                        presentation = .details(record)
                    }
                }
            ) {
                VStack(alignment: .leading, spacing: 4) {
                    Text(record.filename)
                        .font(.callout.weight(.medium))
                        .foregroundStyle(.primary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                        .help(record.filename)
                        .accessibilityIdentifier("history.record.\(record.id.uuidString)")
                    HStack(spacing: 4) {
                        Text(record.destinationName).lineLimit(1)
                        Text("·")
                        Text(record.createdAt, format: HistoryQuery.timestampStyle(for: record.createdAt))
                            .monospacedDigit()
                    }
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                }
                .padding(.horizontal, 11)
                .padding(.vertical, 9)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .clipShape(RoundedRectangle(cornerRadius: MacTheme.cardRadius, style: .continuous))
        .macFlagshipCard(radius: MacTheme.cardRadius)
        .overlay {
            if isSelected {
                RoundedRectangle(cornerRadius: MacTheme.cardRadius, style: .continuous)
                    .strokeBorder(UPicTheme.brandAzure, lineWidth: 2)
                    .allowsHitTesting(false)
            }
        }
        .macHoverHighlight(radius: MacTheme.cardRadius)
        .contentShape(Rectangle())
        .contextMenu {
            recordContextMenu(record, generation: generation)
        }
    }

    private func macTable(records: [UploadRecord], generation: UUID?) -> some View {
        // Keep one native table and its scroll position. In checkbox mode a native row
        // selection is a click, never a replacement for the checked set.
        let selection = Binding<UUID?>(
            get: { batchSelection.isActive ? nil : selectedRecordID },
            set: { id in
                if batchSelection.isActive {
                    if let id { toggleMacRecord(id) }
                } else {
                    selectedRecordID = id
                }
            }
        )
        return ScrollViewReader { proxy in
            Table(records, selection: selection) { macTableColumns }
            .alternatingRowBackgrounds(.disabled)
            .focusable()
            .focusEffectDisabled()
            .focused($historyFocus, equals: .table)
            .simultaneousGesture(TapGesture().onEnded { historyFocus = .table })
            .onAppear {
                if let selectedRecordID { proxy.scrollTo(selectedRecordID) }
                focusHistoryIfIdle(.table)
            }
            .onChange(of: selectedRecordID) { _, id in
                if let id {
                    if presentation == nil { historyFocus = .table }
                    proxy.scrollTo(id)
                }
            }
            .onKeyPress(phases: [.down, .repeat]) { press in
                handleMacKeyPress(press, in: records, allowsHorizontal: false, columns: 1)
            }
            .onDeleteCommand { handleDeleteCommand(generation: generation) }
            .onCopyCommand { historyCopyProviders(in: records) }
            .contextMenu(forSelectionType: UUID.self) { ids in
                if ids.count > 1 {
                    batchContextMenu(records.filter { ids.contains($0.id) }, generation: generation)
                } else if let id = ids.first, let record = model.recordsByID[id] ?? records.first(where: { $0.id == id }) {
                    recordContextMenu(record, generation: generation)
                }
            } primaryAction: { ids in
                if !batchSelection.isActive, let id = ids.first, let record = model.recordsByID[id] ?? records.first(where: { $0.id == id }) {
                    selectedRecordID = record.id
                    presentation = HistoryPreviewRequest.supports(record) ? .preview(record) : .details(record)
                }
            }
        }
    }

    @TableColumnBuilder<UploadRecord, Never>
    private var macTableColumns: some TableColumnContent<UploadRecord, Never> {
        TableColumn(L10n.tr("文件")) { record in
            HStack(spacing: 10) {
                if batchSelection.isActive {
                    let selected = batchSelection.selectedIDs.contains(record.id)
                    selectionBadge(selected: selected)
                        .accessibilityRepresentation {
                            Toggle(record.filename, isOn: Binding(
                                get: { batchSelection.selectedIDs.contains(record.id) },
                                set: { checked in
                                    if checked != batchSelection.selectedIDs.contains(record.id) { toggleMacRecord(record.id) }
                                }
                            ))
                        }
                    ThumbnailView(model: model, record: record, maxPixelSize: 120)
                        .frame(width: 36, height: 36)
                        .clipShape(RoundedRectangle(cornerRadius: 7, style: .continuous))
                } else {
                    historyThumbnailButton(record)
                }
                Text(record.filename).font(.callout.weight(.medium)).lineLimit(1).truncationMode(.middle)
                    .help(record.filename)
                    .accessibilityIdentifier("history.record.\(record.id.uuidString)")
                if let percent = CompressionSavingsFormatter.savedPercent(for: record) {
                    let full = CompressionSavingsFormatter.format(for: record) ?? "-\(percent)%"
                    CompressionPercentBadge(text: "-\(percent)%")
                        .fixedSize()
                        .help(full)
                        .accessibilityElement(children: .ignore)
                        .accessibilityLabel(full)
                        .accessibilityIdentifier("history.savings.\(record.id.uuidString)")
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .frame(height: 46)
            .contentShape(Rectangle())
            .accessibilityAddTraits(batchSelection.selectedIDs.contains(record.id) ? .isSelected : [])
            .id(record.id)
        }.width(min: 220, ideal: 340)
        TableColumn(L10n.tr("上传到")) { record in
            MacMetadataPill(text: record.destinationName)
                .frame(maxWidth: .infinity, alignment: .leading)
                .contentShape(Rectangle())
        }.width(min: 90, ideal: 120, max: 160)
        TableColumn(L10n.tr("上传时间")) { record in
            Text(record.createdAt, format: HistoryQuery.timestampStyle(for: record.createdAt))
                .font(.callout.monospacedDigit())
                .foregroundStyle(.secondary)
                .frame(maxWidth: .infinity, alignment: .leading)
                .contentShape(Rectangle())
        }.width(min: 148, ideal: 168)
        TableColumn("") { record in
            if !batchSelection.isActive {
                CopyLinkButton(filename: record.filename) { model.copy(model.output(for: record)) }
            }
        }.width(42)
    }
    #endif

    private func historyMenu(records: [UploadRecord], targets: [(id: UUID, name: String)]) -> some View {
        Menu {
            Picker(L10n.tr("排序"), selection: $historyOrder) {
                ForEach(HistoryQuery.Order.allCases) { order in Text(order.label).tag(order) }
            }
            Picker(L10n.tr("文件类型"), selection: $historyFileType) {
                ForEach(HistoryQuery.FileTypeFilter.allCases) { type in Text(type.label).tag(type) }
            }
            if targets.count > 1 || historyDestinationID != nil {
                Picker(L10n.tr("目标"), selection: $historyDestinationID) {
                    Text(L10n.tr("全部目标")).tag(nil as UUID?)
                    ForEach(targets, id: \.id) { target in Text(target.name).tag(Optional(target.id)) }
                }
            }
            Divider()
            Button(batchSelection.isActive ? L10n.tr("退出多选") : L10n.tr("选择多项"),
                   systemImage: batchSelection.isActive ? "checkmark.circle.fill" : "checklist") {
                #if os(iOS)
                selectionFeedbackRevision &+= 1
                #endif
                if batchSelection.isActive { batchSelection.exit() }
                else { batchSelection.enter(selecting: selectedRecordID) }
            }.disabled(records.isEmpty && !batchSelection.isActive)
            Button(query.isFiltering ? L10n.tr("复制当前列表链接") : L10n.tr("复制全部链接"), systemImage: "doc.on.doc") {
                let text = records.map { model.output(for: $0) }.joined(separator: "\n")
                if model.copy(text) {
                    #if os(iOS)
                    menuCopySuccessRevision &+= 1
                    #endif
                    showCopyToast(records.count == 1 ? L10n.tr("已复制 1 个链接") : L10n.tr("已复制 \(records.count) 个链接"))
                }
            }.disabled(records.isEmpty)
            Button(L10n.tr("导出全部历史…"), systemImage: "square.and.arrow.up") {
                let generation = model.snapshotGeneration
                Task {
                    do {
                        let data = try await model.exportHistory()
                        guard !Task.isCancelled, generation == model.snapshotGeneration else { return }
                        exportDocument = HistoryExportDocument(data: data); exporting = true
                    } catch { if generation == model.snapshotGeneration { model.error = error.localizedDescription } }
                }
            }.disabled(model.records.isEmpty)
        } label: { Label(L10n.tr("更多操作"), systemImage: "ellipsis.circle") }
            .accessibilityIdentifier("history.actions")
    }

    @ViewBuilder private func filterActions(hasResults: Bool) -> some View {
        if query.isFiltering && hasResults {
            Button(L10n.tr("重置筛选")) {
                resetHistoryFilters()
                #if os(macOS)
                scheduleHistoryFocus(activeHistoryFocus, preserveTextEditing: false)
                #endif
            }
            .controlSize(.small)
            .fixedSize()
            .accessibilityIdentifier("history.filter.reset")
        }
        if historyOrder != .newest {
            Label(historyOrder.label, systemImage: "arrow.up.arrow.down")
                .font(.caption)
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .accessibilityIdentifier("history.sort.active")
        }
    }

    private func resetHistoryFilters() { search = ""; historyDestinationID = nil; historyFileType = .all }
}

private extension View {
    func historyDeletionAlert(_ intent: Binding<HistoryRecordDeletionIntent?>,
                              confirm: @escaping (HistoryRecordDeletionIntent, Bool) -> Void) -> some View {
        alert(L10n.tr("删除这条上传记录？"), isPresented: Binding(
            get: { intent.wrappedValue != nil }, set: { if !$0 { intent.wrappedValue = nil } }
        ), presenting: intent.wrappedValue) { request in
            if request.supportsRemoteDelete {
                Button(L10n.tr("仅删除历史记录")) { confirm(request, false) }
                Button(L10n.tr("同时删除远端文件"), role: .destructive) { confirm(request, true) }
            } else {
                Button(L10n.tr("删除记录"), role: .destructive) { confirm(request, false) }
            }
            Button(L10n.tr("取消"), role: .cancel) {}
        } message: { request in
            Text(request.alertMessage)
        }
    }
}

private struct HistoryErrorPresenter: ViewModifier {
    let model: AppModel
    var enabled = true
    @State private var registeredErrorPresenter = false

    func body(content: Content) -> some View {
        content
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
            .alert(L10n.tr("未能完成操作"), isPresented: Binding(
                get: { registeredErrorPresenter && enabled && model.error != nil },
                set: { if !$0 && enabled { model.error = nil } }
            )) {
                Button(L10n.tr("好"), role: .cancel) { model.error = nil }
            } message: {
                Text(model.error ?? "")
            }
    }
}

private struct HistoryPreviewGallery: View {
    let model: AppModel
    let initial: UploadRecord
    let visibleRecords: [UploadRecord]
    let onDetails: (UploadRecord) -> Void
    var onNavigate: (UploadRecord) -> Void = { _ in }
    @State private var current: UploadRecord?

    var body: some View {
        let record = current ?? initial
        let neighbors = HistoryPreviewRequest.neighbors(of: record.id, in: visibleRecords)
        HistoryPreviewView(
            record: record,
            thumbnailData: historyThumbnailData(model: model, record: record),
            copy: { model.copy(model.output(for: record)) },
            copyFormatted: { format, template in
                model.copy(HistoryCopyFormatting.render(record: record, format: format, customTemplate: template, model: model))
            },
            customTemplates: model.preferences.customOutputTemplates,
            output: model.output(for: record),
            previous: navigation(to: neighbors.previous),
            next: navigation(to: neighbors.next),
            showDetails: { onDetails(record) }
        )
        .id(record.id)
        .modifier(HistoryErrorPresenter(model: model))
    }

    private func navigation(to record: UploadRecord?) -> (() -> Void)? {
        guard let record else { return nil }
        return {
            current = record
            onNavigate(record)
        }
    }
}

struct HistoryDetailView: View {
    let model: AppModel
    @State private var record: UploadRecord
    let visibleRecords: [UploadRecord]
    let onRequirePro: (() -> Void)?

    init(model: AppModel, record: UploadRecord, visibleRecords: [UploadRecord] = [], onRequirePro: (() -> Void)? = nil) {
        self.model = model
        self._record = State(initialValue: record)
        self.visibleRecords = visibleRecords
        self.onRequirePro = onRequirePro
    }

    @Environment(\.dismiss) private var dismiss
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @Environment(\.locale) private var locale
    #if os(iOS)
    @Environment(\.openURL) private var openURL
    #endif
    @State private var showingPreview = false
    @State private var reuploading = false
    @State private var isMounted = true
    @State private var recordToDelete: HistoryRecordDeletionIntent?
    @State private var deleting = false
    @State private var resumeProOnDisappear = false
    #if os(iOS)
    @State private var copiedAs = false
    @State private var copyAsRevision = 0
    @State private var copyAsSuccessRevision = 0
    @State private var reuploadRevision = 0
    #endif

    private var reuploadTargets: [Destination] {
        model.readyReuploadDestinations(excluding: record.destinationID)
    }

    private func triggerReupload(to destination: Destination) {
        guard !reuploading, let generation = model.snapshotGeneration else { return }
        #if os(iOS)
        reuploadRevision &+= 1
        #endif
        reuploading = true
        let requested = record
        Task {
            defer { reuploading = false }
            let ids = await model.reupload(requested, to: destination, expectedGeneration: generation)
            guard isMounted, model.snapshotGeneration == generation else { return }
            if model.showPro {
                model.showPro = false
                if let onRequirePro { onRequirePro() }
                else { resumeProOnDisappear = true }
                dismiss()
            } else if !ids.isEmpty {
                dismiss()
            }
        }
    }

    private func requestDeletion() {
        guard let generation = model.snapshotGeneration, recordToDelete == nil, !deleting, !reuploading else { return }
        let requested = record
        Task {
            guard let intent = await HistoryRecordDeletionIntent.prepare(record: requested, generation: generation, model: model),
                  isMounted, !showingPreview, record.id == requested.id, recordToDelete == nil,
                  !deleting, !reuploading else { return }
            recordToDelete = intent
        }
    }

    var body: some View {
        Group {
            #if os(macOS)
            DesktopHistoryDetail(record: record,
                                 output: model.output(for: record),
                                 formatLabel: model.preferences.outputFormat.label,
                                 compressionSummary: CompressionSavingsFormatter.format(for: record),
                                 reuploadTargets: reuploadTargets,
                                 isReuploading: reuploading,
                                 reupload: { triggerReupload(to: $0) },
                                 copy: { model.copy(model.output(for: record)) },
                                 copyFormatted: { format, template in
                                     model.copy(HistoryCopyFormatting.render(record: record, format: format, customTemplate: template, model: model))
                                 },
                                 customTemplates: model.preferences.customOutputTemplates,
                                 close: { dismiss() },
                                 delete: canDelete ? { requestDeletion() } : nil,
                                 preview: { showingPreview = true }) {
                ThumbnailView(model: model, record: record, maxPixelSize: 360)
            }
            #else
            NavigationStack {
                ScrollView {
                    VStack(alignment: .leading, spacing: 18) {
                        iosHeroCard
                        iosLinkCard
                        iosActionDeck
                    }
                    .padding(.horizontal, UPicTheme.pageHorizontalPadding)
                    .padding(.top, 12)
                    .padding(.bottom, 28)
                    .iosCenteredColumn(maxWidth: UPicTheme.sheetContentMaxWidth)
                }
                .background(UPicTheme.canvasBackground.ignoresSafeArea())
                .navigationTitle(L10n.tr("文件详情"))
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .confirmationAction) {
                        Button(L10n.tr("完成")) { dismiss() }
                            .accessibilityIdentifier("history.detail.done")
                    }
                }
            }
            .task(id: copyAsRevision) {
                guard copiedAs else { return }
                do { try await Task.sleep(for: .seconds(2)) } catch { return }
                copiedAs = false
            }
            #endif
        }
        .disabled(deleting)
        .sheet(isPresented: $showingPreview) {
            HistoryPreviewGallery(model: model, initial: record, visibleRecords: visibleRecords, onDetails: { current in
                record = current
                showingPreview = false
            })
        }
        .onAppear { isMounted = true }
        .onDisappear {
            isMounted = false
            if resumeProOnDisappear {
                resumeProOnDisappear = false
                model.showPro = true
            }
        }
        .onChange(of: model.snapshotGeneration) { _, _ in dismiss() }
        .modifier(HistoryErrorPresenter(model: model, enabled: !showingPreview && recordToDelete == nil))
        .historyDeletionAlert($recordToDelete) { intent, remote in
            deleting = true
            Task {
                defer { deleting = false }
                await intent.confirm(in: model, alsoDeleteRemote: remote)
                guard isMounted, model.snapshotGeneration == intent.generation,
                      model.recordsByID[intent.id] == nil else { return }
                dismiss()
            }
        }
    }

    private var canDelete: Bool { model.recordsByID[record.id] == record }

    #if os(iOS)
    private var iosHeroCard: some View {
        let supportsPreview = HistoryPreviewRequest.supports(record)
        return VStack(alignment: .leading, spacing: 0) {
            if supportsPreview {
                Button { showingPreview = true } label: {
                    ZStack(alignment: .bottomTrailing) {
                        Rectangle()
                            .fill(UPicTheme.elevatedSurface)
                            .frame(height: UIDevice.current.userInterfaceIdiom == .pad ? 164 : 216)
                            .overlay { ThumbnailView(model: model, record: record, maxPixelSize: 360) }
                            .clipped()

                        HStack(spacing: 5) {
                            Image(systemName: "arrow.up.left.and.arrow.down.right")
                                .font(.caption2.weight(.semibold))
                            Text(L10n.tr("查看大图"))
                                .font(.caption.weight(.semibold))
                        }
                        .foregroundStyle(.white)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 6)
                        .background(.black.opacity(0.62), in: Capsule())
                        .overlay { Capsule().strokeBorder(.white.opacity(0.22), lineWidth: 0.5) }
                        .padding(12)
                    }
                }
                .buttonStyle(UPicTactileButtonStyle(.media, cornerRadius: UPicTheme.cardRadius, haptic: .none))
                .accessibilityLabel(L10n.tr("预览图片"))
                .accessibilityHint(record.filename)
                .accessibilityIdentifier("history.detail.preview")
            } else {
                ZStack {
                    UPicTheme.elevatedSurface
                    ThumbnailView(model: model, record: record, maxPixelSize: 120)
                        .frame(width: 80, height: 80)
                        .clipShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
                        .accessibilityHidden(true)
                }
                .frame(maxWidth: .infinity)
                .frame(height: 132)
            }

            VStack(alignment: .leading, spacing: 12) {
                detailFilename

                iosMetadataSection

                HStack(spacing: 6) {
                    Image(systemName: "clock")
                        .font(.caption)
                    Text(record.createdAt.formatted(.dateTime.year().month().day().hour().minute().locale(locale)))
                        .font(.footnote)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .foregroundStyle(.secondary)
            }
            .padding(18)
        }
        .clipShape(RoundedRectangle(cornerRadius: UPicTheme.cardRadius, style: .continuous))
        .iosFlagshipCard()
    }

    @ViewBuilder private var iosMetadataSection: some View {
        let savings = CompressionSavingsFormatter.summary(for: record)
        if dynamicTypeSize.isAccessibilitySize {
            VStack(alignment: .leading, spacing: 8) {
                iosDetailDestinationTag(allowsWrapping: true)
                if let savings {
                    CompressionSavingsInlineRow(summary: savings, allowsWrapping: true)
                        .accessibilityIdentifier("history.detail.savings")
                } else if record.byteCount > 0 {
                    IOSMetadataPill(
                        text: CompressionSavingsFormatter.formatByteCount(record.byteCount),
                        symbol: "doc"
                    )
                    .fixedSize()
                }
            }
        } else {
            ViewThatFits(in: .horizontal) {
                HStack(alignment: .center, spacing: 8) {
                    iosDetailDestinationTag(allowsWrapping: false)
                        .fixedSize(horizontal: true, vertical: false)
                    if let savings {
                        CompressionSavingsInlineRow(summary: savings, allowsWrapping: false)
                            .accessibilityIdentifier("history.detail.savings")
                    } else if record.byteCount > 0 {
                        IOSMetadataPill(
                            text: CompressionSavingsFormatter.formatByteCount(record.byteCount),
                            symbol: "doc"
                        )
                        .fixedSize(horizontal: true, vertical: false)
                    }
                }
                VStack(alignment: .leading, spacing: 6) {
                    iosDetailDestinationTag(allowsWrapping: true)
                    if let savings {
                        CompressionSavingsInlineRow(summary: savings, allowsWrapping: true)
                            .accessibilityIdentifier("history.detail.savings")
                    } else if record.byteCount > 0 {
                        IOSMetadataPill(
                            text: CompressionSavingsFormatter.formatByteCount(record.byteCount),
                            symbol: "doc"
                        )
                        .fixedSize()
                    }
                }
            }
        }
    }

    @ViewBuilder private func iosDetailDestinationTag(allowsWrapping: Bool) -> some View {
        if allowsWrapping {
            HStack(alignment: .firstTextBaseline, spacing: 4) {
                Image(systemName: "externaldrive.fill")
                    .font(.caption2.weight(.semibold))
                Text(record.destinationName)
                    .font(.caption.weight(.semibold))
                    .fixedSize(horizontal: false, vertical: true)
            }
            .foregroundStyle(UPicTheme.brandAzure)
            .padding(.horizontal, 9)
            .padding(.vertical, 4)
            .background(
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .fill(UPicTheme.brandAzure.opacity(0.13))
            )
        } else {
            IOSMetadataPill(
                text: record.destinationName,
                symbol: "externaldrive.fill",
                tint: UPicTheme.brandAzure,
                prominent: true
            )
        }
    }

    private var iosLinkCard: some View {
        VStack(alignment: .leading, spacing: 12) {
            ViewThatFits(in: .horizontal) {
                HStack {
                    Text(L10n.tr("链接"))
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: true, vertical: false)
                    Spacer(minLength: 8)
                    IOSMetadataPill(
                        text: model.preferences.outputFormat.label,
                        symbol: "link",
                        tint: UPicTheme.brandAzure,
                        prominent: true
                    )
                    .fixedSize()
                }
                VStack(alignment: .leading, spacing: 6) {
                    Text(L10n.tr("链接"))
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(.secondary)
                    IOSMetadataPill(
                        text: model.preferences.outputFormat.label,
                        symbol: "link",
                        tint: UPicTheme.brandAzure,
                        prominent: true
                    )
                    .fixedSize()
                }
            }

            Text(model.output(for: record))
                .font(.callout.monospaced())
                .foregroundStyle(.primary)
                .textSelection(.enabled)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(12)
                .background(
                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                        .fill(UPicTheme.elevatedSurface)
                )
                .accessibilityIdentifier("history.detail.url")
        }
        .padding(18)
        .iosFlagshipCard(radius: UPicTheme.tileRadius)
    }

    private var iosActionDeck: some View {
        let output = model.output(for: record)
        let publicURL = URL(string: record.url).flatMap { HistoryPreviewRequest.isPublicLink($0) ? $0 : nil }
        let targets = reuploadTargets
        let copyButton = CopyLinkButton(filename: record.filename, showsTitle: true, prominent: true) {
            model.copy(output)
        }
        .accessibilityIdentifier("history.detail.copy")
        let copyAsMenu = Menu {
            CopyAsMenuItems(customTemplates: model.preferences.customOutputTemplates) { format, template, _ in
                let text = HistoryCopyFormatting.render(record: record, format: format, customTemplate: template, model: model)
                copyAsRevision += 1
                copiedAs = model.copy(text)
                if copiedAs {
                    copyAsSuccessRevision &+= 1
                }
            }
        } label: {
            HStack(spacing: 6) {
                Image(systemName: copiedAs ? "checkmark.circle.fill" : "doc.on.clipboard")
                    .font(.body.weight(.semibold))
                    .foregroundStyle(copiedAs ? .green : UPicTheme.brandAzure)
                    .contentTransition(.symbolEffect(.replace))
                Text(copiedAs ? L10n.tr("已复制") : L10n.tr("复制为"))
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(copiedAs ? Color.green : Color.primary)
                    .lineLimit(1)
                if !copiedAs {
                    Image(systemName: "chevron.up.chevron.down")
                        .font(.caption2.weight(.semibold))
                        .foregroundStyle(Color.secondary)
                }
            }
            .padding(.horizontal, 14)
            .frame(maxWidth: dynamicTypeSize.isAccessibilitySize ? .infinity : nil, minHeight: 52)
            .iosFlagshipCard(radius: UPicTheme.tileRadius)
        }
        .menuStyle(.button)
        .buttonStyle(UPicPassivePressButtonStyle(.surfaceBar, cornerRadius: UPicTheme.tileRadius))
        .tint(Color.primary)
        .fixedSize(horizontal: !dynamicTypeSize.isAccessibilitySize, vertical: false)
        .upicSensoryFeedback(.success, trigger: copyAsSuccessRevision)
        .accessibilityLabel(copiedAs ? L10n.tr("已复制") : L10n.tr("复制为"))
        .accessibilityIdentifier("history.detail.copyAs")
        return VStack(spacing: 12) {
            if dynamicTypeSize.isAccessibilitySize {
                VStack(spacing: 10) {
                    copyButton
                    copyAsMenu
                }
            } else {
                HStack(spacing: 10) {
                    copyButton
                    copyAsMenu
                }
            }

            Group {
                if let publicURL {
                    if dynamicTypeSize.isAccessibilitySize {
                        VStack(spacing: 10) {
                            iosShareTile(output: output)
                            iosOpenLinkTile(url: publicURL)
                        }
                    } else {
                        ViewThatFits(in: .horizontal) {
                            HStack(spacing: 12) {
                                iosShareTile(output: output, fixedLabel: true)
                                iosOpenLinkTile(url: publicURL, fixedLabel: true)
                            }
                            VStack(spacing: 10) {
                                iosShareTile(output: output)
                                iosOpenLinkTile(url: publicURL)
                            }
                        }
                    }
                } else {
                    iosShareTile(output: output)
                }
            }

            if publicURL != nil, !targets.isEmpty {
                Menu {
                    ForEach(targets) { destination in
                        Button(destination.name) {
                            triggerReupload(to: destination)
                        }
                    }
                } label: {
                    HStack(spacing: 8) {
                        if reuploading {
                            ProgressView().controlSize(.small)
                        } else {
                            Image(systemName: "arrow.triangle.2.circlepath")
                                .font(.body.weight(.semibold))
                                .foregroundStyle(.indigo)
                        }
                        Text(reuploading ? L10n.tr("正在转存…") : L10n.tr("转存到其他目标"))
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(Color.primary)
                            .lineLimit(1)
                            .minimumScaleFactor(0.85)
                    }
                    .padding(.horizontal, 14)
                    .frame(maxWidth: .infinity, minHeight: 52)
                    .iosFlagshipCard(radius: UPicTheme.tileRadius)
                }
                .menuStyle(.button)
                .buttonStyle(UPicPassivePressButtonStyle(.surfaceBar, cornerRadius: UPicTheme.tileRadius))
                .tint(Color.primary)
                .disabled(reuploading)
                .upicSensoryFeedback(.lightImpact, trigger: reuploadRevision)
                .accessibilityIdentifier("history.detail.reupload")
            }
            if canDelete {
                Button(role: .destructive, action: requestDeletion) {
                    Label(L10n.tr("删除历史记录"), systemImage: "trash")
                        .frame(maxWidth: .infinity, minHeight: 44)
                }
                .disabled(reuploading)
                .accessibilityIdentifier("history.detail.delete")
            }
        }
    }

    private func iosShareTile(output: String, fixedLabel: Bool = false) -> some View {
        ShareLink(item: output) {
            HStack(spacing: 8) {
                Image(systemName: "square.and.arrow.up")
                    .font(.body.weight(.semibold))
                    .foregroundStyle(UPicTheme.brandAzure)
                Text(L10n.tr("分享链接"))
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(Color.primary)
                    .lineLimit(1)
                    .fixedSize(horizontal: fixedLabel, vertical: false)
                    .minimumScaleFactor(fixedLabel ? 1 : 0.85)
            }
            .padding(.horizontal, 14)
            .frame(maxWidth: .infinity, minHeight: 52)
            .iosFlagshipCard(radius: UPicTheme.tileRadius)
        }
        .buttonStyle(UPicPassivePressButtonStyle(.surfaceTile, cornerRadius: UPicTheme.tileRadius))
        .accessibilityIdentifier("history.detail.share")
    }

    private func iosOpenLinkTile(url: URL, fixedLabel: Bool = false) -> some View {
        Button {
            openURL(url)
        } label: {
            HStack(spacing: 8) {
                Image(systemName: "safari")
                    .font(.body.weight(.semibold))
                    .foregroundStyle(.teal)
                Text(L10n.tr("在浏览器中打开"))
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(Color.primary)
                    .lineLimit(1)
                    .fixedSize(horizontal: fixedLabel, vertical: false)
                    .minimumScaleFactor(fixedLabel ? 1 : 0.85)
            }
            .padding(.horizontal, 14)
            .frame(maxWidth: .infinity, minHeight: 52)
            .iosFlagshipCard(radius: UPicTheme.tileRadius)
        }
        .buttonStyle(UPicTactileButtonStyle(.surfaceTile, cornerRadius: UPicTheme.tileRadius, haptic: .lightImpact))
        .accessibilityIdentifier("history.detail.open")
    }

    private var detailFilename: some View {
        Text(record.filename)
            .font(.headline)
            .foregroundStyle(.primary)
            .textSelection(.enabled)
            .fixedSize(horizontal: false, vertical: true)
            .accessibilityIdentifier("history.detail.filename")
    }
    #endif
}

/// Read only a thumbnail from the same library generation that opened the sheet.
/// Account changes dismiss the sheet and cannot leak a previous library's image.
@MainActor func historyThumbnailData(model: AppModel, record: UploadRecord) -> @MainActor () async -> Data? {
    let generation = model.snapshotGeneration
    return {
        guard let generation, generation == model.snapshotGeneration, !Task.isCancelled else { return nil }
        let bytes = try? await model.store.thumbnailData(for: record, expectedGeneration: generation)
        guard !Task.isCancelled, model.snapshotGeneration == generation,
              (try? await model.store.accountGeneration()) == generation else { return nil }
        return bytes
    }
}

private struct HistoryExportDocument: FileDocument {
    static let readableContentTypes: [UTType] = [.json]
    let data: Data
    init(data: Data) { self.data = data }
    init(configuration: ReadConfiguration) throws { data = configuration.file.regularFileContents ?? Data() }
    func fileWrapper(configuration: WriteConfiguration) throws -> FileWrapper { FileWrapper(regularFileWithContents: data) }
}

private struct LazyBatchLinksTransferable: Transferable, Sendable {
    let visibleRecords: [UploadRecord]
    let selectedIDs: Set<UUID>
    let format: OutputFormat
    let template: String
    let encodeURLPath: Bool
    let destinations: [Destination]

    static var transferRepresentation: some TransferRepresentation {
        ProxyRepresentation(exporting: { $0.render() })
    }

    func render() -> String {
        let suffixes = Dictionary(
            destinations.map { ($0.id, $0.urlSuffix) },
            uniquingKeysWith: { first, _ in first }
        )
        return visibleRecords.lazy
            .filter { selectedIDs.contains($0.id) }
            .map { record in
                format.render(
                    url: record.url,
                    filename: record.filename,
                    template: template,
                    encodeURLPath: encodeURLPath,
                    urlSuffix: suffixes[record.destinationID] ?? ""
                )
            }
            .joined(separator: "\n")
    }
}

struct ThumbnailView: View {
    let model: AppModel
    let record: UploadRecord
    var maxPixelSize: Int = 360
    @State private var loadedKey: ThumbnailImageCache.Key?
    @State private var image: PlatformImage?

    private var cacheKey: ThumbnailImageCache.Key? {
        guard record.deletedAt == nil,
              record.thumbnailPurgedAt == nil,
              let name = record.thumbnailName,
              let generation = model.snapshotGeneration else {
            return nil
        }
        return ThumbnailImageCache.Key(
            generation: generation,
            recordID: record.id,
            thumbnailName: name,
            updatedAt: record.updatedAt,
            maxPixelSize: maxPixelSize
        )
    }

    var body: some View {
        if let key = cacheKey {
            let resolved: PlatformImage? = if loadedKey == key, let image {
                image
            } else {
                ThumbnailImageCache.shared.cachedImage(for: key)
            }
            Group {
                if let resolved, resolved.size.width > 2, resolved.size.height > 2 {
                    #if os(macOS)
                    Image(nsImage: resolved).resizable().scaledToFill()
                    #else
                    Image(uiImage: resolved).resizable().scaledToFill()
                    #endif
                } else {
                    placeholder
                }
            }
            .task(id: key) {
                if let cached = ThumbnailImageCache.shared.cachedImage(for: key) {
                    loadedKey = key
                    image = cached
                    return
                }
                loadedKey = nil
                image = nil
                guard let generation = key.generation else { return }
                let store = model.store
                let recordSnapshot = record
                let loaded = await ThumbnailImageCache.shared.load(
                    key: key,
                    diskURL: {
                        store.cachedThumbnailURL(for: recordSnapshot, expectedGeneration: generation)
                    },
                    fallbackData: {
                        try? await store.thumbnailData(for: recordSnapshot, expectedGeneration: generation)
                    }
                )
                guard !Task.isCancelled, model.snapshotGeneration == generation else { return }
                loadedKey = key
                image = loaded
            }
        } else {
            placeholder
        }
    }

    private var placeholder: some View {
        Image(systemName: HistoryQuery.FileTypeFilter.category(for: record).symbol)
            .font(.system(size: 18, weight: .regular)).foregroundStyle(.secondary)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(Color.secondary.opacity(0.08))
    }
}

#if os(macOS)
/// Hover + active mouse-down highlight wrapper for macOS History grid card metadata.
/// Preserves single-click select, double-click open detail, right-click context menu,
/// and direct `AXStaticText` accessibility exposure of `history.record.<id>`.
private struct MacGridCardMetadataRegion<Content: View>: View {
    let onSingleClick: () -> Void
    let onDoubleClick: () -> Void
    @ViewBuilder let content: Content

    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.isEnabled) private var isEnabled
    @State private var pointerState = UPicMacPointerState()
    @State private var regionSize: CGSize = .zero
    @GestureState private var isPressing = false

    var body: some View {
        let isHovered = pointerState.effectiveHovered(isEnabled: isEnabled)
        let isPressed = pointerState.effectivePressed(isPressing, isEnabled: isEnabled)
        let backgroundColor: Color = {
            if isPressed {
                return UPicInteractionTokens.macRowPressFill(for: colorScheme).color
            }
            if isHovered {
                return UPicInteractionTokens.macRowHoverFill(for: colorScheme).color
            }
            return .clear
        }()
        let fillAnimation: Animation = isPressed
            ? .easeOut(duration: UPicInteractionTokens.macPressInDuration)
            : .easeOut(duration: UPicInteractionTokens.macHoverDuration)

        content
            .background {
                Rectangle()
                    .fill(backgroundColor)
                    .animation(fillAnimation, value: isPressed)
                    .animation(.easeOut(duration: UPicInteractionTokens.macHoverDuration), value: isHovered)
            }
            .contentShape(Rectangle())
            .onGeometryChange(for: CGSize.self) { $0.size } action: { regionSize = $0 }
            .onTapGesture(count: 2) { onDoubleClick() }
            .onTapGesture { onSingleClick() }
            .simultaneousGesture(
                DragGesture(minimumDistance: 0)
                    .updating($isPressing) { value, state, _ in
                        state = regionSize == .zero || CGRect(origin: .zero, size: regionSize).contains(value.location)
                    }
            )
            .onHover { pointerState.setHovered($0, isEnabled: isEnabled) }
            .onChange(of: isEnabled) { _, enabled in
                pointerState.handleEnabledChange(enabled)
            }
            .onDisappear {
                pointerState.reset()
            }
    }
}
#endif
