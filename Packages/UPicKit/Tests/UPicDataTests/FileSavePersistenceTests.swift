import Foundation
import SwiftData
import Testing
import UPicDomain
@testable import UPicData

struct FileSavePersistenceTests {
    @Test func fullNamingOptionsTravelInSyncedDestinationPayloadAndFrozenLocalJobs() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("UPicNamingPersistence-\(UUID())")
        defer { try? FileManager.default.removeItem(at: root) }
        let store = try LibraryStore(directory: root, allowsCloudSync: false)
        let generation = try await store.accountGeneration()
        let options = FileSaveOptions(directoryMode: .custom, nameMode: .custom,
                                      directoryTemplate: "博客/{year}/{month}", nameTemplate: "cafe\u{301}-{filename}-{random}")
        let input = Destination(name: "Synthetic", pluginID: "synthetic", configuration: ["token": "synthetic-value"], fileSaveOptions: options)
        let original = try await store.saveDestination(input, intent: .create, expectedGeneration: generation)
        let job = UploadJob(destination: original, pluginVersion: "1.0.0", filename: "original.jpg", stagedFileName: "staged.jpg",
                            objectKey: "frozen/path/wire.jpg", uploadFilename: "wire.jpg")
        try await store.saveJob(job, expectedGeneration: generation)
        var edit = original
        edit.name = "Renamed"; edit.fileSaveOptions.nameTemplate = "café-{filename}-{random}"
        let saved = try await store.saveDestination(edit, intent: .update(expectedRevision: original.revision), expectedGeneration: generation)
        let reopened = try LibraryStore(directory: root, allowsCloudSync: false)
        let snapshot = try await reopened.snapshot()
        let target = try #require(snapshot.destinations.first)
        #expect(target.revision == saved.revision)
        #expect(target.fileSaveOptions.nameTemplate.utf8.elementsEqual(edit.fileSaveOptions.nameTemplate.utf8))
        #expect(target.configuration == input.configuration)
        let frozen = try #require(snapshot.jobs.first)
        #expect(frozen.destination.fileSaveOptions == options)
        #expect(frozen.effectiveUploadFilename == "wire.jpg")
        #expect(frozen.objectKey == job.objectKey)
        // NativeDestination is the CloudKit-mirrored model; options are part of
        // its complete Data value, not device-only metadata or a separate schema.
        let persistence = try NativePersistence.open(directory: root, cloudContainerIdentifier: nil, allowsCloudSync: false)
        let encoded = try persistence.transaction { context, _ in
            try #require(try context.fetch(FetchDescriptor<NativeDestination>()).first?.value)
        }
        #expect(try JSONDecoder().decode(Destination.self, from: encoded).fileSaveOptions == edit.fileSaveOptions)
    }
}
