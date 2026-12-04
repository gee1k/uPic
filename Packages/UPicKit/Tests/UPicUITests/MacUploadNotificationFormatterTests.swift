#if os(macOS)
import Foundation
import Testing
import UPicDomain
import UPicLocalization
@testable import UPicUI

struct MacUploadNotificationFormatterTests {
    @Test func detectsOpaqueUUIDAndHexFilenamesWithoutFalsePositives() {
        #expect(MacUploadNotificationFormatter.isOpaqueGeneratedFilename("b5245bfe-5332-4e8a-a050-ddbcfad387d0.PNG"))
        #expect(MacUploadNotificationFormatter.isOpaqueGeneratedFilename("A1B2C3D4-E5F6-7890-ABCD-EF1234567890.pdf"))
        #expect(MacUploadNotificationFormatter.isOpaqueGeneratedFilename("b5245bfe53324e8aa050ddbcfad387d0.jpg"))

        #expect(!MacUploadNotificationFormatter.isOpaqueGeneratedFilename("hero-banner.png"))
        #expect(!MacUploadNotificationFormatter.isOpaqueGeneratedFilename("IMG_1273.PNG"))
        #expect(!MacUploadNotificationFormatter.isOpaqueGeneratedFilename("20261204.png"))
        #expect(!MacUploadNotificationFormatter.isOpaqueGeneratedFilename("Screenshot-20261204-091702.png"))
        #expect(!MacUploadNotificationFormatter.isOpaqueGeneratedFilename("invoice-b5245bfe-5332-4e8a-a050-ddbcfad387d0.pdf"))
    }

    @Test func middleTruncatesLongHumanFilenamesPreservingExtension() {
        let short = "hero-banner.png"
        #expect(MacUploadNotificationFormatter.displayFilename(short) == short)

        let long = "product-launch-hero-illustration-final-2026.png"
        let truncated = MacUploadNotificationFormatter.displayFilename(long)
        #expect(truncated.count == MacUploadNotificationFormatter.maxFilenameLength)
        #expect(truncated.contains("…"))
        #expect(truncated.hasSuffix(".png"))
    }

    @Test func formatsSingleOpaqueUUIDImageWithoutCompression() {
        let job = makeJob(
            filename: "b5245bfe-5332-4e8a-a050-ddbcfad387d0.PNG",
            destinationName: "Cloudflare R2",
            uploadedByteCount: 186_000
        )
        let record = makeRecord(for: job, mimeType: "image/png", byteCount: 186_000)
        let completion = UploadCompletion(batchID: job.batchID, jobs: [job])

        let payload = MacUploadNotificationFormatter.format(
            completion,
            recordsByID: [record.id: record],
            copiedToClipboard: true,
            outputFormat: .url
        )

        #expect(payload.title == L10n.tr("已上传并复制链接"))
        #expect(payload.subtitle == "Cloudflare R2")
        #expect(payload.body.hasPrefix(L10n.tr("\("PNG") 图片") + " · "))
        #expect(!payload.body.contains("b5245bfe"))
        #expect(!payload.body.contains("https://"))
        #expect(payload.categoryIdentifier == MacUploadNotificationCategory.singleCopyMarkdown)
        #expect(payload.succeededRecordIDs == [job.id])
    }

    @Test func formatsSingleOpaqueImageConvertedWithCompressionSavings() {
        let job = makeJob(
            filename: "b5245bfe-5332-4e8a-a050-ddbcfad387d0.PNG",
            uploadFilename: "b5245bfe-5332-4e8a-a050-ddbcfad387d0.webp",
            destinationName: "Cloudflare R2",
            originalByteCount: 1_200_000,
            uploadedByteCount: 186_000
        )
        let record = makeRecord(for: job, mimeType: "image/webp", byteCount: 186_000)
        let completion = UploadCompletion(batchID: job.batchID, jobs: [job])

        let payload = MacUploadNotificationFormatter.format(
            completion,
            recordsByID: [record.id: record],
            copiedToClipboard: true,
            outputFormat: .markdown
        )

        let expectedSavings = CompressionSavingsFormatter.format(for: job)!
        #expect(payload.title == L10n.tr("已上传并复制 Markdown"))
        #expect(payload.subtitle == "Cloudflare R2")
        #expect(payload.body == "\(L10n.tr("\("WebP") 图片"))\n\(expectedSavings)")
        #expect(payload.categoryIdentifier == MacUploadNotificationCategory.singleCopyURL)
    }

    @Test func formatsSingleOpaqueNonImageFileAndUncopiedState() {
        let job = makeJob(
            filename: "A1B2C3D4-E5F6-7890-ABCD-EF1234567890.pdf",
            destinationName: "S3",
            uploadedByteCount: 2_400_000
        )
        let record = makeRecord(for: job, mimeType: "application/pdf", byteCount: 2_400_000)
        let completion = UploadCompletion(batchID: job.batchID, jobs: [job])

        let payload = MacUploadNotificationFormatter.format(
            completion,
            recordsByID: [record.id: record],
            copiedToClipboard: false,
            outputFormat: .url
        )

        #expect(payload.title == L10n.tr("上传完成"))
        #expect(payload.subtitle == "S3")
        #expect(payload.body.hasPrefix(L10n.tr("\("PDF") 文件") + " · "))
        #expect(payload.categoryIdentifier == MacUploadNotificationCategory.singleCopyURL)
    }

    @Test func formatsOpaqueExtensionlessImageWithSingularLabel() {
        let job = makeJob(
            filename: "b5245bfe-5332-4e8a-a050-ddbcfad387d0",
            destinationName: "Cloudflare R2",
            uploadedByteCount: 64_000
        )
        let record = makeRecord(for: job, mimeType: "image/x-custom-unknown", byteCount: 64_000)
        let completion = UploadCompletion(batchID: job.batchID, jobs: [job])

        let payload = MacUploadNotificationFormatter.format(
            completion,
            recordsByID: [record.id: record],
            copiedToClipboard: true,
            outputFormat: .url
        )

        #expect(payload.body.hasPrefix(L10n.tr("图片文件") + " · "))
        #expect(!payload.body.hasPrefix("Images"))
    }

    @Test func formatsSingleHumanFilenameWithAndWithoutCompression() {
        let plainJob = makeJob(filename: "hero-banner.png", destinationName: "OSS", uploadedByteCount: 92_000)
        let plain = MacUploadNotificationFormatter.format(
            UploadCompletion(batchID: plainJob.batchID, jobs: [plainJob]),
            recordsByID: [:],
            copiedToClipboard: true,
            outputFormat: .html
        )
        #expect(plain.title == L10n.tr("已上传并复制 HTML"))
        #expect(plain.subtitle == "OSS")
        #expect(plain.body == "hero-banner.png")
        #expect(plain.categoryIdentifier == MacUploadNotificationCategory.singleCopyURL)

        let compressedJob = makeJob(
            filename: "hero-banner.png",
            destinationName: "OSS",
            originalByteCount: 2_000_000,
            uploadedByteCount: 300_000
        )
        let compressed = MacUploadNotificationFormatter.format(
            UploadCompletion(batchID: compressedJob.batchID, jobs: [compressedJob]),
            recordsByID: [:],
            copiedToClipboard: true,
            outputFormat: .url
        )
        let expectedSavings = CompressionSavingsFormatter.format(for: compressedJob)!
        #expect(compressed.body == "hero-banner.png\n\(expectedSavings)")
    }

    @Test func formatsMultiFileBatchesForNormalOpaqueCompressedAndCancelled() {
        let batchID = UUID()
        let first = makeJob(batchID: batchID, filename: "cover.png", destinationName: "R2")
        let second = makeJob(batchID: batchID, filename: "detail.png", destinationName: "R2")
        let normalBatch = MacUploadNotificationFormatter.format(
            UploadCompletion(batchID: batchID, jobs: [first, second]),
            recordsByID: [:],
            copiedToClipboard: true,
            outputFormat: .url
        )
        #expect(normalBatch.title == L10n.tr("已上传 \(2) 个文件 · 已复制"))
        #expect(normalBatch.subtitle == "R2")
        #expect(normalBatch.body == L10n.tr("\("cover.png") 等 \(2) 个文件"))
        #expect(normalBatch.categoryIdentifier == MacUploadNotificationCategory.batchCopyMarkdown)
        #expect(normalBatch.succeededRecordIDs == [first.id, second.id])

        let u1 = makeJob(batchID: batchID, filename: "b5245bfe-5332-4e8a-a050-ddbcfad387d0.png", destinationName: "R2", uploadedByteCount: 100_000)
        let u2 = makeJob(batchID: batchID, filename: "c5245bfe-5332-4e8a-a050-ddbcfad387d1.png", destinationName: "R2", uploadedByteCount: 200_000)
        let opaqueBatch = MacUploadNotificationFormatter.format(
            UploadCompletion(batchID: batchID, jobs: [u1, u2]),
            recordsByID: [:],
            copiedToClipboard: false,
            outputFormat: .url
        )
        #expect(opaqueBatch.title == L10n.tr("已上传 \(2) 个文件"))
        #expect(opaqueBatch.body.hasPrefix(L10n.tr("共 \(2) 张图片") + " · "))
        #expect(opaqueBatch.categoryIdentifier == MacUploadNotificationCategory.batchCopyURL)

        let c1 = makeJob(batchID: batchID, filename: "a.png", destinationName: "R2", originalByteCount: 1_000_000, uploadedByteCount: 200_000)
        let c2 = makeJob(batchID: batchID, filename: "b.png", destinationName: "R2", originalByteCount: 1_000_000, uploadedByteCount: 300_000)
        let cancelled = makeJob(batchID: batchID, filename: "c.png", destinationName: "R2", state: .cancelled)
        let mixed = MacUploadNotificationFormatter.format(
            UploadCompletion(batchID: batchID, jobs: [c1, c2, cancelled]),
            recordsByID: [:],
            copiedToClipboard: true,
            outputFormat: .url
        )
        let aggregateSavings = CompressionSavingsFormatter.formatAggregate(for: [c1, c2])!
        #expect(mixed.title == L10n.tr("已上传 \(2) 个文件 · 已复制"))
        #expect(mixed.body == "\(aggregateSavings)\n\(L10n.tr("其余 \(1) 个已取消"))")
    }

    @Test func formatsFailuresAndUncertainWithoutActionsOrURLs() {
        let singleFail = makeJob(
            filename: "b5245bfe-5332-4e8a-a050-ddbcfad387d0.png",
            destinationName: "R2",
            state: .failed
        )
        let singlePayload = MacUploadNotificationFormatter.format(
            UploadCompletion(batchID: singleFail.batchID, jobs: [singleFail]),
            recordsByID: [:],
            copiedToClipboard: false,
            outputFormat: .url
        )
        #expect(singlePayload.title == L10n.tr("上传失败"))
        #expect(singlePayload.subtitle == "R2")
        #expect(singlePayload.body == L10n.tr("\(L10n.tr("\("PNG") 图片")) · 点击查看详情"))
        #expect(singlePayload.categoryIdentifier == nil)
        #expect(singlePayload.succeededRecordIDs.isEmpty)

        let batchID = UUID()
        let ok = makeJob(batchID: batchID, filename: "ok.png", destinationName: "R2", state: .succeeded)
        let bad = makeJob(batchID: batchID, filename: "bad.png", destinationName: "R2", state: .failed)
        let partial = MacUploadNotificationFormatter.format(
            UploadCompletion(batchID: batchID, jobs: [ok, bad]),
            recordsByID: [:],
            copiedToClipboard: false,
            outputFormat: .url
        )
        #expect(partial.title == L10n.tr("部分文件上传失败"))
        #expect(partial.body == L10n.tr("\(1) 个已上传，\(1) 个失败"))
        #expect(partial.categoryIdentifier == nil)

        let cancelledAndFailedBatchID = UUID()
        let cancelled = makeJob(batchID: cancelledAndFailedBatchID, filename: "cancelled.png", destinationName: "R2", state: .cancelled)
        let loneFailure = makeJob(batchID: cancelledAndFailedBatchID, filename: "failed.png", destinationName: "R2", state: .failed)
        let oneFailedPayload = MacUploadNotificationFormatter.format(
            UploadCompletion(batchID: cancelledAndFailedBatchID, jobs: [cancelled, loneFailure]),
            recordsByID: [:],
            copiedToClipboard: false,
            outputFormat: .url
        )
        #expect(oneFailedPayload.body == L10n.tr("1 个文件上传失败 · 点击查看详情"))

        let multiFailBatchID = UUID()
        let fail1 = makeJob(batchID: multiFailBatchID, filename: "f1.png", destinationName: "R2", state: .failed)
        let fail2 = makeJob(batchID: multiFailBatchID, filename: "f2.png", destinationName: "R2", state: .failed)
        let twoFailedPayload = MacUploadNotificationFormatter.format(
            UploadCompletion(batchID: multiFailBatchID, jobs: [fail1, fail2]),
            recordsByID: [:],
            copiedToClipboard: false,
            outputFormat: .url
        )
        #expect(twoFailedPayload.body == L10n.tr("\(2) 个文件上传失败 · 点击查看详情"))

        let uncertain = makeJob(filename: "maybe.png", destinationName: "R2", state: .uncertain)
        let uncertainPayload = MacUploadNotificationFormatter.format(
            UploadCompletion(batchID: uncertain.batchID, jobs: [uncertain]),
            recordsByID: [:],
            copiedToClipboard: false,
            outputFormat: .url
        )
        #expect(uncertainPayload.title == L10n.tr("上传结果待确认"))
        #expect(uncertainPayload.subtitle == "R2")
        #expect(uncertainPayload.categoryIdentifier == nil)
    }

    @Test func registersExpectedNotificationCategoriesAndTimestampTag() {
        let categories = MacUploadNotificationCategory.makeCategories()
        let ids = Set(categories.map(\.identifier))
        #expect(ids == [
            MacUploadNotificationCategory.singleCopyURL,
            MacUploadNotificationCategory.singleCopyMarkdown,
            MacUploadNotificationCategory.batchCopyURL,
            MacUploadNotificationCategory.batchCopyMarkdown
        ])
        for category in categories {
            for action in category.actions {
                #expect(!action.options.contains(.foreground))
            }
        }

        let date = Date(timeIntervalSince1970: 1_796_347_022) // 2026-12-04 01:17:02 UTC
        let utc = TimeZone(secondsFromGMT: 0)!
        let shanghai = TimeZone(secondsFromGMT: 8 * 3600)!
        #expect(AppModel.captureTimestampTag(for: date, timeZone: utc) == "20261204-011702")
        #expect(AppModel.captureTimestampTag(for: date, timeZone: shanghai) == "20261204-091702")
    }

    private func makeJob(
        batchID: UUID = UUID(),
        filename: String,
        uploadFilename: String? = nil,
        destinationName: String,
        state: UploadState = .succeeded,
        originalByteCount: Int64? = nil,
        uploadedByteCount: Int64? = nil
    ) -> UploadJob {
        UploadJob(
            batchID: batchID,
            destination: Destination(name: destinationName, pluginID: "com.svend.upic.s3"),
            pluginVersion: "1.0.0",
            filename: filename,
            stagedFileName: filename,
            objectKey: filename,
            state: state,
            resultURL: state == .succeeded ? "https://cdn.example.com/\(filename)" : nil,
            uploadFilename: uploadFilename,
            originalByteCount: originalByteCount,
            uploadedByteCount: uploadedByteCount
        )
    }

    private func makeRecord(for job: UploadJob, mimeType: String, byteCount: Int64) -> UploadRecord {
        UploadRecord(
            id: job.id,
            destinationID: job.destination.id,
            destinationName: job.destination.name,
            pluginID: job.destination.pluginID,
            filename: job.filename,
            mimeType: mimeType,
            byteCount: byteCount,
            url: job.resultURL ?? "https://cdn.example.com/\(job.filename)",
            originalByteCount: job.originalByteCount,
            uploadedByteCount: job.uploadedByteCount
        )
    }
}
#endif
