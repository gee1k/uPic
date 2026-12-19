import Darwin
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

    @Test func activeImageOptionsPreserveSVGAndRejectBrokenRasterFiles() throws {
        let root = try directory(); defer { try? FileManager.default.removeItem(at: root) }
        let staging = root.appendingPathComponent("staging")
        let source = root.appendingPathComponent("vector.SVG")
        let svg = Data(#"<svg xmlns="http://www.w3.org/2000/svg"><circle r="3"/></svg>"#.utf8)
        try svg.write(to: source)
        let options = ImageOptions(maximumDimension: 1, jpegQuality: 0.5, removeLocation: true)
        let staged = try UploadFiles.stage(source, directory: staging, id: UUID(), options: options)
        #expect(!UploadFiles.isProcessableImage(source))
        #expect(staged.pathExtension.lowercased() == "svg")
        #expect(try Data(contentsOf: staged) == svg)
        for suffix in ["png", "jpg", "webp", "heic", "gif"] {
            let broken = root.appendingPathComponent("broken.\(suffix)")
            try Data("broken".utf8).write(to: broken)
            #expect(throws: UPicError.self) {
                try UploadFiles.stage(broken, directory: staging, id: UUID(), options: options)
            }
        }
    }

    @Test func multipartReplacesQuotesOnlyInTheWireFilename() throws {
        let root = try directory(); defer { try? FileManager.default.removeItem(at: root) }
        let file = root.appendingPathComponent("27\" Studio Display.png")
        let output = root.appendingPathComponent("request.multipart")
        try Data("payload".utf8).write(to: file)
        let info = try UploadFiles.describe(file, name: file.lastPathComponent)
        for field in ["bad\"field", "bad\\field", "bad\0field"] {
            #expect(throws: UPicError.self) {
                try UploadFiles.multipart(file: file, info: info, body: .init(kind: .multipart, fileField: field),
                                          to: output, boundary: "fixture")
            }
        }
        try UploadFiles.multipart(file: file, info: info, body: .init(kind: .multipart, fileField: "file"),
                                  to: output, boundary: "fixture")
        let body = try String(contentsOf: output, encoding: .utf8)
        #expect(body.contains("filename=\"27_ Studio Display.png\"\r\n"))
        #expect(try String(contentsOf: file, encoding: .utf8) == "payload")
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
        let watcher = PartialWriteCanceller(output: output, maxSize: Self.sparseFileSize) { copying.cancel() }
        await #expect(throws: CancellationError.self) { try await copying.value }
        watcher.finish()
        #expect(watcher.observedPartialWrite, "The test must cancel a real in-progress copy, not merely a task before it starts.")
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
        let watcher = PartialWriteCanceller(output: output, maxSize: Self.sparseFileSize) { composing.cancel() }
        await #expect(throws: CancellationError.self) { try await composing.value }
        watcher.finish()
        #expect(watcher.observedPartialWrite)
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

    @Test func outputFormatsEncodeAVIFJPEGPNGAndWebPFallbackCleanly() throws {
        let root = try directory(); defer { try? FileManager.default.removeItem(at: root) }
        let staging = root.appendingPathComponent("staging")

        // Textured opaque PNG source
        let opaquePNG = root.appendingPathComponent("textured.png")
        try writeImage(image(width: 160, height: 120, alpha: false, textured: true), type: .png, to: opaquePNG)
        let originalPNGSize = Int64(try Data(contentsOf: opaquePNG).count)

        // AVIF conversion with quality produces real AVIF (on Apple ImageIO with AVIF writer) and shrinks bytes
        let avifLow = try UploadFiles.stageWithMetadata(opaquePNG, directory: staging, id: UUID(),
            options: .init(jpegQuality: 0.2, outputFormat: .avif))
        let avifHigh = try UploadFiles.stageWithMetadata(opaquePNG, directory: staging, id: UUID(),
            options: .init(jpegQuality: 0.9, outputFormat: .avif))
        #expect(avifLow.originalByteCount == originalPNGSize)
        #expect(avifLow.stagedByteCount < avifHigh.stagedByteCount)
        #expect(avifLow.stagedByteCount == Int64(try Data(contentsOf: avifLow.url).count))
        #expect(avifLow.md5 == (try UploadFiles.md5(of: avifLow.url)))
        if UploadFiles.supportedDestinationTypes().contains("public.avif") {
            let avifSrc = try #require(CGImageSourceCreateWithURL(avifLow.url as CFURL, nil))
            #expect(CGImageSourceGetType(avifSrc) as String? == "public.avif")
            #expect(avifLow.url.pathExtension == "avif")
        }

        // Transparent PNG -> explicit JPEG flattens transparency onto white (never black)
        let transparentPNG = root.appendingPathComponent("alpha.png")
        try writeImage(image(width: 20, height: 20, alpha: true), type: .png, to: transparentPNG)
        let asJPEG = try UploadFiles.stageWithMetadata(transparentPNG, directory: staging, id: UUID(),
            options: .init(jpegQuality: 0.9, outputFormat: .jpeg))
        let jpegSrc = try #require(CGImageSourceCreateWithURL(asJPEG.url as CFURL, nil))
        #expect(CGImageSourceGetType(jpegSrc) as String? == UTType.jpeg.identifier)
        #expect(asJPEG.url.pathExtension == "jpg")
        let jpegImg = try #require(CGImageSourceCreateImageAtIndex(jpegSrc, 0, nil))
        let inspectCtx = try #require(CGContext(data: nil, width: 20, height: 20, bitsPerComponent: 8, bytesPerRow: 80,
            space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        inspectCtx.draw(jpegImg, in: CGRect(x: 0, y: 0, width: 20, height: 20))
        let px = try #require(inspectCtx.data).assumingMemoryBound(to: UInt8.self)
        // Left half was alpha=0; flattened onto white should be ~255,255,255
        #expect(px[0] > 240 && px[1] > 240 && px[2] > 240)

        // JPEG -> PNG conversion
        let asPNG = try UploadFiles.stageWithMetadata(asJPEG.url, directory: staging, id: UUID(),
            options: .init(outputFormat: .png))
        let pngSrc = try #require(CGImageSourceCreateWithURL(asPNG.url as CFURL, nil))
        #expect(CGImageSourceGetType(pngSrc) as String? == UTType.png.identifier)
        #expect(asPNG.url.pathExtension == "png")

        // WebP request: native when supported, clean fallback (JPEG for opaque, PNG for alpha) otherwise
        let webpFromOpaque = try UploadFiles.stageWithMetadata(opaquePNG, directory: staging, id: UUID(),
            options: .init(jpegQuality: 0.75, outputFormat: .webp))
        let webpOpaqueSrc = try #require(CGImageSourceCreateWithURL(webpFromOpaque.url as CFURL, nil))
        if UploadFiles.supportedDestinationTypes().contains(UTType.webP.identifier) {
            #expect(CGImageSourceGetType(webpOpaqueSrc) as String? == UTType.webP.identifier)
            #expect(webpFromOpaque.url.pathExtension == "webp")
        } else {
            #expect(CGImageSourceGetType(webpOpaqueSrc) as String? == UTType.jpeg.identifier)
            #expect(webpFromOpaque.url.pathExtension == "jpg")
        }

        // Transparent HEIC -> WebP fallback preserves alpha via PNG when ImageIO lacks WebP encoder
        let transparentHEIC = root.appendingPathComponent("alpha.heic")
        try writeImage(image(width: 20, height: 20, alpha: true), type: .heic, to: transparentHEIC)
        let webpFromAlpha = try UploadFiles.stageWithMetadata(transparentHEIC, directory: staging, id: UUID(),
            options: .init(outputFormat: .webp), supportedDestinations: [UTType.jpeg.identifier, UTType.png.identifier])
        let fallbackAlphaSrc = try #require(CGImageSourceCreateWithURL(webpFromAlpha.url as CFURL, nil))
        #expect(CGImageSourceGetType(fallbackAlphaSrc) as String? == UTType.png.identifier)
        #expect(webpFromAlpha.url.pathExtension == "png")

        // Verify target resolver selects native WebP when host supports it, and AVIF->HEIC fallback when AVIF missing
        let nativeWebPTarget = try UploadFiles.resolveOutputTarget(
            options: .init(outputFormat: .webp), sourceType: UTType.png.identifier, sourceExtension: "png",
            isHEIC: false, hasAlpha: { true }, resizing: false,
            supportedDestinations: [UTType.webP.identifier, UTType.jpeg.identifier, UTType.png.identifier])
        #expect(nativeWebPTarget.utTypeIdentifier == UTType.webP.identifier)
        #expect(nativeWebPTarget.fileExtension == "webp")
        #expect(nativeWebPTarget.converting)

        let avifFallbackTarget = try UploadFiles.resolveOutputTarget(
            options: .init(outputFormat: .avif), sourceType: UTType.png.identifier, sourceExtension: "png",
            isHEIC: false, hasAlpha: { false }, resizing: false,
            supportedDestinations: [UTType.heic.identifier, UTType.jpeg.identifier])
        #expect(avifFallbackTarget.utTypeIdentifier == UTType.heic.identifier)
        #expect(avifFallbackTarget.fileExtension == "heic")
    }

    @Test func jsonBase64StreamsArbitraryBinaryPayloadAndHandlesNonMultipleOf3Chunks() throws {
        let root = try directory(); defer { try? FileManager.default.removeItem(at: root) }
        let file = root.appendingPathComponent("blob.bin")
        let output = root.appendingPathComponent("body.json")
        // Cross the 786,432-byte chunk boundary with +5 remainder bytes and binary values
        let payload = Data((0..<(786_432 + 5)).map { UInt8(truncatingIfNeeded: $0 &* 31 &+ 7) })
        try payload.write(to: file)

        try UploadFiles.jsonBase64(
            file: file,
            body: UploadBody(kind: .jsonBase64,
                             fields: ["branch": "main", "message": "upload \"你好\"\nline2", "content": "ignored-collision"],
                             fileField: "content"),
            to: output
        )
        let parsed = try #require(JSONSerialization.jsonObject(with: Data(contentsOf: output)) as? [String: String])
        #expect(parsed["branch"] == "main")
        #expect(parsed["message"] == "upload \"你好\"\nline2")
        let contentB64 = try #require(parsed["content"])
        let decoded = try #require(Data(base64Encoded: contentB64))
        #expect(decoded == payload)
    }

    @Test func extendedRangeRGBAAlphaPNGFlattensCleanlyToJPEG() throws {
        let root = try directory(); defer { try? FileManager.default.removeItem(at: root) }
        let staging = root.appendingPathComponent("staging")
        let extendedSpace = try #require(CGColorSpace(name: CGColorSpace.extendedSRGB))
        #expect(CGColorSpaceUsesExtendedRange(extendedSpace))
        let bitmapInfo = CGBitmapInfo.floatComponents.rawValue | CGImageAlphaInfo.premultipliedLast.rawValue
        let hdrCtx = try #require(CGContext(data: nil, width: 20, height: 20, bitsPerComponent: 32,
            bytesPerRow: 20 * 16, space: extendedSpace, bitmapInfo: bitmapInfo))
        hdrCtx.clear(CGRect(x: 0, y: 0, width: 20, height: 20))
        hdrCtx.setFillColor(CGColor(colorSpace: extendedSpace, components: [0.8, 0.2, 0.4, 0.5])!)
        hdrCtx.fill(CGRect(x: 10, y: 0, width: 10, height: 20))
        let hdrImage = try #require(hdrCtx.makeImage())
        #expect(hdrImage.colorSpace.map(CGColorSpaceUsesExtendedRange) == true)

        let source = root.appendingPathComponent("hdr-alpha.png")
        try writeImage(hdrImage, type: .png, to: source)

        let converted = try UploadFiles.stageWithMetadata(source, directory: staging, id: UUID(),
            options: .init(jpegQuality: 0.9, outputFormat: .jpeg))
        let jpegSrc = try #require(CGImageSourceCreateWithURL(converted.url as CFURL, nil))
        #expect(CGImageSourceGetType(jpegSrc) as String? == UTType.jpeg.identifier)
        #expect(converted.url.pathExtension == "jpg")
        let jpegImg = try #require(CGImageSourceCreateImageAtIndex(jpegSrc, 0, nil))
        let inspectCtx = try #require(CGContext(data: nil, width: 20, height: 20, bitsPerComponent: 8, bytesPerRow: 80,
            space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        inspectCtx.draw(jpegImg, in: CGRect(x: 0, y: 0, width: 20, height: 20))
        let px = try #require(inspectCtx.data).assumingMemoryBound(to: UInt8.self)
        #expect(px[0] > 240 && px[1] > 240 && px[2] > 240)
    }

    @Test func passThroughJPEGQualityRecompressionSkipsBitmapDecodeAndPreservesMetadata() throws {
        let root = try directory(); defer { try? FileManager.default.removeItem(at: root) }
        let staging = root.appendingPathComponent("staging")
        let source = root.appendingPathComponent("photo.jpg")
        try writeImage(image(width: 160, height: 120, textured: true), type: .jpeg, to: source, properties: [
            kCGImagePropertyExifDictionary: [kCGImagePropertyExifUserComment: "keep-in-passthrough"],
            kCGImagePropertyOrientation: 6
        ])

        let passthroughTarget = try UploadFiles.resolveOutputTarget(
            options: .init(jpegQuality: 0.4),
            sourceType: UTType.jpeg.identifier,
            sourceExtension: "jpg",
            isHEIC: false,
            hasAlpha: { false },
            resizing: false,
            supportedDestinations: [UTType.jpeg.identifier]
        )
        #expect(!UploadFiles.requiresBitmapDecode(options: .init(jpegQuality: 0.4), target: passthroughTarget, resizing: false))
        #expect(UploadFiles.requiresBitmapDecode(options: .init(jpegQuality: 0.4, removeLocation: true), target: passthroughTarget, resizing: false))
        #expect(UploadFiles.requiresBitmapDecode(options: .init(maximumDimension: 80, jpegQuality: 0.4), target: passthroughTarget, resizing: true))

        let staged = try UploadFiles.stageWithMetadata(source, directory: staging, id: UUID(), options: .init(jpegQuality: 0.3))
        let afterProps = try properties(staged.url)
        #expect((afterProps[kCGImagePropertyExifDictionary] as? [CFString: Any])?[kCGImagePropertyExifUserComment] as? String == "keep-in-passthrough")
        #expect((afterProps[kCGImagePropertyOrientation] as? NSNumber)?.intValue == 6)
        let described = try UploadFiles.describe(staged.url, name: staged.url.lastPathComponent)
        #expect(staged.md5 == described.md5)
        #expect(staged.sha256 == described.sha256)
        #expect(staged.stagedByteCount == described.size)

        // Inspecting alpha reuses metadata when present and returns the decoded CGImage when absent.
        let alphaPNG = root.appendingPathComponent("inspect-alpha.png")
        try writeImage(image(width: 16, height: 16, alpha: true), type: .png, to: alphaPNG)
        let imgSrc = try #require(CGImageSourceCreateWithURL(alphaPNG as CFURL, [kCGImageSourceShouldCache: false] as CFDictionary))
        let fullProps = try properties(alphaPNG)
        let withMetadata = try UploadFiles.inspectSourceAlpha(imgSrc, properties: fullProps)
        #expect(withMetadata.hasAlpha == true)
        #expect(withMetadata.decodedImage == nil)
        var strippedProps = fullProps
        strippedProps.removeValue(forKey: kCGImagePropertyHasAlpha)
        let withoutMetadata = try UploadFiles.inspectSourceAlpha(imgSrc, properties: strippedProps)
        #expect(withoutMetadata.hasAlpha == true)
        #expect(withoutMetadata.decodedImage != nil)
    }

    @Test func stageWithMetadataComputesSinglePassHashesAndClonesOwnedTempFiles() async throws {
        let root = try directory(); defer { try? FileManager.default.removeItem(at: root) }
        let staging = root.appendingPathComponent("staging")

        // 1. External binary file (streaming copy + single-pass sha256 & md5)
        let payload = Data((0..<128_000).map { UInt8(truncatingIfNeeded: $0 &* 17 &+ 3) })
        let external = root.appendingPathComponent("external.bin")
        try payload.write(to: external)
        let expectedInfo = try UploadFiles.describe(external, name: "external.bin")
        let stagedExternal = try UploadFiles.stageWithMetadata(external, directory: staging, id: UUID(), options: .init())
        #expect(stagedExternal.originalByteCount == Int64(payload.count))
        #expect(stagedExternal.stagedByteCount == Int64(payload.count))
        #expect(stagedExternal.md5 == expectedInfo.md5)
        #expect(stagedExternal.sha256 == expectedInfo.sha256)

        // 2. uPic-owned temporary file (APFS clonefile fast path on same volume)
        let owned = try await TemporaryUploadFiles.write(payload, filename: "owned.bin")
        defer { TemporaryUploadFiles.cleanUp([owned]) }
        let cloneID = UUID()
        let stagedOwned = try UploadFiles.stageWithMetadata(owned, directory: staging, id: cloneID, options: .init())
        #expect(try Data(contentsOf: stagedOwned.url) == payload)
        #expect(stagedOwned.originalByteCount == Int64(payload.count))
        #expect(stagedOwned.stagedByteCount == Int64(payload.count))
        #expect(stagedOwned.md5 == expectedInfo.md5)
        #expect(stagedOwned.sha256 == expectedInfo.sha256)
        let attrs = try FileManager.default.attributesOfItem(atPath: stagedOwned.url.path)
        #expect((attrs[.posixPermissions] as? NSNumber)?.intValue == 0o600)

        // Collision on owned file must not overwrite existing staged file
        #expect(throws: (any Error).self) {
            try UploadFiles.stageWithMetadata(owned, directory: staging, id: cloneID, options: .init())
        }
        #expect(try Data(contentsOf: stagedOwned.url) == payload)
    }

    @Test func bandedAlphaFlatteningPreservesExactDimensionsRowOrderAndWhiteBackground() throws {
        let width = 64, height = 150
        let space = try #require(CGColorSpace(name: CGColorSpace.sRGB))
        let srcCtx = try #require(CGContext(
            data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4,
            space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ))
        srcCtx.clear(CGRect(x: 0, y: 0, width: width, height: height))
        // CGContext origin is bottom-left:
        // Top band (pixel rows 0..<50 -> CG y 100..<150): right half opaque red
        srcCtx.setFillColor(CGColor(colorSpace: space, components: [1, 0, 0, 1])!)
        srcCtx.fill(CGRect(x: width / 2, y: 100, width: width / 2, height: 50))
        // Middle band (pixel rows 50..<100 -> CG y 50..<100): right half 50% alpha green
        srcCtx.setFillColor(CGColor(colorSpace: space, components: [0, 1, 0, 0.5])!)
        srcCtx.fill(CGRect(x: width / 2, y: 50, width: width / 2, height: 50))
        // Bottom band (pixel rows 100..<150 -> CG y 0..<50): right half opaque blue
        srcCtx.setFillColor(CGColor(colorSpace: space, components: [0, 0, 1, 1])!)
        srcCtx.fill(CGRect(x: width / 2, y: 0, width: width / 2, height: 50))
        let srcImage = try #require(srcCtx.makeImage())

        // Force 5 horizontal bands across a height not divisible by maxBandRows.
        let flattened = try UploadFiles.flattenAlphaOntoWhite(srcImage, maxBandRows: 32)
        #expect(flattened.width == width)
        #expect(flattened.height == height)
        #expect(flattened.alphaInfo == .noneSkipLast)

        let inspectCtx = try #require(CGContext(
            data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4,
            space: space, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue
        ))
        inspectCtx.draw(flattened, in: CGRect(x: 0, y: 0, width: width, height: height))
        let px = try #require(inspectCtx.data).assumingMemoryBound(to: UInt8.self)

        func rgb(x: Int, row: Int) -> (UInt8, UInt8, UInt8) {
            let i = (row * width + x) * 4
            return (px[i], px[i + 1], px[i + 2])
        }

        // Check left transparent half -> pure white across top, band seams (31/32, 63/64, 95/96, 127/128), and bottom.
        for row in [0, 2, 31, 32, 63, 64, 95, 96, 127, 128, 149] {
            let left = rgb(x: 4, row: row)
            #expect(left == (255, 255, 255), "Row \(row) transparent pixel must composite to pure white")
        }
        // Top rows (0..<50): right half opaque red
        let topRight = rgb(x: width - 4, row: 10)
        #expect(topRight.0 > 250 && topRight.1 < 5 && topRight.2 < 5)
        let topSeam = rgb(x: width - 4, row: 32)
        #expect(topSeam.0 > 250 && topSeam.1 < 5 && topSeam.2 < 5)
        // Middle rows (50..<100): right half 50% green over white -> ~(128, 255, 128)
        let midRight = rgb(x: width - 4, row: 64)
        #expect((120...136).contains(midRight.0) && midRight.1 > 250 && (120...136).contains(midRight.2))
        // Bottom rows (100..<150): right half opaque blue
        let bottomRight = rgb(x: width - 4, row: 140)
        #expect(bottomRight.0 < 5 && bottomRight.1 < 5 && bottomRight.2 > 250)
    }

    @Test func bandedAlphaFlatteningStreams48MPImageWithinBoundedMemory() throws {
        let root = try directory(); defer { try? FileManager.default.removeItem(at: root) }
        let width = 8000, height = 6000
        let rowBytes = width * 4
        var row = [UInt8](repeating: 0, count: rowBytes)
        for x in (width / 2)..<width {
            let i = x * 4
            row[i] = 102; row[i + 1] = 25; row[i + 2] = 51; row[i + 3] = 128
        }
        final class StreamingAlphaRowSource {
            let row: [UInt8]
            let total: Int
            var offset = 0
            init(row: [UInt8], height: Int) { self.row = row; self.total = row.count * height }
        }
        let rowSource = StreamingAlphaRowSource(row: row, height: height)
        let info = Unmanaged.passRetained(rowSource).toOpaque()
        var callbacks = CGDataProviderSequentialCallbacks(
            version: 0,
            getBytes: { info, dst, count in
                guard let info else { return 0 }
                let src = Unmanaged<StreamingAlphaRowSource>.fromOpaque(info).takeUnretainedValue()
                let avail = min(count, src.total - src.offset)
                guard avail > 0 else { return 0 }
                let out = dst.assumingMemoryBound(to: UInt8.self)
                var copied = 0
                let rowLen = src.row.count
                src.row.withUnsafeBytes { ptr in
                    let base = ptr.baseAddress!.assumingMemoryBound(to: UInt8.self)
                    while copied < avail {
                        let rowOff = (src.offset + copied) % rowLen
                        let chunk = min(avail - copied, rowLen - rowOff)
                        memcpy(out.advanced(by: copied), base.advanced(by: rowOff), chunk)
                        copied += chunk
                    }
                }
                src.offset += avail
                return avail
            },
            skipForward: { info, count in
                guard let info else { return 0 }
                let src = Unmanaged<StreamingAlphaRowSource>.fromOpaque(info).takeUnretainedValue()
                let step = min(Int(count), src.total - src.offset)
                src.offset += step
                return off_t(step)
            },
            rewind: { info in
                guard let info else { return }
                Unmanaged<StreamingAlphaRowSource>.fromOpaque(info).takeUnretainedValue().offset = 0
            },
            releaseInfo: { info in
                guard let info else { return }
                Unmanaged<StreamingAlphaRowSource>.fromOpaque(info).release()
            }
        )
        let provider = try #require(CGDataProvider(sequentialInfo: info, callbacks: &callbacks))
        let space = try #require(CGColorSpace(name: CGColorSpace.sRGB))
        let sourceImage = try #require(CGImage(
            width: width, height: height, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: rowBytes,
            space: space, bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.premultipliedLast.rawValue),
            provider: provider, decode: nil, shouldInterpolate: false, intent: .defaultIntent
        ))

        let output = root.appendingPathComponent("flattened-48mp.jpg")
        try autoreleasepool {
            let flattened = try UploadFiles.flattenAlphaOntoWhite(sourceImage)
            #expect(flattened.width == width)
            #expect(flattened.height == height)
            let writer = try #require(CGImageDestinationCreateWithURL(output as CFURL, UTType.jpeg.identifier as CFString, 1, nil))
            CGImageDestinationAddImage(writer, flattened, [kCGImageDestinationLossyCompressionQuality: 0.75] as CFDictionary)
            #expect(CGImageDestinationFinalize(writer))
        }

        let outProps = try properties(output)
        #expect((outProps[kCGImagePropertyPixelWidth] as? NSNumber)?.intValue == width)
        #expect((outProps[kCGImagePropertyPixelHeight] as? NSNumber)?.intValue == height)
    }

    private static let sparseFileSize: Int64 = 1024 * 1024 * 1024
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

    /// Watches the output file from a dedicated thread and cancels the task the
    /// moment a partial write is visible, avoiding Swift cooperative-pool starvation
    /// under constrained CI CPUs.
    private final class PartialWriteCanceller: @unchecked Sendable {
        private let lock = NSLock()
        private var stopRequested = false
        private var observed = false
        private let finished = DispatchSemaphore(value: 0)

        var observedPartialWrite: Bool { lock.withLock { observed } }

        init(output: URL, maxSize: Int64, cancel: @escaping @Sendable () -> Void) {
            let path = output.path
            let started = DispatchSemaphore(value: 0)
            Thread.detachNewThread {
                started.signal()
                let deadline = ContinuousClock.now.advanced(by: .seconds(15))
                while ContinuousClock.now < deadline {
                    if self.lock.withLock({ self.stopRequested }) { break }
                    var info = stat()
                    if stat(path, &info) == 0, info.st_size >= 1024 * 1024, info.st_size < maxSize {
                        self.lock.withLock { self.observed = true }
                        cancel()
                        break
                    }
                    usleep(1_000)
                }
                self.finished.signal()
            }
            started.wait()
        }

        func finish() {
            lock.withLock { stopRequested = true }
            finished.wait()
        }
    }
}
