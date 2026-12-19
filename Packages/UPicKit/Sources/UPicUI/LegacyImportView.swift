import UPicLocalization
import SwiftUI
import UniformTypeIdentifiers
import UPicDomain
import UPicData

/// Bounded off-actor JSON reader so large exports never block the UI thread
/// or open directories/special files.
enum LegacyImportFileReader {
    static let maximumBytes = 32 * 1024 * 1024

    @concurrent static func read(_ url: URL) async throws -> Data {
        try Task.checkCancellation()
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        let values = try url.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey])
        guard values.isRegularFile == true else { throw LegacyImportError.invalidFormat }
        if let size = values.fileSize, size > maximumBytes { throw LegacyImportError.tooLarge }
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        var data = Data()
        while true {
            try Task.checkCancellation()
            let chunk = try handle.read(upToCount: min(256 * 1024, maximumBytes + 1 - data.count)) ?? Data()
            if chunk.isEmpty { break }
            data.append(chunk)
            guard data.count <= maximumBytes else { throw LegacyImportError.tooLarge }
        }
        return data
    }
}

/// Off-actor bridge for read-only on-device 1.x detection and preview so SQLite
/// reads never run on the main actor.
enum LegacyOnDeviceReader {
    @concurrent static func detect() async -> LegacyOnDeviceSummary? {
        guard !Task.isCancelled else { return nil }
        return LegacyOnDeviceMigration.detectCurrentDevice()
    }

    @concurrent static func preview() async throws -> LegacyImportPreview {
        try Task.checkCancellation()
        return try LegacyOnDeviceMigration.previewCurrentDevice()
    }

    @concurrent static func remove() async throws -> LegacyOnDeviceCleanupReport {
        try Task.checkCancellation()
        return try LegacyOnDeviceMigration.removeCurrentDeviceData()
    }
}

struct LegacyImportView: View {
    let model: AppModel
    var autoLoadOnDevice = false

    private enum ImportSource: Equatable {
        case none
        case onDevice
        case jsonFile(String)
    }

    @Environment(\.dismiss) private var dismiss
    @State private var choosing = false
    @State private var preview: LegacyImportPreview?
    @State private var data: Data?
    @State private var source: ImportSource = .none
    @State private var onDeviceSummary: LegacyOnDeviceSummary?
    @State private var epoch = "auto"
    @State private var generation: UUID?
    @State private var error: String?
    @State private var completed: String?
    @State private var busy = false
    @State private var cleaningUp = false
    @State private var confirmingCleanup = false
    @State private var readTask: Task<Void, Never>?
    @State private var previewTask: Task<Void, Never>?
    @State private var probeTask: Task<Void, Never>?
    @State private var readRevision = UUID()
    @State private var previewRevision = UUID()
    @State private var countTask: Task<Void, Never>?
    @State private var existingItemCountInPreview = 0
    @State private var didAutoLoad = false
    @State private var registeredErrorPresenter = false
    #if !os(macOS)
    @State private var showingEpochOptions = false
    #endif

    private var isLoadingOrImporting: Bool { busy || cleaningUp || readTask != nil || previewTask != nil }

    private func canOfferCleanup(for summary: LegacyOnDeviceSummary) -> Bool {
        completed != nil || !model.destinations.isEmpty || !model.records.isEmpty || !summary.hasImportableData
    }

    private func formattedByteCount(_ bytes: Int64) -> String {
        CompressionSavingsFormatter.formatByteCount(max(0, bytes))
    }

    private var selectedFileName: String? {
        if case let .jsonFile(name) = source { return name }
        return nil
    }

    private func setPreview(_ newPreview: LegacyImportPreview?) {
        preview = newPreview
        recomputeExistingItemCount(for: newPreview)
    }

    private var canImport: Bool {
        guard let preview, !preview.destinations.isEmpty || !preview.records.isEmpty else { return false }
        return !isLoadingOrImporting && completed == nil && generation != nil
    }

    private func recomputeExistingItemCount(for targetPreview: LegacyImportPreview? = nil) {
        countTask?.cancel()
        existingItemCountInPreview = 0
        guard let activePreview = targetPreview ?? preview, let generation else { return }
        countTask = Task {
            do {
                let count = try await model.store.existingLegacyItemCount(in: activePreview, expectedGeneration: generation)
                guard !Task.isCancelled else { return }
                existingItemCountInPreview = count
            } catch {
                if !Task.isCancelled { self.error = error.localizedDescription }
            }
        }
    }

    private func skippedMessage(_ count: Int) -> String {
        count == 1 ? L10n.tr("导入时会跳过 1 个已有或已删除的项目。")
            : L10n.tr("导入时会跳过 \(count) 个已有或已删除的项目。")
    }

    var body: some View {
        #if os(macOS)
        VStack(spacing: 0) {
            DesktopPanelHeader(title: L10n.tr("导入旧版数据"), symbol: "square.and.arrow.down.fill", tint: .orange)
            macFormContent
            DesktopPanelFooter {
                Spacer()
                Button(L10n.tr("完成")) { dismiss() }.keyboardShortcut(.cancelAction).disabled(isLoadingOrImporting)
                Button(L10n.tr("导入")) { Task { await performImport() } }
                    .buttonStyle(.borderedProminent)
                    .tint(UPicTheme.brandAzure)
                    .keyboardShortcut(.defaultAction)
                    .disabled(!canImport)
            }
        }
        .background(MacCanvasBackground())
        .frame(width: 560, height: 520)
        .modifier(importLifecycle)
        #else
        NavigationStack {
            formContent
                .navigationTitle(L10n.tr("导入旧版数据"))
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) { Button(L10n.tr("完成")) { dismiss() }.disabled(isLoadingOrImporting) }
                    ToolbarItem(placement: .confirmationAction) {
                        Button(L10n.tr("导入")) { Task { await performImport() } }
                            .disabled(!canImport)
                    }
                }
        }
        .modifier(importLifecycle)
        #endif
    }

    #if os(macOS)
    private var macFormContent: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                if let onDeviceSummary {
                    DesktopPanelGroup {
                        HStack(alignment: .top, spacing: 14) {
                            MacTintedBadge(symbol: "arrow.down.doc.fill", color: UPicTheme.brandAzure, size: 42)
                            VStack(alignment: .leading, spacing: 4) {
                                Text(L10n.tr("发现本机旧版 uPic 数据")).font(.headline)
                                Text(onDeviceDescription(for: onDeviceSummary))
                                    .font(.callout)
                                    .foregroundStyle(.secondary)
                                    .fixedSize(horizontal: false, vertical: true)
                            }
                            Spacer(minLength: 0)
                        }
                        HStack(spacing: 10) {
                            Button(source == .onDevice ? L10n.tr("重新读取本机数据") : L10n.tr("读取本机旧版数据"), systemImage: "arrow.down.circle") {
                                loadOnDeviceData()
                            }
                            .buttonStyle(.borderedProminent)
                            .tint(UPicTheme.brandAzure)
                            .disabled(isLoadingOrImporting)
                            .accessibilityIdentifier("legacyImport.readOnDevice")

                            if canOfferCleanup(for: onDeviceSummary) {
                                Button(cleanupButtonTitle(for: onDeviceSummary), systemImage: "trash", role: .destructive) {
                                    confirmingCleanup = true
                                }
                                .buttonStyle(.bordered)
                                .disabled(isLoadingOrImporting)
                                .accessibilityIdentifier("legacyImport.cleanupOnDevice")
                            }
                        }
                    }
                }
                if let completed {
                    DesktopPanelGroup {
                        Label(completed, systemImage: "checkmark.circle.fill")
                            .foregroundStyle(.green)
                            .font(.callout)
                    }
                }
                if let error {
                    DesktopPanelGroup {
                        Label(error, systemImage: "exclamationmark.circle.fill")
                            .foregroundStyle(.red)
                            .font(.callout)
                    }
                }
                if isLoadingOrImporting {
                    DesktopPanelGroup {
                        HStack(spacing: 10) {
                            ProgressView().controlSize(.small)
                            Text(cleaningUp ? L10n.tr("正在清理本机旧版数据…") : busy ? L10n.tr("正在导入…") : L10n.tr("正在读取旧版数据…"))
                                .font(.callout).foregroundStyle(.secondary)
                        }
                    }
                }
                if source == .onDevice, let preview {
                    macPreviewCard(preview)
                }

                DesktopPanelGroup {
                    if onDeviceSummary == nil {
                        HStack(alignment: .top, spacing: 14) {
                            MacTintedBadge(symbol: "square.and.arrow.down.fill", color: .orange, size: 42)
                            VStack(alignment: .leading, spacing: 4) {
                                Text(L10n.tr("带回旧版配置与历史")).font(.headline)
                                Text(L10n.tr("选择旧版导出的 JSON 备份，预览后再导入；已有项目会自动跳过。"))
                                    .font(.callout).foregroundStyle(.secondary)
                                    .fixedSize(horizontal: false, vertical: true)
                            }
                        }
                    } else {
                        Text(L10n.tr("或从 JSON 文件导入")).font(.subheadline.weight(.semibold))
                        Text(L10n.tr("如果你在旧版导出过 JSON 备份，也可以从文件导入。"))
                            .font(.callout).foregroundStyle(.secondary)
                    }
                    HStack(spacing: 10) {
                        Button(selectedFileName == nil ? L10n.tr("选择 JSON 文件…") : L10n.tr("重新选择文件…"), systemImage: "doc") {
                            choosing = true
                        }
                        .disabled(isLoadingOrImporting)
                        if let selectedFileName {
                            Text(selectedFileName).font(.caption.monospaced()).foregroundStyle(.secondary).lineLimit(1)
                        }
                    }
                    Divider()
                    DisclosureGroup(L10n.tr("日期格式（可选）")) {
                        VStack(alignment: .leading, spacing: 8) {
                            Picker(L10n.tr("数字日期的起点"), selection: $epoch) {
                                Text(L10n.tr("不转换数字日期")).tag("auto")
                                Text(L10n.tr("Unix · 1970 年")).tag("unix")
                                Text(L10n.tr("Apple · 2001 年")).tag("apple")
                            }.disabled(isLoadingOrImporting)
                            Text(L10n.tr("通常无需调整。只有导出文件以数字保存日期时，才需要选择对应起点。"))
                                .font(.caption).foregroundStyle(.secondary)
                        }
                        .padding(.top, 6)
                    }
                    .font(.callout)
                }

                if source != .onDevice, let preview {
                    macPreviewCard(preview)
                }
            }
            .padding(20)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    @ViewBuilder
    private func macPreviewCard(_ preview: LegacyImportPreview) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(L10n.tr("导入预览")).font(.caption.weight(.semibold)).foregroundStyle(.secondary).padding(.horizontal, 4)
            DesktopPanelGroup {
                if let sourceLabel = sourceDisplayLabel {
                    LabeledContent(L10n.tr("数据来源"), value: sourceLabel)
                    Divider()
                }
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: 10) {
                        MacMetadataPill(text: L10n.tr("上传目标") + " \(preview.destinations.count)", symbol: "externaldrive.fill", tint: UPicTheme.brandAzure, prominent: true)
                            .fixedSize()
                        MacMetadataPill(text: L10n.tr("历史记录") + " \(preview.records.count)", symbol: "clock.fill", tint: .teal, prominent: true)
                            .fixedSize()
                        MacMetadataPill(text: L10n.tr("访问凭据") + " \(preview.credentialCount)", symbol: "key.fill", tint: .orange, prominent: true)
                            .fixedSize()
                    }
                    VStack(alignment: .leading, spacing: 8) {
                        HStack(spacing: 10) {
                            MacMetadataPill(text: L10n.tr("上传目标") + " \(preview.destinations.count)", symbol: "externaldrive.fill", tint: UPicTheme.brandAzure, prominent: true)
                                .fixedSize()
                            MacMetadataPill(text: L10n.tr("历史记录") + " \(preview.records.count)", symbol: "clock.fill", tint: .teal, prominent: true)
                                .fixedSize()
                        }
                        MacMetadataPill(text: L10n.tr("访问凭据") + " \(preview.credentialCount)", symbol: "key.fill", tint: .orange, prominent: true)
                            .fixedSize()
                    }
                }
                if !preview.destinations.isEmpty {
                    Divider()
                    VStack(alignment: .leading, spacing: 10) {
                        ForEach(preview.destinations.prefix(30)) { destination in
                            let plugin = model.plugins.first { $0.manifest.id == destination.pluginID }
                            let service = StorageService.identify(destination, plugin: plugin)
                            HStack(spacing: 10) {
                                MacServiceIconTile(service: service, tileSize: 32, iconSize: 19)
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(destination.name).font(.callout.weight(.medium))
                                    let subtitle = service.destinationSubtitle(for: destination, state: model.configurationState(for: destination))
                                    if !subtitle.isEmpty {
                                        Text(subtitle).font(.caption).foregroundStyle(.secondary)
                                    }
                                }
                            }
                        }
                    }
                }
                let existing = existingItemCountInPreview
                if existing > 0 {
                    Divider()
                    Text(skippedMessage(existing))
                        .font(.caption).foregroundStyle(.secondary)
                }
            }
        }
        if !preview.warnings.isEmpty {
            VStack(alignment: .leading, spacing: 8) {
                Text(L10n.tr("需要核对")).font(.caption.weight(.semibold)).foregroundStyle(.secondary).padding(.horizontal, 4)
                DesktopPanelGroup {
                    ForEach(Array(preview.warnings.prefix(50).enumerated()), id: \.offset) { item in
                        if item.offset > 0 { Divider() }
                        HStack(alignment: .top, spacing: 8) {
                            Image(systemName: "exclamationmark.triangle.fill")
                                .font(.caption)
                                .foregroundStyle(.orange)
                                .padding(.top, 2)
                            Text(item.element).font(.callout)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    }
                }
            }
        }
    }
    #endif

    #if !os(macOS)
    private var epochDisplayLabel: String {
        switch epoch {
        case "unix": L10n.tr("Unix · 1970 年")
        case "apple": L10n.tr("Apple · 2001 年")
        default: L10n.tr("不转换数字日期")
        }
    }

    private var formContent: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: IOSFormStyle.sectionSpacing) {
                if let onDeviceSummary {
                    onDeviceSection(summary: onDeviceSummary)
                }
                if let completed {
                    IOSFormCard(radius: IOSFormStyle.fieldRadius) {
                        Label(completed, systemImage: "checkmark.circle.fill")
                            .foregroundStyle(.green)
                            .font(.callout)
                            .fixedSize(horizontal: false, vertical: true)
                            .padding(.horizontal, IOSFormStyle.rowHorizontalPadding)
                            .padding(.vertical, 12)
                    }
                }
                if let error {
                    IOSFormCard(radius: IOSFormStyle.fieldRadius) {
                        Label(error, systemImage: "exclamationmark.circle.fill")
                            .foregroundStyle(.red)
                            .font(.callout)
                            .fixedSize(horizontal: false, vertical: true)
                            .padding(.horizontal, IOSFormStyle.rowHorizontalPadding)
                            .padding(.vertical, 12)
                    }
                }
                if isLoadingOrImporting {
                    IOSFormCard(radius: IOSFormStyle.fieldRadius) {
                        HStack(spacing: 12) {
                            ProgressView().tint(UPicTheme.brandAzure)
                            Text(cleaningUp ? L10n.tr("正在清理本机旧版数据…") : busy ? L10n.tr("正在导入…") : L10n.tr("正在读取旧版数据…"))
                                .font(.body)
                                .foregroundStyle(.secondary)
                        }
                        .padding(.horizontal, IOSFormStyle.rowHorizontalPadding)
                        .padding(.vertical, IOSFormStyle.rowVerticalPadding)
                        .frame(maxWidth: .infinity, minHeight: IOSFormStyle.rowMinHeight, alignment: .leading)
                    }
                }
                if source == .onDevice, let preview {
                    previewSection(preview)
                }
                jsonFileSection(hasOnDeviceOption: onDeviceSummary != nil)
                if source != .onDevice, let preview {
                    previewSection(preview)
                }
            }
            .padding(.horizontal, UPicTheme.pageHorizontalPadding)
            .padding(.top, 12)
            .padding(.bottom, 28)
            .iosCenteredColumn(maxWidth: UPicTheme.sheetContentMaxWidth)
        }
        .background(UPicTheme.canvasBackground.ignoresSafeArea())
    }

    @ViewBuilder
    private func onDeviceSection(summary: LegacyOnDeviceSummary) -> some View {
        IOSFormSection {
            IOSFormCard(radius: IOSFormStyle.cardRadius) {
                VStack(alignment: .leading, spacing: 14) {
                    HStack(alignment: .top, spacing: 14) {
                        IOSTintedSymbolBadge(symbol: "arrow.down.doc.fill", color: UPicTheme.brandAzure, size: 46)
                        VStack(alignment: .leading, spacing: 4) {
                            Text(L10n.tr("发现本机旧版 uPic 数据"))
                                .font(.headline)
                            Text(onDeviceDescription(for: summary))
                                .font(.subheadline)
                                .foregroundStyle(.secondary)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    }

                    Button { loadOnDeviceData() } label: {
                        HStack(spacing: 8) {
                            Image(systemName: "arrow.down.circle.fill")
                                .font(.body.weight(.semibold))
                            Text(source == .onDevice ? L10n.tr("重新读取本机数据") : L10n.tr("读取本机旧版数据"))
                                .font(.subheadline.weight(.semibold))
                        }
                        .foregroundStyle(.white)
                        .frame(maxWidth: .infinity, minHeight: 46)
                        .background(UPicTheme.brandGradient, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                    }
                    .buttonStyle(UPicTactileButtonStyle(.primaryHero, cornerRadius: 14, haptic: .mediumImpact))
                    .disabled(isLoadingOrImporting)
                    .accessibilityIdentifier("legacyImport.readOnDevice")

                    if canOfferCleanup(for: summary) {
                        Button(role: .destructive) { confirmingCleanup = true } label: {
                            HStack(spacing: 8) {
                                Image(systemName: "trash")
                                    .font(.subheadline.weight(.semibold))
                                Text(cleanupButtonTitle(for: summary))
                                    .font(.subheadline.weight(.medium))
                            }
                            .foregroundStyle(.red)
                            .frame(maxWidth: .infinity, minHeight: 42)
                            .background(Color.red.opacity(0.09), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                        }
                        .buttonStyle(UPicTactileButtonStyle(.surfaceBar, cornerRadius: 14, haptic: .warning))
                        .disabled(isLoadingOrImporting)
                        .accessibilityIdentifier("legacyImport.cleanupOnDevice")
                    }
                }
                .padding(16)
            }
        }
    }

    @ViewBuilder
    private func jsonFileSection(hasOnDeviceOption: Bool) -> some View {
        IOSFormSection(hasOnDeviceOption ? L10n.tr("或从 JSON 文件导入") : nil) {
            IOSFormCard(radius: IOSFormStyle.cardRadius) {
                VStack(alignment: .leading, spacing: 14) {
                    if !hasOnDeviceOption {
                        HStack(alignment: .top, spacing: 14) {
                            IOSTintedSymbolBadge(symbol: "square.and.arrow.down.fill", color: .orange, size: 46)
                            VStack(alignment: .leading, spacing: 4) {
                                Text(L10n.tr("带回旧版配置与历史"))
                                    .font(.headline)
                                Text(L10n.tr("选择旧版导出的 JSON 备份，预览后再导入；已有项目会自动跳过。"))
                                    .font(.subheadline)
                                    .foregroundStyle(.secondary)
                                    .fixedSize(horizontal: false, vertical: true)
                            }
                        }
                    } else {
                        Text(L10n.tr("如果你在旧版导出过 JSON 备份，也可以从文件导入。"))
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }

                    Button { choosing = true } label: {
                        HStack(spacing: 8) {
                            Image(systemName: "doc.fill")
                                .font(.body.weight(.semibold))
                            Text(selectedFileName == nil ? L10n.tr("选择 JSON 文件…") : L10n.tr("重新选择文件…"))
                                .font(.subheadline.weight(.semibold))
                        }
                        .foregroundStyle(UPicTheme.brandAzure)
                        .frame(maxWidth: .infinity, minHeight: 44)
                        .background(UPicTheme.brandAzure.opacity(0.12), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                    }
                    .buttonStyle(UPicTactileButtonStyle(.surfaceBar, cornerRadius: 14, haptic: .lightImpact))
                    .disabled(isLoadingOrImporting)

                    if let selectedFileName {
                        HStack(spacing: 8) {
                            Image(systemName: "doc.text.fill")
                                .font(.caption)
                                .foregroundStyle(UPicTheme.brandAzure)
                            Text(selectedFileName)
                                .font(.footnote.monospaced())
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                        }
                    }
                }
                .padding(16)
            }

            VStack(alignment: .leading, spacing: IOSFormStyle.surfaceToNoteSpacing) {
                IOSFormCard(radius: showingEpochOptions ? IOSFormStyle.cardRadius : IOSFormStyle.fieldRadius) {
                    IOSFormDisclosureRow(
                        title: L10n.tr("日期格式（可选）"),
                        isExpanded: $showingEpochOptions,
                        symbol: "calendar.badge.clock"
                    )
                    if showingEpochOptions {
                        IOSFormDivider(hasLeadingIcon: true)
                        IOSFormMenuPickerRow(
                            title: L10n.tr("数字日期的起点"),
                            value: epochDisplayLabel
                        ) {
                            Picker(L10n.tr("数字日期的起点"), selection: $epoch) {
                                Text(L10n.tr("不转换数字日期")).tag("auto")
                                Text(L10n.tr("Unix · 1970 年")).tag("unix")
                                Text(L10n.tr("Apple · 2001 年")).tag("apple")
                            }
                        }
                        .disabled(isLoadingOrImporting)
                    }
                }
                if showingEpochOptions {
                    Text(L10n.tr("通常无需调整。只有导出文件以数字保存日期时，才需要选择对应起点。"))
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                        .padding(.horizontal, 6)
                }
            }
        }
    }

    private func iosPreviewStatRow(symbol: String, title: String, value: String, monospaced: Bool = false) -> some View {
        HStack(spacing: IOSFormStyle.iconTextSpacing) {
            IOSFormRowIcon(symbol: symbol)
            Text(title)
                .font(.body)
                .foregroundStyle(.primary)
            Spacer(minLength: 8)
            Text(value)
                .font(monospaced ? .subheadline.monospacedDigit() : .subheadline)
                .foregroundStyle(.secondary)
                .lineLimit(1)
        }
        .padding(.horizontal, IOSFormStyle.rowHorizontalPadding)
        .padding(.vertical, IOSFormStyle.rowVerticalPadding)
        .frame(maxWidth: .infinity, minHeight: IOSFormStyle.rowMinHeight, alignment: .leading)
    }

    @ViewBuilder
    private func previewSection(_ preview: LegacyImportPreview) -> some View {
        let existing = existingItemCountInPreview
        IOSFormSection(L10n.tr("导入预览")) {
            IOSFormCard(radius: IOSFormStyle.cardRadius) {
                if let sourceLabel = sourceDisplayLabel {
                    iosPreviewStatRow(
                        symbol: source == .onDevice ? "iphone.and.arrow.left.and.arrow.right" : "doc.text",
                        title: L10n.tr("数据来源"),
                        value: sourceLabel
                    )
                    IOSFormDivider(hasLeadingIcon: true)
                }
                iosPreviewStatRow(
                    symbol: "externaldrive",
                    title: L10n.tr("上传目标"),
                    value: String(preview.destinations.count),
                    monospaced: true
                )
                IOSFormDivider(hasLeadingIcon: true)
                iosPreviewStatRow(
                    symbol: "clock",
                    title: L10n.tr("历史记录"),
                    value: String(preview.records.count),
                    monospaced: true
                )
                IOSFormDivider(hasLeadingIcon: true)
                iosPreviewStatRow(
                    symbol: "key",
                    title: L10n.tr("访问凭据"),
                    value: String(preview.credentialCount),
                    monospaced: true
                )
                ForEach(preview.destinations.prefix(30)) { destination in
                    let plugin = model.plugins.first { $0.manifest.id == destination.pluginID }
                    let service = StorageService.identify(destination, plugin: plugin)
                    IOSFormDivider()
                    HStack(spacing: 12) {
                        ZStack {
                            RoundedRectangle(cornerRadius: 10, style: .continuous)
                                .fill(UPicTheme.elevatedSurface)
                                .frame(width: 38, height: 38)
                            StorageServiceIcon(service: service, size: 24)
                        }
                        VStack(alignment: .leading, spacing: 2) {
                            Text(destination.name).font(.body.weight(.medium))
                            let subtitle = service.destinationSubtitle(for: destination, state: model.configurationState(for: destination))
                            if !subtitle.isEmpty {
                                Text(subtitle).font(.caption).foregroundStyle(.secondary)
                            }
                        }
                    }
                    .padding(.horizontal, IOSFormStyle.rowHorizontalPadding)
                    .padding(.vertical, 10)
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
        } footer: {
            if existing > 0 {
                Text(skippedMessage(existing))
            }
        }
        if !preview.warnings.isEmpty {
            IOSFormSection(L10n.tr("需要核对")) {
                IOSFormCard(radius: IOSFormStyle.cardRadius) {
                    ForEach(Array(preview.warnings.prefix(50).enumerated()), id: \.offset) { index, warning in
                        if index > 0 { IOSFormDivider() }
                        Text(warning)
                            .font(.callout)
                            .fixedSize(horizontal: false, vertical: true)
                            .padding(.horizontal, IOSFormStyle.rowHorizontalPadding)
                            .padding(.vertical, 12)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                }
            }
        }
    }
    #endif

    private var sourceDisplayLabel: String? {
        switch source {
        case .none: return nil
        case .onDevice: return L10n.tr("本机旧版 uPic")
        case let .jsonFile(name): return name
        }
    }

    private func onDeviceDescription(for summary: LegacyOnDeviceSummary) -> String {
        let destinations = summary.importableDestinationCount
        let records = summary.historyCount
        var counts: [String] = []
        if destinations > 0 {
            counts.append(destinations == 1 ? L10n.tr("1 个可导入目标") : L10n.tr("\(destinations) 个可导入目标"))
        }
        if records > 0 {
            counts.append(records == 1 ? L10n.tr("1 条历史记录") : L10n.tr("\(records) 条历史记录"))
        }
        if !counts.isEmpty {
            let items = counts.joined(separator: " · ")
            return L10n.tr("检测到 \(items)。预览不会修改原数据。")
        }
        return summary.unsupportedHostCount == 1
            ? L10n.tr("检测到 1 个暂不支持自动转换的旧版存储服务。")
            : L10n.tr("检测到 \(summary.unsupportedHostCount) 个暂不支持自动转换的旧版存储服务。")
    }

    private func cleanupButtonTitle(for summary: LegacyOnDeviceSummary) -> String {
        if summary.diskBytes > 0 {
            let size = formattedByteCount(summary.diskBytes)
            return L10n.tr("清理本机旧版数据（约 \(size)）…")
        }
        return L10n.tr("清理本机旧版数据…")
    }

    private func cleanupConfirmationMessage(for summary: LegacyOnDeviceSummary) -> String {
        if summary.unsupportedHostCount == 1 {
            return L10n.tr("将永久删除本机旧版数据，不影响当前 uPic 中已导入的数据和远端文件。1 个未转换的存储服务将无法恢复。")
        }
        if summary.unsupportedHostCount > 0 {
            return L10n.tr("将永久删除本机旧版数据，不影响当前 uPic 中已导入的数据和远端文件。\(summary.unsupportedHostCount) 个未转换的存储服务将无法恢复。")
        }
        return L10n.tr("将永久删除本机旧版数据，不影响当前 uPic 中已导入的数据和远端文件。此操作无法撤销。")
    }

    private var importLifecycle: ImportLifecycle {
        ImportLifecycle(choosing: $choosing, confirmingCleanup: $confirmingCleanup,
                        cleanupMessage: onDeviceSummary.map(cleanupConfirmationMessage(for:)) ?? "",
                        isLoadingOrImporting: isLoadingOrImporting,
                        snapshotGeneration: model.snapshotGeneration,
                        destinations: model.destinations,
                        records: model.records,
                        onFileSelected: loadFile,
                        onConfirmCleanup: { Task { await performOnDeviceCleanup() } },
                        onAppear: handleAppear,
                        onGenerationChanged: resetForAccountChange, onEpochChanged: updatePreview,
                        onLibraryChanged: { recomputeExistingItemCount() },
                        onDisappear: handleDisappear, epoch: epoch)
    }

    private func handleAppear() {
        if !registeredErrorPresenter {
            registeredErrorPresenter = true
            model.modalErrorPresenterCount += 1
        }
        if generation == nil { generation = model.snapshotGeneration }
        startOnDeviceProbe()
    }

    private func handleDisappear() {
        cancelPendingWork()
        if registeredErrorPresenter {
            registeredErrorPresenter = false
            model.modalErrorPresenterCount = max(0, model.modalErrorPresenterCount - 1)
        }
    }

    private func startOnDeviceProbe() {
        probeTask?.cancel()
        probeTask = Task {
            let detected = await LegacyOnDeviceReader.detect()
            guard !Task.isCancelled else { return }
            onDeviceSummary = detected
            probeTask = nil
            if autoLoadOnDevice, !didAutoLoad, detected != nil, preview == nil, !isLoadingOrImporting {
                didAutoLoad = true
                loadOnDeviceData()
            }
        }
    }

    private func loadOnDeviceData() {
        guard !isLoadingOrImporting else { return }
        let revision = UUID()
        readRevision = revision
        error = nil; completed = nil
        readTask = Task {
            defer { if readRevision == revision { readTask = nil } }
            do {
                let loaded = try await LegacyOnDeviceReader.preview()
                guard !Task.isCancelled, readRevision == revision else { return }
                data = nil
                source = .onDevice
                setPreview(loaded)
                error = nil
                completed = nil
            } catch is CancellationError {
            } catch {
                guard !Task.isCancelled, readRevision == revision else { return }
                setPreview(nil); data = nil; source = .none; completed = nil
                self.error = error.localizedDescription
            }
        }
    }

    private func loadFile(_ result: Result<URL, Error>) {
        guard !isLoadingOrImporting else { return }
        let url: URL
        do { url = try result.get() }
        catch let error as CocoaError where error.code == .userCancelled { return }
        catch let error as NSError where error.domain == NSCocoaErrorDomain && error.code == NSUserCancelledError { return }
        catch {
            setPreview(nil); data = nil; source = .none; completed = nil
            self.error = error.localizedDescription
            return
        }
        let revision = UUID()
        readRevision = revision
        error = nil; completed = nil
        readTask = Task {
            defer { if readRevision == revision { readTask = nil } }
            do {
                let bytes = try await LegacyImportFileReader.read(url)
                guard !Task.isCancelled, readRevision == revision else { return }
                data = bytes; source = .jsonFile(url.lastPathComponent); updatePreview()
            } catch is CancellationError {
            } catch {
                guard !Task.isCancelled, readRevision == revision else { return }
                setPreview(nil); data = nil; source = .none; completed = nil
                self.error = error.localizedDescription
            }
        }
    }

    private func resetForAccountChange(_ newGeneration: UUID?) {
        cancelPendingWork()
        generation = newGeneration
        setPreview(nil); data = nil; source = .none; error = nil; completed = nil
        if onDeviceSummary == nil { startOnDeviceProbe() }
    }

    private func cancelPendingWork() {
        countTask?.cancel(); countTask = nil
        readRevision = UUID()
        previewRevision = UUID()
        readTask?.cancel(); readTask = nil
        previewTask?.cancel(); previewTask = nil
        probeTask?.cancel(); probeTask = nil
    }

    private func updatePreview() {
        previewTask?.cancel()
        previewTask = nil
        previewRevision = UUID()
        guard let data else { return }
        let numericDateEpoch: LegacyNumericDateEpoch? =
            epoch == "unix" ? .unix : epoch == "apple" ? .appleReference : nil
        let revision = previewRevision
        setPreview(nil)
        error = nil
        completed = nil
        previewTask = Task {
            defer { if previewRevision == revision { previewTask = nil } }
            let parsing = Task.detached(priority: .userInitiated) {
                try Task.checkCancellation()
                return try LegacyMigration.preview(json: data, numericDateEpoch: numericDateEpoch)
            }
            do {
                let parsed = try await withTaskCancellationHandler {
                    try await parsing.value
                } onCancel: {
                    parsing.cancel()
                }
                guard !Task.isCancelled, previewRevision == revision else { return }
                setPreview(parsed)
                error = nil
                completed = nil
            } catch is CancellationError {
            } catch {
                guard !Task.isCancelled, previewRevision == revision else { return }
                setPreview(nil)
                self.error = error.localizedDescription
            }
        }
    }

    private func performImport() async {
        guard canImport else { return }
        guard let preview, let generation, generation == model.snapshotGeneration else {
            error = LibraryError.accountChanged.localizedDescription
            return
        }
        busy = true; defer { busy = false }
        do {
            let report = try await model.store.importLegacy(preview, expectedGeneration: generation)
            guard generation == model.snapshotGeneration else { return }
            completed = L10n.tr("已导入 \(report.destinations) 个目标、\(report.records) 条历史；跳过 \(report.skippedExisting) 个已有项目。")
            setPreview(nil); data = nil; await model.refresh()
        } catch {
            if generation == model.snapshotGeneration { self.error = error.localizedDescription }
        }
    }

    private func performOnDeviceCleanup() async {
        guard !isLoadingOrImporting else { return }
        cleaningUp = true; defer { cleaningUp = false }
        error = nil
        do {
            let report = try await LegacyOnDeviceReader.remove()
            onDeviceSummary = nil
            if source == .onDevice {
                setPreview(nil)
                source = .none
            }
            if report.reclaimedBytes > 0 {
                let size = formattedByteCount(report.reclaimedBytes)
                completed = L10n.tr("已清理本机旧版数据，释放约 \(size)。")
            } else {
                completed = L10n.tr("已清理本机旧版数据。")
            }
        } catch is CancellationError {
        } catch {
            self.error = error.localizedDescription
        }
    }

    private struct ImportLifecycle: ViewModifier {
        @Binding var choosing: Bool
        @Binding var confirmingCleanup: Bool
        let cleanupMessage: String
        let isLoadingOrImporting: Bool
        let snapshotGeneration: UUID?
        let destinations: [Destination]
        let records: [UploadRecord]
        let onFileSelected: (Result<URL, Error>) -> Void
        let onConfirmCleanup: () -> Void
        let onAppear: () -> Void
        let onGenerationChanged: (UUID?) -> Void
        let onEpochChanged: () -> Void
        let onLibraryChanged: () -> Void
        let onDisappear: () -> Void
        let epoch: String

        func body(content: Content) -> some View {
            content
                .interactiveDismissDisabled(isLoadingOrImporting)
                .fileImporter(
                    isPresented: $choosing,
                    allowedContentTypes: [.json],
                    allowsMultipleSelection: false,
                    onCompletion: { result in
                        switch result {
                        case .success(let urls):
                            guard let url = urls.first else { return }
                            onFileSelected(.success(url))
                        case .failure(let error):
                            onFileSelected(.failure(error))
                        }
                    },
                    onCancellation: {}
                )
                .alert(L10n.tr("清理本机旧版数据？"), isPresented: $confirmingCleanup) {
                    Button(L10n.tr("清理旧版数据"), role: .destructive, action: onConfirmCleanup)
                    Button(L10n.tr("取消"), role: .cancel) {}
                } message: {
                    Text(cleanupMessage)
                }
                .onAppear(perform: onAppear)
                .onChange(of: snapshotGeneration) { oldGeneration, newGeneration in
                    if oldGeneration != newGeneration { onGenerationChanged(newGeneration) }
                }
                .onChange(of: destinations) { _, _ in onLibraryChanged() }
                .onChange(of: records) { _, _ in onLibraryChanged() }
                .onChange(of: epoch) { _, _ in onEpochChanged() }
                .onDisappear(perform: onDisappear)
        }
    }
}
