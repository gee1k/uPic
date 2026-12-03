import Foundation
import Testing
import UPicData
import UPicDomain
import UPicEngine
import UPicPlugins
@testable import UPicUI

@MainActor @Suite(.serialized)
struct RemoteURLAndReuploadTests {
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
