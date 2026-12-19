import UPicLocalization
import Foundation
import UniformTypeIdentifiers
import Testing
import Darwin
@testable import UPicUI

@MainActor @Suite(.serialized) struct SharedFilesTests {
    @Test func selectionRejectsBrowserLinksAndFoldersAndPreservesConcreteTypes() {
        func provider(_ types: [UTType]) -> NSItemProvider {
            let provider = NSItemProvider()
            for type in types {
                provider.registerDataRepresentation(forTypeIdentifier: type.identifier, visibility: .all) { _ in nil }
            }
            return provider
        }
        #expect(SharedFiles.representation(for: provider([.url, .plainText, .webArchive, .data])) == nil)
        #expect(SharedFiles.representation(for: provider([.directory, .fileURL])) == nil)
        #expect(SharedFiles.representation(for: provider([.data, .image, .png, .jpeg])) == .bytes(UTType.png.identifier))
        #expect(SharedFiles.representation(for: provider([.image, .data, .pdf])) == .bytes(UTType.pdf.identifier))
        #expect(SharedFiles.representation(for: provider([.url, .image, .heic])) == .bytes(UTType.heic.identifier))
        #expect(!SharedFiles.isClipboardFile(provider([.webArchive, .html, .plainText])))
        #expect(SharedFiles.isClipboardFile(provider([.pdf])))
        #expect(SharedFiles.isClipboardFile(provider([.fileURL])))
    }

    #if os(macOS)
    @Test func rawImageDragPreservesTheOriginalBytesWithoutAFileURL() async throws {
        let source = try #require(Data(base64Encoded: "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mNk+A8AAQUBAScY42YAAAAASUVORK5CYII="))
        let provider = NSItemProvider()
        provider.registerDataRepresentation(forTypeIdentifier: UTType.png.identifier, visibility: .all) { finish in
            finish(source, nil)
            return nil
        }
        let files = try await SharedFiles.receive(providers: [provider])
        defer { SharedFiles.cleanUp(files) }
        let file = try #require(files.first)
        #expect(file.pathExtension == "png")
        #expect(try Data(contentsOf: file) == source)
    }
    #endif

    @Test func unavailableFileFallsBackToBytesOfTheSelectedType() async throws {
        let provider = ControlledShareProvider()
        provider.suggestedName = "photo.heic"
        provider.fallbackData = Data([4, 5, 6])
        let receiving = Task { try await SharedFiles.receive([item([provider])]) }
        await provider.started.wait()
        provider.deliver(nil, error: CocoaError(.fileReadUnknown))
        let files = try await receiving.value
        defer { SharedFiles.cleanUp(files) }
        let file = try #require(files.first)
        #expect(file.lastPathComponent == "photo.png")
        #expect(try Data(contentsOf: file) == Data([4, 5, 6]))
    }

    @Test func fileURLsKeepTheirNamesAndSameNameItemsRemainIndependent() async throws {
        let fixture = try ShareFixture(); defer { fixture.clean() }
        let source = try fixture.file("假日照片.png", data: Data([1, 2, 3]))
        let first = NSItemProvider(item: source as NSURL, typeIdentifier: UTType.fileURL.identifier)
        let second = NSItemProvider(item: source as NSURL, typeIdentifier: UTType.fileURL.identifier)
        let files = try await SharedFiles.receive([item([first, second])])
        defer { SharedFiles.cleanUp(files) }

        #expect(files.count == 2)
        #expect(files.map(\.lastPathComponent) == ["假日照片.png", "假日照片.png"])
        #expect(files[0].deletingLastPathComponent() != files[1].deletingLastPathComponent())
        for file in files {
            #expect(UUID(uuidString: file.deletingLastPathComponent().lastPathComponent) != nil)
            #expect(try Data(contentsOf: file) == Data([1, 2, 3]))
        }
        #expect(try Data(contentsOf: source) == Data([1, 2, 3]))
        let root = try #require(SharedFileCopy.root(containing: files[0]))
        SharedFiles.cleanUp(files)
        #expect(!FileManager.default.fileExists(atPath: root.path))
        #expect(FileManager.default.fileExists(atPath: source.path))
    }

    @Test func realFileRepresentationUsesSuggestedNameAndTypeExtension() async throws {
        let provider = NSItemProvider()
        provider.suggestedName = "旅行照片"
        provider.registerDataRepresentation(forTypeIdentifier: UTType.png.identifier, visibility: .all) { completion in
            completion(Data([4, 5, 6]), nil)
            return nil
        }
        let files = try await SharedFiles.receive([item([provider])])
        defer { SharedFiles.cleanUp(files) }
        #expect(files.count == 1)
        #expect(files[0].lastPathComponent == "旅行照片.png")
        #expect(try Data(contentsOf: files[0]) == Data([4, 5, 6]))
    }

    @Test func concreteMediaNameMatchesVendedRepresentationWhileAbstractDataAndTextRemainUntouched() throws {
        let fixture = try ShareFixture(); defer { fixture.clean() }
        let source = try fixture.file("provider-temp.bin", data: Data([41, 42]))
        for (type, suggestedName, expectedName) in [
            (UTType.png, "original.HEIC", "original.png"),
            (UTType.jpeg, "photo.jpg", "photo.jpg"),
            (UTType.jpeg, "photo.JPEG", "photo.JPEG"),
            (UTType.mpeg4Movie, "movie.MOV", "movie.mp4"),
            (UTType.mp3, "audio.wav", "audio.mp3"),
            (UTType.image, "original.HEIC", "original.HEIC"),
            (UTType.data, "document.custom", "document.custom"),
            (UTType.plainText, "notes.custom", "notes.custom")
        ] {
            let copied = try SharedFileCopy.copy(source, to: fixture.root, suggestedName: suggestedName,
                type: type.identifier, prefersSourceName: false, checkCancellation: {})
            let written = try SharedFileCopy.write(Data([41, 42]), to: fixture.root, suggestedName: suggestedName,
                type: type.identifier, checkCancellation: {})
            #expect(copied.lastPathComponent == expectedName)
            #expect(written.lastPathComponent == expectedName)
            #expect(try Data(contentsOf: copied) == Data([41, 42]))
            #expect(try Data(contentsOf: written) == Data([41, 42]))
        }
    }

    @Test func correctingMediaSuffixDoesNotExceedFilesystemNameLimit() throws {
        let fixture = try ShareFixture(); defer { fixture.clean() }
        let source = try fixture.file("temp.bin", data: Data([43]))
        let suggestedName = String(repeating: "a", count: 253) + ".x"
        let copied = try SharedFileCopy.copy(source, to: fixture.root, suggestedName: suggestedName,
            type: UTType.heic.identifier, prefersSourceName: false, checkCancellation: {})
        #expect(copied.lastPathComponent == L10n.tr("共享文件") + ".heic")
        #expect(try Data(contentsOf: copied) == Data([43]))
    }

    @Test func unsafeSuggestedNamesFallBackWithoutCreatingPathsOutsideTheItem() throws {
        let fixture = try ShareFixture(); defer { fixture.clean() }
        let source = try fixture.file("original.png", data: Data([7]))
        for suggested in ["..", "../escape.png", "/tmp/escape.png", "a\\b.png", "a\n.png", "a\0.png", String(repeating: "a", count: 300)] {
            let output = try SharedFileCopy.copy(source, to: fixture.root, suggestedName: suggested,
                                                 type: UTType.png.identifier, prefersSourceName: false, checkCancellation: {})
            #expect(output.lastPathComponent == "original.png")
            #expect(output.deletingLastPathComponent().deletingLastPathComponent() == fixture.root)
            #expect(try Data(contentsOf: output) == Data([7]))
        }
        #expect(try Data(contentsOf: source) == Data([7]))
    }

    @Test func rejectsDirectoriesSymlinksAndFIFOsWithoutWaitingOrLeavingOutput() throws {
        let fixture = try ShareFixture(); defer { fixture.clean() }
        let source = try fixture.file("original.png", data: Data([8]))
        let directory = fixture.sources.appendingPathComponent("folder")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
        let link = fixture.sources.appendingPathComponent("link.png")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: source)
        let fifo = fixture.sources.appendingPathComponent("pipe.png")
        #expect(mkfifo(fifo.path, 0o600) == 0)
        let start = ContinuousClock.now
        for invalid in [directory, link, fifo] {
            #expect(throws: (any Error).self) {
                try SharedFileCopy.copy(invalid, to: fixture.root, suggestedName: nil,
                                        type: UTType.png.identifier, prefersSourceName: true, checkCancellation: {})
            }
        }
        #expect(start.duration(to: .now) < .seconds(5))
        #expect(try FileManager.default.contentsOfDirectory(atPath: fixture.root.path).isEmpty)
        #expect(try Data(contentsOf: source) == Data([8]))
    }

    @Test func cancelledChunkedCopyRemovesPartialOutputAndKeepsItsSource() async throws {
        let fixture = try ShareFixture(); defer { fixture.clean() }
        let original = Data(repeating: 31, count: 2 * 1024 * 1024)
        let source = try fixture.file("large.bin", data: original)
        let root = fixture.root
        let cancelled = await Task.detached {
            var checks = 0
            do {
                _ = try SharedFileCopy.copy(source, to: root, suggestedName: nil, type: UTType.data.identifier,
                                            prefersSourceName: true) {
                    checks += 1
                    if checks == 5 { throw CancellationError() }
                }
                return false
            } catch is CancellationError { return true }
            catch { return false }
        }.value
        #expect(cancelled)
        #expect(try FileManager.default.contentsOfDirectory(atPath: root.path).isEmpty)
        #expect(try Data(contentsOf: source) == original)
    }

    @Test func cancellationWhileProviderNeverCompletesReturnsPromptlyAndLateCallbacksDoNothing() async throws {
        let fixture = try ShareFixture(); defer { fixture.clean() }
        let source = try fixture.file("original.png", data: Data([9]))
        let marker = try fixture.file("prepared-\(UUID()).png", data: Data([1]))
        let markerProvider = NSItemProvider(item: marker as NSURL, typeIdentifier: UTType.fileURL.identifier)
        let provider = ControlledShareProvider()
        let receiving = Task { try await SharedFiles.receive([item([markerProvider, provider])]) }
        await provider.started.wait()
        let stagedRoot = try #require(try rootContainingPreparedFile(marker.lastPathComponent))
        let start = ContinuousClock.now
        receiving.cancel()
        await #expect(throws: CancellationError.self) { try await receiving.value }
        #expect(start.duration(to: .now) < .seconds(5))
        #expect(provider.progress.isCancelled)
        #expect(!FileManager.default.fileExists(atPath: stagedRoot.path))

        await Task.detached {
            provider.deliver(source, error: nil)
            provider.deliver(nil, error: CocoaError(.fileReadUnknown))
            provider.deliver(nil, error: nil)
        }.value
        #expect(!FileManager.default.fileExists(atPath: stagedRoot.path))
        #expect(try Data(contentsOf: source) == Data([9]))
    }

    @Test func representationCopyFinishesBeforeCallbackReturnsAndDuplicateCallbacksAreIgnored() async throws {
        let fixture = try ShareFixture(); defer { fixture.clean() }
        let source = try fixture.file("provided.png", data: Data([10, 11]))
        let provider = ControlledShareProvider()
        provider.suggestedName = "original-name.png"
        let receiving = Task { try await SharedFiles.receive([item([provider])]) }
        await provider.started.wait()
        try await Task.detached {
            provider.deliver(source, error: nil)
            try FileManager.default.removeItem(at: source)
            provider.deliver(nil, error: CocoaError(.fileReadUnknown))
        }.value
        let files = try await receiving.value
        defer { SharedFiles.cleanUp(files) }
        #expect(files.count == 1)
        #expect(files[0].lastPathComponent == "original-name.png")
        #expect(try Data(contentsOf: files[0]) == Data([10, 11]))
    }

    @Test func nilProviderResultFailsOnceAndCleansItsRoot() async throws {
        let fixture = try ShareFixture(); defer { fixture.clean() }
        let marker = try fixture.file("prepared-\(UUID()).png", data: Data([1]))
        let markerProvider = NSItemProvider(item: marker as NSURL, typeIdentifier: UTType.fileURL.identifier)
        let provider = ControlledShareProvider()
        let receiving = Task { try await SharedFiles.receive([item([markerProvider, provider])]) }
        await provider.started.wait()
        let stagedRoot = try #require(try rootContainingPreparedFile(marker.lastPathComponent))
        await Task.detached { provider.deliver(nil, error: nil); provider.deliver(nil, error: CocoaError(.fileReadUnknown)) }.value
        await #expect(throws: (any Error).self) { try await receiving.value }
        #expect(!FileManager.default.fileExists(atPath: stagedRoot.path))
    }

    @Test func cleanupRejectsLookalikeRootsExternalDirectoriesAndSymlinkParents() throws {
        let fixture = try ShareFixture(); defer { fixture.clean() }
        let outside = try fixture.file("keep.txt", data: Data([12]))
        SharedFiles.cleanUp([outside])
        #expect(FileManager.default.fileExists(atPath: outside.path))

        let lookalike = FileManager.default.temporaryDirectory.appendingPathComponent("uPicShare-not-a-uuid-\(UUID())")
        defer { try? FileManager.default.removeItem(at: lookalike) }
        let leaf = lookalike.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: leaf, withIntermediateDirectories: true)
        let fake = leaf.appendingPathComponent("keep.txt")
        try Data([13]).write(to: fake)
        SharedFiles.cleanUp([fake])
        #expect(FileManager.default.fileExists(atPath: fake.path))

        let rootLink = FileManager.default.temporaryDirectory.appendingPathComponent("uPicShare-\(UUID())")
        defer { try? FileManager.default.removeItem(at: rootLink) }
        try FileManager.default.createSymbolicLink(at: rootLink, withDestinationURL: fixture.sources)
        SharedFiles.cleanUp([rootLink.appendingPathComponent(UUID().uuidString).appendingPathComponent("keep.txt")])
        #expect(FileManager.default.fileExists(atPath: outside.path))
        #expect(FileManager.default.fileExists(atPath: rootLink.path))
    }

    private func item(_ providers: [NSItemProvider]) -> NSExtensionItem {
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

private struct ShareFixture {
    let root: URL
    let sources: URL
    init() throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent("uPicShare-\(UUID())", isDirectory: true)
        sources = FileManager.default.temporaryDirectory.appendingPathComponent("UPicShareSources-\(UUID())", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false)
        try FileManager.default.createDirectory(at: sources, withIntermediateDirectories: false)
    }
    func file(_ name: String, data: Data) throws -> URL {
        let url = sources.appendingPathComponent(name); try data.write(to: url); return url
    }
    func clean() { try? FileManager.default.removeItem(at: root); try? FileManager.default.removeItem(at: sources) }
}

private final class ShareTestSignal: @unchecked Sendable {
    private let lock = NSLock()
    private var signalled = false
    private var waiter: CheckedContinuation<Void, Never>?
    func signal() {
        lock.lock(); signalled = true; let waiter = self.waiter; self.waiter = nil; lock.unlock()
        waiter?.resume()
    }
    func wait() async {
        await withCheckedContinuation { continuation in
            lock.lock()
            if signalled { lock.unlock(); continuation.resume() }
            else { waiter = continuation; lock.unlock() }
        }
    }
}

private final class ControlledShareProvider: NSItemProvider, @unchecked Sendable {
    let started = ShareTestSignal()
    let progress = Progress(totalUnitCount: 1)
    private let callbackLock = NSLock()
    private var callback: (@Sendable (URL?, (any Error)?) -> Void)?
    override init() {
        super.init()
        registerFileRepresentation(forTypeIdentifier: UTType.png.identifier, fileOptions: [], visibility: .all) { _ in nil }
    }
    required init?(coder: NSCoder) { fatalError("Not used by tests") }
    override func loadFileRepresentation(forTypeIdentifier typeIdentifier: String,
                                        completionHandler: @escaping @Sendable (URL?, (any Error)?) -> Void) -> Progress {
        callbackLock.withLock { callback = completionHandler }
        started.signal()
        return progress
    }
    var fallbackData: Data?
    override func loadDataRepresentation(forTypeIdentifier typeIdentifier: String,
                                         completionHandler: @escaping @Sendable (Data?, (any Error)?) -> Void) -> Progress {
        completionHandler(typeIdentifier == UTType.png.identifier ? fallbackData : nil, nil)
        return Progress(totalUnitCount: 1)
    }
    func deliver(_ url: URL?, error: (any Error)?) {
        let callback = callbackLock.withLock { self.callback }
        callback?(url, error)
    }
}
