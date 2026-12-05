import CoreGraphics
import CryptoKit
import Foundation
import ImageIO
import Testing
import UniformTypeIdentifiers
@testable import UPicUI
#if os(macOS)
import AppKit
#else
import UIKit
#endif

@Suite(.serialized)
struct ClipboardImagePayloadTests {
    @Test(arguments: [UTType.jpeg, .heic, .gif, .png])
    func originalEncodedBytesAndDetectedFormatArePreserved(_ type: UTType) async throws {
        let count = type == .gif ? 2 : 1
        let bytes = try encoded(type, frames: count)
        let result = try #require(try await ClipboardImagePayload.select(from: [.init(declaredType: type.identifier, data: bytes)]))
        #expect(result.data == bytes)
        #expect(result.typeIdentifier == type.identifier)
        #expect(result.fileExtension == type.preferredFilenameExtension)
        #expect(result.frameCount == count)
        let source = try #require(CGImageSourceCreateWithData(result.data as CFData, nil))
        #expect(CGImageSourceGetCount(source) == count)
        if count == 2 {
            #expect(CGImageSourceCreateImageAtIndex(source, 1, nil) != nil)
        }
    }

    @Test(arguments: [UTType.jpeg, .heic, .gif])
    func encodedOriginalWinsOverPNGAndTIFFAlternatives(_ originalType: UTType) async throws {
        let original = try encoded(originalType, frames: originalType == .gif ? 2 : 1)
        let result = try #require(try await ClipboardImagePayload.select(from: [
            .init(declaredType: UTType.png.identifier, data: try encoded(.png)),
            .init(declaredType: UTType.tiff.identifier, data: try encoded(.tiff)),
            .init(declaredType: originalType.identifier, data: original)
        ]))
        #expect(result.data == original)
        #expect(result.typeIdentifier == originalType.identifier)
    }

    @Test func actualImageTypeOverridesIncorrectDeclaredType() async throws {
        let jpeg = try encoded(.jpeg)
        let result = try #require(try await ClipboardImagePayload.select(from: [.init(declaredType: UTType.png.identifier, data: jpeg)]))
        #expect(result.data == jpeg)
        #expect(result.typeIdentifier == UTType.jpeg.identifier)
        #expect(result.fileExtension == UTType.jpeg.preferredFilenameExtension)
    }

    @Test func corruptOriginalIsNotHiddenByAValidConvertedPreview() async throws {
        let preview = try encoded(.png)
        await #expect(throws: ClipboardImagePayload.ReadError.self) {
            try await ClipboardImagePayload.select(from: [
                .init(declaredType: UTType.png.identifier, data: preview),
                .init(declaredType: UTType.jpeg.identifier, data: Data("broken JPEG".utf8))
            ])
        }
        await #expect(throws: ClipboardImagePayload.ReadError.self) {
            try await ClipboardImagePayload.select(from: [.init(declaredType: UTType.heic.identifier, data: nil)])
        }
        let gif = try encoded(.gif, frames: 2)
        await #expect(throws: ClipboardImagePayload.ReadError.self) {
            try await ClipboardImagePayload.select(from: [.init(declaredType: UTType.gif.identifier, data: Data(gif.prefix(20)))])
        }
    }

    @Test func noImageRepresentationIsDistinctFromDamagedImageData() async throws {
        #expect(try await ClipboardImagePayload.select(from: []) == nil)
        #expect(try await ClipboardImagePayload.select(from: [.init(declaredType: UTType.utf8PlainText.identifier,
            data: Data("synthetic plain text".utf8))]) == nil)
        await #expect(throws: ClipboardImagePayload.ReadError.self) {
            try await ClipboardImagePayload.select(from: [.init(declaredType: UTType.png.identifier, data: Data())])
        }
    }

    @Test func lazyCaptureRanksUTIsFirstAndAvoidsEagerTIFFOrPNGMaterialization() throws {
        var fetched: [String] = []
        let heicResult = try ClipboardImagePayload.captureRepresentations(
            advertisedTypes: [UTType.tiff.identifier, UTType.png.identifier, UTType.heic.identifier]
        ) { type in
            fetched.append(type)
            return Data([1, 2, 3])
        }
        #expect(fetched == [UTType.heic.identifier])
        #expect(heicResult.map(\.declaredType) == [UTType.heic.identifier])

        fetched.removeAll()
        let pngResult = try ClipboardImagePayload.captureRepresentations(
            advertisedTypes: [UTType.tiff.identifier, UTType.png.identifier, UTType.image.identifier]
        ) { type in
            fetched.append(type)
            return Data([4, 5, 6])
        }
        #expect(fetched == [UTType.png.identifier])
        #expect(pngResult.map(\.declaredType) == [UTType.png.identifier])

        fetched.removeAll()
        let webpAndJPEG = try ClipboardImagePayload.captureRepresentations(
            advertisedTypes: [UTType.tiff.identifier, UTType.png.identifier, UTType.jpeg.identifier, UTType.webP.identifier]
        ) { type in
            fetched.append(type)
            return Data([7, 8, 9])
        }
        #expect(fetched == [UTType.jpeg.identifier, UTType.webP.identifier])
        #expect(webpAndJPEG.map(\.declaredType) == [UTType.jpeg.identifier, UTType.webP.identifier])
    }

    #if os(macOS)
    @Test @MainActor func nativePrivatePasteboardUsesFirstImageItemAndPreservesItsJPEG() async throws {
        let board = NSPasteboard(name: .init("uPic.ClipboardImagePayloadTests.\(UUID())"))
        defer { board.releaseGlobally() }
        let jpeg = try encoded(.jpeg)
        let first = NSPasteboardItem()
        first.setData(try encoded(.png), forType: .png)
        first.setData(jpeg, forType: .init(UTType.jpeg.identifier))
        let second = NSPasteboardItem()
        second.setData(try encoded(.gif, frames: 2), forType: .init(UTType.gif.identifier))
        #expect(board.writeObjects([first, second]))
        let result = try #require(try await ClipboardImagePayload.readMac(from: board))
        #expect(result.data == jpeg)
        #expect(result.typeIdentifier == UTType.jpeg.identifier)
        #expect(result.frameCount == 1)
    }

    @Test @MainActor func nativePrivatePasteboardNeverSkipsItsCorruptFirstImage() async throws {
        let board = NSPasteboard(name: .init("uPic.ClipboardImagePayloadTests.\(UUID())"))
        defer { board.releaseGlobally() }
        let first = NSPasteboardItem()
        first.setData(Data("corrupt image".utf8), forType: .png)
        let second = NSPasteboardItem()
        second.setData(try encoded(.jpeg), forType: .init(UTType.jpeg.identifier))
        #expect(board.writeObjects([first, second]))
        await #expect(throws: ClipboardImagePayload.ReadError.self) { try await ClipboardImagePayload.readMac(from: board) }
    }

    @Test @MainActor func macPasteboardCaptureLazilyMaterializesOnlyHighestPriorityUTI() async throws {
        final class TrackingDataProvider: NSObject, NSPasteboardItemDataProvider {
            let payloads: [NSPasteboard.PasteboardType: Data]
            var requestedTypes: [String] = []
            init(payloads: [NSPasteboard.PasteboardType: Data]) { self.payloads = payloads }
            func pasteboard(_ pasteboard: NSPasteboard?, item: NSPasteboardItem, provideDataForType type: NSPasteboard.PasteboardType) {
                requestedTypes.append(type.rawValue)
                if let data = payloads[type] {
                    item.setData(data, forType: type)
                }
            }
        }

        let heicBytes = try encoded(.heic)
        let pngBytes = try encoded(.png)
        let tiffBytes = try encoded(.tiff)
        let heicType = NSPasteboard.PasteboardType(UTType.heic.identifier)

        let board1 = NSPasteboard(name: .init("uPic.ClipboardLazyHEIC.\(UUID())"))
        defer { board1.releaseGlobally() }
        let provider1 = TrackingDataProvider(payloads: [.tiff: tiffBytes, .png: pngBytes, heicType: heicBytes])
        let item1 = NSPasteboardItem()
        #expect(item1.setDataProvider(provider1, forTypes: [.tiff, .png, heicType]))
        #expect(board1.writeObjects([item1]))

        let result1 = try #require(try await ClipboardImagePayload.readMac(from: board1))
        #expect(result1.typeIdentifier == UTType.heic.identifier)
        #expect(result1.data == heicBytes)
        #expect(provider1.requestedTypes == [UTType.heic.identifier])

        let board2 = NSPasteboard(name: .init("uPic.ClipboardLazyPNG.\(UUID())"))
        defer { board2.releaseGlobally() }
        let provider2 = TrackingDataProvider(payloads: [.tiff: tiffBytes, .png: pngBytes])
        let item2 = NSPasteboardItem()
        #expect(item2.setDataProvider(provider2, forTypes: [.tiff, .png]))
        #expect(board2.writeObjects([item2]))

        let result2 = try #require(try await ClipboardImagePayload.readMac(from: board2))
        #expect(result2.typeIdentifier == UTType.png.identifier)
        #expect(result2.data == pngBytes)
        #expect(provider2.requestedTypes == [UTType.png.identifier])
    }
    #else
    @Test(arguments: [UTType.jpeg, .heic, .gif, .png])
    @MainActor func nativePrivatePasteboardPreservesTheFirstImageAfterText(_ type: UTType) async throws {
        let board = UIPasteboard.withUniqueName()
        defer { UIPasteboard.remove(withName: board.name) }
        let frames = type == .gif ? 2 : 1
        let bytes = try encoded(type, frames: frames)
        board.items = [
            [UTType.utf8PlainText.identifier: "synthetic text before the image"],
            [type.identifier: bytes],
            [UTType.gif.identifier: try encoded(.gif, frames: 3)]
        ]
        recordPrivatePasteboard(board, name: "First image after text \(type.identifier)", original: bytes)
        let result = try #require(try await ClipboardImagePayload.readIOS(from: board))
        #expect(result.data == bytes)
        #expect(result.typeIdentifier == type.identifier)
        #expect(result.frameCount == frames)
    }

    @Test @MainActor func nativePrivatePasteboardRejectsCorruptFirstImageInsteadOfPreviewOrLaterItem() async throws {
        let board = UIPasteboard.withUniqueName()
        defer { UIPasteboard.remove(withName: board.name) }
        let broken = Data("broken JPEG".utf8)
        board.items = [
            [UTType.utf8PlainText.identifier: "synthetic text before the image"],
            [UTType.jpeg.identifier: broken, UTType.png.identifier: try encoded(.png)],
            [UTType.gif.identifier: try encoded(.gif, frames: 2)]
        ]
        recordPrivatePasteboard(board, name: "Corrupt first original and valid alternatives", original: broken)
        await #expect(throws: ClipboardImagePayload.ReadError.self) {
            try await ClipboardImagePayload.readIOS(from: board)
        }
    }

    @Test @MainActor func nativePrivatePasteboardExposesOriginalGIFThroughItemScopedDataAPI() throws {
        let board = UIPasteboard.withUniqueName()
        defer { UIPasteboard.remove(withName: board.name) }
        let gif = try encoded(.gif, frames: 2)
        let jpeg = try encoded(.jpeg)
        board.items = [
            [UTType.gif.identifier: gif, UTType.image.identifier: UIImage(cgImage: try image())],
            [UTType.jpeg.identifier: jpeg]
        ]
        recordPrivatePasteboard(board, name: "GIF and UIImage item representations", original: gif)
        let first = IndexSet(integer: 0), second = IndexSet(integer: 1)
        let firstTypes = board.types(forItemSet: first)?.flatMap { $0 } ?? []
        #expect(firstTypes.contains(UTType.gif.identifier))
        let gifs = try #require(board.data(forPasteboardType: UTType.gif.identifier, inItemSet: first))
        #expect(gifs.count == 1)
        #expect(gifs.first == gif)
        let jpegs = try #require(board.data(forPasteboardType: UTType.jpeg.identifier, inItemSet: second))
        #expect(jpegs.count == 1)
        #expect(jpegs.first == jpeg)
    }

    @Test @MainActor func nativePrivatePasteboardPrefersRawGIFOverUIImageAndDoesNotCombineItems() async throws {
        let board = UIPasteboard.withUniqueName()
        defer { UIPasteboard.remove(withName: board.name) }
        let gif = try encoded(.gif, frames: 2)
        board.items = [
            [UTType.gif.identifier: gif, UTType.image.identifier: UIImage(cgImage: try image())],
            [UTType.jpeg.identifier: try encoded(.jpeg)]
        ]
        recordPrivatePasteboard(board, name: "Before reading original GIF", original: gif)
        let result = try #require(try await ClipboardImagePayload.readIOS(from: board))
        #expect(result.data == gif)
        #expect(result.frameCount == 2)
    }

    @Test @MainActor func nativeImageObjectFallbackRequiresNoRawEncodedRepresentation() async throws {
        let board = UIPasteboard.withUniqueName()
        defer { UIPasteboard.remove(withName: board.name) }
        let nativeImage = UIImage(cgImage: try image())
        board.items = [[UTType.image.identifier: nativeImage]]
        #expect(try await ClipboardImagePayload.readIOS(from: board)?.typeIdentifier == UTType.png.identifier)
        board.items = [[UTType.jpeg.identifier: Data("broken JPEG".utf8), UTType.image.identifier: nativeImage]]
        await #expect(throws: ClipboardImagePayload.ReadError.self) { try await ClipboardImagePayload.readIOS(from: board) }
    }
    #endif

    @Test @MainActor func longGIFValidationKeepsMainActorResponsiveAndUsesCapturedBytes() async throws {
        let bytes = try encoded(.gif, frames: 10_000)
        let board = PrivateImagePasteboard()
        defer { board.close() }
        board.set(bytes, type: .gif)
        let progress = ClipboardReadProgress()
        let reading = Task { @MainActor in
            progress.started = true
            defer { progress.finished = true }
            return try await board.read()
        }
        let heartbeat = Task { @MainActor in
            while !progress.finished && !Task.isCancelled {
                progress.heartbeats += 1
                try? await Task.sleep(for: .milliseconds(1))
            }
        }
        defer { reading.cancel(); heartbeat.cancel() }
        while !progress.started { await Task.yield() }
        #expect(!progress.finished)
        // This can run only after read() has captured its data and suspended.
        // Replacing the private board must not change the admitted image.
        board.set(try encoded(.jpeg), type: .jpeg)
        let result = try #require(await reading.value)
        await heartbeat.value
        #expect(progress.heartbeats >= 2)
        #expect(result.data == bytes)
        #expect(result.typeIdentifier == UTType.gif.identifier)
        #expect(result.frameCount == 10_000)
    }

    @Test @MainActor func cancellingLongGIFReadReturnsCancellationWithoutAResult() async throws {
        let board = PrivateImagePasteboard()
        defer { board.close() }
        board.set(try encoded(.gif, frames: 10_000), type: .gif)
        let progress = ClipboardReadProgress()
        let reading = Task { @MainActor in
            progress.started = true
            defer { progress.finished = true }
            return try await board.read()
        }
        defer { reading.cancel() }
        while !progress.started { await Task.yield() }
        // The real long animation keeps validation active long enough to
        // cancel from MainActor after its synchronous pasteboard capture.
        try await Task.sleep(for: .milliseconds(10))
        #expect(!progress.finished)
        reading.cancel()
        await #expect(throws: CancellationError.self) { try await reading.value }
        #expect(progress.finished)
    }

    private func image(secondFrame: Bool = false) throws -> CGImage {
        let context = try #require(CGContext(data: nil, width: 40, height: 24, bitsPerComponent: 8,
            bytesPerRow: 40 * 4, space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue))
        context.setFillColor(CGColor(red: secondFrame ? 0.2 : 0.8, green: 0.3, blue: secondFrame ? 0.8 : 0.2, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: 40, height: 24))
        return try #require(context.makeImage())
    }
    private func encoded(_ type: UTType, frames: Int = 1) throws -> Data {
        let bytes = NSMutableData()
        let destination = try #require(CGImageDestinationCreateWithData(bytes, type.identifier as CFString, frames, nil))
        for index in 0..<frames {
            let properties: [CFString: Any] = type == .gif
                ? [kCGImagePropertyGIFDictionary: [kCGImagePropertyGIFDelayTime: 0.2]] : [:]
            CGImageDestinationAddImage(destination, try image(secondFrame: index > 0), properties as CFDictionary)
        }
        try #require(CGImageDestinationFinalize(destination))
        return bytes as Data
    }
}

@MainActor private final class ClipboardReadProgress {
    var started = false
    var finished = false
    var heartbeats = 0
}

/// Tests never use or clear the person's general pasteboard.
@MainActor private final class PrivateImagePasteboard {
    #if os(macOS)
    private let board = NSPasteboard(name: .init("uPic.ClipboardAsyncTests.\(UUID())"))
    func set(_ data: Data, type: UTType) {
        board.clearContents()
        #expect(board.setData(data, forType: .init(type.identifier)))
    }
    func read() async throws -> ClipboardImagePayload? { try await ClipboardImagePayload.readMac(from: board) }
    func close() { board.releaseGlobally() }
    #else
    private let board = UIPasteboard.withUniqueName()
    func set(_ data: Data, type: UTType) {
        board.items = [[type.identifier: data]]
        recordPrivatePasteboard(board, name: "Private async \(type.identifier) representations", original: data)
    }
    func read() async throws -> ClipboardImagePayload? { try await ClipboardImagePayload.readIOS(from: board) }
    func close() { UIPasteboard.remove(withName: board.name) }
    #endif
}

#if os(iOS)
/// Only callers above can reach this helper, and every board is UUID-private
/// and contains locally generated pixels. Record metadata/hashes, never pixels.
@MainActor private func recordPrivatePasteboard(_ board: UIPasteboard, name: String, original: Data) {
    func fingerprint(_ data: Data) -> String {
        let source = CGImageSourceCreateWithData(data as CFData, nil)
        let type = source.flatMap { CGImageSourceGetType($0) as String? } ?? "not an encoded image"
        let frames = source.map { CGImageSourceGetCount($0) } ?? 0
        let hash = SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
        return "bytes=\(data.count) type=\(type) frames=\(frames) sha256=\(hash)"
    }
    let items = board.items
    var lines = ["input: \(fingerprint(original))", "numberOfItems=\(board.numberOfItems)"]
    for index in 0..<board.numberOfItems {
        let selection = IndexSet(integer: index)
        let types = board.types(forItemSet: selection)?.flatMap { $0 } ?? []
        lines.append("item[\(index)] types=\(types.sorted())")
        for type in types.sorted() {
            let value = items.indices.contains(index) ? items[index][type] : nil
            let valueClass = value.map { String(reflecting: Swift.type(of: $0)) } ?? "nil"
            lines.append("  \(type) items value class=\(valueClass)")
            for data in board.data(forPasteboardType: type, inItemSet: selection) ?? [] {
                lines.append("    item-specific data: \(fingerprint(data))")
            }
        }
    }
    Attachment.record(lines.joined(separator: "\n"), named: name + ".txt")
}
#endif
