import UPicLocalization
import Foundation
import SwiftUI
import UniformTypeIdentifiers

/// Bounded UTF-8 import. In particular, PEM line endings and trailing newlines
/// are data, so this reader never trims or normalizes the selected file.
enum MultilineConfigurationText {
    static let maximumBytes = 256 * 1024

    enum ImportError: LocalizedError {
        case notRegularFile, tooLarge, invalidUTF8
        var errorDescription: String? {
            switch self {
            case .notRegularFile: L10n.tr("请选择普通文本文件。")
            case .tooLarge: L10n.tr("文本文件不能超过 256 KB。")
            case .invalidUTF8: L10n.tr("文件不是有效的 UTF-8 文本，请转换编码后重试。")
            }
        }
    }

    static func decode(_ data: Data) throws -> String {
        guard data.count <= maximumBytes else { throw ImportError.tooLarge }
        guard let value = String(data: data, encoding: .utf8) else { throw ImportError.invalidUTF8 }
        return value
    }

    @concurrent static func read(_ url: URL) async throws -> String {
        try Task.checkCancellation()
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        guard try url.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile == true else {
            throw ImportError.notRegularFile
        }
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        var data = Data()
        while true {
            try Task.checkCancellation()
            let next = try handle.read(upToCount: min(64 * 1024, maximumBytes + 1 - data.count)) ?? Data()
            if next.isEmpty { break }
            data.append(next)
            guard data.count <= maximumBytes else { throw ImportError.tooLarge }
        }
        return try decode(data)
    }
}

/// An explicit editor keeps a masked multiline value out of single-line native
/// controls. Its draft is published only when the user chooses Apply.
struct MultilineConfigurationEditor: View {
    let model: AppModel
    @State private var registeredErrorPresenter = false
    let title: String
    let help: String?
    let isSecret: Bool
    let initialValue: String
    let onApply: (String) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var draft: String
    @State private var importing = false
    @State private var importTask: Task<Void, Never>?
    @State private var error: String?

    init(model: AppModel, title: String, help: String? = nil, isSecret: Bool, value: String, onApply: @escaping (String) -> Void) {
        // Plugin field labels and help are already resolved through PluginPackage.localizedManifest().
        // Never re-translate plugin-owned display copy through host Localizable.strings.
        self.model = model
        self.title = title; self.help = help; self.isSecret = isSecret; initialValue = value; self.onApply = onApply
        _draft = State(initialValue: value)
    }

    private var hasChanges: Bool { !draft.utf8.elementsEqual(initialValue.utf8) }

    var body: some View {
        editor.onAppear {
            guard !registeredErrorPresenter else { return }
            registeredErrorPresenter = true
            model.modalErrorPresenterCount += 1
        }
        .onDisappear {
            guard registeredErrorPresenter else { return }
            registeredErrorPresenter = false
            model.modalErrorPresenterCount = max(0, model.modalErrorPresenterCount - 1)
        }
    }

    private var editor: some View {
        #if os(macOS)
        VStack(spacing: 0) {
            DesktopPanelHeader(title: title, symbol: isSecret ? "key.fill" : "text.alignleft", tint: isSecret ? .orange : UPicTheme.brandAzure)
            content
                .padding(20)
                .background(MacCanvasBackground())
            DesktopPanelFooter {
                if hasChanges {
                    MacMetadataPill(text: L10n.tr("未保存"), symbol: "circle.fill", tint: .orange, prominent: true)
                        .fixedSize()
                }
                Spacer()
                Button(L10n.tr("取消")) { dismiss() }.keyboardShortcut(.cancelAction)
                    .accessibilityIdentifier("destination.multiline.cancel")
                Button(L10n.tr("应用")) { apply() }
                    .buttonStyle(.borderedProminent)
                    .tint(UPicTheme.brandAzure)
                    .keyboardShortcut(.return, modifiers: .command)
                    .disabled(importTask != nil).accessibilityIdentifier("destination.multiline.apply")
            }
        }
        .frame(width: 580, height: 450)
        .modifier(importBehavior)
        .interactiveDismissDisabled(importTask != nil || hasChanges)
        #else
        NavigationStack {
            content.padding(UPicTheme.pageHorizontalPadding)
                .iosCenteredColumn(maxWidth: UPicTheme.readableContentMaxWidth)
                .frame(maxHeight: .infinity, alignment: .top)
                .background(UPicTheme.canvasBackground.ignoresSafeArea())
                .navigationTitle(title).navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) {
                        Button(L10n.tr("取消")) { dismiss() }.accessibilityIdentifier("destination.multiline.cancel")
                    }
                    ToolbarItem(placement: .confirmationAction) {
                        Button(L10n.tr("应用")) { apply() }.disabled(importTask != nil)
                            .accessibilityIdentifier("destination.multiline.apply")
                    }
                }
        }.modifier(importBehavior)
            .interactiveDismissDisabled(importTask != nil || hasChanges)
        #endif
    }

    private var content: some View {
        VStack(alignment: .leading, spacing: 14) {
            if let help, !help.isEmpty {
                Text(help).font(.callout).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityIdentifier("destination.multiline.help")
            }
            if isSecret {
                #if os(iOS)
                IOSMetadataPill(
                    text: L10n.tr("编辑时显示完整内容。"),
                    symbol: "lock.open.fill",
                    tint: .orange,
                    prominent: true
                )
                #else
                MacMetadataPill(
                    text: L10n.tr("编辑时显示完整内容。"),
                    symbol: "lock.open.fill",
                    tint: .orange,
                    prominent: true
                )
                #endif
            }
            NativePlainTextEditor(text: $draft, accessibilityLabel: title,
                                  accessibilityIdentifier: "destination.multiline.editor", isEditable: importTask == nil)
                #if os(iOS)
                .padding(10)
                .iosFlagshipCard(radius: 14)
                #else
                .padding(6)
                .background(MacTheme.wellSurface, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous).stroke(Color.primary.opacity(0.11), lineWidth: 1))
                #endif
                .disabled(importTask != nil)
            HStack(spacing: 10) {
                Button { importing = true } label: {
                    #if os(iOS)
                    HStack(spacing: 6) {
                        Image(systemName: "doc.badge.arrow.up")
                            .font(.caption.weight(.semibold))
                        Text(L10n.tr("从文本文件导入…"))
                            .font(.subheadline.weight(.medium))
                    }
                    .foregroundStyle(UPicTheme.brandAzure)
                    .padding(.horizontal, 14)
                    .padding(.vertical, 8)
                    .background(UPicTheme.brandAzure.opacity(0.12), in: Capsule())
                    #else
                    Label(L10n.tr("从文本文件导入…"), systemImage: "doc.badge.arrow.up")
                    #endif
                }
                #if os(iOS)
                .buttonStyle(UPicTactileButtonStyle(.compactPill, shape: .capsule, haptic: .lightImpact))
                #endif
                .disabled(importTask != nil).accessibilityIdentifier("destination.multiline.import")
                Spacer()
                if importTask != nil { ProgressView().controlSize(.small) }
                else if hasChanges {
                    Button { draft = initialValue } label: {
                        #if os(iOS)
                        Text(L10n.tr("还原"))
                            .font(.subheadline.weight(.medium))
                            .foregroundStyle(.secondary)
                            .padding(.horizontal, 14)
                            .padding(.vertical, 8)
                            .background(Color.primary.opacity(0.06), in: Capsule())
                        #else
                        Text(L10n.tr("还原"))
                        #endif
                    }
                    #if os(iOS)
                    .buttonStyle(UPicTactileButtonStyle(.compactPill, shape: .capsule, haptic: .lightImpact))
                    #endif
                    .accessibilityIdentifier("destination.multiline.revert")
                }
            }
            #if os(macOS)
            .controlSize(.small)
            #endif
            Text(L10n.tr("应用后，请保存上传目标。"))
                .font(.caption).foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityIdentifier("destination.multiline.saveNotice")
        }
    }

    private var importBehavior: ImportBehavior {
        ImportBehavior(importing: $importing, error: $error, onImport: importFile, onDisappear: {
            importTask?.cancel(); importTask = nil
        })
    }

    private func apply() { guard importTask == nil else { return }; onApply(draft); dismiss() }

    private func importFile(_ result: Result<URL, Error>) {
        guard importTask == nil else { return }
        importTask = Task {
            defer { importTask = nil }
            do {
                let value = try await MultilineConfigurationText.read(result.get())
                try Task.checkCancellation()
                draft = value
            } catch is CancellationError { }
            catch let issue as CocoaError where issue.code == .userCancelled { }
            catch let issue as NSError where issue.domain == NSCocoaErrorDomain && issue.code == NSUserCancelledError { }
            catch { self.error = error.localizedDescription }
        }
    }

    private struct ImportBehavior: ViewModifier {
        @Binding var importing: Bool
        @Binding var error: String?
        let onImport: (Result<URL, Error>) -> Void
        let onDisappear: () -> Void
        func body(content: Content) -> some View {
            content.fileImporter(
                isPresented: $importing,
                allowedContentTypes: [.text, .data],
                allowsMultipleSelection: false,
                onCompletion: { result in
                    switch result {
                    case .success(let urls):
                        guard let url = urls.first else { return }
                        onImport(.success(url))
                    case .failure(let error):
                        onImport(.failure(error))
                    }
                },
                onCancellation: {}
            )
                .alert(L10n.tr("未能导入文本"), isPresented: Binding(get: { error != nil }, set: { if !$0 { error = nil } })) {
                    Button(L10n.tr("好"), role: .cancel) { error = nil }
                } message: { Text(error ?? "") }
                .onDisappear(perform: onDisappear)
        }
    }
}
