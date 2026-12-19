import SwiftUI
import UPicLocalization
import UPicDomain

extension Destination {
    func duplicate(existingNames: Set<String>) -> Destination {
        let base = L10n.tr("\(name) 副本")
        var candidate = base
        var index = 2
        while existingNames.contains(candidate) {
            candidate = "\(base) \(index)"
            index += 1
        }
        return Destination(name: candidate, pluginID: pluginID, configuration: configuration,
                           imageOptions: imageOptions, pluginSourceURL: pluginSourceURL,
                           configuredPluginVersion: configuredPluginVersion, fileSaveOptions: fileSaveOptions,
                           urlSuffix: urlSuffix)
    }
}

struct DestinationsView: View {
    @discardableResult
    static func duplicate(_ destination: Destination, model: AppModel, expectedGeneration: UUID) async throws -> UUID? {
        guard model.snapshotGeneration == expectedGeneration,
              let source = model.destinations.first(where: { $0.id == destination.id }) else { return nil }
        let copy = source.duplicate(existingNames: Set(model.destinations.map(\.name)))
        return try await model.saveDestination(copy, intent: .create, expectedGeneration: expectedGeneration).id
    }

    let model: AppModel
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    #if os(iOS)
    @Environment(\.horizontalSizeClass) private var horizontalSizeClass
    #endif
    @State private var editing: Destination?
    @State private var deleting: DestinationDeletionIntent?
    @State private var adding = false

    var body: some View {
        #if os(macOS)
        MacDestinationsView(model: model)
        #else
        mobileContent
        #endif
    }

    #if !os(macOS)
    private var mobileContent: some View {
        Group {
            if model.destinations.isEmpty {
                ScrollView {
                    VStack(spacing: 22) {
                        Spacer(minLength: 52)
                        IOSTintedSymbolBadge(symbol: "externaldrive.badge.plus", color: UPicTheme.brandAzure, size: 72)
                        VStack(spacing: 8) {
                            Text(L10n.tr("连接存储服务"))
                                .font(.title2.weight(.bold))
                                .multilineTextAlignment(.center)
                            Text(L10n.tr("连接你自己的云存储，随时切换不同的上传目标。"))
                                .font(.subheadline)
                                .foregroundStyle(.secondary)
                                .multilineTextAlignment(.center)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                        .padding(.horizontal, 16)
                        Button { adding = true } label: {
                            HStack(spacing: 8) {
                                Image(systemName: "plus").font(.body.weight(.semibold))
                                Text(L10n.tr("添加上传目标")).font(.body.weight(.semibold))
                            }
                            .foregroundStyle(.white)
                            .frame(maxWidth: 260, minHeight: 50)
                            .background(UPicTheme.brandGradient, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
                            .shadow(color: UPicTheme.brandAzure.opacity(0.22), radius: 12, y: 5)
                        }
                        .buttonStyle(UPicTactileButtonStyle(.primaryHero, cornerRadius: 16, haptic: .mediumImpact))
                        Spacer(minLength: 40)
                    }
                    .padding(.horizontal, 28)
                    .frame(maxWidth: 520, minHeight: 420)
                    .frame(maxWidth: .infinity)
                }
                .background(UPicTheme.canvasBackground.ignoresSafeArea())
            } else {
                let useTwoColumns = horizontalSizeClass == .regular && !dynamicTypeSize.isAccessibilitySize && model.destinations.count > 1
                ScrollView {
                    VStack(spacing: 14) {
                        if useTwoColumns {
                            LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 14), count: 2), spacing: 14) {
                                ForEach(model.destinations) { destination in
                                    destinationCard(destination)
                                }
                            }
                        } else {
                            LazyVStack(spacing: 14) {
                                ForEach(model.destinations) { destination in
                                    destinationCard(destination)
                                }
                            }
                        }
                        addDestinationCard
                    }
                    .padding(.horizontal, horizontalSizeClass == .regular ? 28 : UPicTheme.pageHorizontalPadding)
                    .padding(.top, 10)
                    .padding(.bottom, 28)
                    .iosCenteredColumn(maxWidth: useTwoColumns ? 920 : UPicTheme.readableContentMaxWidth)
                }
                .background(UPicTheme.canvasBackground.ignoresSafeArea())
            }
        }
        .toolbar { Button(L10n.tr("添加上传目标"), systemImage: "plus") { adding = true }.accessibilityIdentifier("destination.add") }
        .sheet(isPresented: $adding) { DestinationEditor(model: model, existing: nil) }
        .sheet(item: $editing) { destination in DestinationEditor(model: model, existing: destination) }
        .confirmationDialog(L10n.tr("删除上传目标？"), isPresented: Binding(get: { deleting != nil }, set: { if !$0 { deleting = nil } })) {
            if let deleting {
                Button(L10n.tr("删除“\(deleting.name)”"), role: .destructive) {
                    self.deleting = nil
                    Task { await model.deleteDestination(deleting.id, expectedGeneration: deleting.generation) }
                }
            }
        } message: { Text(L10n.tr("已有历史和已上传的文件会保留。此目标的删除会同步到其他设备。")) }
        .onChange(of: model.snapshotGeneration) { _, _ in
            deleting = nil; editing = nil; adding = false
        }
    }

    private func destinationCard(_ destination: Destination) -> some View {
        let plugin = model.plugins.first { $0.manifest.id == destination.pluginID }
        let service = StorageService.identify(destination, plugin: plugin)
        let state = model.configurationState(for: destination)
        let isDefault = destination.id == model.preferences.defaultDestinationID
        let tags = capabilityTags(for: destination, plugin: plugin)

        return Button { editing = destination } label: {
            VStack(alignment: .leading, spacing: 14) {
                HStack(alignment: dynamicTypeSize.isAccessibilitySize ? .top : .center, spacing: 14) {
                    ZStack {
                        RoundedRectangle(cornerRadius: 13, style: .continuous)
                            .fill(UPicTheme.elevatedSurface)
                        StorageServiceIcon(service: service, size: 30)
                    }
                    .frame(width: 48, height: 48)

                    VStack(alignment: .leading, spacing: 4) {
                        HStack(spacing: 8) {
                            Text(destination.name)
                                .font(.headline)
                                .foregroundStyle(.primary)
                                .lineLimit(dynamicTypeSize.isAccessibilitySize ? nil : 1)
                                .fixedSize(horizontal: false, vertical: true)
                            if !dynamicTypeSize.isAccessibilitySize && isDefault {
                                IOSMetadataPill(text: L10n.tr("默认"), symbol: "checkmark.circle.fill", tint: UPicTheme.brandAzure, prominent: true)
                                    .fixedSize()
                            }
                        }
                        Text(summary(for: destination, service: service, state: state))
                            .font(.subheadline)
                            .foregroundStyle(state == .ready ? Color.secondary : Color.orange)
                            .lineLimit(dynamicTypeSize.isAccessibilitySize ? 2 : 1)
                            .fixedSize(horizontal: false, vertical: true)
                        if dynamicTypeSize.isAccessibilitySize && isDefault {
                            IOSMetadataPill(text: L10n.tr("默认"), symbol: "checkmark.circle.fill", tint: UPicTheme.brandAzure, prominent: true)
                                .fixedSize()
                        }
                    }

                    Spacer(minLength: 8)
                    Image(systemName: "chevron.right")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.tertiary)
                }

                if !tags.isEmpty {
                    CapabilityTagFlowLayout(spacing: 6, rowSpacing: 6) {
                        ForEach(tags, id: \.text) { tag in
                            IOSMetadataPill(text: tag.text, symbol: tag.symbol, tint: tag.tint, prominent: tag.prominent)
                        }
                    }
                    .allowsHitTesting(false)
                }
            }
            .padding(16)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .iosFlagshipCard()
            .contentShape(RoundedRectangle(cornerRadius: UPicTheme.cardRadius, style: .continuous))
        }
        .buttonStyle(UPicTactileButtonStyle(.surfaceBar, cornerRadius: UPicTheme.cardRadius, haptic: .none))
        .contextMenu {
            Button(L10n.tr("编辑上传目标"), systemImage: "pencil") { editing = destination }
            Button(L10n.tr("复制上传目标"), systemImage: "plus.square.on.square") {
                guard let generation = model.snapshotGeneration else { return }
                Task {
                    do { try await Self.duplicate(destination, model: model, expectedGeneration: generation) }
                    catch { model.error = error.localizedDescription }
                }
            }
            Button(L10n.tr("设为默认"), systemImage: "checkmark") {
                guard let generation = model.snapshotGeneration else { return }
                Task { await model.updatePreferences(changes: [.defaultDestinationID(destination.id)], expectedGeneration: generation) }
            }.disabled(isDefault)
            Button(L10n.tr("删除上传目标"), systemImage: "trash", role: .destructive) {
                guard let generation = model.snapshotGeneration else { return }
                deleting = DestinationDeletionIntent(destination: destination, generation: generation)
            }
        }
    }

    private var addDestinationCard: some View {
        Button { adding = true } label: {
            HStack(spacing: 12) {
                IOSTintedSymbolBadge(symbol: "plus", color: UPicTheme.brandAzure, size: 36)
                VStack(alignment: .leading, spacing: 2) {
                    Text(L10n.tr("添加上传目标"))
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(.primary)
                    Text(L10n.tr("支持 S3、OSS、COS、七牛云、GitHub、S.EE 等"))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 8)
                Image(systemName: "chevron.right")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.tertiary)
            }
            .padding(16)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(
                RoundedRectangle(cornerRadius: UPicTheme.cardRadius, style: .continuous)
                    .fill(UPicTheme.surface.opacity(0.65))
            )
            .overlay {
                RoundedRectangle(cornerRadius: UPicTheme.cardRadius, style: .continuous)
                    .strokeBorder(style: StrokeStyle(lineWidth: 1, dash: [5, 5]))
                    .foregroundStyle(Color.primary.opacity(0.14))
                    .allowsHitTesting(false)
            }
            .contentShape(RoundedRectangle(cornerRadius: UPicTheme.cardRadius, style: .continuous))
        }
        .buttonStyle(UPicTactileButtonStyle(.surfaceBar, cornerRadius: UPicTheme.cardRadius, haptic: .lightImpact))
    }

    private struct CapabilityTagFlowLayout: Layout {
        var spacing: CGFloat = 6
        var rowSpacing: CGFloat = 6

        func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
            let maxWidth = proposal.width ?? .infinity
            var rowWidth: CGFloat = 0
            var rowHeight: CGFloat = 0
            var totalWidth: CGFloat = 0
            var totalHeight: CGFloat = 0

            for subview in subviews {
                var size = subview.sizeThatFits(.unspecified)
                if maxWidth.isFinite && size.width > maxWidth {
                    size = subview.sizeThatFits(ProposedViewSize(width: maxWidth, height: nil))
                }
                if rowWidth > 0 && rowWidth + spacing + size.width > maxWidth {
                    totalWidth = max(totalWidth, rowWidth)
                    totalHeight += rowHeight + rowSpacing
                    rowWidth = size.width
                    rowHeight = size.height
                } else {
                    rowWidth = rowWidth == 0 ? size.width : rowWidth + spacing + size.width
                    rowHeight = max(rowHeight, size.height)
                }
            }
            totalWidth = max(totalWidth, rowWidth)
            totalHeight += rowHeight
            return CGSize(width: maxWidth.isFinite ? min(totalWidth, maxWidth) : totalWidth, height: totalHeight)
        }

        func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
            var x = bounds.minX
            var y = bounds.minY
            var rowHeight: CGFloat = 0

            for subview in subviews {
                var size = subview.sizeThatFits(.unspecified)
                if size.width > bounds.width {
                    size = subview.sizeThatFits(ProposedViewSize(width: bounds.width, height: nil))
                }
                if x > bounds.minX && x + size.width > bounds.maxX {
                    x = bounds.minX
                    y += rowHeight + rowSpacing
                    rowHeight = 0
                }
                subview.place(
                    at: CGPoint(x: x, y: y),
                    proposal: ProposedViewSize(width: size.width, height: size.height)
                )
                x += size.width + spacing
                rowHeight = max(rowHeight, size.height)
            }
        }
    }

    private struct CapabilityTag {
        let text: String
        let symbol: String
        var tint: Color = .secondary
        var prominent: Bool = false
    }

    private func capabilityTags(for destination: Destination, plugin: PluginPackage?) -> [CapabilityTag] {
        var tags: [CapabilityTag] = []
        let capability = plugin?.manifest.effectiveFileSaveCapability ?? .serverAssigned
        if capability == .objectKey {
            let folderLabel: String = switch destination.fileSaveOptions.directoryMode {
            case .byDate: L10n.tr("按日期")
            case .custom: L10n.tr("自定义目录")
            case .root: L10n.tr("根目录")
            }
            tags.append(CapabilityTag(text: folderLabel, symbol: "folder"))
        }
        if capability != .serverAssigned {
            let nameLabel: String = switch destination.fileSaveOptions.nameMode {
            case .random: L10n.tr("随机名称")
            case .originalWithRandom: L10n.tr("原名加随机")
            case .original: L10n.tr("保持原名")
            case .custom: L10n.tr("自定义命名")
            }
            tags.append(CapabilityTag(text: nameLabel, symbol: "tag"))
        }
        if destination.imageOptions.isActive {
            tags.append(CapabilityTag(text: L10n.tr("图片处理"), symbol: "wand.and.stars", tint: .purple, prominent: true))
        }
        return tags
    }

    private func summary(for destination: Destination, service: StorageService, state: ConfigurationState) -> String {
        service.destinationSubtitle(for: destination, state: state)
    }
    #endif
}
