import ActivityKit
import SwiftUI
import WidgetKit

struct UPicUploadLiveActivity: Widget {
    var body: some WidgetConfiguration {
        ActivityConfiguration(for: UPicUploadActivityAttributes.self) { context in
            LockScreenUploadBannerView(
                attributes: context.attributes,
                state: context.state
            )
            .activityBackgroundTint(Color(uiColor: .secondarySystemBackground).opacity(0.92))
            .activitySystemActionForegroundColor(Color(red: 0.04, green: 0.49, blue: 1.0))
        } dynamicIsland: { context in
            DynamicIsland {
                DynamicIslandExpandedRegion(.leading) {
                    HStack(spacing: 6) {
                        StatusSymbolBadge(phase: context.state.phase, size: 28)
                        VStack(alignment: .leading, spacing: 1) {
                            Text("uPic")
                                .font(.caption2.weight(.bold))
                                .foregroundStyle(.secondary)
                            Text(context.attributes.destinationName)
                                .font(.caption.weight(.semibold))
                                .lineLimit(1)
                        }
                    }
                    .padding(.leading, 4)
                }
                DynamicIslandExpandedRegion(.trailing) {
                    VStack(alignment: .trailing, spacing: 2) {
                        if context.state.phase.isTerminal {
                            Text(statusShortLabel(for: context.state))
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(phaseTintColor(for: context.state.phase))
                        } else {
                            Text("\(context.state.progressPercentage)%")
                                .font(.caption.monospacedDigit().weight(.bold))
                                .foregroundStyle(phaseTintColor(for: context.state.phase))
                        }
                        Text("\(context.state.completedCount)/\(max(1, context.state.totalCount))")
                            .font(.caption2.monospacedDigit())
                            .foregroundStyle(.secondary)
                    }
                    .padding(.trailing, 4)
                }
                DynamicIslandExpandedRegion(.bottom) {
                    VStack(alignment: .leading, spacing: 6) {
                        HStack(spacing: 6) {
                            Text(context.state.summaryText)
                                .font(.subheadline.weight(.semibold))
                                .lineLimit(1)
                            Spacer(minLength: 4)
                            if context.state.phase == .succeeded && context.state.copiedLinkAvailable {
                                Label("Link Copied", systemImage: "doc.on.doc.fill")
                                    .font(.caption2.weight(.semibold))
                                    .foregroundStyle(.green)
                            }
                        }
                        if !context.state.currentFilename.isEmpty {
                            Text(context.state.currentFilename)
                                .font(.caption)
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                                .truncationMode(.middle)
                        }
                        ProgressView(value: context.state.clampedProgress)
                            .tint(phaseTintColor(for: context.state.phase))
                    }
                    .padding(.horizontal, 4)
                    .padding(.bottom, 4)
                }
            } compactLeading: {
                Image(systemName: symbolName(for: context.state.phase))
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(phaseTintColor(for: context.state.phase))
                    .padding(.leading, 2)
            } compactTrailing: {
                if context.state.phase.isTerminal {
                    Text("\(context.state.completedCount)/\(max(1, context.state.totalCount))")
                        .font(.caption2.monospacedDigit().weight(.semibold))
                        .foregroundStyle(phaseTintColor(for: context.state.phase))
                } else {
                    Text("\(context.state.progressPercentage)%")
                        .font(.caption2.monospacedDigit().weight(.bold))
                        .foregroundStyle(phaseTintColor(for: context.state.phase))
                }
            } minimal: {
                Image(systemName: symbolName(for: context.state.phase))
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(phaseTintColor(for: context.state.phase))
            }
            .widgetURL(URL(string: "upic://open"))
            .keylineTint(phaseTintColor(for: context.state.phase))
        }
    }
}

private struct LockScreenUploadBannerView: View {
    let attributes: UPicUploadActivityAttributes
    let state: UPicUploadActivityAttributes.ContentState

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 10) {
                StatusSymbolBadge(phase: state.phase, size: 36)
                VStack(alignment: .leading, spacing: 2) {
                    Text(state.summaryText)
                        .font(.subheadline.weight(.semibold))
                        .lineLimit(1)
                    HStack(spacing: 5) {
                        Text(attributes.destinationName)
                            .lineLimit(1)
                        if !state.currentFilename.isEmpty {
                            Text("·")
                            Text(state.currentFilename)
                                .lineLimit(1)
                                .truncationMode(.middle)
                        }
                    }
                    .font(.caption)
                    .foregroundStyle(.secondary)
                }
                Spacer(minLength: 6)
                VStack(alignment: .trailing, spacing: 2) {
                    Text("\(state.completedCount)/\(max(1, state.totalCount))")
                        .font(.caption.monospacedDigit().weight(.semibold))
                    if state.phase == .succeeded && state.copiedLinkAvailable {
                        Text("Copied")
                            .font(.caption2.weight(.semibold))
                            .foregroundStyle(.green)
                    } else if !state.phase.isTerminal {
                        Text("\(state.progressPercentage)%")
                            .font(.caption2.monospacedDigit())
                            .foregroundStyle(.secondary)
                    }
                }
            }

            ProgressView(value: state.clampedProgress)
                .tint(phaseTintColor(for: state.phase))
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 14)
        .widgetURL(URL(string: "upic://open"))
    }
}

private struct StatusSymbolBadge: View {
    let phase: UPicUploadActivityAttributes.Phase
    let size: CGFloat

    var body: some View {
        let color = phaseTintColor(for: phase)
        ZStack {
            RoundedRectangle(cornerRadius: size * 0.28, style: .continuous)
                .fill(color.opacity(0.16))
            Image(systemName: symbolName(for: phase))
                .font(.system(size: size * 0.48, weight: .semibold))
                .foregroundStyle(color)
        }
        .frame(width: size, height: size)
    }
}

private func symbolName(for phase: UPicUploadActivityAttributes.Phase) -> String {
    switch phase {
    case .preparing, .uploading: "icloud.and.arrow.up.fill"
    case .succeeded: "checkmark.circle.fill"
    case .partialFailure, .failed: "exclamationmark.triangle.fill"
    case .cancelled: "xmark.circle.fill"
    }
}

private func phaseTintColor(for phase: UPicUploadActivityAttributes.Phase) -> Color {
    switch phase {
    case .preparing, .uploading: Color(red: 0.04, green: 0.49, blue: 1.0)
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
