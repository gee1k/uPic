import Darwin
import Foundation
import Testing
@testable import UPicEngine

@Suite(.serialized)
struct TemporaryUploadFilesTests {
    @Test func copyPreservesNameBytesAndSourceWhileEqualNamesHaveIndependentDirectories() async throws {
        let fixture = try TemporaryFileFixture()
        defer { fixture.cleanUp() }
        let bytes = Data([0, 1, 2, 127, 255])
        let source = try fixture.file("旅行照片.heic", bytes)
        let first = try await TemporaryUploadFiles.copy(source)
        let second = try await TemporaryUploadFiles.copy(source)
        defer { TemporaryUploadFiles.cleanUp([first, second]) }
        #expect(first.lastPathComponent == "旅行照片.heic")
        #expect(second.lastPathComponent == first.lastPathComponent)
        #expect(first.deletingLastPathComponent() != second.deletingLastPathComponent())
        #expect(try Data(contentsOf: first) == bytes)
        #expect(try Data(contentsOf: second) == bytes)
        #expect(try Data(contentsOf: source) == bytes)
    }

    @Test func suppliedSafeFilenameAndEmptyFilesRemainValid() async throws {
        let fixture = try TemporaryFileFixture()
        defer { fixture.cleanUp() }
        let source = try fixture.file("provider-generated", Data())
        let copied = try await TemporaryUploadFiles.copy(source, filename: "empty.txt")
        let written = try await TemporaryUploadFiles.write(Data(), filename: "empty.txt")
        defer { TemporaryUploadFiles.cleanUp([copied, written]) }
        #expect(copied.lastPathComponent == "empty.txt")
        #expect(written.lastPathComponent == "empty.txt")
        #expect(try Data(contentsOf: copied).isEmpty)
        #expect(try Data(contentsOf: written).isEmpty)
    }

    @Test func rejectsUnsafeNamesWithoutSilentlyTakingTheirBasename() async throws {
        let fixture = try TemporaryFileFixture()
        defer { fixture.cleanUp() }
        let source = try fixture.file("safe.bin", Data([1]))
        for name in ["", " ", ".", "..", "../escape.png", "/tmp/escape.png", "a\\b.png", "a\nb", "a\0b", String(repeating: "x", count: 256)] {
            await #expect(throws: (any Error).self) { try await TemporaryUploadFiles.copy(source, filename: name) }
            await #expect(throws: (any Error).self) { try await TemporaryUploadFiles.write(Data([1]), filename: name) }
        }
    }

    @Test func directoriesLinksAndFIFOsAreRejectedWithoutBlocking() async throws {
        let fixture = try TemporaryFileFixture()
        defer { fixture.cleanUp() }
        let source = try fixture.file("source.bin", Data([1, 2, 3]))
        let link = fixture.directory.appendingPathComponent("link.bin")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: source)
        let fifo = fixture.directory.appendingPathComponent("pipe")
        #expect(mkfifo(fifo.path, 0o600) == 0)
        let started = ContinuousClock.now
        for invalid in [fixture.directory, link, fifo] {
            await #expect(throws: (any Error).self) { try await TemporaryUploadFiles.copy(invalid) }
        }
        #expect(started.duration(to: .now) < .seconds(5))
        #expect(try Data(contentsOf: source) == Data([1, 2, 3]))
    }

    @Test func cancellationAfterWritingSeveralChunksRemovesThePartialCopy() throws {
        let fixture = try TemporaryFileFixture()
        defer { fixture.cleanUp() }
        let bytes = Data(repeating: 42, count: 2 * 1024 * 1024)
        let name = "cancelled-\(UUID()).bin"
        let source = try fixture.file(name, bytes)
        var partialRoots: Set<URL> = []
        var checks = 0
        #expect(throws: CancellationError.self) {
            try TemporaryUploadFiles.copyFile(source, filename: nil) {
                checks += 1
                if checks == 7 {
                    partialRoots = TemporaryFileFixture.importRoots(containing: name)
                    throw CancellationError()
                }
            }
        }
        #expect(checks == 7)
        #expect(partialRoots.count == 1)
        for root in partialRoots { #expect(!FileManager.default.fileExists(atPath: root.path)) }
        #expect(try Data(contentsOf: source) == bytes)
        checks = 0
        #expect(throws: CancellationError.self) {
            try TemporaryUploadFiles.writeData(bytes, filename: name) {
                checks += 1
                if checks == 5 {
                    partialRoots = TemporaryFileFixture.importRoots(containing: name)
                    throw CancellationError()
                }
            }
        }
        #expect(partialRoots.count == 1)
        for root in partialRoots { #expect(!FileManager.default.fileExists(atPath: root.path)) }
    }

    @Test @MainActor func publicAsyncCopyAndWriteInheritCallerCancellation() async throws {
        let fixture = try TemporaryFileFixture()
        defer { fixture.cleanUp() }
        let name = "already-cancelled-\(UUID()).bin"
        let source = try fixture.file(name, Data(repeating: 5, count: 1024 * 1024))
        let copying = Task { @MainActor in try await TemporaryUploadFiles.copy(source) }
        copying.cancel()
        await #expect(throws: CancellationError.self) { try await copying.value }
        let writing = Task { @MainActor in try await TemporaryUploadFiles.write(Data([1, 2]), filename: name) }
        writing.cancel()
        await #expect(throws: CancellationError.self) { try await writing.value }
        #expect(TemporaryFileFixture.importRoots(containing: name).isEmpty)
    }

    @Test @MainActor func mainActorCanCancelWhileThePublicCopyIsActuallyWriting() async throws {
        let fixture = try TemporaryFileFixture()
        defer { fixture.cleanUp() }
        let name = "running-cancellation-\(UUID()).bin"
        let source = try fixture.file(name, Data())
        let sourceSize: UInt64 = 4 * 1024 * 1024 * 1024
        // A sparse file supplies a long copy without allocating a giant Data or
        // filling the disk; cancel as soon as a partial output becomes visible.
        let writer = try FileHandle(forWritingTo: source)
        try writer.truncate(atOffset: sourceSize)
        try writer.close()
        let copying = Task { @MainActor in try await TemporaryUploadFiles.copy(source) }
        var observedRoot: URL?
        let deadline = ContinuousClock.now.advanced(by: .seconds(10))
        while ContinuousClock.now < deadline {
            await Task.yield()
            if let root = TemporaryFileFixture.importRoots(containing: name).first,
               let size = try? root.appendingPathComponent(name).resourceValues(forKeys: [.fileSizeKey]).fileSize,
               size > 0, UInt64(size) < sourceSize {
                observedRoot = root
                break
            }
            try await Task.sleep(for: .milliseconds(1))
        }
        copying.cancel()
        do {
            let copied = try await copying.value
            TemporaryUploadFiles.cleanUp([copied])
            Issue.record("MainActor must be able to cancel the running copy before it completes.")
        } catch is CancellationError {
            // Cancellation is forwarded through @concurrent to the real copy.
        }
        let partialRoot = try #require(observedRoot, "MainActor must observe the file while another executor writes it.")
        #expect(!FileManager.default.fileExists(atPath: partialRoot.path))
        #expect(try source.resourceValues(forKeys: [.fileSizeKey]).fileSize == Int(sourceSize))
    }

    @Test func sourceMutationFailsAndCleansUpInsteadOfReturningTruncatedData() throws {
        let fixture = try TemporaryFileFixture()
        defer { fixture.cleanUp() }
        let name = "changing-\(UUID()).bin"
        let source = try fixture.file(name, Data(repeating: 1, count: 1024 * 1024))
        var partialRoots: Set<URL> = []
        var checks = 0
        #expect(throws: (any Error).self) {
            try TemporaryUploadFiles.copyFile(source, filename: nil) {
                checks += 1
                if checks == 5 {
                    partialRoots = TemporaryFileFixture.importRoots(containing: name)
                    let writer = try FileHandle(forWritingTo: source)
                    try writer.truncate(atOffset: 0)
                    try writer.close()
                }
            }
        }
        #expect(partialRoots.count == 1)
        for root in partialRoots { #expect(!FileManager.default.fileExists(atPath: root.path)) }
    }

    @Test func cleanupOnlyRemovesOwnedDirectoriesAndPreservesSourcesAndLookalikes() async throws {
        let fixture = try TemporaryFileFixture()
        defer { fixture.cleanUp() }
        let source = try fixture.file("original.bin", Data([3, 4]))
        let copied = try await TemporaryUploadFiles.copy(source)
        let badRoot = FileManager.default.temporaryDirectory.appendingPathComponent("uPicImport-not-a-uuid-\(UUID())")
        try FileManager.default.createDirectory(at: badRoot, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: badRoot) }
        let preserved = badRoot.appendingPathComponent("keep.bin")
        try Data([1]).write(to: preserved)
        let linkedRoot = FileManager.default.temporaryDirectory.appendingPathComponent("uPicImport-\(UUID())")
        try FileManager.default.createSymbolicLink(at: linkedRoot, withDestinationURL: fixture.directory)
        defer { try? FileManager.default.removeItem(at: linkedRoot) }
        TemporaryUploadFiles.cleanUp([copied, source, preserved, linkedRoot.appendingPathComponent("original.bin")])
        #expect(!FileManager.default.fileExists(atPath: copied.deletingLastPathComponent().path))
        #expect(try Data(contentsOf: source) == Data([3, 4]))
        #expect(try Data(contentsOf: preserved) == Data([1]))
        #expect(FileManager.default.fileExists(atPath: linkedRoot.path))
    }
}

private struct TemporaryFileFixture {
    let directory: URL
    init() throws {
        directory = FileManager.default.temporaryDirectory.appendingPathComponent("UPicTemporaryFileTests-\(UUID())")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
    }
    func file(_ name: String, _ bytes: Data) throws -> URL {
        let url = directory.appendingPathComponent(name)
        try bytes.write(to: url)
        return url
    }
    func cleanUp() { try? FileManager.default.removeItem(at: directory) }
    static func importRoots(containing name: String) -> Set<URL> {
        let base = FileManager.default.temporaryDirectory
        guard let entries = try? FileManager.default.contentsOfDirectory(atPath: base.path) else { return [] }
        var roots: Set<URL> = []
        for entry in entries where entry.hasPrefix("uPicImport-") {
            let root = base.appendingPathComponent(entry, isDirectory: true)
            if FileManager.default.fileExists(atPath: root.appendingPathComponent(name).path) {
                roots.insert(root)
            }
        }
        return roots
    }
}
