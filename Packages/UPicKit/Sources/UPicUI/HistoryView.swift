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
    @State private var historyOrder: HistoryQuery.Order = .newest
    @State private var queryCache = HistoryQueryCache()
    @State private var presentation: HistoryPresentation?
    @State private var selectedRecordID: UUID?
    @State private var recordToDelete: HistoryRecordDeletionIntent?
    @State private var exportDocument: HistoryExportDocument?
    @State private var exporting = false
    private var query: HistoryQuery { HistoryQuery(search: search, destinationID: historyDestinationID, order: historyOrder) }
    var filtered: [UploadRecord] { queryCache.apply(query, to: model.records) }

    var body: some View {
        let visibleRecords = filtered
        let presentedGeneration = model.snapshotGeneration
        return VStack(spacing: 0) {
            #if os(macOS)
            macHistoryContent(visibleRecords: visibleRecords, generation: presentedGeneration)
            #else
            iosHistoryContent(visibleRecords: visibleRecords, generation: presentedGeneration)
            #endif
        }
        #if os(macOS)
        .safeAreaInset(edge: .bottom, spacing: 0) {
            VStack(spacing: 0) {
                Divider()
                HStack(spacing: 10) {
                    Text(query.isFiltering ? L10n.tr("\(visibleRecords.count) / \(model.records.count) 个文件") : L10n.tr("\(visibleRecords.count) 个文件"))
                        .font(.caption).foregroundStyle(.secondary)
                    MacMetadataPill(text: model.snapshot.preferences.outputFormat.label, symbol: "link")
                    Spacer()
                    if let selected = selectedHistoryRecord {
                        CopyLinkButton(filename: selected.filename, showsTitle: true) {
                            model.copy(model.output(url: selected.url, filename: selected.filename))
                        }
                        .controlSize(.small)
                        if HistoryPreviewRequest.supports(selected) {
                            Button(L10n.tr("预览"), systemImage: "photo") {
                                presentation = .preview(selected)
                            }
                            .controlSize(.small)
                        }
                    }
                    Button(L10n.tr("详情"), systemImage: "info.circle") {
                        if let record = selectedHistoryRecord { presentation = .details(record) }
                    }
                        .disabled(selectedHistoryRecord == nil).controlSize(.small)
                        .accessibilityIdentifier("history.openSelected")
                }
                .padding(.horizontal, MacTheme.pageHorizontalPadding)
                .frame(height: 46)
                .background(Color(nsColor: .windowBackgroundColor))
            }
        }
        .background(MacCanvasBackground())
        .onChange(of: search) { _, _ in
            if selectedHistoryRecord == nil { selectedRecordID = nil }
        }
        .onChange(of: searchRequest) { _, newValue in
            handledSearchRequest = newValue
        }
        .onChange(of: macHistoryLayoutMode) { _, _ in
            if presentation == nil {
                scheduleHistoryFocus(activeHistoryFocus, preserveTextEditing: false)
            }
        }
        .onChange(of: presentation == nil) { wasNil, isNil in
            if !wasNil && isNil {
                scheduleHistoryFocus(activeHistoryFocus, preserveTextEditing: true)
            }
        }
        #endif
        #if os(iOS)
        .searchable(text: $search, prompt: L10n.tr("搜索文件名或目标"))
        .toolbar {
            ToolbarItemGroup(placement: .topBarTrailing) {
                if !model.records.isEmpty {
                    Button {
                        withAnimation(.snappy(duration: 0.2)) {
                            historyLayoutMode = historyLayoutMode == "grid" ? "list" : "grid"
                        }
                    } label: {
                        Image(systemName: historyLayoutMode == "grid" ? "list.bullet" : "square.grid.2x2")
                    }
                    .accessibilityLabel(historyLayoutMode == "grid" ? L10n.tr("切换为列表视图") : L10n.tr("切换为画廊视图"))
                    .accessibilityIdentifier("history.layoutToggle")
                }
                historyMenu(records: visibleRecords)
            }
        }
        #endif
        .sheet(item: $presentation) { item in
            switch item {
            case .details(let record): HistoryDetailView(model: model, record: record)
            case .preview(let record):
                HistoryPreviewView(
                    record: record,
                    thumbnailData: historyThumbnailData(model: model, record: record),
                    copy: { model.copy(model.output(url: record.url, filename: record.filename)) }
                )
            }
        }
        .alert(L10n.tr("删除这条上传记录？"), isPresented: Binding(get: { recordToDelete != nil }, set: { if !$0 { recordToDelete = nil } })) {
            Button(L10n.tr("取消"), role: .cancel) { recordToDelete = nil }
            Button(L10n.tr("删除记录"), role: .destructive) {
                guard let record = recordToDelete else { return }
                recordToDelete = nil
                Task { await model.deleteRecord(record.id, expectedGeneration: record.generation) }
            }
        } message: {
            Text(L10n.tr("会从同步的历史中移除“\(recordToDelete?.filename ?? "")”。存储服务中的文件不受影响。"))
        }
        .fileExporter(isPresented: $exporting, document: exportDocument, contentType: .json, defaultFilename: "uPic-history") { result in
            if case .failure(let error) = result { model.error = error.localizedDescription }
            exportDocument = nil
        }
        .onChange(of: model.snapshotGeneration) { _, _ in
            exporting = false; exportDocument = nil; presentation = nil; selectedRecordID = nil; recordToDelete = nil
            Task { await HistoryPreviewLoader.shared.clear() }
            queryCache.reset()
            resetHistoryFilters()
        }
        .onChange(of: historyDestinationID) { _, _ in
            if !model.records.contains(where: { $0.id == selectedRecordID && query.matches($0) }) { selectedRecordID = nil }
        }
    }

    private func requestRecordDeletion(_ record: UploadRecord, generation: UUID?) {
        guard let generation, generation == model.snapshotGeneration else { return }
        recordToDelete = HistoryRecordDeletionIntent(record: record, generation: generation)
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

    @ViewBuilder private func iosHistoryContent(visibleRecords: [UploadRecord], generation: UUID?) -> some View {
        if visibleRecords.isEmpty {
            ScrollView {
                VStack(spacing: 18) {
                    Spacer(minLength: 60)
                    IOSTintedSymbolBadge(
                        symbol: query.isFiltering ? "magnifyingglass" : "photo.stack.fill",
                        color: UPicTheme.brandAzure,
                        size: 68
                    )
                    VStack(spacing: 8) {
                        Text(query.isFiltering ? L10n.tr("没有匹配的记录") : L10n.tr("还没有上传记录"))
                            .font(.title3.weight(.semibold))
                            .multilineTextAlignment(.center)
                        Text(query.isFiltering
                             ? L10n.tr("试试其他文件名或上传目标。")
                             : L10n.tr("上传完成的照片和文件会在这里汇集，随时回看和复制链接。"))
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                            .multilineTextAlignment(.center)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    .padding(.horizontal, 24)
                    if query.isFiltering {
                        Button {
                            resetHistoryFilters()
                        } label: {
                            Text(historyDestinationID == nil ? L10n.tr("清除搜索") : L10n.tr("重置筛选"))
                                .font(.subheadline.weight(.semibold))
                                .foregroundStyle(.white)
                                .padding(.horizontal, 22)
                                .padding(.vertical, 12)
                                .background(UPicTheme.brandGradient, in: Capsule())
                                .shadow(color: UPicTheme.brandAzure.opacity(0.22), radius: 10, y: 4)
                        }
                        .buttonStyle(IOSCardPressStyle())
                    }
                    Spacer(minLength: 60)
                }
                .frame(maxWidth: 520, minHeight: 420)
                .frame(maxWidth: .infinity)
            }
            .background(UPicTheme.canvasBackground.ignoresSafeArea())
        } else {
            let targets = HistoryQuery.targets(in: model.records)
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    if targets.count > 1 || historyDestinationID != nil {
                        iosTargetFilterBar(targets: targets)
                    }
                    HStack {
                        Text(query.isFiltering
                             ? L10n.tr("\(visibleRecords.count) / \(model.records.count) 个文件")
                             : L10n.tr("\(visibleRecords.count) 个文件"))
                            .font(.caption.weight(.medium))
                            .foregroundStyle(.secondary)
                        Spacer()
                        Text(model.snapshot.preferences.outputFormat.label)
                            .font(.caption.weight(.medium))
                            .foregroundStyle(.secondary)
                    }

                    if historyLayoutMode == "grid" {
                        LazyVGrid(columns: iosGridColumns, spacing: 12) {
                            ForEach(visibleRecords) { record in
                                iosGridCard(record, generation: generation)
                            }
                        }
                    } else {
                        LazyVStack(spacing: 10) {
                            ForEach(visibleRecords) { record in
                                historyRow(record)
                                    .padding(.horizontal, 14)
                                    .padding(.vertical, 12)
                                    .iosFlagshipCard(radius: UPicTheme.tileRadius)
                                    .accessibilityElement(children: .contain)
                                    .accessibilityIdentifier("history.record.\(record.id.uuidString)")
                                    .contextMenu { iosRecordContextMenu(record, generation: generation) }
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

    private func iosTargetFilterBar(targets: [(id: UUID, name: String)]) -> some View {
        let inset: CGFloat = horizontalSizeClass == .regular ? 28 : UPicTheme.pageHorizontalPadding
        return ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                iosFilterChip(title: L10n.tr("全部"), selected: historyDestinationID == nil) {
                    historyDestinationID = nil
                }
                ForEach(targets, id: \.id) { target in
                    iosFilterChip(title: target.name, selected: historyDestinationID == target.id) {
                        historyDestinationID = target.id
                    }
                }
            }
            .padding(.horizontal, inset)
        }
        .padding(.horizontal, -inset)
    }

    private func iosFilterChip(title: String, selected: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title)
                .font(.subheadline.weight(selected ? .semibold : .medium))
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
        .buttonStyle(.plain)
    }

    private func iosGridCard(_ record: UploadRecord, generation: UUID?) -> some View {
        let supportsPreview = HistoryPreviewRequest.supports(record)
        return VStack(alignment: .leading, spacing: 0) {
            ZStack(alignment: .topTrailing) {
                Button { presentation = supportsPreview ? .preview(record) : .details(record) } label: {
                    Rectangle()
                        .fill(UPicTheme.elevatedSurface)
                        .frame(height: accessibleLayout ? 184 : 142)
                        .overlay {
                            ThumbnailView(model: model, record: record)
                        }
                        .clipped()
                }
                .buttonStyle(.plain)
                .accessibilityLabel(supportsPreview ? L10n.tr("预览图片") : L10n.tr("查看详情"))
                .accessibilityHint(record.filename)
                .accessibilityIdentifier("history.preview.\(record.id.uuidString)")

                CopyLinkButton(filename: record.filename, elevatedBackdrop: true) {
                    model.copy(model.output(url: record.url, filename: record.filename))
                }
                .padding(4)
            }

            Button { presentation = .details(record) } label: {
                VStack(alignment: .leading, spacing: 4) {
                    historyFilename(record)
                        .font(.subheadline.weight(.medium))
                    HStack(spacing: 4) {
                        Text(record.destinationName).lineLimit(1)
                        Text("·")
                        Text(record.createdAt, format: .dateTime.month().day().hour().minute()).lineLimit(1)
                    }
                    .font(.caption)
                    .foregroundStyle(.secondary)
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 10)
                .frame(maxWidth: .infinity, alignment: .leading)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("history.details.\(record.id.uuidString)")
        }
        .clipShape(RoundedRectangle(cornerRadius: UPicTheme.tileRadius, style: .continuous))
        .iosFlagshipCard(radius: UPicTheme.tileRadius)
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("history.record.\(record.id.uuidString)")
        .contextMenu { iosRecordContextMenu(record, generation: generation) }
    }

    @ViewBuilder private func iosRecordContextMenu(_ record: UploadRecord, generation: UUID?) -> some View {
        if HistoryPreviewRequest.supports(record) {
            Button(L10n.tr("预览图片"), systemImage: "photo") { presentation = .preview(record) }
        }
        Button(L10n.tr("查看详情"), systemImage: "info.circle") { presentation = .details(record) }
        Button(L10n.tr("复制链接"), systemImage: "doc.on.doc") { model.copy(model.output(url: record.url, filename: record.filename)) }
        ShareLink(item: model.output(url: record.url, filename: record.filename)) { Label(L10n.tr("分享链接"), systemImage: "square.and.arrow.up") }
        if let url = URL(string: record.url), HistoryPreviewRequest.isPublicLink(url) {
            Link(L10n.tr("在浏览器中打开"), destination: url)
        }
        Button(L10n.tr("删除历史记录"), role: .destructive) { requestRecordDeletion(record, generation: generation) }
    }

    @ViewBuilder private func historyRow(_ record: UploadRecord) -> some View {
        if accessibleLayout {
            VStack(alignment: .leading, spacing: 12) {
                historyThumbnailButton(record)
                Button { presentation = .details(record) } label: {
                    VStack(alignment: .leading, spacing: 10) {
                        historyFilename(record)
                        VStack(alignment: .leading, spacing: 4) {
                            Text(record.destinationName).fixedSize(horizontal: false, vertical: true)
                            Text(record.createdAt, format: .dateTime.month().day().hour().minute())
                        }.font(.caption).foregroundStyle(.secondary)
                    }.frame(maxWidth: .infinity, alignment: .leading).contentShape(Rectangle())
                }.buttonStyle(.plain).accessibilityIdentifier("history.details.\(record.id.uuidString)")
                CopyLinkButton(filename: record.filename) { model.copy(model.output(url: record.url, filename: record.filename)) }
                    .frame(maxWidth: .infinity, alignment: .trailing)
            }
        } else {
            HStack(spacing: 12) {
                historyThumbnailButton(record)
                Button { presentation = .details(record) } label: {
                    HStack(spacing: 12) {
                        VStack(alignment: .leading, spacing: 4) {
                            historyFilename(record)
                            HStack(spacing: 6) {
                                Text(record.destinationName).lineLimit(1)
                                Text("·")
                                Text(record.createdAt, format: .dateTime.month().day().hour().minute())
                            }.font(.caption).foregroundStyle(.secondary)
                        }
                        Spacer(minLength: 0)
                    }.contentShape(Rectangle())
                }.buttonStyle(.plain).accessibilityIdentifier("history.details.\(record.id.uuidString)")
                CopyLinkButton(filename: record.filename) { model.copy(model.output(url: record.url, filename: record.filename)) }
            }
        }
    }

    private func historyFilename(_ record: UploadRecord) -> some View {
        Text(record.filename).foregroundStyle(.primary).lineLimit(accessibleLayout ? nil : 1)
            .truncationMode(.middle).fixedSize(horizontal: false, vertical: accessibleLayout)
            .accessibilityIdentifier("history.filename.\(record.id.uuidString)")
    }
    #endif

    private func historyThumbnailButton(_ record: UploadRecord) -> some View {
        let supportsPreview = HistoryPreviewRequest.supports(record)
        return Button { presentation = supportsPreview ? .preview(record) : .details(record) } label: {
            ThumbnailView(model: model, record: record)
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
        }.buttonStyle(.borderless)
            .accessibilityLabel(supportsPreview ? L10n.tr("预览图片") : L10n.tr("查看详情"))
            .accessibilityHint(record.filename)
            .accessibilityIdentifier("history.preview.\(record.id.uuidString)")
    }

    #if os(macOS)
    private var selectedHistoryRecord: UploadRecord? { model.records.first { $0.id == selectedRecordID && query.matches($0) } }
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

    private func handleMacKeyPress(
        _ press: KeyPress,
        in records: [UploadRecord],
        allowsHorizontal: Bool,
        columns: Int
    ) -> KeyPress.Result {
        guard press.modifiers.isEmpty else { return .ignored }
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
    private func macHistoryContent(visibleRecords: [UploadRecord], generation: UUID?) -> some View {
        let targets = HistoryQuery.targets(in: model.records)
        HStack(spacing: 10) {
            MacTintedBadge(symbol: "clock.fill", color: .teal, size: 24)
            Text(L10n.tr("上传历史")).font(.headline)
            Spacer()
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
            MacSearchField(text: $search, placeholder: L10n.tr("搜索文件名或目标"), identifier: "history.search", focusRequest: searchRequest)
                .frame(width: 224, height: 28)
            historyMenu(records: visibleRecords).labelStyle(.iconOnly).menuStyle(.borderlessButton).fixedSize()
        }
        .padding(.horizontal, MacTheme.pageHorizontalPadding)
        .frame(minHeight: 54)

        if targets.count > 1 || historyDestinationID != nil {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 7) {
                    macFilterChip(title: L10n.tr("全部"), selected: historyDestinationID == nil) {
                        historyDestinationID = nil
                        historyFocus = activeHistoryFocus
                    }
                    ForEach(targets, id: \.id) { target in
                        macFilterChip(title: target.name, selected: historyDestinationID == target.id) {
                            historyDestinationID = target.id
                            historyFocus = activeHistoryFocus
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

    private func macFilterChip(title: String, selected: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title)
                .font(.caption.weight(selected ? .semibold : .medium))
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
        .buttonStyle(.plain)
    }

    private var macHistoryEmptyState: some View {
        VStack(spacing: 14) {
            MacTintedBadge(
                symbol: query.isFiltering ? "magnifyingglass" : "photo.stack.fill",
                color: UPicTheme.brandAzure,
                size: 54
            )
            VStack(spacing: 6) {
                Text(query.isFiltering ? L10n.tr("没有匹配的记录") : L10n.tr("还没有上传记录"))
                    .font(.headline)
                Text(query.isFiltering ? L10n.tr("试试其他文件名或上传目标。") : L10n.tr("上传完成后，可以在这里复制和分享链接。"))
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
            }
            if query.isFiltering {
                Button(historyDestinationID == nil ? L10n.tr("清除搜索") : L10n.tr("重置筛选")) {
                    resetHistoryFilters()
                    historyFocus = activeHistoryFocus
                }
                .buttonStyle(.borderedProminent)
                .tint(UPicTheme.brandAzure)
                .controlSize(.small)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .macFlagshipCard(radius: MacTheme.cardRadius)
        .padding(.horizontal, MacTheme.pageHorizontalPadding)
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
            .onDeleteCommand {
                guard let record = selectedHistoryRecord else { return }
                requestRecordDeletion(record, generation: generation)
            }
            .onCopyCommand {
                guard let record = selectedHistoryRecord else { return [] }
                return [NSItemProvider(object: model.output(url: record.url, filename: record.filename) as NSString)]
            }
        }
    }

    private func macGridCard(_ record: UploadRecord, generation: UUID?) -> some View {
        let supportsPreview = HistoryPreviewRequest.supports(record)
        let isSelected = selectedRecordID == record.id
        return VStack(alignment: .leading, spacing: 0) {
            ZStack(alignment: .topTrailing) {
                Button {
                    selectedRecordID = record.id
                    presentation = supportsPreview ? .preview(record) : .details(record)
                } label: {
                    Rectangle()
                        .fill(Color.primary.opacity(0.04))
                        .frame(height: 132)
                        .overlay {
                            ThumbnailView(model: model, record: record)
                        }
                        .clipped()
                }
                .buttonStyle(.plain)
                .accessibilityLabel(supportsPreview ? L10n.tr("预览图片") : L10n.tr("查看详情"))
                .accessibilityHint(record.filename)
                .accessibilityIdentifier("history.preview.\(record.id.uuidString)")

                CopyLinkButton(filename: record.filename, elevatedBackdrop: true) {
                    model.copy(model.output(url: record.url, filename: record.filename))
                }
                .padding(8)
            }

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
                    Text(record.createdAt, format: .dateTime.month(.twoDigits).day(.twoDigits).hour().minute())
                        .monospacedDigit()
                }
                .font(.caption)
                .foregroundStyle(.secondary)
                .lineLimit(1)
            }
            .padding(.horizontal, 11)
            .padding(.vertical, 9)
            .frame(maxWidth: .infinity, alignment: .leading)
            .contentShape(Rectangle())
            .onTapGesture(count: 2) {
                selectedRecordID = record.id
                historyFocus = .grid
                presentation = .details(record)
            }
            .onTapGesture {
                selectedRecordID = record.id
                historyFocus = .grid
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
        .contextMenu {
            macRecordContextMenu(record, generation: generation)
        }
    }

    @ViewBuilder
    private func macRecordContextMenu(_ record: UploadRecord, generation: UUID?) -> some View {
        if HistoryPreviewRequest.supports(record) {
            Button(L10n.tr("预览图片"), systemImage: "photo") { presentation = .preview(record) }
        }
        Button(L10n.tr("查看详情"), systemImage: "info.circle") { presentation = .details(record) }
        Button(L10n.tr("复制链接"), systemImage: "doc.on.doc") { model.copy(model.output(url: record.url, filename: record.filename)) }
        ShareLink(item: model.output(url: record.url, filename: record.filename)) { Label(L10n.tr("分享链接"), systemImage: "square.and.arrow.up") }
        if let url = URL(string: record.url), HistoryPreviewRequest.isPublicLink(url) {
            Link(L10n.tr("在浏览器中打开"), destination: url)
        }
        Divider()
        Button(L10n.tr("删除历史记录"), role: .destructive) { requestRecordDeletion(record, generation: generation) }
    }

    private func macTable(records: [UploadRecord], generation: UUID?) -> some View {
        ScrollViewReader { proxy in
            Table(records, selection: $selectedRecordID) {
                TableColumn(L10n.tr("文件")) { record in
                    HStack(spacing: 10) {
                        historyThumbnailButton(record)
                        Text(record.filename).font(.callout.weight(.medium)).lineLimit(1).truncationMode(.middle)
                            .help(record.filename)
                            .accessibilityIdentifier("history.record.\(record.id.uuidString)")
                    }
                    .frame(height: 46)
                    .id(record.id)
                }.width(min: 220, ideal: 340)
                TableColumn(L10n.tr("上传到")) { record in
                    MacMetadataPill(text: record.destinationName)
                }.width(min: 90, ideal: 120, max: 160)
                TableColumn(L10n.tr("上传时间")) { record in
                    Text(record.createdAt, format: .dateTime.month(.twoDigits).day(.twoDigits).hour().minute())
                        .font(.callout.monospacedDigit())
                        .foregroundStyle(.secondary)
                }.width(124)
                TableColumn("") { record in
                    CopyLinkButton(filename: record.filename) { model.copy(model.output(url: record.url, filename: record.filename)) }
                }.width(42)
            }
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
                    historyFocus = .table
                    proxy.scrollTo(id)
                }
            }
            .onKeyPress(phases: [.down, .repeat]) { press in
                handleMacKeyPress(press, in: records, allowsHorizontal: false, columns: 1)
            }
            .onDeleteCommand {
                guard let record = selectedHistoryRecord else { return }
                requestRecordDeletion(record, generation: generation)
            }
            .onCopyCommand {
                guard let record = selectedHistoryRecord else { return [] }
                return [NSItemProvider(object: model.output(url: record.url, filename: record.filename) as NSString)]
            }
            .contextMenu(forSelectionType: UUID.self) { ids in
                if let id = ids.first, let record = records.first(where: { $0.id == id }) {
                    macRecordContextMenu(record, generation: generation)
                }
            } primaryAction: { ids in
                if let id = ids.first, let record = records.first(where: { $0.id == id }) {
                    presentation = HistoryPreviewRequest.supports(record) ? .preview(record) : .details(record)
                }
            }
        }
    }
    #endif

    private func historyMenu(records: [UploadRecord]) -> some View {
        Menu {
            Picker(L10n.tr("排序"), selection: $historyOrder) {
                ForEach(HistoryQuery.Order.allCases) { order in Text(order.label).tag(order) }
            }
            let targets = HistoryQuery.targets(in: model.records)
            if targets.count > 1 || historyDestinationID != nil {
                Picker(L10n.tr("上传目标"), selection: $historyDestinationID) {
                    Text(L10n.tr("全部上传目标")).tag(nil as UUID?)
                    ForEach(targets, id: \.id) { target in Text(target.name).tag(Optional(target.id)) }
                }
            }
            Divider()
            Button(query.isFiltering ? L10n.tr("复制当前列表链接") : L10n.tr("复制全部链接"), systemImage: "doc.on.doc") {
                model.copy(records.map { model.output(url: $0.url, filename: $0.filename) }.joined(separator: "\n"))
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

    private func resetHistoryFilters() { search = ""; historyDestinationID = nil }
}

struct HistoryDetailView: View {
    let model: AppModel
    let record: UploadRecord
    @Environment(\.dismiss) private var dismiss
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @Environment(\.locale) private var locale
    @State private var showingPreview = false

    var body: some View {
        #if os(macOS)
        DesktopHistoryDetail(record: record,
                             output: model.output(url: record.url, filename: record.filename),
                             formatLabel: model.snapshot.preferences.outputFormat.label,
                             copy: { model.copy(model.output(url: record.url, filename: record.filename)) },
                             close: { dismiss() },
                             thumbnailData: historyThumbnailData(model: model, record: record)) {
            ThumbnailView(model: model, record: record)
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
        .sheet(isPresented: $showingPreview) {
            HistoryPreviewView(
                record: record,
                thumbnailData: historyThumbnailData(model: model, record: record),
                copy: { model.copy(model.output(url: record.url, filename: record.filename)) }
            )
        }
        #endif
    }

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
                            .overlay { ThumbnailView(model: model, record: record) }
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
                .buttonStyle(.plain)
                .accessibilityLabel(L10n.tr("预览图片"))
                .accessibilityHint(record.filename)
                .accessibilityIdentifier("history.detail.preview")
            } else {
                ZStack {
                    UPicTheme.elevatedSurface
                    ThumbnailView(model: model, record: record)
                        .frame(width: 80, height: 80)
                        .clipShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
                        .accessibilityHidden(true)
                }
                .frame(maxWidth: .infinity)
                .frame(height: 132)
            }

            VStack(alignment: .leading, spacing: 12) {
                detailFilename

                ViewThatFits(in: .horizontal) {
                    HStack(spacing: 8) {
                        iosMetadataPills
                    }
                    VStack(alignment: .leading, spacing: 6) {
                        iosMetadataPills
                    }
                }

                HStack(spacing: 6) {
                    Image(systemName: "clock")
                        .font(.caption)
                    Text(record.createdAt.formatted(.dateTime.year().month().day().hour().minute().locale(locale)))
                        .font(.footnote)
                }
                .foregroundStyle(.secondary)
            }
            .padding(18)
        }
        .clipShape(RoundedRectangle(cornerRadius: UPicTheme.cardRadius, style: .continuous))
        .iosFlagshipCard()
    }

    @ViewBuilder private var iosMetadataPills: some View {
        IOSMetadataPill(
            text: record.destinationName,
            symbol: "tray.full.fill",
            tint: UPicTheme.brandAzure,
            prominent: true
        )
        if record.byteCount > 0 {
            IOSMetadataPill(
                text: ByteCountFormatter.string(fromByteCount: record.byteCount, countStyle: .file),
                symbol: "doc"
            )
        }
    }

    private var iosLinkCard: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text(L10n.tr("链接"))
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(.secondary)
                Spacer(minLength: 8)
                IOSMetadataPill(
                    text: model.snapshot.preferences.outputFormat.label,
                    symbol: "link",
                    tint: UPicTheme.brandAzure,
                    prominent: true
                )
            }

            Text(record.url)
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
        let output = model.output(url: record.url, filename: record.filename)
        let publicURL = URL(string: record.url).flatMap { HistoryPreviewRequest.isPublicLink($0) ? $0 : nil }
        return VStack(spacing: 12) {
            CopyLinkButton(filename: record.filename, showsTitle: true, prominent: true) {
                model.copy(output)
            }
            .accessibilityIdentifier("history.detail.copy")

            Group {
                if dynamicTypeSize.isAccessibilitySize || publicURL == nil {
                    VStack(spacing: 10) {
                        iosShareTile(output: output)
                        if let publicURL {
                            iosOpenLinkTile(url: publicURL)
                        }
                    }
                } else if let publicURL {
                    HStack(spacing: 12) {
                        iosShareTile(output: output)
                        iosOpenLinkTile(url: publicURL)
                    }
                }
            }
        }
    }

    private func iosShareTile(output: String) -> some View {
        ShareLink(item: output) {
            HStack(spacing: 8) {
                Image(systemName: "square.and.arrow.up")
                    .font(.body.weight(.semibold))
                    .foregroundStyle(UPicTheme.brandAzure)
                Text(L10n.tr("分享链接"))
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(.primary)
                    .lineLimit(1)
                    .minimumScaleFactor(0.85)
            }
            .padding(.horizontal, 14)
            .frame(maxWidth: .infinity, minHeight: 50)
            .iosFlagshipCard(radius: UPicTheme.tileRadius)
        }
        .buttonStyle(IOSCardPressStyle())
        .accessibilityIdentifier("history.detail.share")
    }

    private func iosOpenLinkTile(url: URL) -> some View {
        Link(destination: url) {
            HStack(spacing: 8) {
                Image(systemName: "safari")
                    .font(.body.weight(.semibold))
                    .foregroundStyle(.teal)
                Text(L10n.tr("在浏览器中打开"))
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(.primary)
                    .lineLimit(1)
                    .minimumScaleFactor(0.85)
            }
            .padding(.horizontal, 14)
            .frame(maxWidth: .infinity, minHeight: 50)
            .iosFlagshipCard(radius: UPicTheme.tileRadius)
        }
        .buttonStyle(IOSCardPressStyle())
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

struct ThumbnailView: View {
    let model: AppModel
    let record: UploadRecord
    @State private var thumbnailData: Data?

    var body: some View {
        Group {
            if let data = thumbnailData {
                #if os(macOS)
                if let image = NSImage(data: data), image.size.width > 2, image.size.height > 2 { Image(nsImage: image).resizable().scaledToFill() } else { placeholder }
                #else
                if let image = UIImage(data: data), image.size.width > 2, image.size.height > 2 { Image(uiImage: image).resizable().scaledToFill() } else { placeholder }
                #endif
            } else { placeholder }
        }.task(id: "\(model.snapshotGeneration?.uuidString ?? "")/\(record.thumbnailName ?? "")/\(record.updatedAt.timeIntervalSinceReferenceDate)") {
            thumbnailData = nil
            guard let generation = model.snapshotGeneration else { return }
            let data = try? await model.store.thumbnailData(for: record, expectedGeneration: generation)
            guard (try? await model.store.accountGeneration()) == generation,
                  model.snapshotGeneration == generation, !Task.isCancelled else { return }
            thumbnailData = data
        }
    }

    private var placeholder: some View {
        Image(systemName: record.mimeType.hasPrefix("image/") ? "photo" : record.mimeType.hasPrefix("video/") ? "film" : "doc")
            .font(.system(size: 18, weight: .regular)).foregroundStyle(.secondary)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(Color.secondary.opacity(0.08))
    }
}
