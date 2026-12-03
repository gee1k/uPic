import Foundation
import Testing
import UPicDomain
import UPicData

struct PreferenceAndMetadataPersistenceTests {
    @Test func newPreferenceDestinationJobAndRecordFieldsSurviveStoreReopen() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("UPicMetadataPersist-\(UUID())")
        defer { try? FileManager.default.removeItem(at: root) }

        let store = try LibraryStore(directory: root)
        let generation = try await store.accountGeneration()
        let preset = OutputTemplatePreset(name: "BBCode", template: "[img]{url}[/img]")
        try await store.updatePreferences(changes: [
            .encodeURLPath(true),
            .customOutputTemplates([preset])
        ], expectedGeneration: generation)

        let destination = Destination(
            name: "OSS CDN",
            pluginID: "app.upic.oss",
            configuration: ["endpoint": "https://bucket.oss.example.com"],
            imageOptions: ImageOptions(maximumDimension: 1600, jpegQuality: 0.8, outputFormat: .avif),
            urlSuffix: "?x-oss-process=image/format,webp"
        )
        let savedDest = try await store.saveDestination(destination, intent: .create, expectedGeneration: generation)

        let job = UploadJob(
            destination: savedDest,
            pluginVersion: "0.1.8",
            filename: "photo.png",
            stagedFileName: "staged.avif",
            objectKey: "2026/12/03/photo.avif",
            state: .finishing,
            originalByteCount: 2_400_000,
            uploadedByteCount: 186_000
        )
        try await store.saveJob(job, expectedGeneration: generation)

        var completedJob = job
        completedJob.state = .succeeded
        completedJob.resultURL = "https://cdn.example.com/2026/12/03/photo.avif"
        let record = UploadRecord(
            id: job.id,
            destinationID: savedDest.id,
            destinationName: savedDest.name,
            pluginID: savedDest.pluginID,
            filename: job.filename,
            mimeType: "image/avif",
            byteCount: 186_000,
            url: "https://cdn.example.com/2026/12/03/photo.avif",
            remoteID: "2026/12/03/photo.avif",
            originalByteCount: 2_400_000,
            uploadedByteCount: 186_000,
            remoteKey: "2026/12/03/photo.avif"
        )
        #expect(try await store.completeUpload(completedJob, record: record, expectedGeneration: generation))

        let reopened = try LibraryStore(directory: root)
        let snapshot = try await reopened.snapshot()
        #expect(snapshot.preferences.encodeURLPath == true)
        #expect(snapshot.preferences.customOutputTemplates == [preset])

        let restoredDest = try #require(snapshot.destinations.first { $0.id == savedDest.id })
        #expect(restoredDest.urlSuffix == "?x-oss-process=image/format,webp")
        #expect(restoredDest.imageOptions.outputFormat == .avif)

        let restoredJob = try #require(snapshot.jobs.first { $0.id == job.id })
        #expect(restoredJob.originalByteCount == 2_400_000)
        #expect(restoredJob.uploadedByteCount == 186_000)

        let restoredRecord = try #require(snapshot.records.first { $0.id == record.id })
        #expect(restoredRecord.originalByteCount == 2_400_000)
        #expect(restoredRecord.uploadedByteCount == 186_000)
        #expect(restoredRecord.remoteKey == "2026/12/03/photo.avif")
    }
}
