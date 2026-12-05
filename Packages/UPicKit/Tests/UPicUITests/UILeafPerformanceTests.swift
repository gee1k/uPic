import Foundation
import Testing
import UPicDomain
@testable import UPicUI

@Suite
struct UILeafPerformanceTests {
    @Test func historyPreviewRequestSupportsUsesCachedImageIOTypeSetAccurately() async {
        let supported: [(filename: String, mime: String)] = [
            ("photo.png", "image/png"),
            ("photo.jpg", "image/jpeg; charset=binary"),
            ("photo.heic", "image/heic"),
            ("anim.gif", "image/gif"),
            ("fallback.PNG", "application/octet-stream"),
            ("fallback.jpeg", "")
        ]
        let unsupported: [(filename: String, mime: String)] = [
            ("vector.svg", "image/svg+xml"),
            ("doc.pdf", "application/pdf"),
            ("note.txt", "text/plain"),
            ("page.png", "text/html"),
            ("archive.zip", "application/octet-stream"),
            ("unknown.bin", "image/x-nonexistent-format")
        ]

        // Concurrent repeated checks verify thread-safety and determinism of cached UTI set.
        await withTaskGroup(of: Bool.self) { group in
            for _ in 0..<8 {
                group.addTask {
                    for _ in 0..<50 {
                        for item in supported {
                            let rec = Self.record(filename: item.filename, mime: item.mime)
                            if !HistoryPreviewRequest.supports(rec) { return false }
                        }
                        for item in unsupported {
                            let rec = Self.record(filename: item.filename, mime: item.mime)
                            if HistoryPreviewRequest.supports(rec) { return false }
                        }
                    }
                    return true
                }
            }
            for await ok in group {
                #expect(ok)
            }
        }
    }

    @Test func historyPreviewLoaderReusesSharedSessionUnlessCustomProtocolsOrTimeoutAreUsed() {
        #expect(HistoryPreviewLoader.usesSharedSession())
        let ephemeralUsesShared = HistoryPreviewLoader.usesSharedSession(configuration: { .ephemeral })
        #expect(ephemeralUsesShared)

        #expect(!HistoryPreviewLoader.usesSharedSession(limits: .init(timeout: 5)))
        let customProtocolUsesShared = HistoryPreviewLoader.usesSharedSession(configuration: {
            let config = URLSessionConfiguration.ephemeral
            config.protocolClasses = [NoOpURLProtocol.self]
            return config
        })
        #expect(!customProtocolUsesShared)
    }

    @Test func compressionSavingsFormatterProvidesZeroAllocationPercentAndMatchesByteCountFormatter() async throws {
        let dest = Destination(name: "CDN", pluginID: "app.upic.s3")

        // Record using uploadedByteCount directly.
        var recordWithUploaded = UploadRecord(
            destinationID: dest.id, destinationName: dest.name, pluginID: dest.pluginID,
            filename: "photo.webp", mimeType: "image/webp", byteCount: 500_000,
            url: "https://cdn.example.com/photo.webp"
        )
        recordWithUploaded.originalByteCount = 4_200_000
        recordWithUploaded.uploadedByteCount = 1_100_000
        #expect(CompressionSavingsFormatter.savedPercent(for: recordWithUploaded) == 74)
        #expect(CompressionSavingsFormatter.formatCompact(for: recordWithUploaded) == "-74%")
        let recordSummary = try #require(CompressionSavingsFormatter.summary(for: recordWithUploaded))
        #expect(CompressionSavingsFormatter.formatCompact(for: recordWithUploaded) == recordSummary.compactPercent)
        #expect(CompressionSavingsFormatter.formatShort(for: recordWithUploaded) == recordSummary.short)

        // Record falling back to byteCount when uploadedByteCount is nil.
        var recordFallback = UploadRecord(
            destinationID: dest.id, destinationName: dest.name, pluginID: dest.pluginID,
            filename: "shot.jpg", mimeType: "image/jpeg", byteCount: 250_000,
            url: "https://cdn.example.com/shot.jpg"
        )
        recordFallback.originalByteCount = 1_000_000
        #expect(CompressionSavingsFormatter.savedPercent(for: recordFallback) == 75)
        #expect(CompressionSavingsFormatter.formatCompact(for: recordFallback) == "-75%")
        #expect(CompressionSavingsFormatter.formatShort(for: recordFallback) == CompressionSavingsFormatter.summary(for: recordFallback)?.short)

        // Non-reduced or negligible cases return nil.
        #expect(CompressionSavingsFormatter.savedPercent(originalByteCount: nil, uploadedByteCount: 100) == nil)
        #expect(CompressionSavingsFormatter.savedPercent(originalByteCount: 100, uploadedByteCount: nil) == nil)
        #expect(CompressionSavingsFormatter.savedPercent(originalByteCount: 100, uploadedByteCount: 100) == nil)
        #expect(CompressionSavingsFormatter.savedPercent(originalByteCount: 100, uploadedByteCount: 150) == nil)
        #expect(CompressionSavingsFormatter.savedPercent(originalByteCount: 10_000, uploadedByteCount: 9_990) == nil)

        // Job helper matches summary.
        var job = UploadJob(
            destination: dest, pluginVersion: "1.0.0", filename: "img.png",
            stagedFileName: "img.webp", objectKey: "img.webp", state: .succeeded
        )
        job.originalByteCount = 2_400_000
        job.uploadedByteCount = 186_000
        #expect(CompressionSavingsFormatter.savedPercent(for: job) == 92)
        #expect(CompressionSavingsFormatter.formatCompact(for: job) == "-92%")
        #expect(CompressionSavingsFormatter.formatShort(for: job) == CompressionSavingsFormatter.summary(for: job)?.short)

        // Thread-safe cached formatter matches Foundation ByteCountFormatter.
        let samples: [Int64] = [0, 512, 1_024, 186_000, 2_400_000, 1_500_000_000]
        let expected = samples.map { ByteCountFormatter.string(fromByteCount: $0, countStyle: .file) }
        await withTaskGroup(of: Bool.self) { group in
            for _ in 0..<8 {
                group.addTask {
                    for (count, want) in zip(samples, expected) {
                        if CompressionSavingsFormatter.formatByteCount(count) != want {
                            return false
                        }
                    }
                    return true
                }
            }
            for await matched in group {
                #expect(matched)
            }
        }
    }

    @MainActor
    @Test func storageServiceBrandImageCacheDecodesAllKnownBrandsAndRejectsUnknown() {
        for brand in StorageBrandAssets.png.keys {
            #expect(StorageServiceIcon.cachedBrandImage(for: brand) != nil)
            // Repeat lookup exercises the cached fast path.
            #expect(StorageServiceIcon.cachedBrandImage(for: brand) != nil)
        }
        #expect(StorageServiceIcon.cachedBrandImage(for: "nonexistent-brand-id") == nil)
    }

    @Test func uploadCompletionTrackerPrunesRemovedJobsAndStaleRetryAttempts() throws {
        var tracker = UploadCompletionTracker()
        let generation = UUID()

        // Run 50 completed batches over time.
        var allJobs: [UploadJob] = []
        for index in 0..<50 {
            var item = Self.job(state: .uploading)
            allJobs.append(item)
            _ = tracker.observe(jobs: [item], generation: generation)
            item.state = .succeeded
            let completions = tracker.observe(jobs: [item], generation: generation)
            #expect(completions.count == 1)
            #expect(tracker.trackedAttemptCount == 1)
            #expect(tracker.deliveredAttemptCount == 1)
            allJobs[index] = item
        }

        // Observing an empty job list prunes all old job/attempt IDs.
        #expect(tracker.observe(jobs: [], generation: generation).isEmpty)
        #expect(tracker.trackedAttemptCount == 0)
        #expect(tracker.deliveredAttemptCount == 0)

        // Previously pruned terminal jobs must not replay if seen again without admission.
        #expect(tracker.observe(jobs: allJobs, generation: generation).isEmpty)
        #expect(tracker.trackedAttemptCount == 0)
        #expect(tracker.deliveredAttemptCount == 0)

        // Retrying a failed job prunes the superseded attempt ID while keeping the current attempt.
        var retried = Self.job(state: .uploading)
        let kept = Self.job(state: .queued)
        _ = tracker.observe(jobs: [retried, kept], generation: generation)
        retried.state = .failed
        #expect(tracker.observe(jobs: [retried, kept], generation: generation).count == 1)
        #expect(tracker.trackedAttemptCount == 2)
        #expect(tracker.deliveredAttemptCount == 1)

        retried.attemptID = UUID()
        retried.state = .succeeded
        tracker.admit([retried.id], generation: generation)
        let retryCompletions = tracker.observe(jobs: [retried, kept], generation: generation)
        #expect(retryCompletions.count == 1)
        #expect(tracker.trackedAttemptCount == 2)
        // Old failed attemptID was pruned; only the new succeeded attemptID remains delivered.
        #expect(tracker.deliveredAttemptCount == 1)

        // retryDelivery still works for jobs present in the snapshot.
        let completion = try #require(retryCompletions.first)
        tracker.retryDelivery(of: completion)
        #expect(tracker.deliveredAttemptCount == 0)
        let redelivered = tracker.observe(jobs: [retried, kept], generation: generation)
        #expect(redelivered.count == 1)
        #expect(tracker.deliveredAttemptCount == 1)

        // Admitted jobs not yet present in the snapshot survive empty observations.
        let upcoming = Self.job(state: .succeeded)
        tracker.admit([upcoming.id], generation: generation)
        #expect(tracker.observe(jobs: [], generation: generation).isEmpty)
        let admittedResult = tracker.observe(jobs: [upcoming], generation: generation)
        #expect(admittedResult.count == 1)
        #expect(admittedResult.first?.jobs.map(\.id) == [upcoming.id])
    }

    private static func record(filename: String, mime: String) -> UploadRecord {
        UploadRecord(
            destinationID: UUID(),
            destinationName: "Fixture",
            pluginID: "fixture",
            filename: filename,
            mimeType: mime,
            byteCount: 128,
            url: "https://cdn.example.com/\(filename)"
        )
    }

    private static func job(batch: UUID = UUID(), state: UploadState) -> UploadJob {
        UploadJob(
            batchID: batch,
            destination: Destination(name: "Fixture", pluginID: "test.notification"),
            pluginVersion: "1.0.0",
            filename: "fixture.txt",
            stagedFileName: "fixture.txt",
            objectKey: "fixture.txt",
            state: state
        )
    }
}

private final class NoOpURLProtocol: URLProtocol {
    override class func canInit(with request: URLRequest) -> Bool { false }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {}
    override func stopLoading() {}
}
