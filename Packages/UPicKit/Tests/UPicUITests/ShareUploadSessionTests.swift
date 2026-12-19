import UPicLocalization
import Foundation
import Testing
import UniformTypeIdentifiers
import UPicData
import UPicDomain
import UPicEngine
import UPicPlugins
@testable import UPicUI

@MainActor @Suite(.serialized)
struct ShareUploadSessionTests {
    @Test func multipleItemsKeepOrderAndCloseCleansFilesBeforeCompletingTheContext() async throws {
        let fixture = try SessionFixture(); defer { fixture.clean() }
        let first = try fixture.file("第一张.png"), second = try fixture.file("第二张.png")
        let context = ShareSessionContext([shareItem([provider(first)]), shareItem([provider(second)])])
        let session = ShareUploadSession(model: fixture.model, context: context)
        await session.prepare()
        #expect(session.phase == .ready)
        #expect(session.files.map(\.lastPathComponent) == ["第一张.png", "第二张.png"])
        let copies = session.files
        context.observeCompletion {
            for copy in copies { #expect(!FileManager.default.fileExists(atPath: copy.path)) }
        }
        await session.close()
        #expect(context.completions == 1)
        #expect(session.phase == .finished)
        #expect(try Data(contentsOf: first) == Data([1, 2, 3]))
        await session.close()
        #expect(context.completions == 1)
    }

    @Test func closeCancelsNeverCompletingProviderBeforeContextCompletionAndRejectsLateCallbacks() async throws {
        let fixture = try SessionFixture(); defer { fixture.clean() }
        let first = try fixture.file("prepared-\(UUID()).png")
        let late = try fixture.file("late.png")
        let delayed = SessionDelayedProvider()
        let context = ShareSessionContext([shareItem([provider(first), delayed])])
        let session = ShareUploadSession(model: fixture.model, context: context)
        let preparing = Task { await session.prepare() }
        await delayed.started.wait()
        let copiedRoot = try #require(try rootContainingPreparedFile(first.lastPathComponent))
        context.observeCompletion {
            #expect(delayed.progress.isCancelled)
            #expect(!FileManager.default.fileExists(atPath: copiedRoot.path))
        }
        await session.close()
        await preparing.value
        #expect(context.completions == 1)
        #expect(session.phase == .finished)
        await Task.detached { @Sendable [delayed, late] in delayed.deliver(late); delayed.deliver(nil) }.value
        #expect(!FileManager.default.fileExists(atPath: copiedRoot.path))
        #expect(try Data(contentsOf: late) == Data([1, 2, 3]))
    }

    @Test func mixedUnsupportedAttachmentFailsTheWholeBatchWithAnExplicitMessage() async throws {
        let fixture = try SessionFixture(); defer { fixture.clean() }
        let source = try fixture.file("supported-\(UUID()).png")
        let session = ShareUploadSession(model: fixture.model,
            context: ShareSessionContext([shareItem([provider(source), NSItemProvider()])]))
        await session.prepare()
        #expect(session.files.isEmpty)
        #expect(session.message == L10n.tr("这批文件未上传。\(L10n.tr("此分享项不是受支持的文件或图片。"))"))
        #expect(try rootContainingPreparedFile(source.lastPathComponent) == nil)
        #expect(!session.canSubmit)
        await session.close()
    }

    @Test func unsupportedOnlyAndEmptyInputCanStillBeClosed() async throws {
        let fixture = try SessionFixture(); defer { fixture.clean() }
        for items in [[shareItem([NSItemProvider()])], []] {
            let context = ShareSessionContext(items)
            let session = ShareUploadSession(model: fixture.model, context: context)
            await session.prepare()
            #expect(session.files.isEmpty && session.phase == .ready)
            let detail = items.isEmpty ? L10n.tr("没有收到可上传的文件。") : L10n.tr("此分享项不是受支持的文件或图片。")
            #expect(session.message == L10n.tr("这批文件未上传。\(detail)"))
            await session.close()
            #expect(context.completions == 1)
        }
    }

    @Test func missingUntrustedDisabledAndIncompleteTargetsPreventSubmissionAndExplainWhereToFixThem() async throws {
        let fixture = try SessionFixture(); defer { fixture.clean() }
        let destination = try await fixture.destination()
        let context = ShareSessionContext([shareItem([provider(try fixture.file("input.png"))])])
        let session = ShareUploadSession(model: fixture.model, context: context)
        await session.prepare()
        #expect(session.targetIssue == L10n.tr("请打开 uPic，在“插件”中安装此目标需要的插件，再重新分享。"))
        #expect(!session.canSubmit)
        let package = try await fixture.installPlugin(requiredSecret: true)
        await fixture.model.refresh(includePlugins: true)
        #expect(session.targetIssue == L10n.tr("请打开 uPic，在“插件”中确认此版本的权限，再重新分享。"))
        #expect(!session.canSubmit)
        try await fixture.model.catalog.setTrusted(package, trusted: true)
        await fixture.model.refresh(includePlugins: true)
        #expect(session.targetIssue == L10n.tr("配置或访问凭据尚未就绪。请打开 uPic，在“上传目标”中检查此目标，并等待 iCloud 同步完成。"))
        #expect(!session.canSubmit)
        var complete = destination
        complete.configuration["token"] = "synthetic-not-a-real-key"
        try await fixture.model.store.saveDestination(complete)
        await fixture.model.refresh()
        #expect(session.targetIssue == nil)
        // Purchase admission is tested with StoreKit's signed host. Reading a
        // complete target alone must not grant upload access in this process.
        #expect(session.canSubmit == fixture.model.entitlements.canUpload)
        try await fixture.model.catalog.setEnabled(false, for: destination.pluginID)
        await fixture.model.refresh(includePlugins: true)
        #expect(session.targetIssue == L10n.tr("此插件已停用。请打开 uPic，在“插件”中启用后再重新分享。"))
        #expect(!session.canSubmit)
        await session.close()
    }

    @Test func claimingJobIDsWithoutCoordinatorAdmissionCannotCancelLibraryJobs() async throws {
        let fixture = try SessionFixture(); defer { fixture.clean() }
        let target = try await fixture.destination()
        let generation = try await fixture.model.store.accountGeneration()
        let own = UploadJob(destination: target, pluginVersion: "1.0.0", filename: "own.bin", stagedFileName: "own.bin", objectKey: "own.bin")
        let other = UploadJob(destination: target, pluginVersion: "1.0.0", filename: "other.bin", stagedFileName: "other.bin", objectKey: "other.bin")
        try await fixture.model.store.saveJobs([own, other], expectedGeneration: generation)
        try await ShareUploadAdmission(ids: [own.id], generation: generation).stop(using: fixture.model)
        let jobs = try await fixture.model.store.snapshot(expectedGeneration: generation).jobs
        #expect(jobs.first { $0.id == own.id } == own)
        #expect(jobs.first { $0.id == other.id } == other)
    }

    @Test func presentationRetainsObservedFailureInsteadOfAdoptingAnotherAttempt() {
        let failed = UploadJob(destination: Destination(name: "Original", pluginID: "test.share"), pluginVersion: "1.0.0",
            filename: "file.bin", stagedFileName: "file.bin", objectKey: "file", state: .failed)
        var retried = failed; retried.attemptID = UUID(); retried.state = .uploading
        let attempts = [failed.id: failed.executionAttemptID]
        #expect(ShareAttemptPresentation.jobs(current: [retried], retained: [failed.id: failed], admittedAttempts: attempts) == [failed])
        retried.state = .succeeded; retried.resultURL = "https://example.invalid/new-attempt"
        #expect(ShareAttemptPresentation.jobs(current: [retried], retained: [failed.id: failed], admittedAttempts: attempts) == [failed])
        #expect(ShareAttemptPresentation.jobs(current: [retried], retained: [:], admittedAttempts: attempts).isEmpty)
    }

    @Test func presentationTracksProgressAndSuccessOnlyForItsOriginalAttempt() {
        let queued = UploadJob(destination: Destination(name: "Original", pluginID: "test.share"), pluginVersion: "1.0.0",
            filename: "file.bin", stagedFileName: "file.bin", objectKey: "file")
        var success = queued; success.state = .succeeded; success.resultURL = "https://example.invalid/original"
        let attempts = [queued.id: queued.executionAttemptID]
        #expect(ShareAttemptPresentation.jobs(current: [success], retained: [queued.id: queued], admittedAttempts: attempts) == [success])
        #expect(ShareAttemptPresentation.jobs(current: [], retained: [success.id: success], admittedAttempts: attempts) == [success])
        #expect(ShareAttemptPresentation.jobs(current: [], retained: [queued.id: queued], admittedAttempts: attempts).isEmpty)
    }

    @Test func oldAdmissionAndChangedAccountSessionCanCloseWithoutCancellingNewAccountJobWithTheSameID() async throws {
        let fixture = try SessionFixture(); defer { fixture.clean() }
        try await fixture.model.store.activateCloudAccount("synthetic-share-account-A")
        let target = try await fixture.destination()
        let oldGeneration = try await fixture.model.store.accountGeneration()
        let oldJob = UploadJob(destination: target, pluginVersion: "1.0.0", filename: "old.bin", stagedFileName: "old.bin", objectKey: "old.bin")
        try await fixture.model.store.saveJob(oldJob, expectedGeneration: oldGeneration)
        let admission = ShareUploadAdmission(ids: [oldJob.id], generation: oldGeneration)
        let context = ShareSessionContext([shareItem([provider(try fixture.file("input.png"))])])
        let session = ShareUploadSession(model: fixture.model, context: context)
        await session.prepare()
        try await fixture.model.store.activateCloudAccount("synthetic-share-account-B")
        let newGeneration = try await fixture.model.store.accountGeneration()
        #expect(newGeneration != oldGeneration)
        let otherTarget = Destination(name: "New account", pluginID: "synthetic.other")
        let newJob = UploadJob(id: oldJob.id, destination: otherTarget, pluginVersion: "1.0.0", filename: "private.bin",
                               stagedFileName: "private.bin", objectKey: "private.bin")
        try await fixture.model.store.saveJob(newJob, expectedGeneration: newGeneration)
        await fixture.model.refresh()
        await session.generationChanged(to: newGeneration)
        #expect(session.phase == .accountChanged)
        #expect(session.ownJobs.isEmpty && !session.canSubmit)
        try await admission.stop(using: fixture.model)
        await session.close()
        #expect(context.completions == 1 && session.phase == .finished)
        #expect(try await fixture.model.store.snapshot(expectedGeneration: newGeneration).jobs == [newJob])
    }

    @Test func preUploadQuickRenameAndCompressionOverrideStayIsolatedFromStoredDestination() async throws {
        let fixture = try SessionFixture(); defer { fixture.clean() }
        let target = try await fixture.destination()
        let source = try fixture.file("IMG_0001.png")
        let context = ShareSessionContext([shareItem([provider(source)])])
        let session = ShareUploadSession(model: fixture.model, context: context)
        await session.prepare()
        #expect(session.phase == .ready)
        #expect(session.hasImageFiles)
        #expect(!session.isCompressionEnabled)

        // Sanitizing filenames strips path separators and preserves original extension.
        #expect(ShareUploadSession.sanitizedFilename("  hero/banner:2026 ", originalFilename: "IMG_0001.png") == "hero_banner_2026.png")
        #expect(ShareUploadSession.sanitizedFilename("custom.jpg", originalFilename: "IMG_0001.png") == "custom.jpg.png")
        #expect(ShareUploadSession.sanitizedFilename("v1.2", originalFilename: "IMG_0001.png") == "v1.2.png")
        #expect(ShareUploadSession.sanitizedFilename("v1.2.PNG", originalFilename: "IMG_0001.png") == "v1.2.PNG")
        #expect(ShareUploadSession.sanitizedFilename("..", originalFilename: "IMG_0001.png") == "IMG_0001.png")
        #expect(ShareUploadSession.sanitizedFilename("   ", originalFilename: "IMG_0001.png") == "IMG_0001.png")

        let stagedFile = try #require(session.files.first)
        session.customFilenames[stagedFile] = "release-hero"
        let renamed = try await session.applyCustomFilenames()
        #expect(renamed.map(\.lastPathComponent) == ["release-hero.png"])
        #expect(FileManager.default.fileExists(atPath: renamed[0].path))

        // Quick compression override modifies only the upload's destination copy.
        session.isCompressionEnabled = true
        let compressedTarget = session.effectiveDestination(from: target)
        #expect(compressedTarget.id == target.id && compressedTarget.revision == target.revision)
        #expect(compressedTarget.imageOptions.jpegQuality == 0.80)
        #expect(target.imageOptions.jpegQuality == nil)

        session.isCompressionEnabled = false
        var preCompressed = target
        preCompressed.imageOptions.jpegQuality = 0.75
        let uncompressedTarget = session.effectiveDestination(from: preCompressed)
        #expect(uncompressedTarget.imageOptions.jpegQuality == nil)

        session.resetCompressionOverride()
        #expect(session.compressionOverride == nil)

        await session.close()
        #expect(!FileManager.default.fileExists(atPath: renamed[0].path))
    }

    @Test func vectorShareSkipsCompressionAndFailedRenameKeepsTheOriginal() async throws {
        let fixture = try SessionFixture(); defer { fixture.clean() }
        _ = try await fixture.destination()
        let source = try fixture.file("icon.svg")
        let session = ShareUploadSession(model: fixture.model, context: ShareSessionContext([shareItem([provider(source)])]))
        await session.prepare()
        #expect(!session.hasImageFiles && !session.supportsCompressionToggle)
        let staged = try #require(session.files.first)
        let conflict = staged.deletingLastPathComponent().appendingPathComponent("taken.svg")
        try Data([1]).write(to: conflict)
        session.customFilenames[staged] = "taken"
        await #expect(throws: UPicError.self) { try await session.applyCustomFilenames() }
        #expect(session.files == [staged])
        #expect(try Data(contentsOf: conflict) == Data([1]))
        #expect(FileManager.default.fileExists(atPath: staged.path))
        await session.close()
    }

    @Test func compressionToggleHandlesOriginalLossyAndLosslessPNGDestinationsPredictably() async throws {
        let fixture = try SessionFixture(); defer { fixture.clean() }
        let base = try await fixture.destination()
        let screenshot = try fixture.file("Screenshot.png")
        let context = ShareSessionContext([shareItem([provider(screenshot)])])
        let session = ShareUploadSession(model: fixture.model, context: context)
        await session.prepare()
        #expect(session.phase == .ready)
        #expect(session.hasImageFiles)

        // 1. Default (.original) destination: toggle is visible, starts off, and enabling
        // forces lossy JPEG conversion + 0.80 quality so PNG/HEIC screenshots actually compress.
        #expect(session.supportsCompressionToggle)
        #expect(!session.isCompressionEnabled)
        session.isCompressionEnabled = true
        let compressedFromOriginal = session.effectiveDestination(from: base)
        #expect(compressedFromOriginal.imageOptions.outputFormat == .jpeg)
        #expect(compressedFromOriginal.imageOptions.jpegQuality == 0.80)

        // 2. WebP destination (lossy format even without explicit jpegQuality):
        // toggle starts ON; turning it OFF overrides to .original + nil quality + no HEIC conversion.
        session.resetCompressionOverride()
        var webpTarget = base
        webpTarget.imageOptions = ImageOptions(jpegQuality: nil, convertHEICToJPEG: true, removeLocation: true, outputFormat: .webp)
        let generation = try #require(fixture.model.snapshotGeneration)
        let savedWebp = try await fixture.model.store.saveDestination(webpTarget, intent: .update(expectedRevision: base.revision), expectedGeneration: generation)
        await fixture.model.refresh()
        fixture.model.selectedDestinationID = savedWebp.id
        #expect(session.supportsCompressionToggle)
        #expect(session.isCompressionEnabled)

        session.isCompressionEnabled = false
        let disabledWebp = session.effectiveDestination(from: savedWebp)
        #expect(disabledWebp.imageOptions.outputFormat == .original)
        #expect(disabledWebp.imageOptions.jpegQuality == nil)
        #expect(disabledWebp.imageOptions.convertHEICToJPEG == false)
        #expect(disabledWebp.imageOptions.removeLocation == true)

        // Enabling while already WebP preserves WebP and applies default 0.80 quality.
        session.isCompressionEnabled = true
        let enabledWebp = session.effectiveDestination(from: savedWebp)
        #expect(enabledWebp.imageOptions.outputFormat == .webp)
        #expect(enabledWebp.imageOptions.jpegQuality == 0.80)

        // 3. Lossless PNG destination: toggle is hidden and effectiveDestination leaves PNG untouched.
        session.resetCompressionOverride()
        var pngTarget = savedWebp
        pngTarget.imageOptions = ImageOptions(outputFormat: .png)
        let savedPNG = try await fixture.model.store.saveDestination(pngTarget, intent: .update(expectedRevision: savedWebp.revision), expectedGeneration: generation)
        await fixture.model.refresh()
        fixture.model.selectedDestinationID = savedPNG.id
        #expect(!session.supportsCompressionToggle)
        #expect(!session.isCompressionEnabled)
        session.isCompressionEnabled = true
        let unchangedPNG = session.effectiveDestination(from: savedPNG)
        #expect(unchangedPNG.imageOptions.outputFormat == .png)
        #expect(unchangedPNG.imageOptions.jpegQuality == nil)

        await session.close()
    }

    @Test func shareCopyFormattingRendersSingleFileAcrossAllFormatsAndPresetsWithoutMutatingPreferences() async throws {
        let fixture = try SessionFixture(); defer { fixture.clean() }
        let generation = try await fixture.model.store.accountGeneration()
        let destination = try await fixture.model.store.saveDestination(
            Destination(name: "Cloudflare R2", pluginID: "test.share.session", urlSuffix: "?w=1200"),
            intent: .create,
            expectedGeneration: generation
        )
        let bbcode = OutputTemplatePreset(name: "BBCode", template: "[img]{url}[/img]")
        let captioned = OutputTemplatePreset(name: "Figure", template: "<figure alt=\"{filename}\">{url}</figure>")
        try await fixture.model.store.updatePreferences(
            changes: [
                .outputFormat(.url),
                .outputTemplate("custom:{filename}=>{url}"),
                .encodeURLPath(true),
                .customOutputTemplates([bbcode, captioned])
            ],
            expectedGeneration: generation
        )
        await fixture.model.refresh()

        let job = UploadJob(
            destination: destination,
            pluginVersion: "1.0.0",
            filename: "IMG 1278.PNG",
            stagedFileName: "staged.png",
            objectKey: "IMG 1278.PNG",
            state: .succeeded,
            resultURL: "https://cdn.example.invalid/photos/IMG 1278.PNG"
        )
        let encoded = "https://cdn.example.invalid/photos/IMG%201278.PNG?w=1200"

        #expect(ShareCopyFormatting.render(job: job, model: fixture.model) == encoded)
        #expect(ShareCopyFormatting.render(job: job, format: .url, model: fixture.model) == encoded)
        #expect(ShareCopyFormatting.render(job: job, format: .markdown, model: fixture.model) == "![IMG 1278.PNG](<\(encoded)>)")
        #expect(ShareCopyFormatting.render(job: job, format: .html, model: fixture.model) == "<img src=\"\(encoded)\" alt=\"IMG 1278.PNG\" />")
        #expect(ShareCopyFormatting.render(job: job, format: .custom, model: fixture.model) == "custom:IMG 1278.PNG=>\(encoded)")
        #expect(ShareCopyFormatting.render(job: job, format: .custom, customTemplate: bbcode.template, model: fixture.model) == "[img]\(encoded)[/img]")
        #expect(ShareCopyFormatting.render(job: job, format: .custom, customTemplate: captioned.template, model: fixture.model) == "<figure alt=\"IMG 1278.PNG\">\(encoded)</figure>")

        let failedWithStaleURL = UploadJob(
            destination: destination,
            pluginVersion: "1.0.0",
            filename: "failed.png",
            stagedFileName: "failed.png",
            objectKey: "failed.png",
            state: .failed,
            resultURL: "https://cdn.example.invalid/photos/failed.png"
        )
        #expect(ShareCopyFormatting.render(job: failedWithStaleURL, format: .markdown, model: fixture.model) == nil)

        // One-shot Copy As formatting must not mutate global preferences.
        #expect(fixture.model.snapshot.preferences.outputFormat == .url)
        #expect(fixture.model.snapshot.preferences.outputTemplate == "custom:{filename}=>{url}")
    }

    @Test func shareCopyFormattingRendersMultiFileBatchInPositionOrderAndFallsBackToCurrentSuffix() async throws {
        let fixture = try SessionFixture(); defer { fixture.clean() }
        let generation = try await fixture.model.store.accountGeneration()
        let savedDestination = try await fixture.model.store.saveDestination(
            Destination(name: "CDN", pluginID: "test.share.session", urlSuffix: "!webp"),
            intent: .create,
            expectedGeneration: generation
        )
        var snapshotDestination = savedDestination
        snapshotDestination.urlSuffix = ""

        let linkPreset = OutputTemplatePreset(name: "Markdown Link", template: "[{filename}]({url})")
        try await fixture.model.store.updatePreferences(
            changes: [
                .outputFormat(.markdown),
                .outputTemplate("{filename} -> {url}"),
                .encodeURLPath(true),
                .customOutputTemplates([linkPreset])
            ],
            expectedGeneration: generation
        )
        await fixture.model.refresh()

        let third = UploadJob(
            position: 2,
            destination: snapshotDestination,
            pluginVersion: "1.0.0",
            filename: "c 3.png",
            stagedFileName: "c.png",
            objectKey: "c.png",
            state: .succeeded,
            resultURL: "https://cdn.example.invalid/c 3.png"
        )
        let failed = UploadJob(
            position: 1,
            destination: snapshotDestination,
            pluginVersion: "1.0.0",
            filename: "bad.png",
            stagedFileName: "bad.png",
            objectKey: "bad.png",
            state: .failed,
            resultURL: "https://cdn.example.invalid/bad.png"
        )
        let first = UploadJob(
            position: 0,
            destination: snapshotDestination,
            pluginVersion: "1.0.0",
            filename: "a 1.png",
            stagedFileName: "a.png",
            objectKey: "a.png",
            state: .succeeded,
            resultURL: "https://cdn.example.invalid/a 1.png"
        )

        let url1 = "https://cdn.example.invalid/a%201.png!webp"
        let url3 = "https://cdn.example.invalid/c%203.png!webp"
        let batch = [third, failed, first]

        #expect(ShareCopyFormatting.renderBatch(batch, model: fixture.model) == "![a 1.png](<\(url1)>)\n![c 3.png](<\(url3)>)")
        #expect(ShareCopyFormatting.renderBatch(batch, format: .url, model: fixture.model) == "\(url1)\n\(url3)")
        #expect(ShareCopyFormatting.renderBatch(batch, format: .markdown, model: fixture.model) == "![a 1.png](<\(url1)>)\n![c 3.png](<\(url3)>)")
        #expect(ShareCopyFormatting.renderBatch(batch, format: .html, model: fixture.model) == "<img src=\"\(url1)\" alt=\"a 1.png\" />\n<img src=\"\(url3)\" alt=\"c 3.png\" />")
        #expect(ShareCopyFormatting.renderBatch(batch, format: .custom, model: fixture.model) == "a 1.png -> \(url1)\nc 3.png -> \(url3)")
        #expect(ShareCopyFormatting.renderBatch(batch, format: .custom, customTemplate: linkPreset.template, model: fixture.model) == "[a 1.png](\(url1))\n[c 3.png](\(url3))")

        // Verify global preferences stay unchanged.
        #expect(fixture.model.snapshot.preferences.outputFormat == .markdown)
        #expect(fixture.model.snapshot.preferences.outputTemplate == "{filename} -> {url}")
    }

    private func provider(_ file: URL) -> NSItemProvider {
        NSItemProvider(item: file as NSURL, typeIdentifier: UTType.fileURL.identifier)
    }
    private func shareItem(_ providers: [NSItemProvider]) -> NSExtensionItem {
        let item = NSExtensionItem(); item.attachments = providers; return item
    }
    private func rootContainingPreparedFile(_ filename: String) throws -> URL? {
        let roots = try FileManager.default.contentsOfDirectory(at: FileManager.default.temporaryDirectory, includingPropertiesForKeys: nil)
        for root in roots where root.lastPathComponent.hasPrefix("uPicShare-") {
            let children = (try? FileManager.default.contentsOfDirectory(at: root, includingPropertiesForKeys: nil)) ?? []
            if children.contains(where: { FileManager.default.fileExists(atPath: $0.appendingPathComponent(filename).path) }) { return root }
        }
        return nil
    }
}

@MainActor private struct SessionFixture {
    let directory: URL
    let model: AppModel
    init() throws {
        directory = FileManager.default.temporaryDirectory.appendingPathComponent("UPicShareSessionTests-\(UUID())")
        model = try AppModel(directory: directory.appendingPathComponent("library-\(UUID())"),
                             checkpoints: MemoryUploadCheckpointStore(), executionScope: .newJobsOnly)
    }
    func file(_ name: String) throws -> URL {
        let file = directory.appendingPathComponent(name)
        try Data([1, 2, 3]).write(to: file)
        return file
    }
    func destination() async throws -> Destination {
        let generation = try await model.store.accountGeneration()
        let destination = try await model.store.saveDestination(Destination(name: "Synthetic share target", pluginID: "test.share.session"),
            intent: .create, expectedGeneration: generation)
        await model.refresh(); model.selectedDestinationID = destination.id
        return destination
    }
    func installPlugin(requiredSecret: Bool = false) async throws -> PluginPackage {
        let root = directory.appendingPathComponent("plugin")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let manifest = PluginManifest(id: "test.share.session", name: "Synthetic share", publisher: "Local tests",
            description: "Never sends a network request", fields: requiredSecret ? [.init(id: "token", label: "Token", type: .secret, required: true)] : [])
        try JSONEncoder().encode(manifest).write(to: root.appendingPathComponent("manifest.json"))
        try Data("function prepareUpload() { throw new Error('Synthetic fixture stops before network'); }\nfunction finishUpload() { throw new Error('Never called'); }".utf8)
            .write(to: root.appendingPathComponent("plugin.js"))
        return try await model.catalog.install(from: root)
    }
    func clean() {
        model.stopMonitoring()
        try? FileManager.default.removeItem(at: directory)
    }
}

private final class ShareSessionContext: NSExtensionContext, @unchecked Sendable {
    private let items: [NSExtensionItem]
    private let lock = NSLock()
    private var count = 0
    private var observer: (@Sendable () -> Void)?
    init(_ items: [NSExtensionItem]) { self.items = items; super.init() }
    required init?(coder: NSCoder) { fatalError("Not used by tests") }
    override var inputItems: [Any] { items }
    var completions: Int { lock.withLock { count } }
    func observeCompletion(_ observer: @escaping @Sendable () -> Void) { lock.withLock { self.observer = observer } }
    override func completeRequest(returningItems items: [Any]?, completionHandler: (@Sendable (Bool) -> Void)? = nil) {
        let callback = lock.withLock { count += 1; return observer }
        callback?(); completionHandler?(false)
    }
}

private final class SessionProviderSignal: @unchecked Sendable {
    private let lock = NSLock()
    private var ready = false
    private var waiter: CheckedContinuation<Void, Never>?
    func signal() { let continuation = lock.withLock { ready = true; defer { waiter = nil }; return waiter }; continuation?.resume() }
    func wait() async {
        await withCheckedContinuation { continuation in
            let resume = lock.withLock { if ready { return true }; waiter = continuation; return false }
            if resume { continuation.resume() }
        }
    }
}

private final class SessionDelayedProvider: NSItemProvider, @unchecked Sendable {
    let started = SessionProviderSignal()
    let progress = Progress(totalUnitCount: 1)
    private let lock = NSLock()
    private var callback: (@Sendable (URL?, (any Error)?) -> Void)?
    override init() {
        super.init()
        registerFileRepresentation(forTypeIdentifier: UTType.png.identifier, fileOptions: [], visibility: .all) { _ in nil }
    }
    required init?(coder: NSCoder) { fatalError("Not used by tests") }
    override func loadFileRepresentation(forTypeIdentifier typeIdentifier: String,
                                        completionHandler: @escaping @Sendable (URL?, (any Error)?) -> Void) -> Progress {
        lock.withLock { callback = completionHandler }; started.signal(); return progress
    }
    func deliver(_ url: URL?) { lock.withLock { callback }?(url, nil) }
}
