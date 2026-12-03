import Foundation
import UPicDomain

/// Formats image/file compression savings as e.g. `2.4 MB → 186 KB (-92%)`.
/// Returns nil when sizes are unavailable or no meaningful reduction occurred.
enum CompressionSavingsFormatter {
    static func format(originalByteCount: Int64?, uploadedByteCount: Int64?) -> String? {
        guard let original = originalByteCount, let uploaded = uploadedByteCount,
              original > 0, uploaded > 0, uploaded < original else {
            return nil
        }
        let savedPercent = Int(((Double(original - uploaded) / Double(original)) * 100.0).rounded())
        guard savedPercent >= 1 else { return nil }
        let originalText = ByteCountFormatter.string(fromByteCount: original, countStyle: .file)
        let uploadedText = ByteCountFormatter.string(fromByteCount: uploaded, countStyle: .file)
        return "\(originalText) → \(uploadedText) (-\(savedPercent)%)"
    }

    static func format(for job: UploadJob) -> String? {
        format(originalByteCount: job.originalByteCount, uploadedByteCount: job.uploadedByteCount)
    }

    static func format(for record: UploadRecord) -> String? {
        format(originalByteCount: record.originalByteCount, uploadedByteCount: record.uploadedByteCount)
    }

    static func formatAggregate(for jobs: [UploadJob]) -> String? {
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
        return format(originalByteCount: totalOriginal, uploadedByteCount: totalUploaded)
    }
}
