import UPicLocalization
import Foundation
import SwiftUI
import UPicDomain

/// Shared, draft-only controls. Saving belongs to DestinationEditor; previews
/// use fixed sample metadata and never consume random values or create jobs.
struct FileSaveOptionsEditor: View {
    @Binding var options: FileSaveOptions
    let capability: FileSaveCapability
    var showsSectionHeader: Bool = true
    @State private var previewDate = Date.now
    @FocusState private var focusedTemplate: TemplateKind?
    private let previewID = UUID(uuidString: "7a3c8e91-5b24-4d60-a172-3f9b6e084c25")!

    var body: some View {
        #if os(iOS)
        VStack(alignment: .leading, spacing: IOSFormStyle.headerToContentSpacing) {
            if showsSectionHeader {
                Text(L10n.tr("文件保存"))
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(.primary)
                    .padding(.leading, 4)
                    .accessibilityAddTraits(.isHeader)
            }
            iosContent
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        #else
        fields
        #endif
    }

    #if os(iOS)
    @ViewBuilder private var iosContent: some View {
        if capability == .serverAssigned {
            IOSFormCard(radius: IOSFormStyle.fieldRadius) {
                HStack(alignment: .top, spacing: IOSFormStyle.iconTextSpacing) {
                    IOSFormRowIcon(symbol: "info.circle")
                        .padding(.top, 2)
                    Text(L10n.tr("文件地址由此服务生成，不支持自定义目录和文件名。"))
                        .font(.callout)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .padding(.horizontal, IOSFormStyle.rowHorizontalPadding)
                .padding(.vertical, 14)
                .frame(maxWidth: .infinity, alignment: .leading)
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(L10n.tr("文件地址由此服务生成，不支持自定义目录和文件名。"))
                .accessibilityIdentifier("destination.fileSave.serverAssigned")
            }
        } else {
            VStack(alignment: .leading, spacing: IOSFormStyle.surfaceToNoteSpacing) {
                IOSFormCard {
                    if capability == .objectKey {
                        IOSFormMenuPickerRow(
                            title: L10n.tr("保存目录"),
                            value: directoryModeLabel,
                            symbol: "folder",
                            accessibilityID: "destination.fileSave.directoryMode"
                        ) {
                            Picker(L10n.tr("保存目录"), selection: $options.directoryMode) {
                                Text(L10n.tr("根目录")).tag(FileSaveOptions.DirectoryMode.root)
                                Text(L10n.tr("按日期")).tag(FileSaveOptions.DirectoryMode.byDate)
                                Text(L10n.tr("自定义")).tag(FileSaveOptions.DirectoryMode.custom)
                            }
                        }
                        if options.directoryMode == .custom {
                            IOSFormDivider(hasLeadingIcon: true)
                            iosTemplateField(
                                L10n.tr("目录模板"),
                                text: $options.directoryTemplate,
                                placeholder: "blog/{year}/{month}/{day}",
                                kind: .directory
                            )
                        }
                        IOSFormDivider(hasLeadingIcon: true)
                    }
                    IOSFormMenuPickerRow(
                        title: L10n.tr("文件命名"),
                        value: nameModeLabel,
                        symbol: "doc.text",
                        accessibilityID: "destination.fileSave.nameMode"
                    ) {
                        Picker(L10n.tr("文件命名"), selection: $options.nameMode) {
                            Text(L10n.tr("随机名称")).tag(FileSaveOptions.NameMode.random)
                            Text(L10n.tr("原名加随机后缀")).tag(FileSaveOptions.NameMode.originalWithRandom)
                            Text(L10n.tr("保留原文件名")).tag(FileSaveOptions.NameMode.original)
                            Text(L10n.tr("自定义")).tag(FileSaveOptions.NameMode.custom)
                        }
                    }
                    if options.nameMode == .custom {
                        IOSFormDivider(hasLeadingIcon: true)
                        iosTemplateField(
                            L10n.tr("名称模板"),
                            text: $options.nameTemplate,
                            placeholder: "{filename}-{random}",
                            kind: .name
                        )
                    }
                    IOSFormDivider()
                    preview
                        .padding(.horizontal, IOSFormStyle.rowHorizontalPadding)
                        .padding(.vertical, 12)
                }

                VStack(alignment: .leading, spacing: 4) {
                    Text(L10n.tr("以“旅行照片.jpg”为例"))
                    if options.nameMode == .custom {
                        Text(L10n.tr("扩展名会按实际上传格式自动补齐。"))
                    }
                    if mayReplaceExistingFile {
                        Text(L10n.tr("同名文件可能被替换。使用随机名称或随机后缀可减少重名。"))
                            .accessibilityIdentifier("destination.fileSave.overwriteHint")
                    }
                }
                .font(.footnote)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.horizontal, 6)
            }
        }
    }

    private var directoryModeLabel: String {
        switch options.directoryMode {
        case .root: L10n.tr("根目录")
        case .byDate: L10n.tr("按日期")
        case .custom: L10n.tr("自定义")
        }
    }

    private var nameModeLabel: String {
        switch options.nameMode {
        case .random: L10n.tr("随机名称")
        case .originalWithRandom: L10n.tr("原名加随机后缀")
        case .original: L10n.tr("保留原文件名")
        case .custom: L10n.tr("自定义")
        }
    }

    private func iosTemplateField(
        _ title: String,
        text: Binding<String>,
        placeholder: String,
        kind: TemplateKind
    ) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(title)
                .font(.footnote.weight(.medium))
                .foregroundStyle(.secondary)
            TextField(
                title,
                text: text,
                prompt: Text(verbatim: placeholder)
                    .foregroundStyle(Color(uiColor: .placeholderText))
            )
            .font(.body)
            .foregroundStyle(.primary)
            .autocorrectionDisabled()
            .focused($focusedTemplate, equals: kind)
            .onSubmit { focusedTemplate = nil }
            .textInputAutocapitalization(.never)
            .accessibilityIdentifier("destination.fileSave.\(kind.rawValue)Template")

            HStack(spacing: 8) {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 6) {
                        ForEach(quickTokens(for: kind), id: \.0) { token, label in
                            Button {
                                text.wrappedValue += "{\(token)}"
                            } label: {
                                Text("{\(token)}")
                                    .font(.caption.monospaced().weight(.medium))
                                    .foregroundStyle(UPicTheme.brandAzure)
                                    .padding(.horizontal, 9)
                                    .padding(.vertical, 4)
                                    .background(UPicTheme.brandAzure.opacity(0.11), in: Capsule())
                            }
                            .buttonStyle(UPicTactileButtonStyle(.compactPill, shape: .capsule, haptic: .lightImpact))
                            .help(label)
                            .accessibilityLabel("\(label) {\(token)}")
                            .accessibilityIdentifier("destination.fileSave.\(kind.rawValue).token.\(token)")
                        }
                    }
                }
                Menu {
                    ForEach(tokens(for: kind), id: \.0) { token, label in
                        Button("\(label)  {\(token)}") { text.wrappedValue += "{\(token)}" }
                    }
                } label: {
                    Label(L10n.tr("添加变量"), systemImage: "plus")
                        .font(.caption.weight(.medium))
                }
                .buttonStyle(.bordered)
                .buttonBorderShape(.capsule)
                .controlSize(.small)
                .tint(UPicTheme.brandAzure)
                .fixedSize()
                .accessibilityIdentifier("destination.fileSave.\(kind.rawValue)Variables")
            }
        }
        .padding(.horizontal, IOSFormStyle.rowHorizontalPadding)
        .padding(.vertical, 12)
    }
    #endif

    @ViewBuilder private var fields: some View {
        if capability == .serverAssigned {
            Text(L10n.tr("文件地址由此服务生成，不支持自定义目录和文件名。"))
                .font(.callout).foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(L10n.tr("文件地址由此服务生成，不支持自定义目录和文件名。"))
                .accessibilityIdentifier("destination.fileSave.serverAssigned")
        } else {
            if capability == .objectKey {
                #if os(macOS)
                ConfigurationFieldRow(L10n.tr("保存目录")) {
                    directoryPicker
                }
                #else
                directoryPicker
                #endif
                if options.directoryMode == .custom {
                    templateField(L10n.tr("目录模板"), text: $options.directoryTemplate,
                        placeholder: "blog/{year}/{month}/{day}", kind: .directory)
                }
            }
            #if os(macOS)
            ConfigurationFieldRow(L10n.tr("文件命名")) { namePicker }
            #else
            namePicker
            #endif
            if options.nameMode == .custom {
                templateField(L10n.tr("名称模板"), text: $options.nameTemplate,
                    placeholder: "{filename}-{random}", kind: .name)
                #if os(macOS)
                note(L10n.tr("扩展名会按实际上传格式自动补齐。"))
                #endif
            }
            #if os(macOS)
            if mayReplaceExistingFile {
                note(L10n.tr("同名文件可能被替换。使用随机名称或随机后缀可减少重名。"))
                    .accessibilityIdentifier("destination.fileSave.overwriteHint")
            }
            #endif
            preview
        }
    }

    private var directoryPicker: some View {
        Picker(L10n.tr("保存目录"), selection: $options.directoryMode) {
            Text(L10n.tr("根目录")).tag(FileSaveOptions.DirectoryMode.root)
            Text(L10n.tr("按日期")).tag(FileSaveOptions.DirectoryMode.byDate)
            Text(L10n.tr("自定义")).tag(FileSaveOptions.DirectoryMode.custom)
        }.accessibilityIdentifier("destination.fileSave.directoryMode")
    }

    private var namePicker: some View {
        Picker(L10n.tr("文件命名"), selection: $options.nameMode) {
            Text(L10n.tr("随机名称")).tag(FileSaveOptions.NameMode.random)
            Text(L10n.tr("原名加随机后缀")).tag(FileSaveOptions.NameMode.originalWithRandom)
            Text(L10n.tr("保留原文件名")).tag(FileSaveOptions.NameMode.original)
            Text(L10n.tr("自定义")).tag(FileSaveOptions.NameMode.custom)
        }.accessibilityIdentifier("destination.fileSave.nameMode")
    }

    private enum TemplateKind: String { case directory, name }
    private func templateField(_ title: String, text: Binding<String>, placeholder: String,
                               kind: TemplateKind) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            ConfigurationFieldRow(title, longValue: true) {
                #if os(iOS)
                TextField(
                    title,
                    text: text,
                    prompt: Text(verbatim: placeholder)
                        .foregroundStyle(Color(uiColor: .placeholderText))
                )
                    .autocorrectionDisabled()
                    .focused($focusedTemplate, equals: kind)
                    .onSubmit { focusedTemplate = nil }
                    .textInputAutocapitalization(.never)
                    .accessibilityIdentifier("destination.fileSave.\(kind.rawValue)Template")
                #else
                TextField(title, text: text, prompt: Text(verbatim: placeholder))
                    .autocorrectionDisabled()
                    .focused($focusedTemplate, equals: kind)
                    .onSubmit { focusedTemplate = nil }
                    .accessibilityIdentifier("destination.fileSave.\(kind.rawValue)Template")
                #endif
            }
            HStack(spacing: 8) {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 6) {
                        ForEach(quickTokens(for: kind), id: \.0) { token, label in
                            Button {
                                text.wrappedValue += "{\(token)}"
                            } label: {
                                Text("{\(token)}")
                                    .font(.caption.monospaced().weight(.medium))
                                    .foregroundStyle(UPicTheme.brandAzure)
                                    .padding(.horizontal, 9)
                                    .padding(.vertical, 4)
                                    .background(UPicTheme.brandAzure.opacity(0.11), in: Capsule())
                            }
                            #if os(iOS)
                            .buttonStyle(UPicTactileButtonStyle(.compactPill, shape: .capsule, haptic: .lightImpact))
                            #else
                            .buttonStyle(MacPillButtonStyle(shape: .capsule, hoverTint: UPicTheme.brandAzure))
                            #endif
                            .help(label)
                            .accessibilityLabel("\(label) {\(token)}")
                            .accessibilityIdentifier("destination.fileSave.\(kind.rawValue).token.\(token)")
                        }
                    }
                }
                Menu {
                    ForEach(tokens(for: kind), id: \.0) { token, label in
                        Button("\(label)  {\(token)}") { text.wrappedValue += "{\(token)}" }
                    }
                } label: {
                    Label(L10n.tr("添加变量"), systemImage: "plus")
                        #if os(iOS)
                        .font(.subheadline.weight(.medium))
                        #endif
                }
                #if os(iOS)
                .buttonStyle(.bordered)
                .buttonBorderShape(.capsule)
                .controlSize(.small)
                .tint(UPicTheme.brandAzure)
                #else
                .controlSize(.small)
                #endif
                .fixedSize()
                .accessibilityIdentifier("destination.fileSave.\(kind.rawValue)Variables")
            }
            #if os(macOS)
            .padding(.leading, 128)
            #endif
        }
    }

    private func quickTokens(for kind: TemplateKind) -> [(String, String)] {
        if kind == .directory {
            return [("year", L10n.tr("年")), ("month", L10n.tr("月")), ("day", L10n.tr("日")),
                    ("timestamp", L10n.tr("时间戳"))]
        }
        return [("shortid", L10n.tr("短随机 ID")), ("timestamp", L10n.tr("时间戳")),
                ("md5", L10n.tr("文件 MD5")), ("filename", L10n.tr("原文件名")),
                ("random", L10n.tr("随机标识"))]
    }

    private func tokens(for kind: TemplateKind) -> [(String, String)] {
        let date = [("year", L10n.tr("年")), ("month", L10n.tr("月")), ("day", L10n.tr("日")),
                    ("hour", L10n.tr("时")), ("minute", L10n.tr("分")), ("second", L10n.tr("秒")),
                    ("timestamp", L10n.tr("时间戳"))]
        return kind == .directory ? date : [
            ("filename", L10n.tr("原文件名")),
            ("shortid", L10n.tr("短随机 ID")),
            ("timestamp", L10n.tr("时间戳")),
            ("md5", L10n.tr("文件 MD5")),
            ("random", L10n.tr("随机标识")),
            ("uuid", "UUID")
        ] + date.filter { $0.0 != "timestamp" }
    }

    private var sampleLocation: Result<FileSaveLocation, Error> {
        Result {
            try options.validate(capability: capability)
            var previewOptions = options
            if capability == .filename { previewOptions.directoryMode = .root }
            return try previewOptions.resolve(filename: L10n.tr("旅行照片.jpg"), date: previewDate,
                identifier: previewID, timeZone: .current)
        }
    }

    @ViewBuilder private var preview: some View {
        switch sampleLocation {
        case let .success(location):
            #if os(iOS)
            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 5) {
                    Image(systemName: capability == .objectKey ? "folder" : "doc.text")
                        .font(.caption2.weight(.semibold))
                    Text(capability == .objectKey ? L10n.tr("保存位置预览") : L10n.tr("文件名预览"))
                        .font(.caption.weight(.medium))
                }
                .foregroundStyle(.secondary)
                Text(location.objectKey)
                    .font(.system(.footnote, design: .monospaced))
                    .foregroundStyle(.primary)
                    .fixedSize(horizontal: false, vertical: true)
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 10)
                    .background(
                        RoundedRectangle(cornerRadius: 10, style: .continuous)
                            .fill(UPicTheme.elevatedSurface)
                    )
                    .accessibilityElement(children: .ignore)
                    .accessibilityLabel(capability == .objectKey ? L10n.tr("保存位置预览") : L10n.tr("文件名预览"))
                    .accessibilityValue(location.objectKey)
                    .accessibilityIdentifier("destination.fileSave.preview")
            }
            .padding(.vertical, 4)
            #else
            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 5) {
                    Image(systemName: capability == .objectKey ? "folder" : "doc.text")
                        .font(.caption2.weight(.semibold))
                    Text(capability == .objectKey ? L10n.tr("保存位置预览") : L10n.tr("文件名预览"))
                        .font(.caption.weight(.medium))
                }
                .foregroundStyle(.secondary)
                Text(location.objectKey)
                    .font(.system(.footnote, design: .monospaced))
                    .foregroundStyle(.primary)
                    .fixedSize(horizontal: false, vertical: true)
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 8)
                    .background(
                        RoundedRectangle(cornerRadius: 8, style: .continuous)
                            .fill(Color.primary.opacity(0.045))
                    )
                    .accessibilityElement(children: .ignore)
                    .accessibilityLabel(capability == .objectKey ? L10n.tr("保存位置预览") : L10n.tr("文件名预览"))
                    .accessibilityValue(location.objectKey)
                    .accessibilityIdentifier("destination.fileSave.preview")
                Text(L10n.tr("以“旅行照片.jpg”为例"))
                    .font(.caption).foregroundStyle(.secondary)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.top, 4)
            .padding(.leading, 128)
            .padding(.trailing, 30)
            #endif
        case let .failure(error):
            HStack(alignment: .top, spacing: 8) {
                Image(systemName: "exclamationmark.circle.fill")
                    .font(.footnote)
                    .foregroundStyle(.red)
                Text(error.localizedDescription)
                    .font(.footnote).foregroundStyle(.red)
                    .fixedSize(horizontal: false, vertical: true)
            }
            #if os(macOS)
            .padding(.leading, 128)
            #endif
            .accessibilityElement(children: .combine)
            .accessibilityIdentifier("destination.fileSave.error")
        }
    }

    private var mayReplaceExistingFile: Bool {
        options.nameMode == .original || (options.nameMode == .custom
            && !options.nameTemplate.contains("{random}")
            && !options.nameTemplate.contains("{uuid}")
            && !options.nameTemplate.contains("{shortid}")
            && !options.nameTemplate.contains("{timestamp}")
            && !options.nameTemplate.contains("{md5}"))
    }

    private func note(_ text: String) -> some View {
        Text(text).font(.footnote).foregroundStyle(.secondary)
            .fixedSize(horizontal: false, vertical: true)
            #if os(macOS)
            .padding(.leading, 128)
            #endif
    }
}
