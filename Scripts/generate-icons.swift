#!/usr/bin/env swift
// Prepare all platform icon assets from the original uPic cloud master artwork
// (Brand/Sources/uPic-Cloud-Original.png), keeping AppIcon, Store assets, Finder right-click
// menu, and in-app brand marks 100% consistent with Apps/Shared/AppIcon.icon.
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
let finderCatalog = repository.appendingPathComponent("Extensions/macOSFinder/Assets.xcassets", isDirectory: true)
let finderIconSet = finderCatalog.appendingPathComponent("FinderMenuIcon.imageset", isDirectory: true)
let widgetCatalog = repository.appendingPathComponent("Extensions/iOSWidgets/Assets.xcassets", isDirectory: true)
let widgetBrandSet = widgetCatalog.appendingPathComponent("WidgetBrandCloud.imageset", isDirectory: true)
let uiResources = repository.appendingPathComponent("Packages/UPicKit/Sources/UPicUI/Resources", isDirectory: true)
let fileManager = FileManager.default
try fileManager.createDirectory(at: output, withIntermediateDirectories: true)
try fileManager.createDirectory(at: finderIconSet, withIntermediateDirectories: true)
try fileManager.createDirectory(at: widgetBrandSet, withIntermediateDirectories: true)
try fileManager.createDirectory(at: uiResources, withIntermediateDirectories: true)
let colorSpace = CGColorSpace(name: CGColorSpace.sRGB)!

let cloudURL = repository.appendingPathComponent("Brand/Sources/uPic-Cloud-Original.png")
guard let source = CGImageSourceCreateWithURL(cloudURL as CFURL, nil),
      let cloud = CGImageSourceCreateImageAtIndex(source, 0, nil),
      cloud.width == cloud.height else {
    fatalError("Brand/Sources/uPic-Cloud-Original.png must be a readable square PNG")
}

func savePNG(_ image: CGImage, to url: URL) throws {
    guard let destination = CGImageDestinationCreateWithURL(url as CFURL, UTType.png.identifier as CFString, 1, nil)
    else { throw CocoaError(.fileWriteUnknown) }
    CGImageDestinationAddImage(destination, image, nil)
    guard CGImageDestinationFinalize(destination) else { throw CocoaError(.fileWriteUnknown) }
}

func writeJSON(_ object: [String: Any], to url: URL) throws {
    var bytes = try JSONSerialization.data(withJSONObject: object, options: [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes])
    bytes.append(0x0a)
    try bytes.write(to: url, options: .atomic)
}

// 1. Render opaque 1024x1024 master matching Apps/Shared/AppIcon.icon
//    (pure white fill, 0.85 scale, subtle neutral shadow and optical centering).
let masterContext = CGContext(data: nil, width: 1024, height: 1024,
                              bitsPerComponent: 8, bytesPerRow: 1024 * 4,
                              space: colorSpace, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
masterContext.setFillColor(CGColor(gray: 1.0, alpha: 1.0))
masterContext.fill(CGRect(x: 0, y: 0, width: 1024, height: 1024))
masterContext.interpolationQuality = .high
do {
    let scaled: CGFloat = 1024 * 0.85
    let originX = (1024 - scaled) / 2 + 3
    let originY = (1024 - scaled) / 2 + 12
    masterContext.saveGState()
    masterContext.setShadow(offset: CGSize(width: 0, height: -8), blur: 18,
                            color: CGColor(gray: 0, alpha: 0.14))
    masterContext.draw(cloud, in: CGRect(x: originX, y: originY, width: scaled, height: scaled))
    masterContext.restoreGState()
}
guard let master = masterContext.makeImage() else { fatalError("Failed to create master icon image") }
try savePNG(master, to: repository.appendingPathComponent("Brand/AppIcon-Master.png"))

// Sync Store marketing icons if present.
for storeRelPath in ["Store/2.0.0/assets/app-icon-1024.png"] {
    let url = repository.appendingPathComponent(storeRelPath)
    if fileManager.fileExists(atPath: url.deletingLastPathComponent().path) {
        try savePNG(master, to: url)
    }
}

// 2. Render fallback AppIcon.appiconset for iOS and macOS.
func renderAppIcon(_ slot: IconSlot) throws {
    let alpha = slot.mac ? CGImageAlphaInfo.premultipliedLast : .noneSkipLast
    let context = CGContext(data: nil, width: slot.pixels, height: slot.pixels,
                            bitsPerComponent: 8, bytesPerRow: slot.pixels * 4,
                            space: colorSpace, bitmapInfo: alpha.rawValue)!
    let scale = CGFloat(slot.pixels) / 1024
    context.scaleBy(x: scale, y: scale)
    let inset: CGFloat = slot.mac ? 96 : 0
    let tile = CGRect(x: inset, y: inset, width: 1024 - inset * 2, height: 1024 - inset * 2)
    let radius: CGFloat = slot.mac ? 186 : 0
    let outline = CGPath(roundedRect: tile, cornerWidth: radius, cornerHeight: radius, transform: nil)
    if slot.mac {
        context.saveGState()
        context.setShadow(offset: CGSize(width: 0, height: -5), blur: 12,
                          color: CGColor(gray: 0, alpha: 0.16))
        context.addPath(outline)
        context.setFillColor(CGColor(gray: 1.0, alpha: 1.0))
        context.fillPath()
        context.restoreGState()
    }
    context.addPath(outline)
    context.clip()
    context.interpolationQuality = .high
    context.draw(master, in: tile)

    guard let bitmap = context.makeImage() else { throw CocoaError(.fileWriteUnknown) }
    try savePNG(bitmap, to: output.appendingPathComponent(slot.filename))
}

var slots = [IconSlot(filename: "AppIcon-iOS-1024.png", pixels: 1024, mac: false,
                      attributes: ["idiom": "universal", "platform": "ios", "size": "1024x1024"])]
for points in [16, 32, 128, 256, 512] {
    for scale in [1, 2] {
        slots.append(IconSlot(filename: "AppIcon-macOS-\(points)@\(scale)x.png", pixels: points * scale, mac: true,
                              attributes: ["idiom": "mac", "size": "\(points)x\(points)", "scale": "\(scale)x"]))
    }
}
for slot in slots { try renderAppIcon(slot) }

let info: [String: Any] = ["author": "uPic", "version": 1]
try writeJSON(["info": info], to: catalog.appendingPathComponent("Contents.json"))
try writeJSON(["info": info, "images": slots.map { slot in
    slot.attributes.merging(["filename": slot.filename]) { _, new in new }
}], to: output.appendingPathComponent("Contents.json"))

// 3. Render crisp transparent colorful Finder right-click menu icons (16pt @1x/@2x for macOS).
try? fileManager.removeItem(at: finderIconSet.appendingPathComponent("FinderMenuIcon@3x.png"))
var finderImages: [[String: String]] = []
for scale in [1, 2] {
    let pixels = 16 * scale
    let ctx = CGContext(data: nil, width: pixels, height: pixels,
                        bitsPerComponent: 8, bytesPerRow: pixels * 4,
                        space: colorSpace, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
    ctx.interpolationQuality = .high
    ctx.draw(cloud, in: CGRect(x: 0, y: 0, width: pixels, height: pixels))
    let filename = scale == 1 ? "FinderMenuIcon.png" : "FinderMenuIcon@\(scale)x.png"
    guard let bitmap = ctx.makeImage() else { throw CocoaError(.fileWriteUnknown) }
    try savePNG(bitmap, to: finderIconSet.appendingPathComponent(filename))
    finderImages.append(["filename": filename, "idiom": "mac", "scale": "\(scale)x"])
}
try writeJSON(["info": info], to: finderCatalog.appendingPathComponent("Contents.json"))
try writeJSON(["info": info, "images": finderImages], to: finderIconSet.appendingPathComponent("Contents.json"))

// 4. Render 512x512 transparent cloud artwork for UPicUI in-app brand marks (iOS, iPadOS & macOS).
let uiCloudCtx = CGContext(data: nil, width: 512, height: 512,
                           bitsPerComponent: 8, bytesPerRow: 512 * 4,
                           space: colorSpace, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
uiCloudCtx.interpolationQuality = .high
uiCloudCtx.draw(cloud, in: CGRect(x: 0, y: 0, width: 512, height: 512))
guard let uiCloud = uiCloudCtx.makeImage() else { throw CocoaError(.fileWriteUnknown) }
try savePNG(uiCloud, to: uiResources.appendingPathComponent("UPicBrandCloud.png"))

// 5. Render compact transparent cloud icons (48pt @2x/@3x) for iOS Widgets & Live Activities.
var widgetBrandImages: [[String: String]] = []
for scale in [2, 3] {
    let pixels = 48 * scale
    let ctx = CGContext(data: nil, width: pixels, height: pixels,
                        bitsPerComponent: 8, bytesPerRow: pixels * 4,
                        space: colorSpace, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
    ctx.interpolationQuality = .high
    ctx.draw(cloud, in: CGRect(x: 0, y: 0, width: pixels, height: pixels))
    let filename = "WidgetBrandCloud@\(scale)x.png"
    guard let bitmap = ctx.makeImage() else { throw CocoaError(.fileWriteUnknown) }
    try savePNG(bitmap, to: widgetBrandSet.appendingPathComponent(filename))
    widgetBrandImages.append(["filename": filename, "idiom": "universal", "scale": "\(scale)x"])
}
try writeJSON(["info": info], to: widgetCatalog.appendingPathComponent("Contents.json"))
try writeJSON(["info": info, "images": widgetBrandImages], to: widgetBrandSet.appendingPathComponent("Contents.json"))

print("Generated AppIcon (\(slots.count) PNGs), FinderMenuIcon (2 scales), WidgetBrandCloud (2 scales), Store icons, and UPicBrandCloud.png")
