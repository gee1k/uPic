#!/usr/bin/env swift
// Prepare platform AppIcon assets from the checked-in, opaque brand master.
// This script changes only size, macOS padding and the platform mask.
import AppKit
import CoreGraphics
import ImageIO
import UniformTypeIdentifiers

struct IconSlot {
    let filename: String
    let pixels: Int
    let mac: Bool
    let attributes: [String: String]
}

let repository = URL(fileURLWithPath: #filePath).standardizedFileURL
    .deletingLastPathComponent().deletingLastPathComponent()
let catalog = repository.appendingPathComponent("Apps/Shared/Assets.xcassets", isDirectory: true)
let output = catalog.appendingPathComponent("AppIcon.appiconset", isDirectory: true)
let fileManager = FileManager.default
try fileManager.createDirectory(at: output, withIntermediateDirectories: true)
let colorSpace = CGColorSpace(name: CGColorSpace.sRGB)!

let masterURL = repository.appendingPathComponent("Brand/AppIcon-Master.png")
guard let source = CGImageSourceCreateWithURL(masterURL as CFURL, nil),
      let master = CGImageSourceCreateImageAtIndex(source, 0, nil),
      master.width == master.height else {
    fatalError("Brand/AppIcon-Master.png must be a readable square PNG")
}

func render(_ slot: IconSlot) throws {
    let alpha = slot.mac ? CGImageAlphaInfo.premultipliedLast : .noneSkipLast
    let context = CGContext(data: nil, width: slot.pixels, height: slot.pixels,
                            bitsPerComponent: 8, bytesPerRow: slot.pixels * 4,
                            space: colorSpace, bitmapInfo: alpha.rawValue)!
    let scale = CGFloat(slot.pixels) / 1024
    context.scaleBy(x: scale, y: scale)
    // iOS applies its own mask. macOS needs a padded, rounded tile.
    let inset: CGFloat = slot.mac ? 96 : 0
    let tile = CGRect(x: inset, y: inset, width: 1024 - inset * 2, height: 1024 - inset * 2)
    let radius: CGFloat = slot.mac ? 186 : 0
    let outline = CGPath(roundedRect: tile, cornerWidth: radius, cornerHeight: radius, transform: nil)
    if slot.mac {
        // A restrained platform shadow separates the near-white tile from light backgrounds.
        context.saveGState()
        context.setShadow(offset: CGSize(width: 0, height: -5), blur: 12,
                          color: CGColor(gray: 0, alpha: 0.16))
        context.addPath(outline)
        context.setFillColor(CGColor(gray: 0.97, alpha: 1))
        context.fillPath()
        context.restoreGState()
    }
    context.addPath(outline)
    context.clip()
    context.interpolationQuality = .high
    context.draw(master, in: tile)

    let url = output.appendingPathComponent(slot.filename)
    guard let bitmap = context.makeImage(),
          let destination = CGImageDestinationCreateWithURL(url as CFURL, UTType.png.identifier as CFString, 1, nil)
    else { throw CocoaError(.fileWriteUnknown) }
    CGImageDestinationAddImage(destination, bitmap, nil)
    guard CGImageDestinationFinalize(destination) else { throw CocoaError(.fileWriteUnknown) }
}

var slots = [IconSlot(filename: "AppIcon-iOS-1024.png", pixels: 1024, mac: false,
                      attributes: ["idiom": "universal", "platform": "ios", "size": "1024x1024"])]
for points in [16, 32, 128, 256, 512] {
    for scale in [1, 2] {
        slots.append(IconSlot(filename: "AppIcon-macOS-\(points)@\(scale)x.png", pixels: points * scale, mac: true,
                              attributes: ["idiom": "mac", "size": "\(points)x\(points)", "scale": "\(scale)x"]))
    }
}
for slot in slots { try render(slot) }
let info: [String: Any] = ["author": "uPic", "version": 1]
func writeJSON(_ object: [String: Any], to url: URL) throws {
    var bytes = try JSONSerialization.data(withJSONObject: object, options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes])
    bytes.append(0x0a)
    try bytes.write(to: url, options: .atomic)
}
try writeJSON(["info": info], to: catalog.appendingPathComponent("Contents.json"))
try writeJSON(["info": info, "images": slots.map { slot in
    slot.attributes.merging(["filename": slot.filename]) { _, new in new }
}], to: output.appendingPathComponent("Contents.json"))
print("Generated \(slots.count) AppIcon PNGs in Apps/Shared/Assets.xcassets/AppIcon.appiconset")
