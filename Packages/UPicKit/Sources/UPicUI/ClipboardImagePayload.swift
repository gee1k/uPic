import UPicLocalization
import Foundation
import ImageIO
import UniformTypeIdentifiers
#if os(macOS)
import AppKit
#else
import UIKit
#endif

/// One clipboard image, retaining its encoded bytes when the source exposes
/// them. The detected type, rather than the advertised pasteboard type, names
/// the file. Multiple clipboard items are not combined into an upload batch.
public struct ClipboardImagePayload: Sendable, Equatable {
    public let data: Data
    public let typeIdentifier: String
    public let fileExtension: String
    public let frameCount: Int

    public enum ReadError: LocalizedError {
        case invalidEncodedImage, cannotEncodeImage
        public var errorDescription: String? {
            switch self {
            case .invalidEncodedImage: L10n.tr("剪贴板中的原始图片数据无法读取，请重新复制图片或选择原文件。")
            case .cannotEncodeImage: L10n.tr("无法读取剪贴板图片，请重新复制图片或选择原文件。")
            }
        }
    }

    struct Representation: Sendable {
        let declaredType: String
        let data: Data?
    }
    private struct Candidate {
        let index: Int
        let representation: Representation
        let priority: Int
    }

    /// Pasteboards do not identify which alternative was the copying app's
    /// source. Prefer animation and formats commonly accompanied by converted
    /// PNG/TIFF previews; ties keep the provider's order. Never transcode an
    /// available encoded representation, even if that representation is broken.
    @concurrent static func select(from representations: [Representation]) async throws -> Self? {
        try Task.checkCancellation()
        let candidates = representations.enumerated().filter { isImageType($0.element.declaredType) }
        guard !candidates.isEmpty else { return nil }
        var ranked: [Candidate] = []
        for (index, representation) in candidates {
            try Task.checkCancellation()
            var identifier = representation.declaredType
            var animated = false
            if let data = representation.data,
               let source = CGImageSourceCreateWithData(data as CFData, [kCGImageSourceShouldCache: false] as CFDictionary) {
                if let actualType = CGImageSourceGetType(source) { identifier = actualType as String }
                animated = CGImageSourceGetCount(source) > 1
            }
            ranked.append(Candidate(index: index, representation: representation,
                                    priority: priority(for: identifier) - (animated ? 100 : 0)))
        }
        ranked.sort { $0.priority == $1.priority ? $0.index < $1.index : $0.priority < $1.priority }
        let selected = ranked[0].representation
        guard let data = selected.data else { throw ReadError.invalidEncodedImage }
        return try await validate(data)
    }

    @concurrent private static func validate(_ data: Data) async throws -> Self {
        try Task.checkCancellation()
        guard !data.isEmpty,
              let source = CGImageSourceCreateWithData(data as CFData, [kCGImageSourceShouldCache: false] as CFDictionary),
              CGImageSourceGetStatus(source) == .statusComplete,
              let identifier = CGImageSourceGetType(source) as String?,
              let type = UTType(identifier), type.conforms(to: .image),
              let suffix = type.preferredFilenameExtension else { throw ReadError.invalidEncodedImage }
        let count = CGImageSourceGetCount(source)
        guard count > 0 else { throw ReadError.invalidEncodedImage }
        for index in 0..<count {
            try Task.checkCancellation()
            guard CGImageSourceGetStatusAtIndex(source, index) == .statusComplete,
                  CGImageSourceCopyPropertiesAtIndex(source, index, nil) != nil else { throw ReadError.invalidEncodedImage }
        }
        // Check that ImageIO can create the first frame. Cache-disabled image
        // creation may defer pixel decoding; this is not a full pixel-stream
        // validation. Return only the untouched input data.
        guard CGImageSourceCreateImageAtIndex(source, 0, [kCGImageSourceShouldCache: false] as CFDictionary) != nil else {
            throw ReadError.invalidEncodedImage
        }
        try Task.checkCancellation()
        return Self(data: data, typeIdentifier: identifier, fileExtension: suffix, frameCount: count)
    }

    private static func isImageType(_ identifier: String) -> Bool {
        UTType(identifier)?.conforms(to: .image) == true
    }

    /// Formats that may carry multi-frame animation and are not routinely
    /// synthesized as static preview fallbacks by AppKit/UIKit alongside JPEG/HEIC.
    private static let dedicatedAnimatedTypes: Set<String> = [
        UTType.gif.identifier,
        "public.heics",
        "public.heifs",
        UTType.webP.identifier,
        "public.avis",
    ]

    private static func priority(for identifier: String) -> Int {
        switch identifier {
        case UTType.gif.identifier: 0
        case UTType.heic.identifier, UTType.heif.identifier, "public.heics", "public.heifs": 10
        case UTType.jpeg.identifier: 20
        case UTType.png.identifier: 40
        case UTType.tiff.identifier: 50
        case UTType.image.identifier: 60
        default: 30
        }
    }

    /// Ranks advertised pasteboard image UTIs by `priority(for:)` first and
    /// materializes only the highest-priority representation (plus any
    /// dedicated animation-capable alternative so multi-frame GIF/WebP/HEICS
    /// still beats a static poster frame) without eagerly realizing bulky
    /// uncompressed TIFF or synthesized PNG previews on the main actor.
    static func captureRepresentations(
        advertisedTypes: [String],
        checkCancellation: () throws -> Void = {},
        fetchData: (String) -> Data?
    ) throws -> [Representation] {
        let ranked = advertisedTypes.enumerated()
            .filter { isImageType($0.element) }
            .sorted { lhs, rhs in
                let lp = priority(for: lhs.element)
                let rp = priority(for: rhs.element)
                return lp == rp ? lhs.offset < rhs.offset : lp < rp
            }
        guard let primary = ranked.first else { return [] }
        var captured: [Representation] = []
        try checkCancellation()
        captured.append(Representation(declaredType: primary.element, data: fetchData(primary.element)))
        var seenTypes: Set<String> = [primary.element]
        for candidate in ranked.dropFirst() {
            guard dedicatedAnimatedTypes.contains(candidate.element),
                  seenTypes.insert(candidate.element).inserted else { continue }
            try checkCancellation()
            captured.append(Representation(declaredType: candidate.element, data: fetchData(candidate.element)))
        }
        return captured
    }

    #if os(macOS)
    /// Synchronous capture of the first image item (or TIFF fallback) from an
    /// AppKit pasteboard. Safe to invoke inside `NSDraggingDestination.performDragOperation`
    /// before AppKit invalidates the dragging pasteboard.
    public struct MacImageSnapshot: Sendable {
        fileprivate let representations: [Representation]
        fileprivate let fallbackTIFF: Data?
    }

    @MainActor public static func captureMacSnapshot(from pasteboard: NSPasteboard) -> MacImageSnapshot? {
        for item in pasteboard.pasteboardItems ?? [] {
            let advertised = item.types.map(\.rawValue)
            let representations = (try? captureRepresentations(advertisedTypes: advertised) { identifier in
                item.data(forType: .init(identifier))
            }) ?? []
            if !representations.isEmpty {
                return MacImageSnapshot(representations: representations, fallbackTIFF: nil)
            }
        }
        guard let image = NSImage(pasteboard: pasteboard) else { return nil }
        return MacImageSnapshot(representations: [], fallbackTIFF: image.tiffRepresentation)
    }

    public static func decode(_ snapshot: MacImageSnapshot) async throws -> Self? {
        try Task.checkCancellation()
        if !snapshot.representations.isEmpty {
            return try await select(from: snapshot.representations)
        }
        guard let data = snapshot.fallbackTIFF else { throw ReadError.cannotEncodeImage }
        return try await validate(data)
    }

    /// The caller handles file URLs first. Only this method's explicit default
    /// reads the general pasteboard; tests can supply a private named board.
    @MainActor public static func readMac(from pasteboard: NSPasteboard = .general) async throws -> Self? {
        try Task.checkCancellation()
        // Capture the first image item's bytes before suspending. Later
        // pasteboard changes cannot replace this operation's chosen image.
        guard let snapshot = captureMacSnapshot(from: pasteboard) else { return nil }
        return try await decode(snapshot)
    }
    #else
    /// Select the first item containing an image. Later items are not read as
    /// substitutes for a corrupt image, and are not included in a hidden batch.
    @MainActor public static func readIOS(from pasteboard: UIPasteboard = .general) async throws -> Self? {
        try Task.checkCancellation()
        for index in 0..<pasteboard.numberOfItems {
            try Task.checkCancellation()
            let itemSet = IndexSet(integer: index)
            let identifiers = (pasteboard.types(forItemSet: itemSet)?.first ?? []).sorted()
            // The items/value getters can decode encoded GIF/JPEG into UIImage.
            // Request the highest-priority original Data lazily before suspending;
            // otherwise converting that UIImage loses animation and encoding.
            let representations = try captureRepresentations(
                advertisedTypes: identifiers,
                checkCancellation: Task.checkCancellation
            ) { identifier in
                pasteboard.data(forPasteboardType: identifier, inItemSet: itemSet)?.first
            }
            if !representations.isEmpty { return try await select(from: representations) }
            // Only an image object without an advertised image representation
            // can be encoded as a fallback. Never substitute another item or
            // hide unavailable/corrupt encoded image bytes with its preview.
            for identifier in identifiers {
                try Task.checkCancellation()
                guard let image = pasteboard.values(forPasteboardType: identifier, inItemSet: itemSet)?.first as? UIImage else { continue }
                guard let data = image.pngData() else { throw ReadError.cannotEncodeImage }
                return try await validate(data)
            }
        }
        return nil
    }
    #endif
}
