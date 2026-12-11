import SwiftUI
import UPicDomain
import UPicLocalization

/// Shared icon alignment for native form actions. The Form supplies row height
/// and insets; text may grow naturally with translations and Dynamic Type.
struct FormActionLabel: View {
    let title: String
    let symbol: String

    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: symbol)
                #if os(iOS)
                .font(.system(size: 20))
                .frame(width: 24, height: 24)
                #else
                .frame(width: 24)
                #endif
                .accessibilityHidden(true)
            Text(title).fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
        }
        #if os(iOS)
        .frame(maxWidth: .infinity, alignment: .leading)
        #endif
        .contentShape(Rectangle())
    }
}

/// Expanded fields remain sibling Form rows, sharing the original insets and
/// separator edges instead of inheriting DisclosureGroup's extra indentation.
struct ConfigurationDisclosureRow: View {
    let title: String
    @Binding var isExpanded: Bool
    var badgeSymbol: String? = nil
    var badgeColor: Color = .blue

    var body: some View {
        Button { withAnimation { isExpanded.toggle() } } label: {
            HStack(spacing: 12) {
                #if os(iOS)
                if let badgeSymbol {
                    IOSSettingsBadge(symbol: badgeSymbol, color: badgeColor, size: 28)
                }
                #endif
                Text(title).foregroundStyle(.primary)
                    .fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 8)
                Image(systemName: isExpanded ? "chevron.down" : "chevron.right")
                    .font(.caption.weight(.semibold)).foregroundStyle(.tertiary)
                    .accessibilityHidden(true)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .contentShape(Rectangle())
        }
        #if os(iOS)
        .buttonStyle(.automatic)
        .tint(.primary)
        #else
        .buttonStyle(MacRowButtonStyle(cornerRadius: 8))
        #endif
        .accessibilityValue(isExpanded ? L10n.tr("已展开") : L10n.tr("已折叠"))
    }
}

struct ConfigurationSummaryRow: View {
    let title: String
    let value: String

    var body: some View {
        ViewThatFits(in: .horizontal) {
            HStack(alignment: .firstTextBaseline, spacing: 16) {
                Text(title).fixedSize()
                Spacer(minLength: 0)
                Text(value).foregroundStyle(.secondary).fixedSize()
            }
            VStack(alignment: .leading, spacing: 6) {
                Text(title)
                Text(value).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .combine)
    }
}

struct ConfigurationToggleRow: View {
    let title: String
    @Binding var isOn: Bool

    var body: some View {
        Toggle(isOn: $isOn) {
            Text(title).fixedSize(horizontal: false, vertical: true)
        }
    }
}

private enum ImageFormatPresentation {
    static let orderedFormats: [ImageOutputFormat] = [.original, .webp, .avif, .jpeg, .png]
}

/// Explanations belong below the native group, while editable values stay in
/// its rows. In particular, help must not displace or enlarge the last toggle.
struct ImageProcessingOptionsSection: View {
    @Binding var isExpanded: Bool
    @Binding var resize: Bool
    @Binding var maximumDimension: Int
    @Binding var compress: Bool
    @Binding var quality: Double
    @Binding var convert: Bool
    @Binding var stripLocation: Bool
    @Binding var outputFormat: ImageOutputFormat

    init(isExpanded: Binding<Bool>, resize: Binding<Bool>, maximumDimension: Binding<Int>,
         compress: Binding<Bool>, quality: Binding<Double>, convert: Binding<Bool>,
         stripLocation: Binding<Bool>, outputFormat: Binding<ImageOutputFormat> = .constant(.original)) {
        _isExpanded = isExpanded
        _resize = resize
        _maximumDimension = maximumDimension
        _compress = compress
        _quality = quality
        _convert = convert
        _stripLocation = stripLocation
        _outputFormat = outputFormat
    }

    private var hasActiveImageOptions: Bool {
        resize || compress || convert || stripLocation || outputFormat != .original
    }

    var body: some View {
        #if os(iOS)
        VStack(alignment: .leading, spacing: IOSFormStyle.surfaceToNoteSpacing) {
            IOSFormCard(radius: isExpanded ? IOSFormStyle.cardRadius : IOSFormStyle.fieldRadius) {
                IOSFormDisclosureRow(
                    title: L10n.tr("图片处理"),
                    isExpanded: $isExpanded,
                    symbol: "wand.and.stars",
                    statusText: hasActiveImageOptions ? L10n.tr("已开启") : nil,
                    statusTint: .purple,
                    accessibilityID: "destination.imageProcessing"
                )
                if isExpanded {
                    IOSFormDivider()
                    ImageProcessingOptionsEditor(resize: $resize, maximumDimension: $maximumDimension,
                                                 compress: $compress, quality: $quality, convert: $convert,
                                                 stripLocation: $stripLocation, outputFormat: $outputFormat)
                }
            }
            if isExpanded {
                Text(L10n.tr("转换格式、缩放或压缩仅影响上传副本，保留颜色与方向。"))
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.horizontal, 6)
                    .accessibilityIdentifier("destination.image.help")
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        #else
        Section {
            ConfigurationDisclosureRow(
                title: L10n.tr("图片处理"),
                isExpanded: $isExpanded,
                badgeSymbol: "wand.and.stars",
                badgeColor: .purple
            )
                .accessibilityIdentifier("destination.imageProcessing")
            if isExpanded {
                ImageProcessingOptionsEditor(resize: $resize, maximumDimension: $maximumDimension,
                                             compress: $compress, quality: $quality, convert: $convert,
                                             stripLocation: $stripLocation, outputFormat: $outputFormat)
            }
        } footer: {
            if isExpanded {
                Text(L10n.tr("转换格式、缩放或压缩仅影响上传副本，保留颜色与方向。"))
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityIdentifier("destination.image.help")
            }
        }
        #endif
    }
}

#if os(macOS)
struct MacImageProcessingOptionsEditor: View {
    @Binding var resize: Bool
    @Binding var maximumDimension: Int
    @Binding var compress: Bool
    @Binding var quality: Double
    @Binding var convert: Bool
    @Binding var stripLocation: Bool
    @Binding var outputFormat: ImageOutputFormat

    init(resize: Binding<Bool>, maximumDimension: Binding<Int>,
         compress: Binding<Bool>, quality: Binding<Double>, convert: Binding<Bool>,
         stripLocation: Binding<Bool>, outputFormat: Binding<ImageOutputFormat> = .constant(.original)) {
        _resize = resize
        _maximumDimension = maximumDimension
        _compress = compress
        _quality = quality
        _convert = convert
        _stripLocation = stripLocation
        _outputFormat = outputFormat
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 12) {
                Text(L10n.tr("图片格式"))
                Spacer(minLength: 8)
                Picker(L10n.tr("图片格式"), selection: $outputFormat) {
                    ForEach(ImageFormatPresentation.orderedFormats, id: \.self) { format in
                        Text(format.label).tag(format)
                    }
                }
                .labelsHidden()
                .frame(width: 160, alignment: .trailing)
                .accessibilityIdentifier("destination.image.outputFormat")
            }
            .frame(minHeight: 28)
            Divider()
            macToggleRow(L10n.tr("限制图片尺寸"), isOn: $resize, identifier: "destination.image.resize")
            if resize {
                HStack(spacing: 12) {
                    Text(L10n.tr("最长边"))
                        .font(.callout)
                        .foregroundStyle(.secondary)
                    Spacer()
                    Stepper(L10n.tr("\(maximumDimension) 像素"), value: $maximumDimension, in: 256...8192, step: 256)
                        .monospacedDigit()
                        .accessibilityIdentifier("destination.image.maximumDimension")
                }
                .padding(.leading, 12)
                .padding(.vertical, 2)
            }
            if outputFormat != .png {
                Divider()
                macToggleRow(outputFormat == .original ? L10n.tr("调整 JPEG 质量") : L10n.tr("调整压缩质量"),
                             isOn: $compress, identifier: "destination.image.compress")
                if compress {
                    HStack(spacing: 12) {
                        Text(L10n.tr("质量"))
                            .font(.callout)
                            .foregroundStyle(.secondary)
                        Slider(value: $quality, in: 0.1...1)
                            .frame(maxWidth: 200)
                            .accessibilityLabel(L10n.tr("压缩质量"))
                            .accessibilityIdentifier("destination.image.quality")
                        Text("\(Int(quality * 100))%")
                            .font(.callout.monospacedDigit())
                            .foregroundStyle(.secondary)
                            .frame(width: 38, alignment: .trailing)
                    }
                    .padding(.leading, 12)
                    .padding(.vertical, 2)
                }
            }
            if outputFormat == .original {
                Divider()
                macToggleRow(L10n.tr("将 HEIC 转为 JPEG"), isOn: $convert, identifier: "destination.image.convert")
            }
            Divider()
            HStack(spacing: 8) {
                Text(L10n.tr("移除位置与描述信息"))
                ConfigurationHelp(
                    L10n.tr("移除照片中的位置和描述信息，保留颜色与方向。所有处理只影响上传副本。"),
                    title: L10n.tr("移除位置与描述信息")
                )
                Spacer(minLength: 8)
                Toggle(L10n.tr("移除位置与描述信息"), isOn: $stripLocation)
                    .toggleStyle(.switch)
                    .controlSize(.small)
                    .labelsHidden()
                    .accessibilityIdentifier("destination.image.stripLocation")
            }
            .frame(minHeight: 28)
        }
    }

    private func macToggleRow(_ title: String, isOn: Binding<Bool>, identifier: String) -> some View {
        HStack(spacing: 12) {
            Text(title)
            Spacer(minLength: 8)
            Toggle(title, isOn: isOn)
                .toggleStyle(.switch)
                .controlSize(.small)
                .labelsHidden()
                .accessibilityIdentifier(identifier)
        }
        .frame(minHeight: 28)
    }
}
#endif

/// Draft-only image controls also hosted by the isolated visual review app.
struct ImageProcessingOptionsEditor: View {
    @Binding var resize: Bool
    @Binding var maximumDimension: Int
    @Binding var compress: Bool
    @Binding var quality: Double
    @Binding var convert: Bool
    @Binding var stripLocation: Bool
    @Binding var outputFormat: ImageOutputFormat

    init(resize: Binding<Bool>, maximumDimension: Binding<Int>,
         compress: Binding<Bool>, quality: Binding<Double>, convert: Binding<Bool>,
         stripLocation: Binding<Bool>, outputFormat: Binding<ImageOutputFormat> = .constant(.original)) {
        _resize = resize
        _maximumDimension = maximumDimension
        _compress = compress
        _quality = quality
        _convert = convert
        _stripLocation = stripLocation
        _outputFormat = outputFormat
    }

    var body: some View {
        #if os(iOS)
        IOSFormMenuPickerRow(
            title: L10n.tr("图片格式"),
            value: outputFormat.label,
            accessibilityID: "destination.image.outputFormat"
        ) {
            Picker(L10n.tr("图片格式"), selection: $outputFormat) {
                ForEach(ImageFormatPresentation.orderedFormats, id: \.self) { format in
                    Text(format.label).tag(format)
                }
            }
        }
        IOSFormDivider()
        IOSFormToggleRow(
            title: L10n.tr("限制图片尺寸"),
            isOn: $resize,
            accessibilityID: "destination.image.resize"
        )
        if resize {
            IOSFormDivider()
            Stepper(L10n.tr("最长边 \(maximumDimension) 像素"), value: $maximumDimension, in: 256...8192, step: 256)
                .monospacedDigit()
                .padding(.horizontal, IOSFormStyle.rowHorizontalPadding)
                .padding(.vertical, 10)
                .accessibilityIdentifier("destination.image.maximumDimension")
        }
        if outputFormat != .png {
            IOSFormDivider()
            IOSFormToggleRow(
                title: outputFormat == .original ? L10n.tr("调整 JPEG 质量") : L10n.tr("调整压缩质量"),
                isOn: $compress,
                accessibilityID: "destination.image.compress"
            )
            if compress {
                IOSFormDivider()
                VStack(alignment: .leading, spacing: 8) {
                    HStack {
                        Text(L10n.tr("质量"))
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                        Spacer(minLength: 8)
                        Text("\(Int(quality * 100))%")
                            .font(.subheadline.monospacedDigit())
                            .foregroundStyle(.secondary)
                    }
                    Slider(value: $quality, in: 0.1...1)
                        .accessibilityLabel(L10n.tr("压缩质量"))
                        .accessibilityIdentifier("destination.image.quality")
                }
                .padding(.horizontal, IOSFormStyle.rowHorizontalPadding)
                .padding(.vertical, 10)
            }
        }
        if outputFormat == .original {
            IOSFormDivider()
            IOSFormToggleRow(
                title: L10n.tr("将 HEIC 转为 JPEG"),
                isOn: $convert,
                accessibilityID: "destination.image.convert"
            )
        }
        IOSFormDivider()
        IOSFormToggleRow(
            title: L10n.tr("移除位置与描述信息"),
            isOn: $stripLocation,
            accessibilityID: "destination.image.stripLocation"
        )
        #else
        Picker(L10n.tr("图片格式"), selection: $outputFormat) {
            ForEach(ImageFormatPresentation.orderedFormats, id: \.self) { format in
                Text(format.label).tag(format)
            }
        }
        .accessibilityIdentifier("destination.image.outputFormat")
        ConfigurationToggleRow(title: L10n.tr("限制图片尺寸"), isOn: $resize)
            .accessibilityIdentifier("destination.image.resize")
        if resize {
            Stepper(L10n.tr("最长边 \(maximumDimension) 像素"), value: $maximumDimension, in: 256...8192, step: 256)
                .accessibilityIdentifier("destination.image.maximumDimension")
        }
        if outputFormat != .png {
            ConfigurationToggleRow(title: outputFormat == .original ? L10n.tr("调整 JPEG 质量") : L10n.tr("调整压缩质量"), isOn: $compress)
                .accessibilityIdentifier("destination.image.compress")
            if compress {
                VStack(alignment: .leading, spacing: 8) {
                    HStack {
                        Text(L10n.tr("质量"))
                        Spacer(minLength: 8)
                        Text("\(Int(quality * 100))%").monospacedDigit().foregroundStyle(.secondary)
                    }
                    Slider(value: $quality, in: 0.1...1)
                        .accessibilityLabel(L10n.tr("压缩质量"))
                        .accessibilityIdentifier("destination.image.quality")
                }
            }
        }
        if outputFormat == .original {
            ConfigurationToggleRow(title: L10n.tr("将 HEIC 转为 JPEG"), isOn: $convert)
                .accessibilityIdentifier("destination.image.convert")
        }
        ConfigurationToggleRow(title: L10n.tr("移除位置与描述信息"), isOn: $stripLocation)
            .accessibilityIdentifier("destination.image.stripLocation")
        #endif
    }
}

struct ConfigurationFieldRow<Content: View>: View {
    let title: String
    let help: String?
    let accessory: AnyView?
    let longValue: Bool
    let showsControlLabel: Bool
    let content: Content
    init(_ title: String, help: String? = nil, accessory: AnyView? = nil, longValue: Bool = false, showsControlLabel: Bool = false,
         @ViewBuilder content: () -> Content) {
        self.title = title; self.help = help; self.accessory = accessory
        self.longValue = longValue; self.showsControlLabel = showsControlLabel; self.content = content()
    }
    var body: some View {
        #if os(macOS)
        HStack(alignment: .center, spacing: 12) {
            Text(title).lineLimit(3).multilineTextAlignment(.trailing)
                .fixedSize(horizontal: false, vertical: true)
                .frame(width: 116, alignment: .trailing)
                .help(title)
            HStack(spacing: 6) {
                Group {
                    if showsControlLabel { content }
                    else { content.labelsHidden() }
                }.frame(maxWidth: .infinity, alignment: .leading)
                Group {
                    if let accessory { accessory }
                    else if let help, !help.isEmpty { ConfigurationHelp(help, title: title) }
                    else { Color.clear.frame(height: 1).accessibilityHidden(true) }
                }.frame(width: 24)
            }
        }
        #else
        VStack(alignment: .leading, spacing: 5) {
            HStack(spacing: 8) {
                fieldTitle
                Spacer(minLength: 0)
                if let accessory { accessory }
                else if let help, !help.isEmpty { ConfigurationHelp(help, title: title) }
            }
            control.frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(.vertical, 1)
        #endif
    }
    #if os(iOS)
    @ViewBuilder private var control: some View {
        if showsControlLabel { content }
        else { content.labelsHidden() }
    }
    private var fieldTitle: some View {
        Text(title)
            .font(.footnote.weight(.medium))
            .foregroundStyle(.secondary)
            .fixedSize(horizontal: false, vertical: true)
    }
    #endif
}

struct ConfigurationHelp: View {
    let message: String
    let title: String
    @State private var presented = false
    init(_ message: String, title: String = L10n.tr("说明")) { self.message = message; self.title = title }
    var body: some View {
        Button { presented = true } label: {
            Image(systemName: "questionmark.circle")
                #if os(iOS)
                .font(.system(size: 20))
                .foregroundStyle(Color.secondary)
                .frame(width: 44, height: 44).contentShape(Rectangle())
                #else
                .foregroundStyle(.secondary)
                #endif
        }
            #if os(macOS)
            .buttonStyle(MacIconButtonStyle(shape: .circle, minSize: 22))
            #else
            .buttonStyle(.borderless)
            #endif
            .accessibilityLabel(L10n.tr("\(title)帮助"))
            #if os(macOS)
            .help(message)
            #endif
            .popover(isPresented: $presented) {
                Text(message).font(.callout).padding(16).frame(idealWidth: 280, maxWidth: 320)
                    .presentationCompactAdaptation(.popover)
            }
    }
}
