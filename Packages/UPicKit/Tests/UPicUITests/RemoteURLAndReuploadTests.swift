import Foundation
import Testing
import UPicData
import UPicDomain
import UPicEngine
import UPicPlugins
@testable import UPicUI

@MainActor @Suite(.serialized)
struct RemoteURLAndReuploadTests {
    @Test func clipboardPrefersTypedHTTPURLsAndFallsBackToTrimmedPlainText() {
        let direct = "https://example.invalid/direct"
        let plain = "http://example.invalid/plain"
        #expect(AppModel.clipboardURLText(url: direct, text: plain) == direct)
        #expect(AppModel.clipboardURLText(url: "file:///tmp/local", text: "  \(plain)\n") == plain)
        #expect(AppModel.clipboardURLText(url: nil, text: "  ") == nil)
        #expect(AppModel.publicUploadURL("  \(plain)\n")?.absoluteString == plain)
        for invalid in ["https://example.invalid/not a URL", "file:///tmp/test", "ftp://example.invalid", "https://u:p@example.invalid"] {
            #expect(AppModel.publicUploadURL(invalid) == nil)
        }
    }

    @Test func cancellingConcurrentDownloadsStopsEveryTransferWithoutSurfacingErrors() async throws {
        let fixture = try Fixture(); defer { fixture.clean() }
        let model = fixture.model
        let (started, signal) = AsyncStream<Void>.makeStream()
        model.remoteURLDownloader = { url, _ in
            signal.yield()
            try await Task.sleep(for: .seconds(5))
            return url
        }
        let url = try #require(URL(string: "https://example.invalid/photo"))
        let tasks = (0..<2).map { _ in Task { try await model.downloadRemoteFile(url, into: fixture.directory) } }
        var iterator = started.makeAsyncIterator()
        _ = await iterator.next()
        _ = await iterator.next()
        #expect(model.isDownloadingRemoteURL)
        model.cancelRemoteDownloads()
        for task in tasks {
            await #expect(throws: CancellationError.self) { try await task.value }
        }
        #expect(!model.isDownloadingRemoteURL)
        #expect(model.error == nil)
    }

    @Test func readyReuploadDestinationsExcludesCurrentAndUnreadyTargets() async throws {
        let fixture = try Fixture(); defer { fixture.clean() }
        let generation = try await fixture.model.store.accountGeneration()
        let plugin = try await fixture.installPlugin()
        try await fixture.model.catalog.setTrusted(plugin, trusted: true)

        let source = try await fixture.model.store.saveDestination(
            Destination(name: "Source", pluginID: plugin.manifest.id, configuration: ["token": "ok"]),
            intent: .create, expectedGeneration: generation
        )
        let readyOther = try await fixture.model.store.saveDestination(
            Destination(name: "Mirror", pluginID: plugin.manifest.id, configuration: ["token": "ok"]),
            intent: .create, expectedGeneration: generation
        )
        _ = try await fixture.model.store.saveDestination(
            Destination(name: "Incomplete", pluginID: plugin.manifest.id, configuration: [:]),
            intent: .create, expectedGeneration: generation
        )
        await fixture.model.refresh()

        let candidates = fixture.model.readyReuploadDestinations(excluding: source.id)
        #expect(candidates.map(\.id) == [readyOther.id])
    }

    @Test func invalidRemoteURLIsRejectedBeforeTouchingDownloader() async throws {
        let fixture = try Fixture(); defer { fixture.clean() }
        actor DownloadCounter {
            var count = 0
            func bump() { count += 1 }
        }
        let counter = DownloadCounter()
        fixture.model.remoteURLDownloader = { _, _ in
            await counter.bump()
            throw UPicError.message("Should never be invoked")
        }
        let ids = await fixture.model.uploadRemoteURL(URL(fileURLWithPath: "/etc/passwd"))
        #expect(ids.isEmpty)
        #expect(fixture.model.error != nil)
        #expect(await counter.count == 0)

        let task = fixture.model.requestRemoteURLUpload(URL(string: "ftp://example.invalid/file.png")!)
        #expect(task == nil)
        #expect(await counter.count == 0)
    }

    @Test func requestRemoteURLUploadRejectsUnknownNamedTarget() async throws {
        let fixture = try Fixture(); defer { fixture.clean() }
        let generation = try await fixture.model.store.accountGeneration()
        _ = try await fixture.model.store.saveDestination(
            Destination(name: "Blog R2", pluginID: "test.remote"),
            intent: .create, expectedGeneration: generation
        )
        await fixture.model.refresh()
        let task = fixture.model.requestRemoteURLUpload(URL(string: "https://example.invalid/pic.png")!, targetName: "NonExistent")
        let result = await task?.value
        #expect(result == [])
        #expect(fixture.model.error?.contains("NonExistent") == true)
    }

    @Test func reuploadRejectsNonPublicRecordURL() async throws {
        let fixture = try Fixture(); defer { fixture.clean() }
        let generation = try await fixture.model.store.accountGeneration()
        let target = Destination(name: "Target", pluginID: "test.remote")
        let record = UploadRecord(destinationID: UUID(), destinationName: "Old", pluginID: "test.remote",
                                  filename: "secret.png", mimeType: "image/png", byteCount: 8, url: "file:///tmp/secret.png")
        let ids = await fixture.model.reupload(record, to: target, expectedGeneration: generation)
        #expect(ids.isEmpty)
        #expect(fixture.model.error != nil)
    }

    @Test func applyPreferredFilenamePreservesActualDownloadedExtensionWhenFormatDiffers() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("UPicPreferredName-\(UUID())", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        // Converted record (original IMG_1234.HEIC downloaded as WebP) keeps stem + .webp.
        let webpFile = dir.appendingPathComponent("abc123.webp")
        try Data([0x52, 0x49, 0x46, 0x46]).write(to: webpFile)
        let converted = AppModel.applyPreferredFilename("IMG_1234.HEIC", to: webpFile)
        #expect(converted.lastPathComponent == "IMG_1234.webp")
        #expect(FileManager.default.fileExists(atPath: converted.path))

        // Equivalent UTType (.jpg vs .jpeg) preserves preferred filename cleanly.
        let jpegFile = dir.appendingPathComponent("def456.jpeg")
        try Data([0xFF, 0xD8, 0xFF]).write(to: jpegFile)
        let equivalent = AppModel.applyPreferredFilename("vacation.jpg", to: jpegFile)
        #expect(equivalent.lastPathComponent == "vacation.jpg")
        #expect(FileManager.default.fileExists(atPath: equivalent.path))

        // Stem-only preferred name adopts downloaded extension.
        let pngFile = dir.appendingPathComponent("ghi789.png")
        try Data([0x89, 0x50, 0x4E, 0x47]).write(to: pngFile)
        let adopted = AppModel.applyPreferredFilename("diagram", to: pngFile)
        #expect(adopted.lastPathComponent == "diagram.png")
        #expect(FileManager.default.fileExists(atPath: adopted.path))

        // Dotfile with empty stem falls back to downloaded name rather than corrupting extension.
        let fallbackFile = dir.appendingPathComponent("keep.webp")
        try Data([0x52, 0x49, 0x46, 0x46]).write(to: fallbackFile)
        let dotfile = AppModel.applyPreferredFilename(".HEIC", to: fallbackFile)
        #expect(dotfile.lastPathComponent == "keep.webp")
    }

    @MainActor private struct Fixture {
        let directory: URL
        let model: AppModel
        init() throws {
            directory = FileManager.default.temporaryDirectory.appendingPathComponent("UPicRemoteURLTests-\(UUID())")
            model = try AppModel(directory: directory.appendingPathComponent("library"),
                                 allowsCloudSync: false,
                                 checkpoints: MemoryUploadCheckpointStore())
        }
        func installPlugin() async throws -> PluginPackage {
            let root = directory.appendingPathComponent("plugin")
            try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
            let manifest = PluginManifest(id: "test.remote", name: "Synthetic remote", publisher: "Local tests",
                description: "Synthetic", fields: [.init(id: "token", label: "Token", type: .secret, required: true)])
            try JSONEncoder().encode(manifest).write(to: root.appendingPathComponent("manifest.json"))
            try Data("function prepareUpload() { throw new Error('stop'); }\nfunction finishUpload() { throw new Error('stop'); }".utf8)
                .write(to: root.appendingPathComponent("plugin.js"))
            return try await model.catalog.install(from: root)
        }
        func clean() {
            model.stopMonitoring()
            try? FileManager.default.removeItem(at: directory)
        }
    }
}
