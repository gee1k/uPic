import UPicLocalization
import Testing
import UPicDomain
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
        #expect(UploadRetryPolicy.notice(for: job, currentTarget: original, activePluginVersion: "1.0.0") == nil)
    }

    @Test func nameEditsDoNotWarnButDeletedTargetsPluginUpdatesAndRemovedFieldsDo() {
        let original = Destination(name: "Original", pluginID: "synthetic.retry", configuration: ["endpoint": "https://example.invalid"])
        let job = makeJob(original)
        var renamed = original; renamed.name = "Renamed"
        #expect(UploadRetryPolicy.notice(for: job, currentTarget: renamed, activePluginVersion: "1.0.0") == nil)
        #expect(UploadRetryPolicy.notice(for: job, currentTarget: original, activePluginVersion: "2.0.0")
            == L10n.tr("插件已更新，重试仍使用入队时的版本。"))
        #expect(UploadRetryPolicy.notice(for: job, currentTarget: nil, activePluginVersion: "1.0.0")
            == L10n.tr("原上传目标已删除，重试仍使用原配置。"))
        renamed.configuration = [:]
        #expect(UploadRetryPolicy.notice(for: job, currentTarget: renamed, activePluginVersion: "1.0.0")
            == L10n.tr("配置已修改，重试仍使用入队时的配置。"))
        var changedFileSave = original
        changedFileSave.fileSaveOptions.directoryMode = .custom
        changedFileSave.fileSaveOptions.directoryTemplate = "blog/{year}"
        #expect(UploadRetryPolicy.notice(for: job, currentTarget: changedFileSave, activePluginVersion: "1.0.0")
            == L10n.tr("配置已修改，重试仍使用入队时的配置。"))
        var completed = job; completed.state = .succeeded
        #expect(UploadRetryPolicy.notice(for: completed, currentTarget: nil, activePluginVersion: nil) == nil)
    }

    private func makeJob(_ destination: Destination) -> UploadJob {
        UploadJob(position: 0, destination: destination, pluginVersion: "1.0.0", filename: "fixture.bin",
            stagedFileName: "fixture.bin", objectKey: "fixture.bin", state: .failed)
    }
}
