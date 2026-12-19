import Foundation
import UniformTypeIdentifiers
import Testing
import UPicDomain
import UPicLocalization
import UPicPlugins
@testable import UPicUI

@MainActor @Suite(.serialized) struct IOSDropFilesTests {
    @Test func preflightRejectsWebLinksWithoutLoadingTheirURLOrTitle() async throws {
        let provider = DropProvider(types: [UTType.url.identifier, UTType.plainText.identifier, UTType.data.identifier])
        #expect(!IOSDropFiles.canReceive([provider]))
        let batch = try await IOSDropFiles.receive([provider])
        #expect(batch.files.isEmpty)
        #expect(batch.failures.map(\.reason) == [.unsupported])
        #expect(provider.requests.isEmpty)
    }

    @Test func advertisedFolderIsRejectedAndFileURLFolderHasAnExplicitFailure() async throws {
        let directory = DropProvider(types: [UTType.folder.identifier, UTType.fileURL.identifier])
        #expect(!IOSDropFiles.canReceive([directory]))
        #expect(directory.requests.isEmpty)
        let fixture = try DropFixture(); defer { fixture.clean() }
        let batch = try await IOSDropFiles.receive([fileProvider(fixture.sources)])
        defer { IOSDropFiles.cleanUp(batch) }
        #expect(batch.files.isEmpty)
        #expect(batch.failures.map(\.reason) == [.directory])
    }

    @Test func genericDataAndMediaProvidersPassPreflightWithoutBeingLoaded() {
        for type in [UTType.png, .heic, .movie, .mp3, .pdf, .data] {
            let provider = DropProvider(types: [type.identifier])
            #expect(IOSDropFiles.canReceive([provider]))
            #expect(provider.requests.isEmpty)
        }
    }

    @Test func nativeDataProviderMaterializesOriginalPhotoBytesAndSuggestedName() async throws {
        let provider = NSItemProvider()
        provider.suggestedName = "原始照片"
        let data = Data([21, 22, 23, 24])
        provider.registerDataRepresentation(forTypeIdentifier: UTType.png.identifier, visibility: .all) { completion in
            completion(data, nil)
            return nil
        }
        let batch = try await IOSDropFiles.receive([provider])
        defer { IOSDropFiles.cleanUp(batch) }
        #expect(batch.failures.isEmpty)
        #expect(batch.files.map(\.lastPathComponent) == ["原始照片.png"])
        #expect(try Data(contentsOf: batch.files[0]) == data)
    }

    @Test func orderedMixedItemsKeepSuccessfulFilesAndReportOriginalFailureIndexes() async throws {
        let fixture = try DropFixture(); defer { fixture.clean() }
        let first = try fixture.file("first.txt", bytes: [1])
        let last = try fixture.file("last.txt", bytes: [3])
        let invalid = NSItemProvider(item: URL(string: "https://example.invalid/remote.png")! as NSURL,
                                     typeIdentifier: UTType.fileURL.identifier)
        let unsupported = DropProvider(types: [UTType.url.identifier])
        var preparationCounts: [Int] = []
        let batch = try await IOSDropFiles.receive([fileProvider(first), invalid, unsupported, fileProvider(last)]) { count, total in
            preparationCounts.append(count)
            #expect(total == 4)
        }
        defer { IOSDropFiles.cleanUp(batch) }
        #expect(batch.files.map(\.lastPathComponent) == ["first.txt", "last.txt"])
        #expect(try batch.files.map { try Data(contentsOf: $0) } == [Data([1]), Data([3])])
        #expect(batch.failures.map(\.index) == [1, 2])
        #expect(batch.failures.map(\.reason) == [.unreadable, .unsupported])
        #expect(preparationCounts == [1, 2, 3, 4])
    }

    @Test func concreteOriginalMediaWinsOverAbstractAndTextRepresentations() async throws {
        let fixture = try DropFixture(); defer { fixture.clean() }
        let source = try fixture.file("provided.heic", bytes: [4, 5])
        let provider = DropProvider(types: [UTType.data.identifier, UTType.image.identifier,
                                          UTType.plainText.identifier, UTType.heic.identifier, UTType.jpeg.identifier])
        provider.suggestedName = "旅行照片"
        let receiving = Task { try await IOSDropFiles.receive([provider]) }
        await provider.fileStarted.wait()
        provider.deliverFile(source)
        let batch = try await receiving.value
        defer { IOSDropFiles.cleanUp(batch) }
        #expect(provider.requests == ["file:\(UTType.heic.identifier)"])
        #expect(batch.files.first?.lastPathComponent == "旅行照片.heic")
        #expect(try Data(contentsOf: batch.files[0]) == Data([4, 5]))
    }

    @Test func pngRepresentationCorrectsOriginalHeicSuggestedNameWithoutChangingItsBytes() async throws {
        let fixture = try DropFixture(); defer { fixture.clean() }
        let source = try fixture.file("provider-temporary.bin", bytes: [31, 32, 33])
        let provider = DropProvider(types: [UTType.png.identifier])
        provider.suggestedName = "IMG_0355.HEIC"
        let receiving = Task { try await IOSDropFiles.receive([provider]) }
        await provider.fileStarted.wait()
        provider.deliverFile(source)
        let batch = try await receiving.value
        defer { IOSDropFiles.cleanUp(batch) }
        #expect(batch.files.map(\.lastPathComponent) == ["IMG_0355.png"])
        #expect(try Data(contentsOf: batch.files[0]) == Data([31, 32, 33]))
        #expect(try Data(contentsOf: source) == Data([31, 32, 33]))
    }

    @Test func dataFallbackCorrectsMediaSuffixAndPreservesEquivalentJpegNames() async throws {
        for (type, suggestedName, expectedName) in [
            (UTType.png, "original.HEIC", "original.png"),
            (UTType.jpeg, "image.jpg", "image.jpg"),
            (UTType.jpeg, "image.JPEG", "image.JPEG"),
            (UTType.heic, "original.png", "original.heic")
        ] {
            let provider = DropProvider(types: [type.identifier])
            provider.suggestedName = suggestedName
            let receiving = Task { try await IOSDropFiles.receive([provider]) }
            await provider.fileStarted.wait()
            provider.deliverFile(nil)
            await provider.dataStarted.wait()
            provider.deliverData(Data([34, 35]))
            let batch = try await receiving.value
            defer { IOSDropFiles.cleanUp(batch) }
            #expect(batch.files.map(\.lastPathComponent) == [expectedName])
            #expect(try Data(contentsOf: batch.files[0]) == Data([34, 35]))
        }
    }

    @Test func fileUrlKeepsActualNameEvenWhenItsProviderSuggestsAnotherMediaFormat() async throws {
        let fixture = try DropFixture(); defer { fixture.clean() }
        let source = try fixture.file("original.HEIC", bytes: [36, 37])
        let provider = fileProvider(source)
        provider.suggestedName = "other.png"
        let batch = try await IOSDropFiles.receive([provider])
        defer { IOSDropFiles.cleanUp(batch) }
        #expect(batch.files.map(\.lastPathComponent) == ["original.HEIC"])
        #expect(try Data(contentsOf: batch.files[0]) == Data([36, 37]))
    }

    @Test func callbackCopiesTemporaryFileBeforeProviderDeletesItAndIgnoresDuplicates() async throws {
        let fixture = try DropFixture(); defer { fixture.clean() }
        let source = try fixture.file("temporary.png", bytes: [6, 7])
        let provider = DropProvider(types: [UTType.png.identifier])
        provider.suggestedName = "original.png"
        let receiving = Task { try await IOSDropFiles.receive([provider]) }
        await provider.fileStarted.wait()
        try await Task.detached { @Sendable [provider, source] in
            provider.deliverFile(source)
            try FileManager.default.removeItem(at: source)
            provider.deliverFile(nil, error: CocoaError(.fileReadUnknown))
        }.value
        let batch = try await receiving.value
        defer { IOSDropFiles.cleanUp(batch) }
        #expect(batch.files.map(\.lastPathComponent) == ["original.png"])
        #expect(try Data(contentsOf: batch.files[0]) == Data([6, 7]))
        #expect(provider.requests == ["file:\(UTType.png.identifier)"])
    }

    @Test func sameNamedDropItemsHaveIndependentCopiesAndCleanupKeepsOriginals() async throws {
        let fixture = try DropFixture(); defer { fixture.clean() }
        let source = try fixture.file("same.png", bytes: [8])
        let batch = try await IOSDropFiles.receive([fileProvider(source), fileProvider(source)])
        #expect(batch.files.count == 2)
        #expect(batch.files[0].deletingLastPathComponent() != batch.files[1].deletingLastPathComponent())
        let root = try #require(SharedFileCopy.root(containing: batch.files[0]))
        IOSDropFiles.cleanUp(batch)
        #expect(!FileManager.default.fileExists(atPath: root.path))
        #expect(try Data(contentsOf: source) == Data([8]))
    }

    @Test func unavailableFileRepresentationFallsBackToSameTypeBytesWithoutTranscoding() async throws {
        let provider = DropProvider(types: [UTType.png.identifier, UTType.jpeg.identifier])
        provider.suggestedName = "transparent"
        let bytes = Data([9, 10, 11])
        let receiving = Task { try await IOSDropFiles.receive([provider]) }
        await provider.fileStarted.wait()
        provider.deliverFile(nil, error: CocoaError(.featureUnsupported))
        await provider.dataStarted.wait()
        provider.deliverData(bytes)
        provider.deliverData(nil, error: CocoaError(.fileReadUnknown))
        let batch = try await receiving.value
        defer { IOSDropFiles.cleanUp(batch) }
        #expect(batch.files.first?.lastPathComponent == "transparent.png")
        #expect(try Data(contentsOf: batch.files[0]) == bytes)
        #expect(provider.requests == ["file:\(UTType.png.identifier)", "data:\(UTType.png.identifier)"])
    }

    @Test func unreadableFilesDoNotBypassValidationUsingDataFallback() async throws {
        let fixture = try DropFixture(); defer { fixture.clean() }
        let source = try fixture.file("source.png", bytes: [12])
        let link = fixture.sources.appendingPathComponent("link.png")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: source)
        let provider = DropProvider(types: [UTType.png.identifier])
        let receiving = Task { try await IOSDropFiles.receive([provider]) }
        await provider.fileStarted.wait()
        provider.deliverFile(link)
        let batch = try await receiving.value
        #expect(batch.files.isEmpty)
        #expect(batch.failures.map(\.reason) == [.unreadable])
        #expect(provider.requests == ["file:\(UTType.png.identifier)"])
        #expect(try Data(contentsOf: source) == Data([12]))
    }

    @Test func failedDataFallbackIsReportedAndLaterFilesStillLoad() async throws {
        let fixture = try DropFixture(); defer { fixture.clean() }
        let source = try fixture.file("later.txt", bytes: [13])
        let provider = DropProvider(types: [UTType.png.identifier])
        let receiving = Task { try await IOSDropFiles.receive([provider, fileProvider(source)]) }
        await provider.fileStarted.wait()
        provider.deliverFile(nil)
        await provider.dataStarted.wait()
        provider.deliverData(nil)
        let batch = try await receiving.value
        defer { IOSDropFiles.cleanUp(batch) }
        #expect(batch.files.map(\.lastPathComponent) == ["later.txt"])
        #expect(batch.failures.map(\.index) == [0])
    }

    @Test func cancelWaitingProviderReturnsPromptlyAndDeletesEarlierCopies() async throws {
        let fixture = try DropFixture(); defer { fixture.clean() }
        let marker = try fixture.file("marker-\(UUID()).txt", bytes: [14])
        let lateSource = try fixture.file("late.png", bytes: [15])
        let provider = DropProvider(types: [UTType.png.identifier])
        let receiving = Task { try await IOSDropFiles.receive([fileProvider(marker), provider]) }
        await provider.fileStarted.wait()
        let root = try #require(try ownedRoot(containing: marker.lastPathComponent))
        let start = ContinuousClock.now
        receiving.cancel()
        await #expect(throws: CancellationError.self) { try await receiving.value }
        #expect(start.duration(to: .now) < .seconds(1))
        #expect(provider.fileProgress.isCancelled)
        #expect(!FileManager.default.fileExists(atPath: root.path))
        await Task.detached { @Sendable [provider, lateSource] in
            provider.deliverFile(lateSource); provider.deliverFile(lateSource)
        }.value
        #expect(!FileManager.default.fileExists(atPath: root.path))
        #expect(try Data(contentsOf: lateSource) == Data([15]))
    }

    @Test func cancelWaitingForDataIgnoresLateBytesAndCancelsProgress() async throws {
        let fixture = try DropFixture(); defer { fixture.clean() }
        let marker = try fixture.file("marker-\(UUID()).txt", bytes: [16])
        let provider = DropProvider(types: [UTType.png.identifier])
        let receiving = Task { try await IOSDropFiles.receive([fileProvider(marker), provider]) }
        await provider.fileStarted.wait()
        provider.deliverFile(nil)
        await provider.dataStarted.wait()
        let root = try #require(try ownedRoot(containing: marker.lastPathComponent))
        receiving.cancel()
        await #expect(throws: CancellationError.self) { try await receiving.value }
        #expect(provider.dataProgress.isCancelled)
        await Task.detached { @Sendable [provider] in
            provider.deliverData(Data([17])); provider.deliverData(Data([17]))
        }.value
        #expect(!FileManager.default.fileExists(atPath: root.path))
    }

    @Test func cancellationInsideChunkedDataWriteRemovesPartialOutput() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("uPicShare-\(UUID())", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
        defer { SharedFileCopy.removeRoot(root) }
        var checks = 0
        #expect(throws: CancellationError.self) {
            try SharedFileCopy.write(Data(repeating: 18, count: 2 * 1024 * 1024), to: root,
                                     suggestedName: "large.bin", type: UTType.data.identifier) {
                checks += 1
                if checks == 4 { throw CancellationError() }
            }
        }
        #expect(try FileManager.default.contentsOfDirectory(atPath: root.path).isEmpty)
    }

    @Test func unsafeDataNamesCannotCreatePathsOutsideTheirPrivateDirectory() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("uPicShare-\(UUID())", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
        defer { SharedFileCopy.removeRoot(root) }
        for name in ["../escaped.png", "a\\b.png", "a\n.png", "..", String(repeating: "a", count: 300)] {
            let file = try SharedFileCopy.write(Data([19]), to: root, suggestedName: name,
                                                type: UTType.png.identifier, checkCancellation: {})
            #expect(file.lastPathComponent == "\(L10n.tr("共享文件")).png")
            #expect(file.deletingLastPathComponent().deletingLastPathComponent() == root)
        }
    }

    @Test func cancellationBeforeStartingMakesNoProviderRequest() async throws {
        let provider = DropProvider(types: [UTType.png.identifier])
        let task = Task {
            withUnsafeCurrentTask { $0?.cancel() }
            return try await IOSDropFiles.receive([provider])
        }
        await #expect(throws: CancellationError.self) { try await task.value }
        #expect(provider.requests.isEmpty)
    }

    @Test func classifySeparatesPluginPackagesFromUploadableFilesAndWebLinks() {
        let pluginByUTI = DropProvider(types: [UTType.zip.identifier, UTType.upicPluginIdentifier, UTType.data.identifier])
        let pluginByName = DropProvider(types: [UTType.data.identifier])
        pluginByName.suggestedName = "custom-s3.upicplugin"
        let webLinkNamedPlugin = DropProvider(types: [UTType.url.identifier, UTType.plainText.identifier, UTType.data.identifier])
        webLinkNamedPlugin.suggestedName = "fake-web-link.upicplugin"
        let photo = DropProvider(types: [UTType.heic.identifier])
        let webLink = DropProvider(types: [UTType.url.identifier, UTType.plainText.identifier, UTType.data.identifier])

        #expect(IOSDropFiles.classify([pluginByUTI]) == .pluginInstall)
        #expect(IOSDropFiles.classify([pluginByName]) == .pluginInstall)
        #expect(IOSDropFiles.classify([webLinkNamedPlugin]) == .unsupported)
        #expect(IOSDropFiles.classify([photo]) == .upload)
        #expect(IOSDropFiles.classify([pluginByUTI, photo]) == .mixed)
        #expect(IOSDropFiles.classify([webLink]) == .unsupported)
        #expect(pluginByUTI.requests.isEmpty)
        #expect(pluginByName.requests.isEmpty)
        #expect(webLinkNamedPlugin.requests.isEmpty)
        #expect(photo.requests.isEmpty)
        #expect(webLink.requests.isEmpty)
    }

    @Test func stagePluginPackageForInstallClampsOverlongFilenames() throws {
        let fixture = try DropFixture(); defer { fixture.clean() }
        let longStem = String(repeating: "a", count: 220)
        let source = try fixture.file("\(longStem).upicplugin", bytes: [0x50, 0x4B, 0x03, 0x04])
        let inbox = source.deletingLastPathComponent().appendingPathComponent("Inbox", isDirectory: true)
        let staged = try IOSDropFiles.stagePluginPackageForInstall(source, inboxDirectory: inbox)
        #expect(FileManager.default.fileExists(atPath: staged.path))
        #expect(staged.pathExtension == "upicplugin")
        #expect(staged.lastPathComponent.utf8.count <= 255)
    }

    @Test func canAcceptBlocksModalSheetsBusyStateAndUnreadyUploadTargets() {
        for intent in [IOSDropFiles.DropIntent.upload, .pluginInstall, .mixed, .unsupported] {
            #expect(!IOSDropFiles.canAccept(intent: intent, targetIsReady: true, isBusy: false, hasBlockingModal: true))
            #expect(!IOSDropFiles.canAccept(intent: intent, targetIsReady: true, isBusy: true, hasBlockingModal: false))
        }
        #expect(!IOSDropFiles.canAccept(intent: .unsupported, targetIsReady: true, isBusy: false, hasBlockingModal: false))
        #expect(IOSDropFiles.canAccept(intent: .pluginInstall, targetIsReady: false, isBusy: false, hasBlockingModal: false))
        #expect(!IOSDropFiles.canAccept(intent: .upload, targetIsReady: false, isBusy: false, hasBlockingModal: false))
        #expect(!IOSDropFiles.canAccept(intent: .mixed, targetIsReady: false, isBusy: false, hasBlockingModal: false))
        #expect(IOSDropFiles.canAccept(intent: .upload, targetIsReady: true, isBusy: false, hasBlockingModal: false))
        #expect(IOSDropFiles.canAccept(intent: .mixed, targetIsReady: true, isBusy: false, hasBlockingModal: false))
    }

    @Test func pluginPackageProviderKeepsUPicPluginExtensionOverGenericZip() async throws {
        let fixture = try DropFixture(); defer { fixture.clean() }
        let archive = try fixture.file("temporary-archive.bin", bytes: [0x50, 0x4B, 0x03, 0x04])
        let provider = DropProvider(types: [UTType.zip.identifier, UTType.upicPluginIdentifier, UTType.data.identifier])
        provider.suggestedName = "custom-s3"
        let receiving = Task { try await IOSDropFiles.receive([provider]) }
        await provider.fileStarted.wait()
        provider.deliverFile(archive)
        let batch = try await receiving.value
        defer { IOSDropFiles.cleanUp(batch) }

        #expect(provider.requests == ["file:\(UTType.upicPluginIdentifier)"])
        #expect(batch.files.map(\.lastPathComponent) == ["custom-s3.upicplugin"])
        let partitioned = IOSDropFiles.partitionReceivedFiles(batch.files)
        #expect(partitioned.pluginPackages.count == 1)
        #expect(partitioned.uploadFiles.isEmpty)

        let inbox = fixture.sources.appendingPathComponent("Inbox", isDirectory: true)
        let staged = try IOSDropFiles.stagePluginPackageForInstall(partitioned.pluginPackages[0], inboxDirectory: inbox)
        #expect(staged.pathExtension == PluginPackageFormat.fileExtension)
        #expect(try Data(contentsOf: staged) == Data([0x50, 0x4B, 0x03, 0x04]))
    }

    @Test func appDropCoordinatorRoutesCrossTabUploadsModalBlocksAndPluginPackages() async throws {
        let fixture = try DropFixture(); defer { fixture.clean() }
        let libraryRoot = fixture.sources.appendingPathComponent("Library", isDirectory: true)
        let inbox = fixture.sources.appendingPathComponent("PluginInbox", isDirectory: true)
        let model = try AppModel(directory: libraryRoot, preparationAccessCheck: { true })

        let coordinator = IOSAppDropCoordinator()
        coordinator.pluginInboxDirectory = inbox

        // 1. Even with 0 upload destinations, dropping a .upicplugin routes to plugin install (no tab switch, no upload).
        let pluginSource = try fixture.file("demo.upicplugin", bytes: [0x50, 0x4B, 0x03, 0x04])
        let pluginProvider = DropProvider(types: [UTType.upicPluginIdentifier, UTType.data.identifier])
        pluginProvider.suggestedName = "demo.upicplugin"
        var switchCount = 0
        #expect(coordinator.updateTarget(providers: [pluginProvider], model: model, hasBlockingModal: false))
        #expect(coordinator.targetedIntent == .pluginInstall)
        let acceptedPlugin = coordinator.performDrop(providers: [pluginProvider], model: model, hasBlockingModal: false) {
            switchCount += 1
        }
        #expect(acceptedPlugin)
        await pluginProvider.fileStarted.wait()
        pluginProvider.deliverFile(pluginSource)
        await coordinator.waitForCurrentDrop()
        #expect(switchCount == 0)
        #expect(model.showPlugins)
        #expect(model.pendingExternalPluginInstall?.url.pathExtension == PluginPackageFormat.fileExtension)
        #expect(model.jobs.isEmpty)
        model.showPlugins = false

        // Install a synthetic plugin and ready destination so upload drops are accepted.
        let pluginDir = fixture.sources.appendingPathComponent("synthetic.upicplugin", isDirectory: true)
        try FileManager.default.createDirectory(at: pluginDir, withIntermediateDirectories: true)
        let manifest = PluginManifest(id: "test.upic.drop", name: "Drop Test", version: "1.0.0",
                                      publisher: "Local tests", description: "No network")
        try JSONEncoder().encode(manifest).write(to: pluginDir.appendingPathComponent("manifest.json"))
        try Data("function prepareUpload(){throw new Error('NO_NET');} function finishUpload(){throw new Error('NO_NET');}".utf8)
            .write(to: pluginDir.appendingPathComponent("plugin.js"))
        let installed = try await model.catalog.install(from: pluginDir)
        try await model.catalog.setTrusted(installed, trusted: true)
        let generation = try await model.store.accountGeneration()
        let destination = try await model.store.saveDestination(
            Destination(name: "Drop Target", pluginID: manifest.id),
            intent: .create,
            expectedGeneration: generation
        )
        await model.refresh()
        model.selectedDestinationID = destination.id
        #expect(model.canUploadToSelectedDestination)

        // 2. Modal sheet blocks hover highlight and drop execution.
        let imageFile = try fixture.file("photo.png", bytes: [1, 2, 3, 4])
        #expect(!coordinator.updateTarget(providers: [fileProvider(imageFile)], model: model, hasBlockingModal: true))
        #expect(coordinator.targetedIntent == nil)
        let blockedModalDrop = coordinator.performDrop(providers: [fileProvider(imageFile)], model: model, hasBlockingModal: true) {
            switchCount += 1
        }
        #expect(!blockedModalDrop)
        #expect(switchCount == 0)

        // 3. Opaque fileURL pointing to a .upicplugin is partitioned to plugin install, never uploaded.
        let opaquePluginFile = try fixture.file("opaque.upicplugin", bytes: [0x50, 0x4B, 0x05, 0x06])
        let opaqueProvider = fileProvider(opaquePluginFile)
        let acceptedOpaque = coordinator.performDrop(providers: [opaqueProvider], model: model, hasBlockingModal: false) {
            switchCount += 1
        }
        #expect(acceptedOpaque)
        #expect(switchCount == 1)
        await coordinator.waitForCurrentDrop()
        #expect(model.pendingExternalPluginInstalls.count == 2)
        #expect(model.jobs.isEmpty)

        // 4. Changing destination while a drop is preparing cancels it cleanly with notice.
        let slowProvider = DropProvider(types: [UTType.png.identifier])
        slowProvider.suggestedName = "slow.png"
        let acceptedSlow = coordinator.performDrop(providers: [slowProvider], model: model, hasBlockingModal: false) {
            switchCount += 1
        }
        #expect(acceptedSlow)
        #expect(switchCount == 2)
        await slowProvider.fileStarted.wait()
        #expect(coordinator.isPreparing)
        var edited = destination
        edited.name = "Edited Target"
        edited.revision = UUID()
        coordinator.handleDestinationsChanged([edited], model: model)
        await coordinator.waitForCurrentDrop()
        #expect(!coordinator.isPreparing)
        #expect(model.uploadNotice == L10n.tr("上传目标已更改，请重新拖入文件。"))
    }

    @Test func appDropCoordinatorTracksSessionsAndClearsHoverOnDeactivationWithoutCancellingInFlightDrop() async throws {
        let fixture = try DropFixture(); defer { fixture.clean() }
        let libraryRoot = fixture.sources.appendingPathComponent("Library", isDirectory: true)
        let model = try AppModel(directory: libraryRoot, preparationAccessCheck: { true })

        let pluginDir = fixture.sources.appendingPathComponent("synthetic.upicplugin", isDirectory: true)
        try FileManager.default.createDirectory(at: pluginDir, withIntermediateDirectories: true)
        let manifest = PluginManifest(id: "test.upic.session", name: "Session Test", version: "1.0.0",
                                      publisher: "Local tests", description: "No network")
        try JSONEncoder().encode(manifest).write(to: pluginDir.appendingPathComponent("manifest.json"))
        try Data("function prepareUpload(){throw new Error('NO_NET');} function finishUpload(){throw new Error('NO_NET');}".utf8)
            .write(to: pluginDir.appendingPathComponent("plugin.js"))
        let installed = try await model.catalog.install(from: pluginDir)
        try await model.catalog.setTrusted(installed, trusted: true)
        let generation = try await model.store.accountGeneration()
        let destination = try await model.store.saveDestination(
            Destination(name: "Session Target", pluginID: manifest.id),
            intent: .create,
            expectedGeneration: generation
        )
        await model.refresh()
        model.selectedDestinationID = destination.id

        let coordinator = IOSAppDropCoordinator()
        let imageFile = try fixture.file("photo.png", bytes: [1, 2, 3, 4])
        final class SessionToken {}
        let tokenA = SessionToken()
        let tokenB = SessionToken()
        let idA = ObjectIdentifier(tokenA)
        let idB = ObjectIdentifier(tokenB)

        // 1. Overlapping session A ending late must not wipe out active session B's overlay.
        #expect(coordinator.updateTarget(providers: [fileProvider(imageFile)], model: model, hasBlockingModal: false, sessionID: idA))
        #expect(coordinator.targetedIntent == .upload)
        #expect(coordinator.updateTarget(providers: [fileProvider(imageFile)], model: model, hasBlockingModal: false, sessionID: idB))
        #expect(coordinator.targetedIntent == .upload)
        coordinator.clearTarget(sessionID: idA)
        #expect(coordinator.targetedIntent == .upload)
        coordinator.clearTarget(sessionID: idB)
        #expect(coordinator.targetedIntent == nil)

        // 2. Scene deactivation clears active hover overlay immediately.
        #expect(coordinator.updateTarget(providers: [fileProvider(imageFile)], model: model, hasBlockingModal: false, sessionID: idB))
        #expect(coordinator.targetedIntent == .upload)
        coordinator.handleSceneDeactivated()
        #expect(coordinator.targetedIntent == nil)

        // 3. Scene deactivation must NOT cancel an already-dropped in-flight preparation task.
        let slowProvider = DropProvider(types: [UTType.png.identifier])
        slowProvider.suggestedName = "inflight.png"
        let acceptedSlow = coordinator.performDrop(providers: [slowProvider], model: model, hasBlockingModal: false, switchToUpload: {})
        #expect(acceptedSlow)
        await slowProvider.fileStarted.wait()
        #expect(coordinator.isPreparing)
        coordinator.handleSceneDeactivated()
        #expect(coordinator.targetedIntent == nil)
        #expect(coordinator.isPreparing)
        coordinator.cancel()
        await coordinator.waitForCurrentDrop()
        #expect(!coordinator.isPreparing)
    }

    private func fileProvider(_ url: URL) -> NSItemProvider {
        NSItemProvider(item: url as NSURL, typeIdentifier: UTType.fileURL.identifier)
    }

    private func ownedRoot(containing filename: String) throws -> URL? {
        for root in try FileManager.default.contentsOfDirectory(at: FileManager.default.temporaryDirectory,
                                                                includingPropertiesForKeys: nil)
        where root.lastPathComponent.hasPrefix("uPicShare-") {
            let items = (try? FileManager.default.contentsOfDirectory(at: root, includingPropertiesForKeys: nil)) ?? []
            if items.contains(where: { FileManager.default.fileExists(atPath: $0.appendingPathComponent(filename).path) }) { return root }
        }
        return nil
    }
}

private struct DropFixture {
    let sources: URL
    init() throws {
        sources = FileManager.default.temporaryDirectory.appendingPathComponent("UPicDropSources-\(UUID())")
        try FileManager.default.createDirectory(at: sources, withIntermediateDirectories: false)
    }
    func file(_ name: String, bytes: [UInt8]) throws -> URL {
        let url = sources.appendingPathComponent(name)
        try Data(bytes).write(to: url)
        return url
    }
    func clean() { try? FileManager.default.removeItem(at: sources) }
}

private final class DropSignal: @unchecked Sendable {
    private let lock = NSLock()
    private var started = false
    private var continuation: CheckedContinuation<Void, Never>?
    func signal() {
        lock.lock(); started = true; let continuation = self.continuation; self.continuation = nil; lock.unlock()
        continuation?.resume()
    }
    func wait() async {
        await withCheckedContinuation { continuation in
            lock.lock()
            if started { lock.unlock(); continuation.resume() }
            else { self.continuation = continuation; lock.unlock() }
        }
    }
}

private final class DropProvider: NSItemProvider, @unchecked Sendable {
    let fileStarted = DropSignal()
    let dataStarted = DropSignal()
    let fileProgress = Progress(totalUnitCount: 1)
    let dataProgress = Progress(totalUnitCount: 1)
    private let lock = NSLock()
    private var fileCompletion: (@Sendable (URL?, (any Error)?) -> Void)?
    private var dataCompletion: (@Sendable (Data?, (any Error)?) -> Void)?
    private var recordedRequests: [String] = []
    var requests: [String] { lock.withLock { recordedRequests } }

    init(types: [String]) {
        super.init()
        for type in types {
            registerFileRepresentation(forTypeIdentifier: type, fileOptions: [], visibility: .all) { _ in nil }
        }
    }
    required init?(coder: NSCoder) { fatalError("Not used by tests") }
    override func loadFileRepresentation(forTypeIdentifier typeIdentifier: String,
                                        completionHandler: @escaping @Sendable (URL?, (any Error)?) -> Void) -> Progress {
        lock.withLock { recordedRequests.append("file:\(typeIdentifier)"); fileCompletion = completionHandler }
        fileStarted.signal()
        return fileProgress
    }
    override func loadDataRepresentation(forTypeIdentifier typeIdentifier: String,
                                        completionHandler: @escaping @Sendable (Data?, (any Error)?) -> Void) -> Progress {
        lock.withLock { recordedRequests.append("data:\(typeIdentifier)"); dataCompletion = completionHandler }
        dataStarted.signal()
        return dataProgress
    }
    func deliverFile(_ url: URL?, error: (any Error)? = nil) { lock.withLock { fileCompletion }?(url, error) }
    func deliverData(_ data: Data?, error: (any Error)? = nil) { lock.withLock { dataCompletion }?(data, error) }
}
