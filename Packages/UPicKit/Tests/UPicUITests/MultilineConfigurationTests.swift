import Foundation
import Testing
@testable import UPicUI

struct MultilineConfigurationTests {
    @Test func preservesLFAndCRLFIncludingLeadingSpacesAndTrailingNewlines() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        for text in ["  first\nsecond\n", "  first\r\nsecond\r\n"] {
            let source = root.appendingPathComponent("input.pem")
            try Data(text.utf8).write(to: source)
            let imported = try await MultilineConfigurationText.read(source)
            #expect(Array(imported.utf8) == Array(text.utf8))
        }
    }

    @Test func rejectsInvalidEncodingAndOversizedImportsWithoutTruncation() throws {
        #expect(throws: MultilineConfigurationText.ImportError.self) {
            try MultilineConfigurationText.decode(Data([0xFF, 0xFE, 0xFF]))
        }
        let maximum = Data(repeating: 0x61, count: MultilineConfigurationText.maximumBytes)
        #expect(try MultilineConfigurationText.decode(maximum).utf8.count == maximum.count)
        #expect(throws: MultilineConfigurationText.ImportError.self) {
            try MultilineConfigurationText.decode(maximum + Data([0x61]))
        }
    }

    @Test func cancelledImportAndDirectoriesProduceNoValue() async throws {
        let cancelled = Task {
            withUnsafeCurrentTask { $0?.cancel() }
            return try await MultilineConfigurationText.read(FileManager.default.temporaryDirectory)
        }
        do {
            _ = try await cancelled.value
            Issue.record("Cancelled import unexpectedly returned text")
        } catch is CancellationError { }
        await #expect(throws: MultilineConfigurationText.ImportError.self) {
            try await MultilineConfigurationText.read(FileManager.default.temporaryDirectory)
        }
    }

    @Test func readsCompleteBoundedFilesAndRejectsAnExtraByte() async throws {
        let source = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: source) }
        let data = Data(repeating: 0x61, count: MultilineConfigurationText.maximumBytes)
        try data.write(to: source)
        #expect(try await MultilineConfigurationText.read(source).utf8.count == data.count)
        try (data + Data([0x61])).write(to: source)
        await #expect(throws: MultilineConfigurationText.ImportError.self) {
            try await MultilineConfigurationText.read(source)
        }
    }
}
