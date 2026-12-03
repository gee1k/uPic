import Foundation
import Testing
import UPicDomain
@testable import UPicUI

@Suite struct CompressionSavingsFormatterTests {
    @Test func formatsMeaningfulByteReductions() throws {
        let formatted = try #require(CompressionSavingsFormatter.format(originalByteCount: 2_400_000, uploadedByteCount: 186_000))
        #expect(formatted.contains("→"))
        #expect(formatted.contains("(-92%)"))
    }

    @Test func returnsNilWhenSizesAreMissingEqualLargerOrNegligible() {
        #expect(CompressionSavingsFormatter.format(originalByteCount: nil, uploadedByteCount: 100) == nil)
        #expect(CompressionSavingsFormatter.format(originalByteCount: 100, uploadedByteCount: nil) == nil)
        #expect(CompressionSavingsFormatter.format(originalByteCount: 0, uploadedByteCount: 0) == nil)
        #expect(CompressionSavingsFormatter.format(originalByteCount: 1000, uploadedByteCount: 1000) == nil)
        #expect(CompressionSavingsFormatter.format(originalByteCount: 1000, uploadedByteCount: 1200) == nil)
        #expect(CompressionSavingsFormatter.format(originalByteCount: 10_000, uploadedByteCount: 9_990) == nil)
    }

    @Test func aggregatesSucceededJobsAndIgnoresFailedOrUncompressed() throws {
        let dest = Destination(name: "Test", pluginID: "test.plugin")
        var job1 = UploadJob(destination: dest, pluginVersion: "1.0.0", filename: "a.png",
                             stagedFileName: "a.webp", objectKey: "a.webp", state: .succeeded)
        job1.originalByteCount = 1_000_000
        job1.uploadedByteCount = 200_000

        var job2 = UploadJob(destination: dest, pluginVersion: "1.0.0", filename: "b.png",
                             stagedFileName: "b.webp", objectKey: "b.webp", state: .succeeded)
        job2.originalByteCount = 1_000_000
        job2.uploadedByteCount = 300_000

        var failed = UploadJob(destination: dest, pluginVersion: "1.0.0", filename: "c.png",
                               stagedFileName: "c.webp", objectKey: "c.webp", state: .failed)
        failed.originalByteCount = 5_000_000
        failed.uploadedByteCount = 100_000

        let summary = try #require(CompressionSavingsFormatter.formatAggregate(for: [job1, job2, failed]))
        #expect(summary.contains("(-75%)"))

        var unchanged = UploadJob(destination: dest, pluginVersion: "1.0.0", filename: "d.png",
                                  stagedFileName: "d.png", objectKey: "d.png", state: .succeeded)
        unchanged.originalByteCount = 500_000
        unchanged.uploadedByteCount = 500_000
        #expect(CompressionSavingsFormatter.formatAggregate(for: [unchanged]) == nil)
    }
}
