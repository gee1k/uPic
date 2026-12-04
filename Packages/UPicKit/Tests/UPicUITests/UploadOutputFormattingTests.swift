import Foundation
import Testing
import UPicDomain
import UPicEngine
@testable import UPicUI

struct UploadOutputFormattingTests {
    @MainActor @Test func rendersAllFormatsAndPresetsWithoutMutatingGlobalPreferences() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("UPicUploadFormat-\(UUID())")
        defer { try? FileManager.default.removeItem(at: directory) }
        let model = try AppModel(directory: directory, checkpoints: MemoryUploadCheckpointStore())
        let generation = try await model.store.accountGeneration()
        let destination = try await model.store.saveDestination(
            Destination(name: "CDN", pluginID: "app.upic.s3", urlSuffix: "?fmt=webp"),
            intent: .create,
            expectedGeneration: generation
        )
        let bbcodePreset = OutputTemplatePreset(name: "BBCode", template: "[img]{url}[/img]")
        let figurePreset = OutputTemplatePreset(name: "Figure", template: "<figure alt=\"{filename}\">{url}</figure>")
        try await model.store.updatePreferences(
            changes: [
                .outputFormat(.url),
                .outputTemplate("custom:{filename}=>{url}"),
                .encodeURLPath(true),
                .customOutputTemplates([bbcodePreset, figurePreset])
            ],
            expectedGeneration: generation
        )
        await model.refresh()

        let job = UploadJob(
            destination: destination,
            pluginVersion: "1.0.0",
            filename: "my pic.png",
            stagedFileName: "staged.png",
            objectKey: "my pic.png",
            state: .succeeded,
            resultURL: "https://cdn.example.invalid/files/my pic.png"
        )
        let expectedEncoded = "https://cdn.example.invalid/files/my%20pic.png?fmt=webp"

        #expect(UploadOutputFormatting.render(url: job.resultURL!, for: job, format: .url, model: model) == expectedEncoded)
        #expect(UploadOutputFormatting.render(url: job.resultURL!, for: job, format: .markdown, model: model)
                == "![my pic.png](<\(expectedEncoded)>)")
        #expect(UploadOutputFormatting.render(url: job.resultURL!, for: job, format: .html, model: model)
                == "<img src=\"\(expectedEncoded)\" alt=\"my pic.png\" />")
        #expect(UploadOutputFormatting.render(url: job.resultURL!, for: job, format: .custom, model: model)
                == "custom:my pic.png=>\(expectedEncoded)")
        #expect(UploadOutputFormatting.render(url: job.resultURL!, for: job, format: .custom,
                                              customTemplate: bbcodePreset.template, model: model)
                == "[img]\(expectedEncoded)[/img]")
        #expect(UploadOutputFormatting.render(url: job.resultURL!, for: job, format: .custom,
                                              customTemplate: figurePreset.template, model: model)
                == "<figure alt=\"my pic.png\">\(expectedEncoded)</figure>")

        // Global preferences must remain untouched.
        #expect(model.snapshot.preferences.outputFormat == .url)
        #expect(model.snapshot.preferences.outputTemplate == "custom:{filename}=>{url}")
    }

    @MainActor @Test func renderBatchFormatsAllSuccessfulJobsInOrderAndFallsBackToCurrentDestinationSuffix() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("UPicBatchFormat-\(UUID())")
        defer { try? FileManager.default.removeItem(at: directory) }
        let model = try AppModel(directory: directory, checkpoints: MemoryUploadCheckpointStore())
        let generation = try await model.store.accountGeneration()
        let savedTarget = try await model.store.saveDestination(
            Destination(name: "CDN", pluginID: "app.upic.s3", urlSuffix: "!thumb"),
            intent: .create,
            expectedGeneration: generation
        )
        var jobSnapshotTarget = savedTarget
        jobSnapshotTarget.urlSuffix = ""

        let preset = OutputTemplatePreset(name: "Link", template: "{filename}: {url}")
        try await model.store.updatePreferences(
            changes: [.outputFormat(.url), .customOutputTemplates([preset])],
            expectedGeneration: generation
        )
        await model.refresh()

        let job1 = UploadJob(destination: jobSnapshotTarget, pluginVersion: "1.0.0", filename: "a.png",
                             stagedFileName: "a.png", objectKey: "a.png", state: .succeeded,
                             resultURL: "https://cdn.example.invalid/a.png")
        let failed = UploadJob(destination: jobSnapshotTarget, pluginVersion: "1.0.0", filename: "bad.png",
                               stagedFileName: "bad.png", objectKey: "bad.png", state: .failed)
        let job2 = UploadJob(destination: jobSnapshotTarget, pluginVersion: "1.0.0", filename: "b.png",
                             stagedFileName: "b.png", objectKey: "b.png", state: .succeeded,
                             resultURL: "https://cdn.example.invalid/b.png")

        let markdown = UploadOutputFormatting.renderBatch([job1, failed, job2], format: .markdown, model: model)
        #expect(markdown == "![a.png](<https://cdn.example.invalid/a.png!thumb>)\n![b.png](<https://cdn.example.invalid/b.png!thumb>)")

        let presetBatch = UploadOutputFormatting.renderBatch([job1, failed, job2], format: .custom,
                                                             customTemplate: preset.template, model: model)
        #expect(presetBatch == "a.png: https://cdn.example.invalid/a.png!thumb\nb.png: https://cdn.example.invalid/b.png!thumb")
        #expect(model.snapshot.preferences.outputFormat == .url)
    }
}
