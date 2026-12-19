import ActivityKit
import SwiftUI
import WidgetKit

struct UPicUploadLiveActivity: Widget {
    // Keep the icon and progress bar inside the expanded island’s rounded corners.
    private static let expandedHorizontalInset: CGFloat = 12

    var body: some WidgetConfiguration {
        ActivityConfiguration(for: UPicUploadActivityAttributes.self) { context in
            LockScreenUploadBannerView(
                attributes: context.attributes,
                state: context.state
            )
            .activitySystemActionForegroundColor(UPicWidgetBrandPalette.brandAzure)
        } dynamicIsland: { context in
            DynamicIsland {
                DynamicIslandExpandedRegion(.leading) {
                    HStack(spacing: 8) {
                        UPicWidgetAppIconTile(
                            size: 32,
                            badgeSymbol: terminalBadgeSymbol(for: context.state.phase),
                            badgeColor: dynamicIslandTintColor(for: context.state.phase),
                            onDarkSurface: true
                        )
                        Text(verbatim: "uPic")
                            .font(.subheadline.weight(.bold))
                            .foregroundStyle(.white)
                            .lineLimit(1)
                    }
                    .padding(.leading, Self.expandedHorizontalInset)
                }
                DynamicIslandExpandedRegion(.trailing) {
                    VStack(alignment: .trailing, spacing: 2) {
                        if context.state.phase.isTerminal {
                            Text(statusShortLabel(for: context.state))
                                .font(.caption.weight(.bold))
                                .foregroundStyle(dynamicIslandTintColor(for: context.state.phase))
                                .lineLimit(1)
                                .minimumScaleFactor(0.85)
                        } else {
                            Text("\(context.state.progressPercentage)%")
                                .font(.headline.monospacedDigit().weight(.bold))
                                .foregroundStyle(dynamicIslandTintColor(for: context.state.phase))
                                .lineLimit(1)
                                .minimumScaleFactor(0.85)
                        }
                        Text("\(context.state.completedCount)/\(max(1, context.state.totalCount))")
                            .font(.caption2.monospacedDigit().weight(.medium))
                            .foregroundStyle(.secondary)
                    }
                    .padding(.trailing, Self.expandedHorizontalInset)
                }
                DynamicIslandExpandedRegion(.bottom) {
                    let destination = formattedDestinationLabel(context.attributes.destinationName)
                    let filename = context.state.currentFilename
                    VStack(alignment: .leading, spacing: 6) {
                        HStack(spacing: 6) {
                            Text(context.state.summaryText)
                                .font(.subheadline.weight(.semibold))
                                .foregroundStyle(.white)
                                .lineLimit(1)
                            Spacer(minLength: 4)
                            if context.state.phase == .succeeded && context.state.copiedLinkAvailable {
                                CopiedLinkCapsule(onDarkSurface: true)
                            }
                        }
                        if destination != nil || !filename.isEmpty {
                            HStack(spacing: 5) {
                                if let destination {
                                    Text(destination)
                                    if !filename.isEmpty {
                                        Text("·")
                                    }
                                }
                                if !filename.isEmpty {
                                    Text(filename)
                                        .truncationMode(.middle)
                                }
                            }
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                        }
                        UPicUploadProgressBar(
                            progress: context.state.clampedProgress,
                            phase: context.state.phase,
                            onDarkSurface: true
                        )
                    }
                    .padding(.horizontal, Self.expandedHorizontalInset)
                    .padding(.bottom, 8)
                }
            } compactLeading: {
                UPicWidgetAppIconTile(size: 21, onDarkSurface: true)
                    .padding(.leading, 1)
            } compactTrailing: {
                if context.state.phase.isTerminal {
                    HStack(spacing: 3) {
                        if let symbol = terminalBadgeSymbol(for: context.state.phase) {
                            Image(systemName: symbol)
                                .font(.system(size: 11, weight: .bold))
                        }
                        Text("\(context.state.completedCount)/\(max(1, context.state.totalCount))")
                            .font(.caption2.monospacedDigit().weight(.semibold))
                    }
                    .foregroundStyle(dynamicIslandTintColor(for: context.state.phase))
                    .lineLimit(1)
                    .minimumScaleFactor(0.85)
                    .padding(.trailing, 2)
                } else {
                    Text("\(context.state.progressPercentage)%")
                        .font(.caption2.monospacedDigit().weight(.bold))
                        .foregroundStyle(dynamicIslandTintColor(for: context.state.phase))
                        .lineLimit(1)
                        .minimumScaleFactor(0.85)
                        .padding(.trailing, 2)
                }
            } minimal: {
                MinimalUploadGlyph(
                    progress: context.state.clampedProgress,
                    phase: context.state.phase
                )
            }
            .widgetURL(URL(string: "upic://open"))
            .keylineTint(dynamicIslandTintColor(for: context.state.phase))
        }
    }
}

private struct LockScreenUploadBannerView: View {
    @Environment(\.colorScheme) private var colorScheme
    let attributes: UPicUploadActivityAttributes
    let state: UPicUploadActivityAttributes.ContentState

    private var adaptiveBrandAccent: Color {
        colorScheme == .dark ? UPicWidgetBrandPalette.islandSky : UPicWidgetBrandPalette.brandAzure
    }

    private var adaptivePhaseTint: Color {
        switch state.phase {
        case .preparing, .uploading: adaptiveBrandAccent
        case .succeeded: .green
        case .partialFailure, .failed: .orange
        case .cancelled: .secondary
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 11) {
            HStack(alignment: .center, spacing: 12) {
                UPicWidgetAppIconTile(
                    size: 42,
                    badgeSymbol: terminalBadgeSymbol(for: state.phase),
                    badgeColor: adaptivePhaseTint,
                    onDarkSurface: colorScheme == .dark
                )

                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 5) {
                        Text(verbatim: "uPic")
                            .font(.caption.weight(.bold))
                            .foregroundStyle(adaptiveBrandAccent)
                            .fixedSize()
                        if let destination = formattedDestinationLabel(attributes.destinationName) {
                            Text("·")
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(.secondary)
                            Text(destination)
                                .font(.caption.weight(.medium))
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                        }
                    }

                    Text(state.summaryText)
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(.primary)
                        .lineLimit(1)

                    if !state.currentFilename.isEmpty {
                        Text(state.currentFilename)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                            .truncationMode(.middle)
                    }
                }
                .layoutPriority(1)

                Spacer(minLength: 6)

                VStack(alignment: .trailing, spacing: 4) {
                    if state.phase == .succeeded && state.copiedLinkAvailable {
                        CopiedLinkCapsule(onDarkSurface: colorScheme == .dark)
                    } else if state.phase.isTerminal {
                        PhaseStatusCapsule(
                            label: statusShortLabel(for: state),
                            tint: adaptivePhaseTint,
                            onDarkSurface: colorScheme == .dark
                        )
                    } else {
                        Text("\(state.progressPercentage)%")
                            .font(.subheadline.monospacedDigit().weight(.bold))
                            .foregroundStyle(adaptivePhaseTint)
                    }

                    Text("\(state.completedCount)/\(max(1, state.totalCount))")
                        .font(.caption2.monospacedDigit().weight(.medium))
                        .foregroundStyle(.secondary)
                }
            }

            UPicUploadProgressBar(
                progress: state.clampedProgress,
                phase: state.phase,
                onDarkSurface: colorScheme == .dark
            )
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 14)
        .widgetURL(URL(string: "upic://open"))
    }
}

private struct MinimalUploadGlyph: View {
    let progress: Double
    let phase: UPicUploadActivityAttributes.Phase

    var body: some View {
        let tint = dynamicIslandTintColor(for: phase)
        ZStack {
            Circle()
                .stroke(tint.opacity(0.28), lineWidth: 2)
            Circle()
                .trim(from: 0, to: max(0.08, progress))
                .stroke(tint, style: StrokeStyle(lineWidth: 2, lineCap: .round))
                .rotationEffect(.degrees(-90))
            if phase == .succeeded {
                Image(systemName: "checkmark")
                    .font(.system(size: 9.5, weight: .bold))
                    .foregroundStyle(tint)
            } else if phase == .failed || phase == .partialFailure {
                Image(systemName: "exclamationmark")
                    .font(.system(size: 9.5, weight: .bold))
                    .foregroundStyle(tint)
            } else {
                UPicCloudGlyphShape()
                    .fill(tint)
                    .frame(width: 12, height: 9)
            }
        }
        .frame(width: 22, height: 22)
    }
}

private struct UPicUploadProgressBar: View {
    let progress: Double
    let phase: UPicUploadActivityAttributes.Phase
    let onDarkSurface: Bool

    var body: some View {
        GeometryReader { proxy in
            let clamped = min(max(progress, 0), 1)
            let fillWidth = max(proxy.size.height, proxy.size.width * clamped)
            ZStack(alignment: .leading) {
                Capsule(style: .continuous)
                    .fill(onDarkSurface ? Color.white.opacity(0.20) : Color.primary.opacity(0.14))
                Capsule(style: .continuous)
                    .fill(progressFillStyle)
                    .frame(width: min(proxy.size.width, fillWidth))
            }
        }
        .frame(height: 5)
        .accessibilityHidden(true)
    }

    private var progressFillStyle: AnyShapeStyle {
        switch phase {
        case .preparing, .uploading:
            AnyShapeStyle(onDarkSurface ? UPicWidgetBrandPalette.islandGradient : UPicWidgetBrandPalette.brandGradient)
        case .succeeded:
            AnyShapeStyle(Color.green)
        case .partialFailure, .failed:
            AnyShapeStyle(Color.orange)
        case .cancelled:
            AnyShapeStyle(Color.secondary)
        }
    }
}

private struct CopiedLinkCapsule: View {
    let onDarkSurface: Bool

    var body: some View {
        HStack(spacing: 3) {
            Image(systemName: "doc.on.doc.fill")
                .font(.system(size: 9, weight: .bold))
            Text("Link Copied")
                .font(.caption2.weight(.semibold))
                .lineLimit(1)
        }
        .foregroundStyle(Color.green)
        .padding(.horizontal, 7)
        .padding(.vertical, 3)
        .background(
            Capsule(style: .continuous)
                .fill(Color.green.opacity(onDarkSurface ? 0.22 : 0.14))
        )
        .fixedSize()
    }
}

private struct PhaseStatusCapsule: View {
    let label: LocalizedStringKey
    let tint: Color
    let onDarkSurface: Bool

    var body: some View {
        Text(label)
            .font(.caption2.weight(.semibold))
            .foregroundStyle(tint)
            .padding(.horizontal, 7)
            .padding(.vertical, 3)
            .background(
                Capsule(style: .continuous)
                    .fill(tint.opacity(onDarkSurface ? 0.22 : 0.14))
            )
            .fixedSize()
    }
}

private func formattedDestinationLabel(_ name: String) -> String? {
    let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !trimmed.isEmpty, trimmed.caseInsensitiveCompare("uPic") != .orderedSame else {
        return nil
    }
    return trimmed
}

private func terminalBadgeSymbol(for phase: UPicUploadActivityAttributes.Phase) -> String? {
    switch phase {
    case .preparing, .uploading: nil
    case .succeeded: "checkmark.circle.fill"
    case .partialFailure, .failed: "exclamationmark.triangle.fill"
    case .cancelled: "xmark.circle.fill"
    }
}

private func dynamicIslandTintColor(for phase: UPicUploadActivityAttributes.Phase) -> Color {
    switch phase {
    case .preparing, .uploading: UPicWidgetBrandPalette.islandSky
    case .succeeded: .green
    case .partialFailure, .failed: .orange
    case .cancelled: .secondary
    }
}

private func statusShortLabel(for state: UPicUploadActivityAttributes.ContentState) -> LocalizedStringKey {
    switch state.phase {
    case .preparing, .uploading: "Uploading"
    case .succeeded: "Done"
    case .partialFailure: "Partial"
    case .failed: "Failed"
    case .cancelled: "Cancelled"
    }
}
