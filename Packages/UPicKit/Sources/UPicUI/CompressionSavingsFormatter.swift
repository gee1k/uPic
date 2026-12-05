import Foundation
import SwiftUI
import UPicDomain

/// Formats image/file compression savings as e.g. `2.4 MB → 186 KB (-92%)`,
/// compact `-92%`, or short `186 KB (-92%)`.
/// Returns nil when sizes are unavailable or no meaningful reduction occurred.
enum CompressionSavingsFormatter {
    struct Summary: Equatable, Sendable {
        let originalText: String
        let uploadedText: String
        let savedPercent: Int

        /// Full detail: `2.4 MB → 186 KB (-92%)`
        var full: String { "\(originalText) → \(uploadedText) (-\(savedPercent)%)" }

        /// Size transition without percent: `2.4 MB → 186 KB`
        var sizeTransition: String { "\(originalText) → \(uploadedText)" }

        /// Final size + savings percent: `186 KB (-92%)`
        var short: String { "\(uploadedText) (-\(savedPercent)%)" }

        /// Ultra-compact percentage badge: `-92%`
        var compactPercent: String { "-\(savedPercent)%" }
    }

    private final class LockedByteCountFormatter: @unchecked Sendable {
        private let lock = NSLock()
        private let formatter: ByteCountFormatter

        init() {
            let formatter = ByteCountFormatter()
            formatter.countStyle = .file
            self.formatter = formatter
        }

        func string(fromByteCount count: Int64) -> String {
            lock.withLock {
                formatter.string(fromByteCount: count)
            }
        }
    }

    private static let cachedByteCountFormatter = LockedByteCountFormatter()

    static func formatByteCount(_ byteCount: Int64) -> String {
        cachedByteCountFormatter.string(fromByteCount: byteCount)
    }

    static func savedPercent(originalByteCount: Int64?, uploadedByteCount: Int64?) -> Int? {
        guard let original = originalByteCount, let uploaded = uploadedByteCount,
              original > 0, uploaded > 0, uploaded < original else {
            return nil
        }
        let percent = Int(((Double(original - uploaded) / Double(original)) * 100.0).rounded())
        return percent >= 1 ? percent : nil
    }

    static func savedPercent(for job: UploadJob) -> Int? {
        savedPercent(originalByteCount: job.originalByteCount, uploadedByteCount: job.uploadedByteCount)
    }

    static func savedPercent(for record: UploadRecord) -> Int? {
        let uploaded = record.uploadedByteCount ?? (record.byteCount > 0 ? record.byteCount : nil)
        return savedPercent(originalByteCount: record.originalByteCount, uploadedByteCount: uploaded)
    }

    static func summary(originalByteCount: Int64?, uploadedByteCount: Int64?) -> Summary? {
        guard let savedPercent = savedPercent(originalByteCount: originalByteCount, uploadedByteCount: uploadedByteCount),
              let original = originalByteCount, let uploaded = uploadedByteCount else {
            return nil
        }
        let originalText = formatByteCount(original)
        let uploadedText = formatByteCount(uploaded)
        return Summary(originalText: originalText, uploadedText: uploadedText, savedPercent: savedPercent)
    }

    static func summary(for job: UploadJob) -> Summary? {
        summary(originalByteCount: job.originalByteCount, uploadedByteCount: job.uploadedByteCount)
    }

    static func summary(for record: UploadRecord) -> Summary? {
        let uploaded = record.uploadedByteCount ?? (record.byteCount > 0 ? record.byteCount : nil)
        return summary(originalByteCount: record.originalByteCount, uploadedByteCount: uploaded)
    }

    static func summaryAggregate(for jobs: [UploadJob]) -> Summary? {
        var totalOriginal: Int64 = 0
        var totalUploaded: Int64 = 0
        var hasReduction = false
        for job in jobs where job.state == .succeeded {
            guard let original = job.originalByteCount, let uploaded = job.uploadedByteCount,
                  original > 0, uploaded > 0 else { continue }
            totalOriginal += original
            totalUploaded += uploaded
            if uploaded < original { hasReduction = true }
        }
        guard hasReduction else { return nil }
        return summary(originalByteCount: totalOriginal, uploadedByteCount: totalUploaded)
    }

    static func format(originalByteCount: Int64?, uploadedByteCount: Int64?) -> String? {
        summary(originalByteCount: originalByteCount, uploadedByteCount: uploadedByteCount)?.full
    }

    static func format(for job: UploadJob) -> String? {
        summary(for: job)?.full
    }

    static func format(for record: UploadRecord) -> String? {
        summary(for: record)?.full
    }

    static func formatAggregate(for jobs: [UploadJob]) -> String? {
        summaryAggregate(for: jobs)?.full
    }

    static func formatCompact(originalByteCount: Int64?, uploadedByteCount: Int64?) -> String? {
        savedPercent(originalByteCount: originalByteCount, uploadedByteCount: uploadedByteCount).map { "-\($0)%" }
    }

    static func formatCompact(for job: UploadJob) -> String? {
        savedPercent(for: job).map { "-\($0)%" }
    }

    static func formatCompact(for record: UploadRecord) -> String? {
        savedPercent(for: record).map { "-\($0)%" }
    }

    static func formatShort(originalByteCount: Int64?, uploadedByteCount: Int64?) -> String? {
        guard let savedPercent = savedPercent(originalByteCount: originalByteCount, uploadedByteCount: uploadedByteCount),
              let uploaded = uploadedByteCount else {
            return nil
        }
        return "\(formatByteCount(uploaded)) (-\(savedPercent)%)"
    }

    static func formatShort(for job: UploadJob) -> String? {
        formatShort(originalByteCount: job.originalByteCount, uploadedByteCount: job.uploadedByteCount)
    }

    static func formatShort(for record: UploadRecord) -> String? {
        let uploaded = record.uploadedByteCount ?? (record.byteCount > 0 ? record.byteCount : nil)
        return formatShort(originalByteCount: record.originalByteCount, uploadedByteCount: uploaded)
    }
}

/// Compact capsule displaying a compression savings percentage such as `-74%`.
struct CompressionPercentBadge: View {
    enum Style {
        case tinted
        case overlay
    }

    let text: String
    var showsIcon: Bool = false
    var style: Style = .tinted

    var body: some View {
        HStack(spacing: 3) {
            if showsIcon {
                Image(systemName: "arrow.down.right.and.arrow.up.left")
                    .font(.caption2.weight(.semibold))
                    .accessibilityHidden(true)
            }
            Text(text)
                .font(.caption2.weight(.semibold).monospacedDigit())
                .lineLimit(1)
        }
        .fixedSize()
        .foregroundStyle(style == .overlay ? Color.white : Color.green)
        .padding(.horizontal, style == .overlay ? 7 : 6)
        .padding(.vertical, style == .overlay ? 3 : 2)
        .background {
            if style == .overlay {
                Capsule(style: .continuous)
                    .fill(.black.opacity(0.62))
            } else {
                Capsule(style: .continuous)
                    .fill(Color.green.opacity(0.13))
            }
        }
        .overlay {
            if style == .overlay {
                Capsule(style: .continuous)
                    .strokeBorder(.white.opacity(0.22), lineWidth: 0.5)
            }
        }
    }
}

/// Unified compression detail row pairing calm secondary size transition (`4.2 MB → 1.1 MB`)
/// with a compact green savings capsule (`-74%`). Wraps cleanly at narrow widths and large
/// Dynamic Type sizes without truncating either value.
struct CompressionSavingsInlineRow: View {
    let summary: CompressionSavingsFormatter.Summary
    var allowsWrapping: Bool = true

    var body: some View {
        Group {
            if allowsWrapping {
                ViewThatFits(in: .horizontal) {
                    singleLine(fixedHorizontal: true)
                    VStack(alignment: .leading, spacing: 4) {
                        Text(summary.sizeTransition)
                            .font(.caption.monospacedDigit())
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                        CompressionPercentBadge(text: summary.compactPercent)
                    }
                }
            } else {
                singleLine(fixedHorizontal: true)
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(summary.full)
    }

    private func singleLine(fixedHorizontal: Bool) -> some View {
        HStack(alignment: .center, spacing: 6) {
            Text(summary.sizeTransition)
                .font(.caption.monospacedDigit())
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .fixedSize(horizontal: fixedHorizontal, vertical: false)
            CompressionPercentBadge(text: summary.compactPercent)
        }
    }
}
