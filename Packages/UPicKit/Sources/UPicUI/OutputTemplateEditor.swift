import UPicLocalization
import SwiftUI
import UPicDomain

/// Keeps editing separate from the persisted preference. A settings refresh
/// updates the last saved value without replacing an unsaved local draft.
struct OutputTemplateDraft: Equatable {
    private(set) var saved: String
    var text: String

    init(saved: String) { self.saved = saved; text = saved }
    var isModified: Bool { !text.utf8.elementsEqual(saved.utf8) }
    var canSave: Bool { isModified && OutputFormat.isValidCustomTemplate(text) }

    mutating func receive(_ value: String) {
        let wasModified = isModified
        saved = value
        if !wasModified { text = value }
    }
    mutating func restoreSaved() { text = saved }

    static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.saved.utf8.elementsEqual(rhs.saved.utf8) && lhs.text.utf8.elementsEqual(rhs.text.utf8)
    }
}

struct OutputTemplateEditor: View {
    let model: AppModel
    let template: String
    let generation: UUID?
    @State private var draft: OutputTemplateDraft
    @State private var saving = false
    @State private var savedMessage = false
    @ScaledMetric(relativeTo: .body) private var editorHeight = 82.0

    init(model: AppModel, template: String, generation: UUID?) {
        self.model = model; self.template = template; self.generation = generation
        _draft = State(initialValue: OutputTemplateDraft(saved: template))
    }

    var body: some View {
        let renderedPreview = OutputFormat.custom.render(url: "https://example.com/photo.jpg", filename: "photo.jpg", template: draft.text)
        VStack(alignment: .leading, spacing: 10) {
            NativePlainTextEditor(text: $draft.text, accessibilityLabel: L10n.tr("自定义模板"),
                                  accessibilityIdentifier: "settings.outputTemplate", isEditable: !saving)
                .frame(height: editorHeight)
                #if os(iOS)
                .padding(6)
                .background(UPicTheme.elevatedSurface, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(Color.primary.opacity(0.08), lineWidth: 0.5))
                #else
                .padding(4)
                .background(MacTheme.wellSurface, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous).stroke(Color.primary.opacity(0.11), lineWidth: 1))
                #endif
                .disabled(saving)
            Text(L10n.tr("{url} 插入链接，{filename} 插入文件名。"))
                .font(.caption).foregroundStyle(.secondary)
            if !OutputFormat.isValidCustomTemplate(draft.text) {
                Label(L10n.tr("模板不能为空。输入内容后再保存。"), systemImage: "exclamationmark.circle.fill")
                    .font(.caption).foregroundStyle(.red)
                    .accessibilityElement(children: .ignore)
                    .accessibilityLabel(L10n.tr("模板不能为空。输入内容后再保存。"))
                    .accessibilityIdentifier("settings.outputTemplate.validation")
            } else {
                VStack(alignment: .leading, spacing: 6) {
                    Text(L10n.tr("复制效果示例")).font(.caption.weight(.medium)).foregroundStyle(.secondary)
                    Text(verbatim: renderedPreview)
                        .font(.caption.monospaced()).textSelection(.enabled)
                        .fixedSize(horizontal: false, vertical: true)
                        #if os(iOS)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.horizontal, 12)
                        .padding(.vertical, 9)
                        .background(
                            RoundedRectangle(cornerRadius: 10, style: .continuous)
                                .fill(UPicTheme.elevatedSurface)
                        )
                        #else
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 8)
                        .background(
                            RoundedRectangle(cornerRadius: 8, style: .continuous)
                                .fill(Color.primary.opacity(0.045))
                        )
                        #endif
                        .accessibilityLabel(renderedPreview)
                        .accessibilityValue(renderedPreview)
                        .accessibilityIdentifier("settings.outputTemplate.preview")
                        .id(Data(renderedPreview.utf8))
                }
            }
            if !OutputFormat.isValidCustomTemplate(template) {
                HStack(alignment: .firstTextBaseline) {
                    Text(L10n.tr("当前模板为空，复制时使用原始链接。"))
                        .font(.caption).foregroundStyle(.secondary)
                    Spacer(minLength: 8)
                    Button(L10n.tr("恢复为链接")) { save("{url}") }
                        .disabled(saving || generation == nil)
                        .accessibilityIdentifier("settings.outputTemplate.recover")
                }
            }
            HStack(spacing: 10) {
                if saving { ProgressView().controlSize(.small) }
                else if draft.isModified {
                    #if os(iOS)
                    IOSMetadataPill(text: L10n.tr("尚未保存"), tint: .orange, prominent: true)
                    #else
                    MacMetadataPill(text: L10n.tr("尚未保存"), tint: .orange, prominent: true)
                    #endif
                }
                else if savedMessage {
                    #if os(iOS)
                    IOSMetadataPill(text: L10n.tr("已保存"), symbol: "checkmark", tint: .green, prominent: true)
                    #else
                    MacMetadataPill(text: L10n.tr("已保存"), symbol: "checkmark", tint: .green, prominent: true)
                    #endif
                }
                Spacer()
                if draft.isModified {
                    Button { draft.restoreSaved(); savedMessage = false } label: {
                        #if os(iOS)
                        Text(L10n.tr("还原"))
                            .font(.subheadline.weight(.medium))
                            .foregroundStyle(.secondary)
                            .padding(.horizontal, 12)
                            .padding(.vertical, 6)
                            .background(Color.primary.opacity(0.06), in: Capsule())
                        #else
                        Text(L10n.tr("还原"))
                        #endif
                    }
                    .disabled(saving)
                    .accessibilityIdentifier("settings.outputTemplate.revert")
                }
                Button { save(draft.text) } label: {
                    #if os(iOS)
                    let enabled = draft.canSave && !saving && generation != nil
                    Text(L10n.tr("保存模板"))
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(enabled ? .white : .secondary)
                        .padding(.horizontal, 14)
                        .padding(.vertical, 6)
                        .background(
                            Capsule()
                                .fill(enabled ? AnyShapeStyle(UPicTheme.brandAzure) : AnyShapeStyle(Color.primary.opacity(0.08)))
                        )
                    #else
                    Text(L10n.tr("保存模板"))
                    #endif
                }
                #if os(macOS)
                .buttonStyle(.borderedProminent)
                .tint(UPicTheme.brandAzure)
                #endif
                .disabled(!draft.canSave || saving || generation == nil)
                .accessibilityIdentifier("settings.outputTemplate.save")
            }
            #if os(macOS)
            .controlSize(.small)
            .buttonStyle(.bordered)
            #else
            .buttonStyle(.plain)
            .padding(.top, 2)
            #endif
        }
        .onChange(of: Data(template.utf8)) { _, _ in draft.receive(template) }
        .onChange(of: Data(draft.text.utf8)) { _, _ in if draft.isModified { savedMessage = false } }
    }

    private func save(_ value: String) {
        guard !saving, OutputFormat.isValidCustomTemplate(value) else { return }
        guard let generation, generation == model.snapshotGeneration else {
            model.error = L10n.tr("资料库已改变，请在当前账户重新编辑模板。")
            return
        }
        saving = true; savedMessage = false
        Task {
            defer { saving = false }
            await model.updatePreferences(changes: [.outputTemplate(value)], expectedGeneration: generation)
            guard generation == model.snapshotGeneration else {
                model.error = L10n.tr("资料库已切换，此模板未保存到新账户。")
                return
            }
            guard model.snapshot.preferences.outputTemplate.utf8.elementsEqual(value.utf8) else { return }
            draft = OutputTemplateDraft(saved: value)
            savedMessage = true
        }
    }
}
