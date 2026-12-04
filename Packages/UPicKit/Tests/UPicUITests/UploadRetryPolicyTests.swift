import Foundation
import UPicLocalization
import Testing
import UPicDomain
import UPicEngine
@testable import UPicUI

struct UploadRetryPolicyTests {
    @Test func canonicallyEquivalentCredentialEditsStillRequireOriginalConfigurationConfirmation() {
        let original = Destination(name: "Original", pluginID: "synthetic.retry", configuration: ["secret": "e\u{301}"])
        let job = makeJob(original)
        var changed = original
        changed.configuration["secret"] = "\u{e9}"
        #expect(changed.configuration == original.configuration)
        #expect(UploadRetryPolicy.notice(for: job, currentTarget: changed, activePluginVersion: "1.0.0")
            == L10n.tr("配置已修改，重试仍使用入队时的配置。"))
        #expect(UploadRetryPolicy.notice(for: job, currentTarget: changed, activePluginVersion: "1.0.0", currentTargetReady: true)
            == L10n.tr("配置已修改，重试时可选择使用新配置或原配置。"))
        #expect(UploadRetryPolicy.notice(for: job, currentTarget: original, activePluginVersion: "1.0.0") == nil)
    }

    @Test func nameEditsDoNotWarnButDeletedTargetsPluginUpdatesAndRemovedFieldsDo() {
        let original = Destination(name: "Original", pluginID: "synthetic.retry", configuration: ["endpoint": "https://example.invalid"])
        let job = makeJob(original)
        var renamed = original; renamed.name = "Renamed"
        #expect(UploadRetryPolicy.notice(for: job, currentTarget: renamed, activePluginVersion: "1.0.0") == nil)
        #expect(UploadRetryPolicy.notice(for: job, currentTarget: original, activePluginVersion: "2.0.0")
            == L10n.tr("插件已更新，重试仍使用入队时的版本。"))
        #expect(UploadRetryPolicy.notice(for: job, currentTarget: original, activePluginVersion: "2.0.0", currentTargetReady: true)
            == L10n.tr("插件已更新，重试时可选择使用新版本或原版本。"))
        #expect(UploadRetryPolicy.notice(for: job, currentTarget: nil, activePluginVersion: "1.0.0")
            == L10n.tr("原上传目标已删除，重试仍使用原配置。"))
        #expect(UploadRetryPolicy.notice(for: job, currentTarget: nil, activePluginVersion: "1.0.0", currentTargetReady: true)
            == L10n.tr("原上传目标已删除，重试仍使用原配置。"))
        renamed.configuration = [:]
        #expect(UploadRetryPolicy.notice(for: job, currentTarget: renamed, activePluginVersion: "1.0.0")
            == L10n.tr("配置已修改，重试仍使用入队时的配置。"))
        var changedFileSave = original
        changedFileSave.fileSaveOptions.directoryMode = .custom
        changedFileSave.fileSaveOptions.directoryTemplate = "blog/{year}"
        #expect(UploadRetryPolicy.notice(for: job, currentTarget: changedFileSave, activePluginVersion: "1.0.0")
            == L10n.tr("配置已修改，重试仍使用入队时的配置。"))
        var changedSuffix = original
        changedSuffix.urlSuffix = "?x-oss-process=image/format,webp"
        #expect(UploadRetryPolicy.notice(for: job, currentTarget: changedSuffix, activePluginVersion: "1.0.0")
            == L10n.tr("配置已修改，重试仍使用入队时的配置。"))
        var completed = job; completed.state = .succeeded
        #expect(UploadRetryPolicy.notice(for: completed, currentTarget: nil, activePluginVersion: nil) == nil)
    }

    @Test func canRetryWithCurrentTargetRequiresReadyChangedDestination() {
        let original = Destination(name: "Original", pluginID: "synthetic.retry", configuration: ["endpoint": "https://a.invalid"])
        let failedJob = makeJob(original, state: .failed)
        let cancelledJob = makeJob(original, state: .cancelled)
        let uncertainJob = makeJob(original, state: .uncertain)
        let succeededJob = makeJob(original, state: .succeeded)
        var changed = original
        changed.configuration["endpoint"] = "https://b.invalid"

        #expect(UploadRetryPolicy.canRetryWithCurrentTarget(
            for: failedJob, currentTarget: changed, currentTargetState: .ready, activePluginVersion: "1.0.0"
        ))
        #expect(UploadRetryPolicy.canRetryWithCurrentTarget(
            for: cancelledJob, currentTarget: changed, currentTargetState: .ready, activePluginVersion: "1.0.0"
        ))
        #expect(UploadRetryPolicy.canRetryWithCurrentTarget(
            for: uncertainJob, currentTarget: original, currentTargetState: .ready, activePluginVersion: "2.0.0"
        ))
        #expect(!UploadRetryPolicy.canRetryWithCurrentTarget(
            for: failedJob, currentTarget: original, currentTargetState: .ready, activePluginVersion: "1.0.0"
        ))
        #expect(!UploadRetryPolicy.canRetryWithCurrentTarget(
            for: failedJob, currentTarget: nil, currentTargetState: nil, activePluginVersion: "1.0.0"
        ))
        #expect(!UploadRetryPolicy.canRetryWithCurrentTarget(
            for: succeededJob, currentTarget: changed, currentTargetState: .ready, activePluginVersion: "1.0.0"
        ))
        for nonReadyState in [ConfigurationState.missing, .invalidFileSaveRule, .pluginDisabled, .permissionNeeded, .pluginMissing] {
            #expect(!UploadRetryPolicy.canRetryWithCurrentTarget(
                for: failedJob, currentTarget: changed, currentTargetState: nonReadyState, activePluginVersion: "1.0.0"
            ))
        }
    }

    @MainActor @Test func appModelRetryUploadRejectsDeletedAndIncompleteTargetsBeforeEntitlements() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("UPicRetryModel-\(UUID())")
        defer { try? FileManager.default.removeItem(at: directory) }
        let model = try AppModel(directory: directory, checkpoints: MemoryUploadCheckpointStore())
        let generation = try await model.store.accountGeneration()
        let dest = try await model.store.saveDestination(
            Destination(name: "Target", pluginID: "synthetic.missing-plugin"),
            intent: .create,
            expectedGeneration: generation
        )
        let job = makeJob(dest, state: .failed)
        try await model.store.saveJob(job, expectedGeneration: generation)
        await model.refresh()

        // Plugin is missing -> configurationState is .pluginMissing (not .ready)
        await model.retryUpload(job.id, acknowledgePossibleDuplicate: false, useCurrentDestination: true, expectedGeneration: generation)
        #expect(model.error == ConfigurationState.pluginMissing.uploadIssue)
        #expect(model.jobs.first?.state == .failed)

        // Delete target -> clear deleted-target error message
        model.error = nil
        try await model.store.deleteDestination(id: dest.id, expectedGeneration: generation)
        await model.refresh()
        await model.retryUpload(job.id, acknowledgePossibleDuplicate: false, useCurrentDestination: true, expectedGeneration: generation)
        #expect(model.error == L10n.tr("原上传目标已删除，无法使用当前配置重试。"))
        #expect(model.jobs.first?.state == .failed)
    }

    private func makeJob(_ destination: Destination, state: UploadState = .failed) -> UploadJob {
        UploadJob(position: 0, destination: destination, pluginVersion: "1.0.0", filename: "fixture.bin",
            stagedFileName: "fixture.bin", objectKey: "fixture.bin", state: state)
    }
}
