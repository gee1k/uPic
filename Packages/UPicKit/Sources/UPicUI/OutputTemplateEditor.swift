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

    struct PresetSave {
        let preset: OutputTemplatePreset
        let presets: [OutputTemplatePreset]

        func isPersisted(in preferences: AppPreferences) -> Bool {
            preferences.outputTemplate.utf8.elementsEqual(preset.template.utf8)
                && preferences.customOutputTemplates.contains(preset)
        }
    }

    static func addingPreset(named rawName: String, template: String,
                             to presets: [OutputTemplatePreset]) -> PresetSave? {
        let name = rawName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty, OutputFormat.isValidCustomTemplate(template) else { return nil }
        var updated = presets
        let index = updated.firstIndex { $0.name.localizedCaseInsensitiveCompare(name) == .orderedSame }
            ?? updated.endIndex
        if index == updated.endIndex {
            updated.append(OutputTemplatePreset(name: name, template: template))
        } else {
            updated[index].name = name
            updated[index].template = template
        }
        return PresetSave(preset: updated[index], presets: updated)
    }

    static func removingPreset(id: UUID, from presets: [OutputTemplatePreset]) -> [OutputTemplatePreset] {
        presets.filter { $0.id != id }
    }
}

private struct UTF8StringKey: Equatable {
    let value: String

    static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.value.utf8.elementsEqual(rhs.value.utf8)
    }
}

struct OutputTemplateEditor: View {
    let model: AppModel
    let template: String
    let presets: [OutputTemplatePreset]
    let encodeURLPath: Bool
    let generation: UUID?
    @State private var draft: OutputTemplateDraft
    @State private var saving = false
    @State private var savedMessage = false
    @State private var addingPreset = false
    @State private var presetToDelete: OutputTemplatePreset?
    @State private var newPresetName = ""
    @ScaledMetric(relativeTo: .body) private var editorHeight = 82.0

    init(model: AppModel, template: String, presets: [OutputTemplatePreset] = [],
         encodeURLPath: Bool = false, generation: UUID?) {
        self.model = model
        self.template = template
        self.presets = presets
        self.encodeURLPath = encodeURLPath
        self.generation = generation
        _draft = State(initialValue: OutputTemplateDraft(saved: template))
    }

    private var starterTemplates: [(name: String, template: String)] {
        [
            ("BBCode", "[img]{url}[/img]"),
            (L10n.tr("Markdown 链接"), "[{filename}]({url})"),
            (L10n.tr("HTML 居中图片"), "<p align=\"center\"><img src=\"{url}\" alt=\"{filename}\" /></p>")
        ]
    }

    var body: some View {
        let sampleURL = encodeURLPath ? "https://example.com/my photo.jpg" : "https://example.com/photo.jpg"
        let renderedPreview = OutputFormat.custom.render(
            url: sampleURL,
            filename: "photo.jpg",
            template: draft.text,
            encodeURLPath: encodeURLPath
        )
        VStack(alignment: .leading, spacing: 10) {
            presetsBar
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
            #if os(macOS)
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text(L10n.tr("{url} 插入链接，{filename} 插入文件名。"))
                    .font(.caption).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 4)
                Menu {
                    ForEach(starterTemplates, id: \.name) { starter in
                        Button(starter.name) {
                            draft.text = starter.template
                        }
                    }
                } label: {
                    Label(L10n.tr("常用模板"), systemImage: "sparkles")
                        .font(.caption.weight(.medium))
                }
                .fixedSize()
                .menuStyle(.borderlessButton)
                .disabled(saving)
                .accessibilityIdentifier("settings.outputTemplate.starters")
            }
            #else
            VStack(alignment: .leading, spacing: 8) {
                Text(L10n.tr("{url} 插入链接，{filename} 插入文件名。"))
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                Menu {
                    ForEach(starterTemplates, id: \.name) { starter in
                        Button(starter.name) {
                            draft.text = starter.template
                        }
                    }
                } label: {
                    HStack(spacing: 4) {
                        Image(systemName: "sparkles")
                            .font(.caption2.weight(.semibold))
                        Text(L10n.tr("常用模板"))
                            .font(.caption.weight(.medium))
                            .lineLimit(1)
                        Image(systemName: "chevron.up.chevron.down")
                            .font(.system(size: 9, weight: .semibold))
                    }
                }
                .buttonStyle(.bordered)
                .buttonBorderShape(.capsule)
                .controlSize(.small)
                .tint(UPicTheme.brandAzure)
                .fixedSize()
                .disabled(saving)
                .accessibilityIdentifier("settings.outputTemplate.starters")
            }
            #endif
            if addingPreset {
                addPresetRow
            }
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
                }
            }
            if !OutputFormat.isValidCustomTemplate(template) {
                HStack(alignment: .firstTextBaseline) {
                    Text(L10n.tr("当前模板为空，复制时使用原始链接。"))
                        .font(.caption).foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                    Spacer(minLength: 8)
                    Button(L10n.tr("恢复为链接")) { save("{url}") }
                        .buttonStyle(.bordered)
                        .controlSize(.small)
                        .fixedSize()
                        .disabled(saving || generation == nil)
                        .accessibilityIdentifier("settings.outputTemplate.recover")
                }
            }
            #if os(macOS)
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 10) {
                    macStatusIndicator
                    Spacer(minLength: 8)
                    macActionButtons
                }
                VStack(alignment: .leading, spacing: 8) {
                    macStatusIndicator
                    HStack(spacing: 8) {
                        Spacer(minLength: 0)
                        macActionButtons
                    }
                }
            }
            .controlSize(.small)
            .buttonStyle(.bordered)
            #else
            iosActionBar
                .padding(.top, 2)
            #endif
        }
        .alert(L10n.tr("删除模板预设？"), isPresented: Binding(
            get: { presetToDelete != nil },
            set: { if !$0 { presetToDelete = nil } }
        ), presenting: presetToDelete) { preset in
            Button(L10n.tr("删除“\(preset.name)”"), role: .destructive) { removePreset(preset) }
            Button(L10n.tr("取消"), role: .cancel) {}
        }
        .upicSensoryFeedback(trigger: savedMessage) { oldValue, newValue in
            (!oldValue && newValue) ? .success : .none
        }
        .onChange(of: UTF8StringKey(value: template)) { _, _ in draft.receive(template) }
        .onChange(of: draft.text) { _, _ in if draft.isModified { savedMessage = false } }
        .onChange(of: draft.isModified) { _, isModified in if isModified { savedMessage = false } }
    }

    #if os(macOS)
    @ViewBuilder private var macStatusIndicator: some View {
        if saving { ProgressView().controlSize(.small) }
        else if draft.isModified {
            MacMetadataPill(text: L10n.tr("尚未保存"), tint: .orange, prominent: true)
                .fixedSize()
        } else if savedMessage {
            MacMetadataPill(text: L10n.tr("已保存"), symbol: "checkmark", tint: .green, prominent: true)
                .fixedSize()
        }
    }

    @ViewBuilder private var macActionButtons: some View {
        if !addingPreset && OutputFormat.isValidCustomTemplate(draft.text) {
            Button {
                newPresetName = ""
                addingPreset = true
            } label: {
                Text(L10n.tr("存为预设")).lineLimit(1)
            }
            .fixedSize()
            .disabled(saving || generation == nil)
            .accessibilityIdentifier("settings.outputTemplate.addPreset")
        }
        if draft.isModified {
            Button { draft.restoreSaved(); savedMessage = false } label: {
                Text(L10n.tr("还原")).lineLimit(1)
            }
            .fixedSize()
            .disabled(saving)
            .accessibilityIdentifier("settings.outputTemplate.revert")
        }
        Button { save(draft.text) } label: {
            Text(L10n.tr("保存模板")).lineLimit(1)
        }
        .buttonStyle(.borderedProminent)
        .tint(UPicTheme.brandAzure)
        .fixedSize()
        .disabled(!draft.canSave || saving || generation == nil)
        .accessibilityIdentifier("settings.outputTemplate.save")
    }
    #else
    private var hasIOSStatus: Bool { saving || draft.isModified || savedMessage }

    private var iosActionBar: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 8) {
                iosStatusIndicator
                Spacer(minLength: 8)
                iosActionButtons
            }
            VStack(alignment: .leading, spacing: 8) {
                if hasIOSStatus {
                    iosStatusIndicator
                }
                HStack(spacing: 8) {
                    Spacer(minLength: 0)
                    iosActionButtons
                }
            }
            VStack(alignment: .leading, spacing: 8) {
                if hasIOSStatus {
                    iosStatusIndicator
                }
                HStack(spacing: 8) {
                    if !addingPreset && OutputFormat.isValidCustomTemplate(draft.text) {
                        iosSavePresetButton
                    }
                    if draft.isModified {
                        iosRevertButton
                    }
                    Spacer(minLength: 0)
                }
                HStack {
                    Spacer(minLength: 0)
                    iosSaveButton
                }
            }
        }
    }

    @ViewBuilder
    private var iosStatusIndicator: some View {
        if saving {
            ProgressView().controlSize(.small)
        } else if draft.isModified {
            IOSMetadataPill(text: L10n.tr("尚未保存"), tint: .orange, prominent: true)
                .fixedSize(horizontal: true, vertical: false)
        } else if savedMessage {
            IOSMetadataPill(text: L10n.tr("已保存"), symbol: "checkmark", tint: .green, prominent: true)
                .fixedSize(horizontal: true, vertical: false)
        }
    }

    @ViewBuilder
    private var iosActionButtons: some View {
        if !addingPreset && OutputFormat.isValidCustomTemplate(draft.text) {
            iosSavePresetButton
        }
        if draft.isModified {
            iosRevertButton
        }
        iosSaveButton
    }

    private var iosSavePresetButton: some View {
        Button {
            newPresetName = ""
            addingPreset = true
        } label: {
            Text(L10n.tr("存为预设"))
                .font(.subheadline.weight(.medium))
                .lineLimit(1)
                .fixedSize(horizontal: true, vertical: false)
                .foregroundStyle(UPicTheme.brandAzure)
                .padding(.horizontal, 12)
                .padding(.vertical, 6)
                .background(UPicTheme.brandAzure.opacity(0.12), in: Capsule())
        }
        .buttonStyle(UPicTactileButtonStyle(.compactPill, shape: .capsule, haptic: .lightImpact))
        .disabled(saving || generation == nil)
        .accessibilityIdentifier("settings.outputTemplate.addPreset")
    }

    private var iosRevertButton: some View {
        Button { draft.restoreSaved(); savedMessage = false } label: {
            Text(L10n.tr("还原"))
                .font(.subheadline.weight(.medium))
                .lineLimit(1)
                .fixedSize(horizontal: true, vertical: false)
                .foregroundStyle(.secondary)
                .padding(.horizontal, 12)
                .padding(.vertical, 6)
                .background(Color.primary.opacity(0.06), in: Capsule())
        }
        .buttonStyle(UPicTactileButtonStyle(.compactPill, shape: .capsule, haptic: .lightImpact))
        .disabled(saving)
        .accessibilityIdentifier("settings.outputTemplate.revert")
    }

    private var iosSaveButton: some View {
        let enabled = draft.canSave && !saving && generation != nil
        return Button { save(draft.text) } label: {
            Text(L10n.tr("保存模板"))
                .font(.subheadline.weight(.semibold))
                .lineLimit(1)
                .fixedSize(horizontal: true, vertical: false)
                .foregroundStyle(enabled ? .white : .secondary)
                .padding(.horizontal, 14)
                .padding(.vertical, 6)
                .background(
                    Capsule()
                        .fill(enabled ? AnyShapeStyle(UPicTheme.brandAzure) : AnyShapeStyle(Color.primary.opacity(0.08)))
                )
        }
        .buttonStyle(UPicTactileButtonStyle(.primaryHero, shape: .capsule, haptic: .none))
        .disabled(!draft.canSave || saving || generation == nil)
        .accessibilityIdentifier("settings.outputTemplate.save")
    }
    #endif

    @ViewBuilder
    private var presetsBar: some View {
        if !presets.isEmpty {
            VStack(alignment: .leading, spacing: 6) {
                Text(L10n.tr("模板预设"))
                    .font(.caption.weight(.medium))
                    .foregroundStyle(.secondary)
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 6) {
                        ForEach(presets) { preset in
                            let isActive = preset.template.utf8.elementsEqual(draft.text.utf8)
                            HStack(spacing: 0) {
                                Button {
                                    draft.text = preset.template
                                    save(preset.template)
                                } label: {
                                    HStack(spacing: 4) {
                                        if isActive {
                                            Image(systemName: "checkmark")
                                                .font(.caption2.weight(.bold))
                                        }
                                        Text(preset.name)
                                            .font(.caption.weight(isActive ? .semibold : .medium))
                                            .lineLimit(1)
                                    }
                                    .foregroundStyle(isActive ? .white : .primary)
                                    .padding(.leading, 10)
                                    .padding(.trailing, 5)
                                    #if os(iOS)
                                    .padding(.vertical, 6)
                                    #else
                                    .padding(.vertical, 5)
                                    #endif
                                }
                                #if os(iOS)
                                .buttonStyle(UPicTactileButtonStyle(.compactPill, shape: .capsule, haptic: .selection))
                                #else
                                .buttonStyle(MacPillButtonStyle(shape: .capsule, hoverTint: UPicTheme.brandAzure))
                                #endif
                                .disabled(saving)

                                Button {
                                    presetToDelete = preset
                                } label: {
                                    Image(systemName: "xmark")
                                        .font(.system(size: 8.5, weight: .bold))
                                        .foregroundStyle(isActive ? .white.opacity(0.85) : .secondary)
                                        #if os(iOS)
                                        .frame(minWidth: 28, minHeight: 28)
                                        .contentShape(Circle())
                                        #endif
                                }
                                #if os(iOS)
                                .buttonStyle(UPicTactileButtonStyle(.compactPill, shape: .circle, haptic: .warning))
                                #else
                                .buttonStyle(MacIconButtonStyle(shape: .circle, minSize: 20))
                                #endif
                                .disabled(saving)
                                .accessibilityLabel(L10n.tr("删除预设 \(preset.name)"))
                            }
                            .padding(.trailing, 3)
                            .background(
                                Capsule(style: .continuous)
                                    .fill(isActive ? AnyShapeStyle(UPicTheme.brandGradient) : AnyShapeStyle(Color.primary.opacity(0.065)))
                            )
                            .accessibilityIdentifier("settings.outputTemplate.preset.\(preset.id.uuidString)")
                        }
                    }
                }
            }
        }
    }

    private var addPresetRow: some View {
        HStack(spacing: 8) {
            TextField(L10n.tr("预设名称（例如：BBCode）"), text: $newPresetName)
                .textFieldStyle(.roundedBorder)
                .disabled(saving)
                .onSubmit { saveNewPreset() }
                .accessibilityIdentifier("settings.outputTemplate.presetName")
            Button(L10n.tr("添加")) { saveNewPreset() }
                .buttonStyle(.borderedProminent)
                .tint(UPicTheme.brandAzure)
                .controlSize(.small)
                .fixedSize()
                .disabled(saving || generation == nil || newPresetName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || !OutputFormat.isValidCustomTemplate(draft.text))
                .accessibilityIdentifier("settings.outputTemplate.confirmPreset")
            Button(L10n.tr("取消")) {
                addingPreset = false
                newPresetName = ""
            }
            .buttonStyle(.bordered)
            .controlSize(.small)
            .fixedSize()
            .disabled(saving)
        }
        #if os(macOS)
        .controlSize(.small)
        #endif
    }

    private func saveNewPreset() {
        guard !saving, let generation, generation == model.snapshotGeneration else { return }
        guard let change = OutputTemplateDraft.addingPreset(named: newPresetName, template: draft.text, to: presets) else { return }
        saving = true
        savedMessage = false
        Task {
            defer { saving = false }
            await model.updatePreferences(
                changes: [.outputTemplate(change.preset.template), .customOutputTemplates(change.presets)],
                expectedGeneration: generation
            )
            guard generation == model.snapshotGeneration, change.isPersisted(in: model.preferences) else { return }
            draft = OutputTemplateDraft(saved: change.preset.template)
            addingPreset = false
            newPresetName = ""
            savedMessage = true
        }
    }

    private func removePreset(_ preset: OutputTemplatePreset) {
        guard !saving, let generation, generation == model.snapshotGeneration else { return }
        guard presets.contains(preset) else { return }
        let updated = OutputTemplateDraft.removingPreset(id: preset.id, from: presets)
        saving = true
        Task {
            defer { saving = false }
            await model.updatePreferences(changes: [.customOutputTemplates(updated)], expectedGeneration: generation)
        }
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
            guard model.preferences.outputTemplate.utf8.elementsEqual(value.utf8) else { return }
            draft = OutputTemplateDraft(saved: value)
            savedMessage = true
        }
    }
}
