import UPicLocalization
import SwiftUI
import UPicDomain

public struct ShareUploadView: View {
    @Bindable private var model: AppModel
    @State private var session: ShareUploadSession
    @State private var modelStarted = false
    @State private var showingMultiRename = false
    #if os(iOS)
    @State private var submitHapticRevision = 0
    #endif

    private let onActivityChange: (Bool) -> Void

    public init(model: AppModel, context: NSExtensionContext, onActivityChange: @escaping (Bool) -> Void = { _ in }) {
        self.onActivityChange = onActivityChange
        self.model = model
        _session = State(initialValue: ShareUploadSession(model: model, context: context))
    }

    private var successfulOutput: String {
        session.formattedOutput()
    }
    private var successfulJobs: [UploadJob] {
        session.successfulJobs
    }
    private var customTemplates: [OutputTemplatePreset] {
        model.preferences.customOutputTemplates
    }
    private func copyAllSuccessful(format: OutputFormat, customTemplate: String?) -> Bool {
        let text = session.formattedOutput(format: format, customTemplate: customTemplate)
        guard !text.isEmpty else { return false }
        return model.copy(text)
    }
    private func copyJob(_ job: UploadJob, format: OutputFormat, customTemplate: String?) -> Bool {
        guard let text = session.formattedOutput(for: job, format: format, customTemplate: customTemplate),
              !text.isEmpty else { return false }
        return model.copy(text)
    }
    private var closeTitle: String {
        if requiresMainApp { return L10n.tr("完成") }
        if session.phase == .accountChanged || session.phase == .closing { return L10n.tr("关闭") }
        if session.phase == .preparing || session.phase == .submitting { return L10n.tr("取消准备") }
        if session.hasActiveUploads { return L10n.tr("取消上传") }
        return session.phase == .submitted ? L10n.tr("完成") : L10n.tr("取消")
    }

    public var body: some View {
        presentation
        .task {
            // start() schedules monitoring; it does not await the first read.
            // Resolve the shared entitlement and library before deciding
            // whether this extension may prepare any attachments.
            await model.entitlements.refresh()
            guard !Task.isCancelled else { return }
            await model.prepareAutomaticSync()
            guard !Task.isCancelled else { return }
            await model.start()
            guard !Task.isCancelled else { model.stopMonitoring(); return }
            modelStarted = true
            // Entitlements are read from the main app's verified snapshot.
            // A blocked extension does not stage attachments or purchase IAPs.
            if !requiresMainApp { await session.prepare() }
        }
        .onChange(of: model.snapshotGeneration) { _, generation in
            Task { await session.generationChanged(to: generation) }
        }
        .onChange(of: session.hasActiveUploads || session.phase == .submitting || session.retryingID != nil, initial: true) { _, active in
            onActivityChange(active)
        }
        .onChange(of: model.jobs) { _, _ in session.observeJobs() }
        .onChange(of: model.selectedDestinationID) { _, _ in session.resetCompressionOverride() }
        .onDisappear { Task { await session.close(completingRequest: false) } }
    }

    private var showsUpload: Bool {
        !requiresMainApp && session.phase != .submitted && session.phase != .accountChanged && session.phase != .finished
    }

    private var requiresMainApp: Bool {
        modelStarted && model.entitlements.isExtensionReader && !model.entitlements.canUpload
            && session.phase != .submitted && session.phase != .accountChanged
            && session.phase != .closing && session.phase != .finished
    }

    private var mainAppInstruction: some View {
        #if os(iOS)
        VStack(spacing: 14) {
            UPicCloudMark(size: 56)
            VStack(spacing: 6) {
                Text(L10n.tr("请先打开 uPic"))
                    .font(.title3.weight(.semibold))
                Text(model.entitlements.shareAccessInstruction)
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(.vertical, 12)
        .frame(maxWidth: .infinity)
        .accessibilityIdentifier("share.mainAppRequired")
        #else
        VStack(spacing: 14) {
            UPicCloudMark(size: 52)
            VStack(spacing: 5) {
                Text(L10n.tr("请先打开 uPic"))
                    .font(.headline)
                Text(model.entitlements.shareAccessInstruction)
                    .font(.callout).foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .accessibilityIdentifier("share.mainAppRequired")
        #endif
    }

    @ViewBuilder private var presentation: some View {
        #if os(macOS)
        // A share extension supplies an NSHostingView, not a window with a
        // SwiftUI navigation toolbar. Keep its essential actions in the view.
        MacSharePanel(closeTitle: closeTitle,
                      canClose: session.phase != .closing && session.phase != .finished,
                      showsUpload: showsUpload, canUpload: session.canSubmit,
                      isClosing: session.phase == .closing,
                      isSubmitting: session.phase == .submitting,
                      linkFormat: model.preferences.outputFormat.label,
                      close: { Task { await session.close() } },
                      upload: { session.submit() },
                      resultOutput: successfulOutput, successfulCount: successfulJobs.count,
                      resultIsFinal: session.phase == .submitted && !session.hasActiveUploads,
                      copy: { model.copy(successfulOutput) },
                      customTemplates: customTemplates,
                      copyAs: { format, template in copyAllSuccessful(format: format, customTemplate: template) }) {
            if requiresMainApp { mainAppInstruction.padding(24).frame(maxHeight: .infinity, alignment: .topLeading) }
            else { macFields }
        }
        #else
        NavigationStack {
            Group {
                if requiresMainApp {
                    ScrollView {
                        IOSFormCard(radius: IOSFormStyle.cardRadius) {
                            mainAppInstruction
                                .padding(16)
                        }
                        .padding(.horizontal, UPicTheme.pageHorizontalPadding)
                        .padding(.top, 12)
                        .padding(.bottom, 28)
                        .iosCenteredColumn(maxWidth: UPicTheme.sheetContentMaxWidth)
                    }
                    .background(UPicTheme.canvasBackground.ignoresSafeArea())
                } else { fields }
            }
                .navigationTitle(L10n.tr("通过 uPic 上传"))
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) {
                        Button(closeTitle) { Task { await session.close() } }
                            .disabled(session.phase == .closing || session.phase == .finished)
                            .accessibilityIdentifier("share.close")
                    }
                    ToolbarItem(placement: .confirmationAction) {
                        if session.phase == .closing { ProgressView().accessibilityLabel(L10n.tr("正在关闭")) }
                        else if session.phase == .submitting {
                            ProgressView().accessibilityLabel(L10n.tr("正在准备上传…"))
                        } else if showsUpload {
                            Button(L10n.tr("上传")) {
                                submitHapticRevision &+= 1
                                session.submit()
                            }
                            .disabled(!session.canSubmit)
                            .accessibilityIdentifier("share.upload")
                        }
                    }
                }
        }
        .upicSensoryFeedback(.lightImpact, trigger: submitHapticRevision)
        #endif
    }

    private func renameBinding(for file: URL) -> Binding<String> {
        Binding(
            get: { session.customFilenames[file] ?? "" },
            set: { session.customFilenames[file] = $0 }
        )
    }

    private func compressionBinding() -> Binding<Bool> {
        Binding(
            get: { session.isCompressionEnabled },
            set: { session.isCompressionEnabled = $0 }
        )
    }

    #if os(iOS)
    private var selectedDestinationLabel: String {
        if let id = model.selectedDestinationID,
           let target = model.destinations.first(where: { $0.id == id }) {
            return target.name
        }
        return L10n.tr("选择上传目标")
    }

    @ViewBuilder private var fields: some View {
        if session.phase == .submitted {
            Form {
                IOSShareResults(jobs: session.ownJobs, destination: session.submissionTarget,
                                successfulOutput: successfulOutput,
                                linkFormat: model.preferences.outputFormat.label,
                                retry: session.retry, retryingID: session.retryingID,
                                notice: uploadAccessNotice,
                                customTemplates: customTemplates,
                                copyAll: { model.copy(successfulOutput) },
                                copyAllAs: { format, template in copyAllSuccessful(format: format, customTemplate: template) },
                                copy: { job in
                    guard let result = job.resultURL else { return false }
                    return model.copy(model.output(url: result, for: job))
                },
                                copyAs: { job, format, template in copyJob(job, format: format, customTemplate: template) })
                if let message = session.message ?? model.error {
                    Section {
                        Text(message).foregroundStyle(.red)
                            .fixedSize(horizontal: false, vertical: true)
                            .accessibilityIdentifier("share.error")
                    }
                }
            }
            .formStyle(.grouped)
        } else {
            ScrollView {
                VStack(alignment: .leading, spacing: IOSFormStyle.sectionSpacing) {
                    if session.phase == .accountChanged {
                        IOSFormSection {
                            IOSFormCard(radius: IOSFormStyle.cardRadius) {
                                HStack(spacing: 12) {
                                    IOSTintedSymbolBadge(symbol: "person.crop.circle.badge.exclamationmark", color: .orange, size: 38)
                                    Text(L10n.tr("账户已变化"))
                                        .font(.headline)
                                }
                                .padding(.horizontal, IOSFormStyle.rowHorizontalPadding)
                                .padding(.vertical, 14)
                            }
                        } footer: {
                            Text(L10n.tr("本次分享已停止，请关闭后重新分享。"))
                        }
                        .accessibilityIdentifier("share.accountChanged")
                    } else {
                        IOSFormSection {
                            IOSFormCard(radius: IOSFormStyle.cardRadius) {
                                if session.phase == .preparing {
                                    HStack(spacing: 12) {
                                        ProgressView()
                                            .tint(UPicTheme.brandAzure)
                                        Text(L10n.tr("正在准备分享的文件…"))
                                            .font(.body)
                                            .foregroundStyle(.secondary)
                                    }
                                    .padding(.horizontal, IOSFormStyle.rowHorizontalPadding)
                                    .padding(.vertical, 14)
                                } else {
                                    HStack(spacing: 12) {
                                        IOSTintedSymbolBadge(symbol: "doc.on.doc.fill", color: UPicTheme.brandAzure, size: 40)
                                        VStack(alignment: .leading, spacing: 3) {
                                            Text(L10n.tr("\(session.files.count) 个文件"))
                                                .font(.headline)
                                            if !session.files.isEmpty {
                                                Text(session.files.prefix(3).map(\.lastPathComponent).joined(separator: L10n.tr("、")) + (session.files.count > 3 ? L10n.tr(" 等") : ""))
                                                    .font(.caption)
                                                    .foregroundStyle(.secondary)
                                                    .lineLimit(2)
                                            }
                                        }
                                    }
                                    .padding(.horizontal, IOSFormStyle.rowHorizontalPadding)
                                    .padding(.vertical, 14)
                                }
                            }

                            if session.phase != .preparing {
                                if session.files.count == 1, let file = session.files.first {
                                    let ext = file.pathExtension
                                    let stem = file.deletingPathExtension().lastPathComponent
                                    IOSFormTextField(
                                        L10n.tr("文件名（可选）"),
                                        text: renameBinding(for: file),
                                        symbol: "pencil",
                                        example: stem,
                                        isDisabled: session.phase != .ready,
                                        accessibilityIdentifier: "share.rename"
                                    ) {
                                        if !ext.isEmpty {
                                            Text(".\(ext)")
                                                .font(.caption.monospaced())
                                                .foregroundStyle(.secondary)
                                                .lineLimit(1)
                                                .fixedSize()
                                        }
                                    }
                                } else if session.files.count > 1 {
                                    IOSFormCard(radius: showingMultiRename ? IOSFormStyle.cardRadius : IOSFormStyle.fieldRadius) {
                                        IOSFormDisclosureRow(
                                            title: L10n.tr("重命名文件（可选）"),
                                            isExpanded: $showingMultiRename,
                                            symbol: "pencil",
                                            accessibilityID: "share.renameMultiple"
                                        )
                                        if showingMultiRename {
                                            ForEach(session.files, id: \.self) { file in
                                                let ext = file.pathExtension
                                                let stem = file.deletingPathExtension().lastPathComponent
                                                IOSFormDivider(hasLeadingIcon: true)
                                                HStack(spacing: 8) {
                                                    TextField(
                                                        stem,
                                                        text: renameBinding(for: file),
                                                        prompt: Text(verbatim: stem)
                                                            .foregroundStyle(Color(uiColor: .placeholderText))
                                                    )
                                                    .font(.body)
                                                    .foregroundStyle(.primary)
                                                    .autocorrectionDisabled()
                                                    .textInputAutocapitalization(.never)
                                                    .disabled(session.phase != .ready)
                                                    if !ext.isEmpty {
                                                        Text(".\(ext)")
                                                            .font(.caption.monospaced())
                                                            .foregroundStyle(.secondary)
                                                            .lineLimit(1)
                                                            .fixedSize()
                                                    }
                                                }
                                                .padding(.horizontal, IOSFormStyle.rowHorizontalPadding)
                                                .padding(.vertical, IOSFormStyle.rowVerticalPadding)
                                                .frame(maxWidth: .infinity, minHeight: IOSFormStyle.rowMinHeight, alignment: .leading)
                                            }
                                        }
                                    }
                                }
                            }

                            IOSFormCard(radius: session.supportsCompressionToggle ? IOSFormStyle.cardRadius : IOSFormStyle.fieldRadius) {
                                IOSFormMenuPickerRow(
                                    title: L10n.tr("目标"),
                                    value: selectedDestinationLabel,
                                    symbol: "externaldrive",
                                    accessibilityID: "share.destination"
                                ) {
                                    Picker(L10n.tr("目标"), selection: $model.selectedDestinationID) {
                                        Text(L10n.tr("选择上传目标")).tag(nil as UUID?)
                                        ForEach(model.destinations) { Text($0.name).tag(Optional($0.id)) }
                                    }
                                }
                                .disabled(session.phase != .ready && session.phase != .preparing)

                                if session.supportsCompressionToggle {
                                    IOSFormDivider(hasLeadingIcon: true)
                                    IOSFormToggleRow(
                                        title: L10n.tr("压缩图片"),
                                        isOn: compressionBinding(),
                                        symbol: "arrow.down.right.and.arrow.up.left",
                                        accessibilityID: "share.compression"
                                    )
                                    .disabled(session.phase != .ready)
                                }
                            }
                        } footer: {
                            if session.targetIssue != nil || uploadAccessNotice != nil {
                                VStack(alignment: .leading, spacing: 6) {
                                    if let issue = session.targetIssue {
                                        Text(issue)
                                            .fixedSize(horizontal: false, vertical: true)
                                            .accessibilityIdentifier("share.targetIssue")
                                    }
                                    if let uploadAccessNotice {
                                        Text(uploadAccessNotice)
                                            .fixedSize(horizontal: false, vertical: true)
                                    }
                                }
                            }
                        }
                    }

                    if let message = session.message ?? model.error {
                        IOSFormCard(radius: IOSFormStyle.fieldRadius) {
                            Label(message, systemImage: "exclamationmark.triangle.fill")
                                .font(.footnote)
                                .foregroundStyle(.red)
                                .fixedSize(horizontal: false, vertical: true)
                                .padding(.horizontal, IOSFormStyle.rowHorizontalPadding)
                                .padding(.vertical, 12)
                                .accessibilityIdentifier("share.error")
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
        }
    }
    private var uploadAccessNotice: String? {
        model.entitlements.canUpload ? nil : model.entitlements.shareAccessInstruction
    }
    #endif

    #if os(macOS)
    private var macFields: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                if session.phase == .accountChanged {
                    DesktopPanelGroup {
                        HStack(alignment: .top, spacing: 12) {
                            MacTintedBadge(symbol: "person.crop.circle.badge.exclamationmark", color: .orange, size: 36)
                            VStack(alignment: .leading, spacing: 4) {
                                Text(L10n.tr("账户已变化")).font(.headline)
                                Text(L10n.tr("本次分享已停止，请关闭后重新分享。"))
                                    .foregroundStyle(.secondary)
                                    .fixedSize(horizontal: false, vertical: true)
                                    .accessibilityIdentifier("share.accountChanged")
                            }
                        }
                    }
                } else if session.phase == .submitted {
                    MacShareResults(jobs: session.ownJobs, destination: session.submissionTarget,
                                    retry: session.retry, retryingID: session.retryingID,
                                    customTemplates: customTemplates,
                                    copy: { job in
                        guard let result = job.resultURL else { return false }
                        return model.copy(model.output(url: result, for: job))
                    },
                                    copyAs: { job, format, template in copyJob(job, format: format, customTemplate: template) })
                    if session.hasActiveUploads {
                        Label(L10n.tr("请保持窗口打开，直到上传完成。"), systemImage: "info.circle")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                } else {
                    if session.phase == .preparing {
                        DesktopPanelGroup {
                            HStack(spacing: 10) {
                                ProgressView().controlSize(.small)
                                Text(L10n.tr("正在准备分享的文件…")).foregroundStyle(.secondary)
                            }
                        }
                    } else {
                        DesktopPanelGroup {
                            HStack(spacing: 12) {
                                MacTintedBadge(symbol: "doc.on.doc.fill", color: UPicTheme.brandAzure, size: 36)
                                VStack(alignment: .leading, spacing: 3) {
                                    Text(L10n.tr("\(session.files.count) 个文件"))
                                        .font(.headline)
                                    if !session.files.isEmpty {
                                        Text(session.files.prefix(3).map(\.lastPathComponent).joined(separator: L10n.tr("、")) + (session.files.count > 3 ? L10n.tr(" 等") : ""))
                                            .font(.caption)
                                            .foregroundStyle(.secondary).lineLimit(2)
                                            .truncationMode(.middle)
                                    }
                                }
                            }
                            if session.files.count == 1, let file = session.files.first {
                                let ext = file.pathExtension
                                let stem = file.deletingPathExtension().lastPathComponent
                                Divider()
                                HStack(spacing: 8) {
                                    Text(L10n.tr("文件名")).foregroundStyle(.secondary)
                                    TextField(L10n.tr("文件名（可选）"), text: renameBinding(for: file), prompt: Text(verbatim: stem))
                                        .textFieldStyle(.roundedBorder)
                                        .disabled(session.phase != .ready)
                                        .accessibilityIdentifier("share.rename")
                                    if !ext.isEmpty {
                                        Text(".\(ext)")
                                            .font(.caption.monospaced())
                                            .foregroundStyle(.secondary)
                                            .lineLimit(1)
                                            .fixedSize()
                                    }
                                }
                            } else if session.files.count > 1 {
                                Divider()
                                DisclosureGroup(L10n.tr("重命名文件（可选）"), isExpanded: $showingMultiRename) {
                                    LazyVStack(spacing: 6) {
                                        ForEach(session.files, id: \.self) { file in
                                            let ext = file.pathExtension
                                            let stem = file.deletingPathExtension().lastPathComponent
                                            HStack(spacing: 6) {
                                                TextField(text: renameBinding(for: file), prompt: Text(verbatim: stem)) {
                                                    Text(verbatim: stem)
                                                }
                                                    .textFieldStyle(.roundedBorder)
                                                    .controlSize(.small)
                                                    .disabled(session.phase != .ready)
                                                if !ext.isEmpty {
                                                    Text(".\(ext)")
                                                        .font(.caption.monospaced())
                                                        .foregroundStyle(.secondary)
                                                        .lineLimit(1)
                                                        .fixedSize()
                                                }
                                            }
                                        }
                                    }
                                    .padding(.top, 6)
                                }
                                .accessibilityIdentifier("share.renameMultiple")
                            }
                        }
                    }
                    DesktopPanelGroup {
                        HStack {
                            Text(L10n.tr("目标")).foregroundStyle(.secondary)
                            Spacer(minLength: 12)
                            Picker(L10n.tr("目标"), selection: $model.selectedDestinationID) {
                                Text(L10n.tr("选择上传目标")).tag(nil as UUID?)
                                ForEach(model.destinations) { Text($0.name).tag(Optional($0.id)) }
                            }
                            .labelsHidden()
                            .disabled(session.phase != .ready && session.phase != .preparing)
                            .accessibilityIdentifier("share.destination")
                        }
                        if let destination = session.selectedDestination {
                            let state = model.configurationState(for: destination)
                            let service = StorageService.identify(destination, plugin: model.plugins.first { $0.manifest.id == destination.pluginID })
                            let subtitle = service.destinationSubtitle(for: destination, state: state)
                            Divider()
                            HStack(spacing: 12) {
                                MacServiceIconTile(service: service, tileSize: 34, iconSize: 20)
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(destination.name).font(.callout.weight(.semibold)).lineLimit(1)
                                    if !subtitle.isEmpty && subtitle != destination.name {
                                        Text(subtitle).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                                    }
                                }
                                Spacer(minLength: 8)
                                if state != .ready {
                                    MacMetadataPill(
                                        text: state.label,
                                        symbol: "exclamationmark.triangle.fill",
                                        tint: .orange,
                                        prominent: true
                                    )
                                    .fixedSize()
                                }
                            }
                            if session.supportsCompressionToggle {
                                Divider()
                                HStack(spacing: 10) {
                                    Text(L10n.tr("压缩图片")).foregroundStyle(.secondary)
                                    Spacer(minLength: 8)
                                    Toggle(L10n.tr("压缩图片"), isOn: compressionBinding())
                                        .toggleStyle(.switch)
                                        .controlSize(.small)
                                        .labelsHidden()
                                        .disabled(session.phase != .ready)
                                        .accessibilityIdentifier("share.compression")
                                }
                            }
                        }
                    }
                    if let issue = session.targetIssue {
                        HStack(alignment: .top, spacing: 8) {
                            Image(systemName: "exclamationmark.triangle.fill")
                                .font(.caption)
                                .foregroundStyle(.orange)
                                .padding(.top, 2)
                            Text(issue).foregroundStyle(.secondary)
                                .fixedSize(horizontal: false, vertical: true)
                                .accessibilityIdentifier("share.targetIssue")
                        }
                    }
                }
                if let message = session.message ?? model.error {
                    Label(message, systemImage: "exclamationmark.circle.fill")
                        .foregroundStyle(.red)
                        .fixedSize(horizontal: false, vertical: true)
                        .accessibilityIdentifier("share.error")
                }
                if !model.entitlements.canUpload {
                    HStack(alignment: .top, spacing: 8) {
                        Image(systemName: "info.circle.fill")
                            .font(.caption)
                            .foregroundStyle(UPicTheme.brandAzure)
                            .padding(.top, 2)
                        Text(model.entitlements.shareAccessInstruction)
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
            }
            .font(.callout)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(20)
        }
        .accessibilityIdentifier("share.content")
    }
    #endif
}

#if os(macOS)
/// An embedded share surface has no window toolbar. The header and footer are
/// ordinary layout children, so scrolling or resizing cannot hide the actions.
struct MacSharePanel<Content: View>: View {
    let closeTitle: String
    let canClose: Bool
    let showsUpload: Bool
    let canUpload: Bool
    let isClosing: Bool
    var isSubmitting = false
    var linkFormat: String? = nil
    let close: () -> Void
    let upload: () -> Void
    var resultOutput: String = ""
    var successfulCount: Int = 0
    var resultIsFinal: Bool = false
    var copy: () -> Bool = { false }
    var customTemplates: [OutputTemplatePreset] = []
    var copyAs: ((OutputFormat, String?) -> Bool)? = nil
    @ViewBuilder let content: () -> Content
    @State private var copyFeedback = ShareCopyFeedback()
    @State private var copyAsFeedback = ShareCopyFeedback()

    var body: some View {
        VStack(spacing: 0) {
            DesktopPanelHeader(title: L10n.tr("通过 uPic 上传"), symbol: "square.and.arrow.up", showsBrandMark: true)
            content().frame(maxWidth: .infinity, maxHeight: .infinity)
            DesktopPanelFooter {
                if !resultOutput.isEmpty && !isClosing, let copyAs {
                    ViewThatFits(in: .horizontal) {
                        macResultFooterRow(copyAs: copyAs, compactCopyAs: false)
                        macResultFooterRow(copyAs: copyAs, compactCopyAs: true)
                    }
                } else {
                    if !resultOutput.isEmpty && !isClosing {
                        macCopyButton
                        macShareButton
                    }
                    if isClosing || isSubmitting {
                        ProgressView().controlSize(.small)
                            .accessibilityLabel(isClosing ? L10n.tr("正在关闭") : L10n.tr("正在准备上传…"))
                    }
                    Spacer(minLength: 0)
                    macCloseAndUploadButtons
                }
            }
            .fixedSize(horizontal: false, vertical: true)
            .accessibilityIdentifier("share.actions")
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(MacCanvasBackground())
        .shareCopyFeedbackReset($copyFeedback)
        .shareCopyFeedbackReset($copyAsFeedback)
    }

    private func macResultFooterRow(copyAs: @escaping (OutputFormat, String?) -> Bool, compactCopyAs: Bool) -> some View {
        HStack(spacing: compactCopyAs ? 6 : 10) {
            VStack(alignment: .leading, spacing: 3) {
                macCopyButton
                if let linkFormat {
                    Text(L10n.tr("链接格式：\(linkFormat)"))
                        .font(.caption).foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .fixedSize()
            ShareBoundCopyAsMenu(
                title: L10n.tr("复制为"),
                hint: successfulCount == 1 ? L10n.tr("复制链接") : L10n.tr("按所选文件顺序合并"),
                identifier: "share.copyAsSuccessful",
                customTemplates: customTemplates,
                prominentFooter: true,
                compactLabel: compactCopyAs,
                feedback: $copyAsFeedback,
                action: copyAs
            )
            macShareButton
                .fixedSize()
            Spacer(minLength: 0)
            macCloseAndUploadButtons
        }
    }

    private var macCopyButton: some View {
        ShareBoundCopyButton(title: successfulCount == 1 ? L10n.tr("复制链接") : L10n.tr("复制 \(successfulCount) 个链接"),
                             hint: L10n.tr("按所选文件顺序合并"), identifier: "share.copySuccessful",
                             prominent: true, isDefault: resultIsFinal, feedback: $copyFeedback, action: copy)
    }

    private var macShareButton: some View {
        ShareLink(item: resultOutput) {
            Image(systemName: "square.and.arrow.up")
        }
        .buttonStyle(.bordered)
        .help(L10n.tr("分享链接"))
        .accessibilityLabel(L10n.tr("分享链接"))
        .accessibilityIdentifier("share.shareSuccessful")
    }

    @ViewBuilder private var macCloseAndUploadButtons: some View {
        Button(closeTitle, action: close)
            .keyboardShortcut(.cancelAction)
            .disabled(!canClose)
            .fixedSize()
            .accessibilityIdentifier("share.close")
        if showsUpload && !isClosing {
            Button(L10n.tr("上传"), action: upload)
                .buttonStyle(.borderedProminent)
                .tint(UPicTheme.brandAzure)
                .keyboardShortcut(.defaultAction)
                .disabled(!canUpload)
                .fixedSize()
                .accessibilityIdentifier("share.upload")
        }
    }
}

#endif

/// One completion summary is shared by both platforms. Destination names are
/// shown once, even when the user named the target after its storage service.
struct ShareResultSummary: View {
    let jobs: [UploadJob]
    let destination: Destination?

    private var active: Bool { jobs.contains { !$0.state.isTerminal } }
    private var succeeded: Int { jobs.filter { $0.state == .succeeded }.count }
    private var allSucceeded: Bool { !jobs.isEmpty && succeeded == jobs.count }
    private var subtitle: String {
        let count = allSucceeded ? L10n.tr("\(jobs.count) 个文件") : L10n.tr("已完成 \(succeeded) / \(jobs.count) 个文件")
        return count + (destination.map { " · " + $0.name } ?? "")
    }
    private var title: String {
        if active || jobs.isEmpty { return L10n.tr("正在上传…") }
        if allSucceeded { return L10n.tr("上传完成") }
        if succeeded > 0 { return L10n.tr("部分文件未上传成功") }
        return L10n.tr("上传未完成")
    }

    var body: some View {
        HStack(alignment: .center, spacing: 12) {
            if active || jobs.isEmpty {
                ProgressView().controlSize(.small).frame(width: 28, height: 28)
            } else {
                Image(systemName: allSucceeded ? "checkmark.circle.fill" : "exclamationmark.circle.fill")
                    .font(.system(size: 26))
                    .foregroundStyle(allSucceeded ? Color.green : Color.orange)
            }
            VStack(alignment: .leading, spacing: 4) {
                Text(title).font(.headline)
                    .fixedSize(horizontal: false, vertical: true)
                Text(subtitle)
                    .font(.caption).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 0)
            if let destination {
                #if os(iOS)
                ZStack {
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .fill(UPicTheme.elevatedSurface)
                        .frame(width: 40, height: 40)
                    StorageServiceIcon(service: .identify(destination), size: 24)
                }
                .accessibilityHidden(true)
                #else
                MacServiceIconTile(service: .identify(destination), tileSize: 36, iconSize: 22)
                    .accessibilityHidden(true)
                #endif
            }
        }
        .accessibilityIdentifier("share.summary")
    }
}

#if os(macOS)
/// A result list shares one summary and one surface. A single result uses the
/// fixed footer copy action; multi-file results also expose individual copies.
struct MacShareResults: View {
    let jobs: [UploadJob]
    let destination: Destination?
    var retry: ((UploadJob) -> Void)? = nil
    var retryingID: UUID? = nil
    var customTemplates: [OutputTemplatePreset] = []
    let copy: (UploadJob) -> Bool
    var copyAs: ((UploadJob, OutputFormat, String?) -> Bool)? = nil

    var body: some View {
        let firstJobID = jobs.first?.id
        VStack(alignment: .leading, spacing: 14) {
            DesktopPanelGroup {
                ShareResultSummary(jobs: jobs, destination: destination)
            }
            LazyVStack(alignment: .leading, spacing: 0) {
                ForEach(jobs) { job in
                    if job.id != firstJobID { Divider().padding(.horizontal, 14) }
                    ShareJobStatusView(
                        job: job,
                        showsCopy: jobs.count > 1,
                        retry: retry, retryingID: retryingID,
                        customTemplates: customTemplates,
                        copy: { copy(job) },
                        copyAs: copyAs.map { handler in { format, template in handler(job, format, template) } }
                    )
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(14)
                }
            }
            .macFlagshipCard(radius: MacTheme.cardRadius)
        }
    }
}
#endif

#if os(iOS)
/// The system Form supplies the same row insets to copy and share actions.
/// Single-file results have one copy action alongside the share action.
struct IOSShareResults: View {
    let jobs: [UploadJob]
    let destination: Destination?
    let successfulOutput: String
    var linkFormat: String? = nil
    var retry: ((UploadJob) -> Void)? = nil
    var retryingID: UUID? = nil
    var notice: String? = nil
    var customTemplates: [OutputTemplatePreset] = []
    let copyAll: () -> Bool
    var copyAllAs: ((OutputFormat, String?) -> Bool)? = nil
    let copy: (UploadJob) -> Bool
    var copyAs: ((UploadJob, OutputFormat, String?) -> Bool)? = nil

    var body: some View {
        Section {
            ShareResultSummary(jobs: jobs, destination: destination)
                .padding(.vertical, 4)
        }
        Section {
            ForEach(jobs) { job in
                ShareJobStatusView(
                    job: job,
                    showsCopy: jobs.count > 1,
                    retry: retry, retryingID: retryingID,
                    customTemplates: customTemplates,
                    copy: { copy(job) },
                    copyAs: copyAs.map { handler in { format, template in handler(job, format, template) } }
                )
                .padding(.vertical, 2)
            }
        } header: { Text(L10n.tr("上传状态")) } footer: {
            VStack(alignment: .leading, spacing: 6) {
                if jobs.contains(where: { !$0.state.isTerminal }) {
                    Text(L10n.tr("请保持分享窗口打开，直到上传完成。"))
                }
                if let notice { Text(notice).fixedSize(horizontal: false, vertical: true) }
            }
        }
        if !successfulOutput.isEmpty {
            let successfulJobs = jobs.filter { $0.state == .succeeded && $0.resultURL != nil }
            let singleSuccess = successfulJobs.count == 1
            let copyHint = singleSuccess ? (successfulJobs.first?.filename ?? "") : L10n.tr("按所选文件顺序合并")
            Section {
                ShareCopyButton(title: singleSuccess ? L10n.tr("复制链接") : L10n.tr("复制全部链接"),
                                hint: copyHint,
                                identifier: "share.copySuccessful", isFormRow: true, action: copyAll)
                if let copyAllAs {
                    ShareCopyAsMenu(
                        title: singleSuccess ? L10n.tr("复制为") : L10n.tr("复制全部为"),
                        hint: copyHint,
                        identifier: "share.copyAsSuccessful",
                        customTemplates: customTemplates,
                        isFormRow: true,
                        action: copyAllAs
                    )
                }
                ShareLink(item: successfulOutput) {
                    FormActionLabel(title: L10n.tr("分享链接"), symbol: "square.and.arrow.up")
                }
                .accessibilityIdentifier("share.shareSuccessful")
            } header: {
                if let linkFormat { Text(L10n.tr("链接格式：\(linkFormat)")) }
            }
        }
    }
}
#endif

struct ShareJobStatusView: View {
    let job: UploadJob
    var showsCopy: Bool = true
    var retry: ((UploadJob) -> Void)? = nil
    var retryingID: UUID? = nil
    var customTemplates: [OutputTemplatePreset] = []
    let copy: () -> Bool
    var copyAs: ((OutputFormat, String?) -> Bool)? = nil
    @State private var copyFeedback = ShareCopyFeedback()
    @State private var copyAsFeedback = ShareCopyFeedback()

    private var compressionSavings: CompressionSavingsFormatter.Summary? {
        job.state == .succeeded ? CompressionSavingsFormatter.summary(for: job) : nil
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            if job.state == .failed {
                Label(L10n.tr("上传失败"), systemImage: "exclamationmark.triangle")
                    .font(.caption).foregroundStyle(.orange)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityElement(children: .ignore)
                    .accessibilityLabel(L10n.tr("上传失败"))
                    .accessibilityIdentifier("share.job.failure.\(job.id.uuidString)")
            }
            Text(job.filename)
                .fontWeight(.medium)
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityLabel(job.filename)
                .accessibilityIdentifier("share.job.filename.\(job.id.uuidString)")
            if !job.state.isTerminal { ProgressView(value: job.progress) }
            if job.state == .succeeded && job.errorMessage == nil {
                succeededStatusRow
            } else if job.errorMessage != nil || job.state != .failed {
                Text(job.errorMessage ?? job.state.label)
                    .font(.caption).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityLabel(job.errorMessage ?? job.state.label)
                    .accessibilityIdentifier("share.job.status.\(job.id.uuidString)")
            }
            if job.state == .failed, let retry {
                if retryingID == job.id {
                    ProgressView().controlSize(.small).accessibilityLabel(L10n.tr("正在准备上传…"))
                } else {
                    Button(L10n.tr("重试"), systemImage: "arrow.clockwise") { retry(job) }
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                        .disabled(retryingID != nil)
                        .accessibilityIdentifier("share.job.retry.\(job.id.uuidString)")
                }
            }
            if showsCopy && job.state == .succeeded && job.resultURL != nil {
                if let copyAs {
                    // Lift feedback state above ViewThatFits so widened copy confirmation
                    // labels switching from HStack to VStack never destroy confirmation state.
                    ViewThatFits(in: .horizontal) {
                        HStack(spacing: 12) {
                            ShareBoundCopyButton(title: L10n.tr("复制链接"), hint: job.filename,
                                                 identifier: "share.job.copy.\(job.id.uuidString)",
                                                 feedback: $copyFeedback, action: copy)
                                .fixedSize()
                            ShareBoundCopyAsMenu(title: L10n.tr("复制为"), hint: job.filename,
                                                 identifier: "share.job.copyAs.\(job.id.uuidString)",
                                                 customTemplates: customTemplates,
                                                 feedback: $copyAsFeedback, action: copyAs)
                                .fixedSize()
                            Spacer(minLength: 0)
                        }
                        VStack(alignment: .leading, spacing: 6) {
                            ShareBoundCopyButton(title: L10n.tr("复制链接"), hint: job.filename,
                                                 identifier: "share.job.copy.\(job.id.uuidString)",
                                                 feedback: $copyFeedback, action: copy)
                            ShareBoundCopyAsMenu(title: L10n.tr("复制为"), hint: job.filename,
                                                 identifier: "share.job.copyAs.\(job.id.uuidString)",
                                                 customTemplates: customTemplates,
                                                 feedback: $copyAsFeedback, action: copyAs)
                        }
                    }
                } else {
                    ShareBoundCopyButton(title: L10n.tr("复制链接"), hint: job.filename,
                                         identifier: "share.job.copy.\(job.id.uuidString)",
                                         feedback: $copyFeedback, action: copy)
                }
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("share.job.\(job.id.uuidString)")
        .shareCopyFeedbackReset($copyFeedback)
        .shareCopyFeedbackReset($copyAsFeedback)
    }

    @ViewBuilder private var succeededStatusRow: some View {
        if let savings = compressionSavings {
            ViewThatFits(in: .horizontal) {
                HStack(alignment: .center, spacing: 6) {
                    succeededStatusIndicator(fixedHorizontal: true)
                    Text("·")
                        .font(.caption)
                        .foregroundStyle(.tertiary)
                        .accessibilityHidden(true)
                    CompressionSavingsInlineRow(summary: savings, allowsWrapping: false)
                        .accessibilityIdentifier("share.job.savings.\(job.id.uuidString)")
                }
                VStack(alignment: .leading, spacing: 4) {
                    succeededStatusIndicator(fixedHorizontal: false)
                    CompressionSavingsInlineRow(summary: savings, allowsWrapping: true)
                        .accessibilityIdentifier("share.job.savings.\(job.id.uuidString)")
                }
            }
        } else {
            succeededStatusIndicator(fixedHorizontal: false)
        }
    }

    private func succeededStatusIndicator(fixedHorizontal: Bool) -> some View {
        HStack(alignment: .center, spacing: 4) {
            Image(systemName: "checkmark.circle.fill")
                .font(.caption)
                .foregroundStyle(.green)
                .accessibilityHidden(true)
            Text(job.state.label)
                .font(.caption)
                .foregroundStyle(.secondary)
                .lineLimit(fixedHorizontal ? 1 : nil)
                .fixedSize(horizontal: fixedHorizontal, vertical: true)
                .accessibilityLabel(job.state.label)
                .accessibilityIdentifier("share.job.status.\(job.id.uuidString)")
        }
    }
}

struct ShareCopyButton: View {
    let title: String
    let hint: String
    let identifier: String
    var prominent: Bool = false
    var isDefault: Bool = false
    var isFormRow: Bool = false
    let action: () -> Bool
    @State private var feedback = ShareCopyFeedback()

    var body: some View {
        ShareBoundCopyButton(
            title: title,
            hint: hint,
            identifier: identifier,
            prominent: prominent,
            isDefault: isDefault,
            isFormRow: isFormRow,
            feedback: $feedback,
            action: action
        )
        .shareCopyFeedbackReset($feedback)
    }
}

private struct ShareBoundCopyButton: View {
    let title: String
    let hint: String
    let identifier: String
    var prominent: Bool = false
    var isDefault: Bool = false
    var isFormRow: Bool = false
    @Binding var feedback: ShareCopyFeedback
    let action: () -> Bool

    @ViewBuilder var body: some View {
        let accent = feedback.isCopied ? Color.green : UPicTheme.brandAzure
        if prominent && isDefault { button.buttonStyle(.borderedProminent).tint(accent).keyboardShortcut(.defaultAction) }
        else if prominent { button.buttonStyle(.borderedProminent).tint(accent) }
        else {
            #if os(iOS)
            if isFormRow { button.buttonStyle(.automatic) }
            else { button.buttonStyle(.bordered).controlSize(.small).tint(accent) }
            #else
            button.buttonStyle(.bordered).controlSize(.small)
            #endif
        }
    }

    private var button: some View {
        Button {
            feedback.record(success: action())
        } label: {
            #if os(iOS)
            if prominent && !isFormRow {
                HStack(spacing: 8) {
                    Image(systemName: feedback.isCopied ? "checkmark" : "doc.on.doc")
                        .font(.body.weight(.semibold))
                        .accessibilityHidden(true)
                    Text(feedback.isCopied ? L10n.tr("已复制") : title)
                        .font(.body.weight(.semibold))
                        .fixedSize(horizontal: false, vertical: true)
                }
                .frame(maxWidth: .infinity, minHeight: 44)
                .contentShape(Rectangle())
            } else if isFormRow {
                FormActionLabel(title: feedback.isCopied ? L10n.tr("已复制") : title,
                                symbol: feedback.isCopied ? "checkmark" : "doc.on.doc")
            } else {
                HStack(spacing: 4) {
                    Image(systemName: feedback.isCopied ? "checkmark" : "doc.on.doc")
                        .font(.caption.weight(.semibold))
                        .accessibilityHidden(true)
                    Text(feedback.isCopied ? L10n.tr("已复制") : title)
                        .lineLimit(1)
                }
                .frame(minWidth: 44, minHeight: 36)
            }
            #else
            let label = Label(feedback.isCopied ? L10n.tr("已复制") : title,
                              systemImage: feedback.isCopied ? "checkmark" : "doc.on.doc")
                .fixedSize(horizontal: false, vertical: true)
                .contentShape(Rectangle())
            if !prominent && feedback.isCopied {
                label.foregroundStyle(.green)
            } else {
                label
            }
            #endif
        }
        .accessibilityLabel(feedback.isCopied ? L10n.tr("已复制") : title)
        .accessibilityHint(hint)
        .accessibilityIdentifier(identifier)
    }
}

struct ShareCopyAsMenu: View {
    let title: String
    let hint: String
    let identifier: String
    var customTemplates: [OutputTemplatePreset] = []
    var isFormRow: Bool = false
    var prominentFooter: Bool = false
    var compactLabel: Bool = false
    let action: (OutputFormat, String?) -> Bool
    @State private var feedback = ShareCopyFeedback()

    var body: some View {
        ShareBoundCopyAsMenu(
            title: title,
            hint: hint,
            identifier: identifier,
            customTemplates: customTemplates,
            isFormRow: isFormRow,
            prominentFooter: prominentFooter,
            compactLabel: compactLabel,
            feedback: $feedback,
            action: action
        )
        .shareCopyFeedbackReset($feedback)
    }
}

private struct ShareBoundCopyAsMenu: View {
    let title: String
    let hint: String
    let identifier: String
    var customTemplates: [OutputTemplatePreset] = []
    var isFormRow: Bool = false
    var prominentFooter: Bool = false
    var compactLabel: Bool = false
    @Binding var feedback: ShareCopyFeedback
    let action: (OutputFormat, String?) -> Bool

    private var copiedTitle: String {
        if let label = feedback.copiedLabel {
            return L10n.tr("已复制 \(label)")
        }
        return L10n.tr("已复制")
    }

    var body: some View {
        #if os(iOS)
        iosBody
        #else
        macBody
        #endif
    }

    #if os(iOS)
    @ViewBuilder private var iosBody: some View {
        if isFormRow {
            // Avoid SwiftUI's Form + default Menu vertical expansion (~250pt) by
            // keeping `.menuStyle(.button)` while using `UPicPassivePressButtonStyle(.formRow)`
            // for native-feeling row press highlight with zero layout height growth.
            Menu {
                CopyAsMenuItems(customTemplates: customTemplates) { format, template, label in
                    feedback.record(success: action(format, template), label: label)
                }
            } label: {
                let actionColor = feedback.isCopied ? Color.green : Color.accentColor
                HStack(spacing: 12) {
                    Image(systemName: feedback.isCopied ? "checkmark" : "doc.on.clipboard")
                        .font(.system(size: 20))
                        .frame(width: 24, height: 24)
                        .foregroundStyle(actionColor)
                        .accessibilityHidden(true)
                    Text(feedback.isCopied ? copiedTitle : title)
                        .foregroundStyle(actionColor)
                        .fixedSize(horizontal: false, vertical: true)
                    Spacer(minLength: 8)
                    if !feedback.isCopied {
                        Image(systemName: "chevron.up.chevron.down")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(Color(uiColor: .secondaryLabel))
                            .accessibilityHidden(true)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .contentShape(Rectangle())
            }
            .menuStyle(.button)
            .buttonStyle(UPicPassivePressButtonStyle(.formRow))
            .accessibilityLabel(feedback.isCopied ? copiedTitle : title)
            .accessibilityHint(hint)
            .accessibilityIdentifier(identifier)
        } else {
            // Inside a multi-file job row (within a Form section), bordered + small
            // prevents Form Menu vertical expansion and keeps independent tap targets.
            Menu {
                CopyAsMenuItems(customTemplates: customTemplates) { format, template, label in
                    feedback.record(success: action(format, template), label: label)
                }
            } label: {
                HStack(spacing: 4) {
                    Image(systemName: feedback.isCopied ? "checkmark" : "doc.on.clipboard")
                        .font(.caption.weight(.semibold))
                        .accessibilityHidden(true)
                    Text(feedback.isCopied ? copiedTitle : title)
                        .lineLimit(1)
                    if !feedback.isCopied {
                        Image(systemName: "chevron.up.chevron.down")
                            .font(.caption2.weight(.semibold))
                            .accessibilityHidden(true)
                    }
                }
                .frame(minHeight: 36)
            }
            .buttonStyle(.bordered)
            .controlSize(.small)
            .tint(feedback.isCopied ? .green : UPicTheme.brandAzure)
            .accessibilityLabel(feedback.isCopied ? copiedTitle : title)
            .accessibilityHint(hint)
            .accessibilityIdentifier(identifier)
        }
    }
    #endif

    #if os(macOS)
    @ViewBuilder private var macBody: some View {
        if prominentFooter {
            Menu {
                CopyAsMenuItems(customTemplates: customTemplates) { format, template, label in
                    feedback.record(success: action(format, template), label: label)
                }
            } label: {
                if compactLabel {
                    HStack(spacing: 3) {
                        Image(systemName: feedback.isCopied ? "checkmark" : "doc.on.clipboard")
                        if !feedback.isCopied {
                            Image(systemName: "chevron.down")
                                .font(.system(size: 8, weight: .semibold))
                                .foregroundStyle(.secondary)
                        }
                    }
                    .foregroundStyle(feedback.isCopied ? AnyShapeStyle(Color.green) : AnyShapeStyle(.primary))
                } else {
                    Label(feedback.isCopied ? L10n.tr("已复制") : title,
                          systemImage: feedback.isCopied ? "checkmark" : "doc.on.clipboard")
                        .fixedSize(horizontal: false, vertical: true)
                        .foregroundStyle(feedback.isCopied ? AnyShapeStyle(Color.green) : AnyShapeStyle(.primary))
                }
            }
            .menuStyle(.borderedButton)
            .menuIndicator(compactLabel ? .hidden : .visible)
            .fixedSize()
            .help(feedback.isCopied ? copiedTitle : title)
            .accessibilityLabel(feedback.isCopied ? copiedTitle : title)
            .accessibilityHint(hint)
            .accessibilityIdentifier(identifier)
        } else {
            Menu {
                CopyAsMenuItems(customTemplates: customTemplates) { format, template, label in
                    feedback.record(success: action(format, template), label: label)
                }
            } label: {
                Label(feedback.isCopied ? L10n.tr("已复制") : title,
                      systemImage: feedback.isCopied ? "checkmark" : "doc.on.clipboard")
                    .fixedSize(horizontal: false, vertical: true)
                    .foregroundStyle(feedback.isCopied ? AnyShapeStyle(Color.green) : AnyShapeStyle(.primary))
                    .contentShape(Rectangle())
            }
            .menuStyle(.borderedButton)
            .controlSize(.small)
            .fixedSize()
            .help(feedback.isCopied ? copiedTitle : title)
            .accessibilityLabel(feedback.isCopied ? copiedTitle : title)
            .accessibilityHint(hint)
            .accessibilityIdentifier(identifier)
        }
    }
    #endif
}

/// Each acknowledgement belongs to one copy attempt. A delayed reset from a
/// previous attempt must not remove a newer acknowledgement.
struct ShareCopyFeedback {
    private(set) var isCopied = false
    private(set) var copiedLabel: String?
    private(set) var revision = UUID()
    private(set) var successRevision: UInt64 = 0

    mutating func record(success: Bool, label: String? = nil) {
        revision = UUID()
        isCopied = success
        copiedLabel = success ? label : nil
        if success {
            successRevision &+= 1
        }
    }

    mutating func clear(revision expected: UUID) {
        guard revision == expected else { return }
        isCopied = false
        copiedLabel = nil
    }
}

private extension View {
    /// Drives both the 2-second confirmation reset and iOS `.success` copy haptic
    /// above `ViewThatFits` so `ShareCopyButton`, `ShareCopyAsMenu`, and per-job
    /// bound controls never drop or duplicate feedback across layout switches.
    func shareCopyFeedbackReset(_ feedback: Binding<ShareCopyFeedback>) -> some View {
        upicSensoryFeedback(.success, trigger: feedback.wrappedValue.successRevision)
            .task(id: feedback.wrappedValue.revision) {
                guard feedback.wrappedValue.isCopied else { return }
                let revision = feedback.wrappedValue.revision
                do { try await Task.sleep(for: .seconds(2)) } catch { return }
                feedback.wrappedValue.clear(revision: revision)
            }
    }
}
