// Run from the repository root: swift Scripts/generate-photo-fixtures.swift
// Creates only generated, non-sensitive media under .build/MediaFixtures.
import CoreGraphics
import CoreText
import CryptoKit
import Foundation
import ImageIO
import UniformTypeIdentifiers

enum FixtureError: Error { case drawing, encoding(String), verification(String) }
struct FixtureDescription: Codable {
    let filename: String
    let letter: String
    let contentType: String
    let width: Int
    let height: Int
    let byteCount: Int
    let sha256: String
}

let output = URL(fileURLWithPath: FileManager.default.currentDirectoryPath, isDirectory: true)
    .appendingPathComponent(".build/MediaFixtures/PhotosPicker", isDirectory: true)
try FileManager.default.createDirectory(at: output, withIntermediateDirectories: true)
let fixtures: [(String, String, UTType, CGColor)] = [
    ("A", "A-red.png", .png, CGColor(red: 0.75, green: 0.13, blue: 0.17, alpha: 1)),
    ("B", "B-green.jpg", .jpeg, CGColor(red: 0.08, green: 0.44, blue: 0.24, alpha: 1)),
    ("C", "C-blue.heic", .heic, CGColor(red: 0.10, green: 0.29, blue: 0.74, alpha: 1))
]

func centeredText(_ text: String, size: CGFloat, centerY: CGFloat, in context: CGContext) {
    let font = CTFontCreateWithName("Helvetica-Bold" as CFString, size, nil)
    let attributes: [NSAttributedString.Key: Any] = [
        NSAttributedString.Key(kCTFontAttributeName as String): font,
        NSAttributedString.Key(kCTForegroundColorAttributeName as String): CGColor(gray: 1, alpha: 1)
    ]
    let line = CTLineCreateWithAttributedString(NSAttributedString(string: text, attributes: attributes))
    let bounds = CTLineGetBoundsWithOptions(line, .useGlyphPathBounds)
    context.textPosition = CGPoint(x: (900 - bounds.width) / 2 - bounds.minX, y: centerY - bounds.midY)
    CTLineDraw(line, context)
}

var descriptions: [FixtureDescription] = []
for (index, fixture) in fixtures.enumerated() {
    let (letter, filename, type, color) = fixture
    guard let colorSpace = CGColorSpace(name: CGColorSpace.sRGB),
          let context = CGContext(data: nil, width: 900, height: 600, bitsPerComponent: 8, bytesPerRow: 3600,
                                  space: colorSpace, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { throw FixtureError.drawing }
    context.setFillColor(color)
    context.fill(CGRect(x: 0, y: 0, width: 900, height: 600))
    context.setStrokeColor(CGColor(gray: 1, alpha: 0.55))
    context.setLineWidth(4)
    context.stroke(CGRect(x: 28, y: 28, width: 844, height: 544))
    centeredText(letter, size: 340, centerY: 345, in: context)
    centeredText("uPic Photo Fixture \(letter)", size: 40, centerY: 104, in: context)
    centeredText("SYNTHETIC  -  NO PERSONAL DATA", size: 18, centerY: 55, in: context)
    guard let image = context.makeImage() else { throw FixtureError.drawing }
    let file = output.appendingPathComponent(filename)
    guard let writer = CGImageDestinationCreateWithURL(file as CFURL, type.identifier as CFString, 1, nil) else {
        throw FixtureError.encoding(filename)
    }
    CGImageDestinationAddImage(writer, image, [
        kCGImageDestinationLossyCompressionQuality: 0.95,
        kCGImagePropertyOrientation: 1,
        kCGImagePropertyExifDictionary: [kCGImagePropertyExifDateTimeOriginal: "2020:01:0\(index + 1) 12:00:00"],
        kCGImagePropertyTIFFDictionary: [kCGImagePropertyTIFFImageDescription: "Synthetic uPic fixture \(letter)"]
    ] as CFDictionary)
    guard CGImageDestinationFinalize(writer),
          let source = CGImageSourceCreateWithURL(file as CFURL, nil), CGImageSourceGetCount(source) == 1,
          CGImageSourceGetType(source) as String? == type.identifier,
          let decoded = CGImageSourceCreateImageAtIndex(source, 0, nil), decoded.width == 900, decoded.height == 600,
          let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
          properties[kCGImagePropertyGPSDictionary] == nil else { throw FixtureError.verification(filename) }
    let bytes = try Data(contentsOf: file)
    descriptions.append(FixtureDescription(filename: filename, letter: letter, contentType: type.identifier,
        width: decoded.width, height: decoded.height, byteCount: bytes.count,
        sha256: SHA256.hash(data: bytes).map { String(format: "%02x", $0) }.joined()))
}
let encoder = JSONEncoder()
encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
try encoder.encode(descriptions).write(to: output.appendingPathComponent("manifest.json"), options: .atomic)
print("Created and decoded 3 synthetic fixtures at \(output.path). Select C, then A, then B for ordered-picker validation.")
