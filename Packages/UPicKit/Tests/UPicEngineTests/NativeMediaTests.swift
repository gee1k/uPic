import CoreGraphics
import Foundation
import ImageIO
import Testing
import UniformTypeIdentifiers
import UPicDomain
@testable import UPicEngine

/// Complements UploadFilesTests' JPEG, alpha, animation, and quality cases with
/// actual HEIC/PNG metadata and the combined, orientation-aware processing path.
struct NativeMediaTests {
    @Test(arguments: ["heic", "png"])
    func defaultOptionsPreserveRealImageBytesAndMetadata(_ suffix: String) throws {
        let fixture = try MediaFixture(suffix: suffix)
        defer { fixture.clean() }
        let before = try fixture.properties(fixture.source)
        #expect(before[kCGImagePropertyGPSDictionary] != nil)
        #expect((before[kCGImagePropertyOrientation] as? NSNumber)?.intValue == 6)
        let staged = try UploadFiles.stage(fixture.source, directory: fixture.staging, id: UUID(), options: .init())
        #expect(try Data(contentsOf: staged) == fixture.original)
        #expect(try fixture.type(staged) == fixture.contentType.identifier)
        let after = try fixture.properties(staged)
        #expect((after[kCGImagePropertyPixelWidth] as? NSNumber)?.intValue == 120)
        #expect((after[kCGImagePropertyPixelHeight] as? NSNumber)?.intValue == 60)
        #expect((after[kCGImagePropertyOrientation] as? NSNumber)?.intValue == 6)
        #expect(after[kCGImagePropertyGPSDictionary] != nil)
        #expect(try Data(contentsOf: fixture.source) == fixture.original)
        #expect(try FileManager.default.contentsOfDirectory(atPath: fixture.staging.path).count == 1)
    }

    @Test(arguments: ["heic", "png"])
    func privacyProcessingRemovesImageMetadataWithoutLosingOrientation(_ suffix: String) throws {
        let fixture = try MediaFixture(suffix: suffix)
        defer { fixture.clean() }
        let before = try fixture.properties(fixture.source)
        // Require the encoder to have written these synthetic markers. A format
        // that silently discarded fixture metadata cannot prove its removal.
        #expect(before[kCGImagePropertyGPSDictionary] != nil)
        #expect((before[kCGImagePropertyExifDictionary] as? [CFString: Any])?[kCGImagePropertyExifUserComment] != nil)
        #expect((before[kCGImagePropertyTIFFDictionary] as? [CFString: Any])?[kCGImagePropertyTIFFImageDescription] != nil)
        let staged = try UploadFiles.stage(fixture.source, directory: fixture.staging, id: UUID(),
                                           options: .init(removeLocation: true))
        let after = try fixture.properties(staged)
        #expect(try fixture.type(staged) == fixture.contentType.identifier)
        #expect(after[kCGImagePropertyGPSDictionary] == nil)
        #expect((after[kCGImagePropertyExifDictionary] as? [CFString: Any])?[kCGImagePropertyExifUserComment] == nil)
        #expect((after[kCGImagePropertyTIFFDictionary] as? [CFString: Any])?[kCGImagePropertyTIFFImageDescription] == nil)
        #expect((after[kCGImagePropertyOrientation] as? NSNumber)?.intValue == 6)
        #expect((after[kCGImagePropertyPixelWidth] as? NSNumber)?.intValue == 120)
        #expect((after[kCGImagePropertyPixelHeight] as? NSNumber)?.intValue == 60)
        #expect(try Data(contentsOf: fixture.source) == fixture.original)
        #expect(try FileManager.default.contentsOfDirectory(atPath: fixture.staging.path).count == 1)
    }

    @Test func HEICConversionWithResizeAndPrivacyAppliesOrientationExactlyOnce() throws {
        let fixture = try MediaFixture(suffix: "heic")
        defer { fixture.clean() }
        let before = try fixture.properties(fixture.source)
        #expect((before[kCGImagePropertyHasAlpha] as? NSNumber)?.boolValue != true)
        let originalSource = try #require(CGImageSourceCreateWithURL(fixture.source as CFURL, nil))
        let originalImage = try #require(CGImageSourceCreateImageAtIndex(originalSource, 0, nil))
        #expect([CGImageAlphaInfo.none, .noneSkipFirst, .noneSkipLast].contains(originalImage.alphaInfo))
        let staged = try UploadFiles.stage(fixture.source, directory: fixture.staging, id: UUID(),
            options: .init(maximumDimension: 40, jpegQuality: 0.8, convertHEICToJPEG: true, removeLocation: true))
        let source = try #require(CGImageSourceCreateWithURL(staged as CFURL, nil))
        let decoded = try #require(CGImageSourceCreateImageAtIndex(source, 0, nil))
        let after = try fixture.properties(staged)
        #expect(CGImageSourceGetType(source) as String? == UTType.jpeg.identifier)
        #expect(staged.pathExtension == "jpg")
        // The source is 120 x 60 with EXIF orientation 6 (90 degrees).
        #expect(decoded.width == 20 && decoded.height == 40)
        #expect((after[kCGImagePropertyOrientation] as? NSNumber)?.intValue == 1)
        #expect(after[kCGImagePropertyGPSDictionary] == nil)
        #expect((after[kCGImagePropertyExifDictionary] as? [CFString: Any])?[kCGImagePropertyExifUserComment] == nil)
        #expect((after[kCGImagePropertyTIFFDictionary] as? [CFString: Any])?[kCGImagePropertyTIFFImageDescription] == nil)
        #expect(decoded.colorSpace?.model == .rgb)
        #expect(try Data(contentsOf: fixture.source) == fixture.original)
        #expect(try FileManager.default.contentsOfDirectory(atPath: fixture.staging.path) == [staged.lastPathComponent])
    }

    @Test func maximumDimensionAboveImageSizeDoesNotUpscaleOrReencodeJPEG() throws {
        let fixture = try MediaFixture(suffix: "jpg")
        defer { fixture.clean() }
        let staged = try UploadFiles.stage(fixture.source, directory: fixture.staging, id: UUID(), options: .init(maximumDimension: 1024))
        #expect(try Data(contentsOf: staged) == fixture.original)
        #expect(try fixture.type(staged) == UTType.jpeg.identifier)
        #expect(try Data(contentsOf: fixture.source) == fixture.original)
    }

    @Test(arguments: [false, true])
    func missingAlphaPropertyFallsBackToOriginalPixels(_ alpha: Bool) throws {
        let fixture = try MediaFixture(suffix: "heic", alpha: alpha)
        defer { fixture.clean() }
        let source = try #require(CGImageSourceCreateWithURL(fixture.source as CFURL, nil))
        var properties = try fixture.properties(fixture.source)
        properties.removeValue(forKey: kCGImagePropertyHasAlpha)
        #expect(try UploadFiles.sourceHasAlpha(source, properties: properties) == alpha)
        if alpha {
            #expect(throws: (any Error).self) {
                try UploadFiles.stage(fixture.source, directory: fixture.staging, id: UUID(),
                    options: .init(maximumDimension: 40, jpegQuality: 0.8, convertHEICToJPEG: true, removeLocation: true))
            }
            #expect(try FileManager.default.contentsOfDirectory(atPath: fixture.staging.path).isEmpty)
        }
        #expect(try Data(contentsOf: fixture.source) == fixture.original)
    }
}

private struct MediaFixture {
    let root: URL
    let source: URL
    let staging: URL
    let contentType: UTType
    let original: Data

    init(suffix: String, alpha: Bool = false) throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent("UPicNativeMedia-\(UUID())")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        source = root.appendingPathComponent("synthetic." + suffix)
        staging = root.appendingPathComponent("staging")
        contentType = suffix == "heic" ? .heic : suffix == "png" ? .png : .jpeg
        let colorSpace = try #require(CGColorSpace(name: CGColorSpace.sRGB))
        let context = try #require(CGContext(data: nil, width: 120, height: 60, bitsPerComponent: 8, bytesPerRow: 480,
            space: colorSpace, bitmapInfo: alpha ? CGImageAlphaInfo.premultipliedLast.rawValue : CGImageAlphaInfo.noneSkipLast.rawValue))
        context.setFillColor(CGColor(red: 0.12, green: 0.35, blue: 0.8, alpha: alpha ? 0.5 : 1))
        context.fill(CGRect(x: 0, y: 0, width: 120, height: 60))
        context.setFillColor(CGColor(red: 1, green: 0.7, blue: 0.1, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: 30, height: 60))
        let image = try #require(context.makeImage())
        let writer = try #require(CGImageDestinationCreateWithURL(source as CFURL, contentType.identifier as CFString, 1, nil))
        CGImageDestinationAddImage(writer, image, [
            kCGImagePropertyOrientation: 6,
            kCGImagePropertyGPSDictionary: [kCGImagePropertyGPSLatitude: 0.0, kCGImagePropertyGPSLatitudeRef: "N",
                                          kCGImagePropertyGPSLongitude: 0.0, kCGImagePropertyGPSLongitudeRef: "E"],
            kCGImagePropertyExifDictionary: [kCGImagePropertyExifUserComment: "Synthetic privacy marker"],
            kCGImagePropertyTIFFDictionary: [kCGImagePropertyTIFFImageDescription: "Generated without user photos"]
        ] as CFDictionary)
        try #require(CGImageDestinationFinalize(writer), "This test requires the native encoder for \(contentType.identifier); unsupported HEIC is a failure, not a skip.")
        original = try Data(contentsOf: source)
    }

    func type(_ file: URL) throws -> String {
        let source = try #require(CGImageSourceCreateWithURL(file as CFURL, nil))
        return try #require(CGImageSourceGetType(source) as String?)
    }
    func properties(_ file: URL) throws -> [CFString: Any] {
        let source = try #require(CGImageSourceCreateWithURL(file as CFURL, nil))
        return try #require(CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any])
    }
    func clean() { try? FileManager.default.removeItem(at: root) }
}
