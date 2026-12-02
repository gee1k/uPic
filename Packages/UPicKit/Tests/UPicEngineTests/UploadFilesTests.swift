import Foundation
import Testing
import UPicDomain
import CoreGraphics
import ImageIO
import UniformTypeIdentifiers
@testable import UPicEngine

struct UploadFilesTests {
    private func directory() throws -> URL {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("UPicFilesTests-\(UUID())")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        return root
    }

    private func image(width: Int = 40, height: Int = 20, alpha: Bool = false, textured: Bool = false) throws -> CGImage {
        let context = try #require(CGContext(data: nil, width: width, height: height, bitsPerComponent: 8,
            bytesPerRow: width * 4, space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: alpha ? CGImageAlphaInfo.premultipliedLast.rawValue : CGImageAlphaInfo.noneSkipLast.rawValue))
        if textured {
            let pixels = try #require(context.data).assumingMemoryBound(to: UInt8.self)
            for y in 0..<height { for x in 0..<width {
                let index = (y * width + x) * 4
                pixels[index] = UInt8((x * 73 + y * 11) % 256)
                pixels[index + 1] = UInt8((x * 7 + y * 97) % 256)
                pixels[index + 2] = UInt8((x * 53 + y * 29) % 256)
                pixels[index + 3] = 255
            } }
        } else {
            context.clear(CGRect(x: 0, y: 0, width: width, height: height))
            context.setFillColor(CGColor(red: 0.8, green: 0.2, blue: 0.4, alpha: alpha ? 0.5 : 1))
            context.fill(CGRect(x: alpha ? width / 2 : 0, y: 0, width: alpha ? width / 2 : width, height: height))
        }
        return try #require(context.makeImage())
    }

    private func writeImage(_ image: CGImage, type: UTType, to url: URL, properties: [CFString: Any] = [:]) throws {
        let writer = try #require(CGImageDestinationCreateWithURL(url as CFURL, type.identifier as CFString, 1, nil))
        CGImageDestinationAddImage(writer, image, properties as CFDictionary)
        try #require(CGImageDestinationFinalize(writer))
    }

    private func properties(_ url: URL) throws -> [CFString: Any] {
        let source = try #require(CGImageSourceCreateWithURL(url as CFURL, nil))
        return try #require(CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any])
    }

    @Test func fileDescriptionMatchesPublishedEmptyAndABCChecksums() throws {
        let root = try directory(); defer { try? FileManager.default.removeItem(at: root) }
        let file = root.appendingPathComponent("fixture.txt")
        try Data().write(to: file)
        var info = try UploadFiles.describe(file, name: "fixture.txt")
        #expect(info.size == 0)
        #expect(info.sha256 == "e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855")
        #expect(info.md5 == "d41d8cd98f00b204e9800998ecf8427e")
        try Data("abc".utf8).write(to: file)
        info = try UploadFiles.describe(file, name: "fixture.txt")
        #expect(info.size == 3)
        #expect(info.mimeType == "text/plain")
        #expect(info.sha256 == "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad")
        #expect(info.md5 == "900150983cd24fb0d6963f7d28e17f72")
    }

    @Test func stagingPreservesBinaryBytesAndRejectsDirectoriesAndSymlinks() throws {
        let root = try directory(); defer { try? FileManager.default.removeItem(at: root) }
        let source = root.appendingPathComponent("input.bin")
        let bytes = Data([0, 255, 13, 10, 128, 42])
        try bytes.write(to: source)
        let staging = root.appendingPathComponent("staging")
        let staged = try UploadFiles.stage(source, directory: staging, id: UUID(), options: .init())
        #expect(try Data(contentsOf: staged) == bytes)
        #expect(try Data(contentsOf: source) == bytes)
        #expect(staged != source)
        #expect(throws: (any Error).self) { try UploadFiles.stage(root, directory: staging, id: UUID(), options: .init()) }
        let link = root.appendingPathComponent("link.bin")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: source)
        #expect(throws: (any Error).self) { try UploadFiles.stage(link, directory: staging, id: UUID(), options: .init()) }
        let linkedDirectory = root.appendingPathComponent("linked-stage")
        try FileManager.default.createSymbolicLink(at: linkedDirectory, withDestinationURL: staging)
        #expect(throws: (any Error).self) { try UploadFiles.stage(source, directory: linkedDirectory, id: UUID(), options: .init()) }
        #expect(throws: (any Error).self) {
            try UploadFiles.stage(source, directory: root.appendingPathComponent("staging/../escape"), id: UUID(), options: .init())
        }
    }

    @Test func defaultJPEGBytesStayIdenticalAndPrivacyProcessingRemovesGPSAndDescriptiveMetadata() throws {
        let root = try directory(); defer { try? FileManager.default.removeItem(at: root) }
        let source = root.appendingPathComponent("gps.jpg")
        try writeImage(image(), type: .jpeg, to: source, properties: [
            kCGImagePropertyGPSDictionary: [kCGImagePropertyGPSLatitude: 31.25, kCGImagePropertyGPSLatitudeRef: "N",
                                          kCGImagePropertyGPSLongitude: 121.4, kCGImagePropertyGPSLongitudeRef: "E"],
            kCGImagePropertyExifDictionary: [kCGImagePropertyExifUserComment: "location fixture"],
            kCGImagePropertyIPTCDictionary: [kCGImagePropertyIPTCCity: "Fixture City"],
            kCGImagePropertyOrientation: 6
        ])
        let original = try Data(contentsOf: source)
        #expect(try properties(source)[kCGImagePropertyGPSDictionary] != nil)
        let staging = root.appendingPathComponent("staging")
        let unprocessed = try UploadFiles.stage(source, directory: staging, id: UUID(), options: .init())
        #expect(try Data(contentsOf: unprocessed) == original)
        let processed = try UploadFiles.stage(source, directory: staging, id: UUID(), options: .init(removeLocation: true))
        let result = try properties(processed)
        #expect(result[kCGImagePropertyGPSDictionary] == nil)
        #expect((result[kCGImagePropertyExifDictionary] as? [CFString: Any])?[kCGImagePropertyExifUserComment] == nil)
        #expect((result[kCGImagePropertyIPTCDictionary] as? [CFString: Any])?[kCGImagePropertyIPTCCity] == nil)
        #expect((result[kCGImagePropertyOrientation] as? NSNumber)?.intValue == 6)
        #expect(try Data(contentsOf: source) == original)
        #expect(try FileManager.default.contentsOfDirectory(atPath: staging.path).count == 2)
    }

    @Test func stagingCollisionNeverOverwritesExistingFiles() throws {
        let root = try directory(); defer { try? FileManager.default.removeItem(at: root) }
        let source = root.appendingPathComponent("input.bin"), staging = root.appendingPathComponent("staging")
        let id = UUID()
        try Data([1, 2, 3]).write(to: source)
        let first = try UploadFiles.stage(source, directory: staging, id: id, options: .init())
        try Data([4, 5, 6]).write(to: source)
        #expect(throws: (any Error).self) { try UploadFiles.stage(source, directory: staging, id: id, options: .init()) }
        #expect(try Data(contentsOf: first) == Data([1, 2, 3]))
        #expect(try Data(contentsOf: source) == Data([4, 5, 6]))
        #expect(try FileManager.default.contentsOfDirectory(atPath: staging.path).count == 1)
    }

    @Test func resizingPNGPreservesTransparencyAndUnrelatedJPEGOptionsLeaveBytesUnchanged() throws {
        let root = try directory(); defer { try? FileManager.default.removeItem(at: root) }
        let source = root.appendingPathComponent("transparent.png")
        try writeImage(image(alpha: true), type: .png, to: source)
        let staging = root.appendingPathComponent("staging")
        let untouched = try UploadFiles.stage(source, directory: staging, id: UUID(),
                                             options: .init(jpegQuality: 0.1, convertHEICToJPEG: true))
        #expect(try Data(contentsOf: untouched) == Data(contentsOf: source))
        let resized = try UploadFiles.stage(source, directory: staging, id: UUID(), options: .init(maximumDimension: 10, removeLocation: true))
        let decoder = try #require(CGImageSourceCreateWithURL(resized as CFURL, nil))
        let image = try #require(CGImageSourceCreateImageAtIndex(decoder, 0, nil))
        #expect(image.width == 10 && image.height == 5)
        #expect([CGImageAlphaInfo.first, .last, .premultipliedFirst, .premultipliedLast].contains(image.alphaInfo))
        let context = try #require(CGContext(data: nil, width: 10, height: 5, bitsPerComponent: 8, bytesPerRow: 40,
            space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        context.draw(image, in: CGRect(x: 0, y: 0, width: 10, height: 5))
        let bytes = try #require(context.data).assumingMemoryBound(to: UInt8.self)
        #expect(bytes[3] == 0)
        #expect(bytes[39] > 0 && bytes[39] < 255)
    }

    @Test func animatedImagesStayIntactOrRejectActualProcessingWithoutLeftovers() throws {
        let root = try directory(); defer { try? FileManager.default.removeItem(at: root) }
        let source = root.appendingPathComponent("animated.gif")
        let writer = try #require(CGImageDestinationCreateWithURL(source as CFURL, UTType.gif.identifier as CFString, 2, nil))
        let frame = try image()
        for _ in 0..<2 { CGImageDestinationAddImage(writer, frame, [kCGImagePropertyGIFDictionary: [kCGImagePropertyGIFDelayTime: 0.1]] as CFDictionary) }
        #expect(CGImageDestinationFinalize(writer))
        let staging = root.appendingPathComponent("staging")
        let staged = try UploadFiles.stage(source, directory: staging, id: UUID(), options: .init(jpegQuality: 0.2, convertHEICToJPEG: true))
        #expect(try Data(contentsOf: staged) == Data(contentsOf: source))
        let decoded = try #require(CGImageSourceCreateWithURL(staged as CFURL, nil))
        #expect(CGImageSourceGetCount(decoded) == 2)
        #expect(throws: (any Error).self) {
            try UploadFiles.stage(source, directory: staging, id: UUID(), options: .init(maximumDimension: 10))
        }
        #expect(throws: (any Error).self) {
            try UploadFiles.stage(source, directory: staging, id: UUID(), options: .init(removeLocation: true))
        }
        #expect(try FileManager.default.contentsOfDirectory(atPath: staging.path).count == 1)
    }

    @Test func HEICConversionProducesJPEGAndRejectsTransparentHEIC() throws {
        let root = try directory(); defer { try? FileManager.default.removeItem(at: root) }
        let source = root.appendingPathComponent("opaque.heic")
        try writeImage(image(), type: .heic, to: source)
        let staging = root.appendingPathComponent("staging")
        let converted = try UploadFiles.stage(source, directory: staging, id: UUID(), options: .init(convertHEICToJPEG: true))
        let result = try #require(CGImageSourceCreateWithURL(converted as CFURL, nil))
        #expect(CGImageSourceGetType(result) as String? == UTType.jpeg.identifier)
        let transparent = root.appendingPathComponent("transparent.heic")
        try writeImage(image(alpha: true), type: .heic, to: transparent)
        #expect((try properties(transparent)[kCGImagePropertyHasAlpha] as? NSNumber)?.boolValue == true)
        #expect(throws: (any Error).self) {
            try UploadFiles.stage(transparent, directory: staging, id: UUID(), options: .init(convertHEICToJPEG: true))
        }
        #expect(try FileManager.default.contentsOfDirectory(atPath: staging.path).count == 1)
    }

    @Test func JPEGQualityChangesEncodedSizeAndInvalidImagesLeaveNoStageFiles() throws {
        let root = try directory(); defer { try? FileManager.default.removeItem(at: root) }
        let source = root.appendingPathComponent("textured.jpg")
        try writeImage(image(width: 160, height: 120, textured: true), type: .jpeg, to: source)
        let staging = root.appendingPathComponent("staging")
        let low = try UploadFiles.stage(source, directory: staging, id: UUID(), options: .init(jpegQuality: 0.1))
        let high = try UploadFiles.stage(source, directory: staging, id: UUID(), options: .init(jpegQuality: 0.95))
        #expect(try Data(contentsOf: low).count < Data(contentsOf: high).count)
        #expect(throws: (any Error).self) {
            try UploadFiles.stage(source, directory: staging, id: UUID(), options: .init(maximumDimension: 0))
        }
        let corrupt = root.appendingPathComponent("corrupt.jpg")
        try Data([0xff, 0xd8, 0xff]).write(to: corrupt)
        #expect(throws: (any Error).self) {
            try UploadFiles.stage(corrupt, directory: staging, id: UUID(), options: .init(removeLocation: true))
        }
        #expect(try FileManager.default.contentsOfDirectory(atPath: staging.path).count == 2)
    }

    @Test func multipartPreservesBinaryPayloadAndUsesCRLFWithDeterministicFieldOrder() throws {
        let root = try directory(); defer { try? FileManager.default.removeItem(at: root) }
        let file = root.appendingPathComponent("bytes.bin"), output = root.appendingPathComponent("request.multipart")
        let payload = Data([0, 255, 13, 10, 128, 42]); try payload.write(to: file)
        let info = try UploadFiles.describe(file, name: "bytes.bin")
        try UploadFiles.multipart(file: file, info: info,
            body: .init(kind: .multipart, fields: ["z": "你好\r\nnext", "a": "A+B%"], fileField: "image"), to: output, boundary: "fixture-boundary")
        var expected = Data(("--fixture-boundary\r\nContent-Disposition: form-data; name=\"a\"\r\n\r\nA+B%\r\n" +
            "--fixture-boundary\r\nContent-Disposition: form-data; name=\"z\"\r\n\r\n你好\r\nnext\r\n" +
            "--fixture-boundary\r\nContent-Disposition: form-data; name=\"image\"; filename=\"bytes.bin\"\r\nContent-Type: \(info.mimeType)\r\n\r\n").utf8)
        expected.append(payload); expected.append(Data("\r\n--fixture-boundary--\r\n".utf8))
        #expect(try Data(contentsOf: output) == expected)
    }

    @Test func multipartRejectsFilenameOrFieldHeaderInjectionBeforeWriting() throws {
        let root = try directory(); defer { try? FileManager.default.removeItem(at: root) }
        let file = root.appendingPathComponent("bytes.bin"), output = root.appendingPathComponent("bad.multipart")
        try Data([1]).write(to: file)
        var info = try UploadFiles.describe(file, name: "bytes.bin")
        info.name = "a\"\r\nInjected: true"
        #expect(throws: (any Error).self) {
            try UploadFiles.multipart(file: file, info: info, body: .init(kind: .multipart, fileField: "file"), to: output, boundary: "safe")
        }
        #expect(!FileManager.default.fileExists(atPath: output.path))
        info.name = "bytes.bin"
        #expect(throws: (any Error).self) {
            try UploadFiles.multipart(file: file, info: info, body: .init(kind: .multipart, fields: ["x\r\nInjected": "value"], fileField: "file"), to: output, boundary: "safe")
        }
    }

    @Test func alreadyCancelledOperationsPreserveSourceAndCreateNoOutputs() async throws {
        let root = try directory(); defer { try? FileManager.default.removeItem(at: root) }
        let source = root.appendingPathComponent("source.png")
        try writeImage(image(), type: .png, to: source)
        let original = try Data(contentsOf: source)
        let info = try UploadFiles.describe(source, name: "source.png")
        let staging = root.appendingPathComponent("staging"), multipart = root.appendingPathComponent("body.multipart")

        let hashing = Task.detached {
            withUnsafeCurrentTask { $0?.cancel() }
            return try UploadFiles.describe(source, name: "source.png")
        }
        await #expect(throws: CancellationError.self) { try await hashing.value }
        let copying = Task.detached {
            withUnsafeCurrentTask { $0?.cancel() }
            return try UploadFiles.stage(source, directory: staging, id: UUID(), options: .init(removeLocation: true))
        }
        await #expect(throws: CancellationError.self) { try await copying.value }
        let composing = Task.detached {
            withUnsafeCurrentTask { $0?.cancel() }
            try UploadFiles.multipart(file: source, info: info, body: .init(kind: .multipart, fileField: "file"),
                                      to: multipart, boundary: "fixture")
        }
        await #expect(throws: CancellationError.self) { try await composing.value }
        let thumbnail = await Task.detached {
            withUnsafeCurrentTask { $0?.cancel() }
            return UploadFiles.thumbnail(source)
        }.value
        #expect(thumbnail == nil)
        #expect(!FileManager.default.fileExists(atPath: staging.path))
        #expect(!FileManager.default.fileExists(atPath: multipart.path))
        #expect(try Data(contentsOf: source) == original)
    }

    @Test func cancellingStagingAfterPartialWriteRemovesOnlyItsOutput() async throws {
        let root = try directory(); defer { try? FileManager.default.removeItem(at: root) }
        let source = try largeSparseFile(in: root)
        let staging = root.appendingPathComponent("staging"), id = UUID()
        let output = staging.appendingPathComponent(id.uuidString).appendingPathExtension("bin")
        let copying = Task.detached {
            try UploadFiles.stage(source, directory: staging, id: id, options: .init())
        }
        let observedPartialWrite = await waitForPartialWrite(output)
        copying.cancel()
        await #expect(throws: CancellationError.self) { try await copying.value }
        #expect(observedPartialWrite, "The test must cancel a real in-progress copy, not merely a task before it starts.")
        #expect(!FileManager.default.fileExists(atPath: output.path))
        #expect(try FileManager.default.contentsOfDirectory(atPath: staging.path).isEmpty)
        try assertSparseSourcePreserved(source)
    }

    @Test func cancellingMultipartAfterPartialWriteRemovesOnlyItsOutput() async throws {
        let root = try directory(); defer { try? FileManager.default.removeItem(at: root) }
        let source = try largeSparseFile(in: root), output = root.appendingPathComponent("body.multipart")
        let info = UploadFileInfo(name: "source.bin", size: Self.sparseFileSize, mimeType: "application/octet-stream", sha256: "", md5: "")
        let composing = Task.detached {
            try UploadFiles.multipart(file: source, info: info, body: .init(kind: .multipart, fileField: "file"),
                                      to: output, boundary: "fixture")
        }
        let observedPartialWrite = await waitForPartialWrite(output)
        composing.cancel()
        await #expect(throws: CancellationError.self) { try await composing.value }
        #expect(observedPartialWrite)
        #expect(!FileManager.default.fileExists(atPath: output.path))
        try assertSparseSourcePreserved(source)
    }

    @Test func multipartSourceFailuresRemoveNewOutputButCollisionsPreserveExistingFiles() throws {
        let root = try directory(); defer { try? FileManager.default.removeItem(at: root) }
        let missing = root.appendingPathComponent("missing.bin"), output = root.appendingPathComponent("body.multipart")
        let info = UploadFileInfo(name: "source.bin", size: 1, mimeType: "application/octet-stream", sha256: "", md5: "")
        let body = UploadBody(kind: .multipart, fileField: "file")
        #expect(throws: (any Error).self) {
            try UploadFiles.multipart(file: missing, info: info, body: body, to: output, boundary: "fixture")
        }
        #expect(!FileManager.default.fileExists(atPath: output.path), "Failure to open the reader must remove the already-created output.")
        #expect(throws: (any Error).self) {
            try UploadFiles.multipart(file: root, info: info, body: body, to: output, boundary: "fixture")
        }
        #expect(!FileManager.default.fileExists(atPath: output.path), "A later read failure must also remove the partial form.")

        let original = Data("existing-file-must-survive".utf8)
        try original.write(to: output)
        #expect(throws: (any Error).self) {
            try UploadFiles.multipart(file: missing, info: info, body: body, to: output, boundary: "fixture")
        }
        #expect(try Data(contentsOf: output) == original)
        let link = root.appendingPathComponent("linked.multipart")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: output)
        #expect(throws: (any Error).self) {
            try UploadFiles.multipart(file: output, info: info, body: body, to: link, boundary: "fixture")
        }
        #expect(try FileManager.default.destinationOfSymbolicLink(atPath: link.path) == output.path)
        #expect(try Data(contentsOf: output) == original)
    }

    @Test func imageProcessingCollisionPreservesSourceAndExistingProcessedOutput() throws {
        let root = try directory(); defer { try? FileManager.default.removeItem(at: root) }
        let source = root.appendingPathComponent("source.png"), staging = root.appendingPathComponent("staging")
        try writeImage(image(), type: .png, to: source)
        let original = try Data(contentsOf: source), id = UUID()
        try FileManager.default.createDirectory(at: staging, withIntermediateDirectories: true)
        let existing = staging.appendingPathComponent(id.uuidString).appendingPathExtension("processed.png")
        let sentinel = Data("another-output".utf8); try sentinel.write(to: existing)
        #expect(throws: (any Error).self) {
            try UploadFiles.stage(source, directory: staging, id: id, options: .init(removeLocation: true))
        }
        #expect(try Data(contentsOf: source) == original)
        #expect(try Data(contentsOf: existing) == sentinel)
        #expect(try FileManager.default.contentsOfDirectory(atPath: staging.path) == [existing.lastPathComponent])
    }

    private static let sparseFileSize: Int64 = 256 * 1024 * 1024
    private static let sparseMarker = Data("uPic-cancellation-fixture".utf8)

    private func largeSparseFile(in root: URL) throws -> URL {
        let source = root.appendingPathComponent("large.bin")
        try Self.sparseMarker.write(to: source)
        let handle = try FileHandle(forWritingTo: source)
        defer { try? handle.close() }
        try handle.truncate(atOffset: UInt64(Self.sparseFileSize))
        try handle.seek(toOffset: UInt64(Self.sparseFileSize - Int64(Self.sparseMarker.count)))
        try handle.write(contentsOf: Self.sparseMarker)
        return source
    }

    private func assertSparseSourcePreserved(_ source: URL) throws {
        let handle = try FileHandle(forReadingFrom: source)
        defer { try? handle.close() }
        #expect(try handle.seekToEnd() == UInt64(Self.sparseFileSize))
        try handle.seek(toOffset: 0)
        #expect(try handle.read(upToCount: Self.sparseMarker.count) == Self.sparseMarker)
        try handle.seek(toOffset: UInt64(Self.sparseFileSize - Int64(Self.sparseMarker.count)))
        #expect(try handle.read(upToCount: Self.sparseMarker.count) == Self.sparseMarker)
    }

    private func waitForPartialWrite(_ output: URL) async -> Bool {
        let deadline = ContinuousClock.now.advanced(by: .seconds(5))
        while ContinuousClock.now < deadline {
            if let attributes = try? FileManager.default.attributesOfItem(atPath: output.path),
               let size = attributes[.size] as? NSNumber,
               size.int64Value >= 1024 * 1024, size.int64Value < Self.sparseFileSize { return true }
            try? await Task.sleep(for: .milliseconds(1))
        }
        return false
    }
}
