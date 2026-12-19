import CoreGraphics
import Foundation
import ImageIO
import Testing
import UniformTypeIdentifiers
import UPicDomain
import UPicEngine
@testable import UPicUI
#if os(macOS)
import AppKit
#endif

@Suite(.serialized)
struct HistoryPreviewTests {
    @Test func previewClampsZoomAndBoundsPanToAspectFitAcrossZoomChanges() {
        let canvas = CGSize(width: 400, height: 300)
        let landscape = CGSize(width: 1200, height: 300)
        let portrait = CGSize(width: 100, height: 300)
        let far = CGSize(width: 1_000, height: -1_000)
        #expect(HistoryPreviewGeometry.clampedZoom(0.2) == 1)
        #expect(HistoryPreviewGeometry.clampedZoom(1.75) == 1.75)
        #expect(HistoryPreviewGeometry.clampedZoom(7) == 4)
        #expect(HistoryPreviewGeometry.boundedOffset(far, scale: 1, image: landscape, in: canvas) == .zero)
        #expect(HistoryPreviewGeometry.boundedOffset(far, scale: 4, image: landscape, in: canvas)
                == CGSize(width: 600, height: -50))
        #expect(HistoryPreviewGeometry.boundedOffset(far, scale: 2, image: portrait, in: canvas)
                == CGSize(width: 0, height: -150))
        let reduced = HistoryPreviewGeometry.boundedOffset(far, scale: 1.5, image: landscape, in: canvas)
        #expect(reduced == CGSize(width: 100, height: 0))
        let inward = CGSize(width: reduced.width - 1, height: reduced.height)
        #expect(HistoryPreviewGeometry.boundedOffset(inward, scale: 1.5, image: landscape, in: canvas) == inward)
        #expect(HistoryPreviewGeometry.boundedOffset(far, scale: 4, image: .zero, in: canvas) == .zero)
        #expect(HistoryPreviewGeometry.boundedOffset(far, scale: 4, image: landscape, in: .zero) == .zero)
    }

    @Test func zoomStepsPreserveTheViewportCenterUntilItHitsTheImageEdge() {
        let size = CGSize(width: 400, height: 300)
        let start = CGSize(width: 80, height: -60)
        let zoomed = HistoryPreviewGeometry.scaledOffset(start, from: 2, to: 2.5, image: size, in: size)
        #expect(zoomed == CGSize(width: 100, height: -75))
        #expect(HistoryPreviewGeometry.scaledOffset(zoomed, from: 2.5, to: 2, image: size, in: size) == start)
        #expect(HistoryPreviewGeometry.scaledOffset(start, from: 2, to: 1, image: size, in: size) == .zero)
        #expect(HistoryPreviewGeometry.scaledOffset(CGSize(width: 600, height: 450), from: 4, to: 1.5,
                                                    image: size, in: size) == CGSize(width: 100, height: 75))
    }

    @Test func navigationSkipsUnsupportedFilesAndStopsAtVisibleEdges() {
        let url = URL(string: "https://preview.test/photo")!
        let first = record(url: url)
        let other = record(url: url, filename: "notes.txt", mime: "text/plain")
        let middle = record(url: url, filename: "second.HEIC", mime: "")
        let last = record(url: url, filename: "last.JPG", mime: "IMAGE/JPEG")
        let ordered = [first, other, middle, last]
        let neighbors = HistoryPreviewRequest.neighbors(of: middle.id, in: ordered)
        #expect(neighbors.previous == first)
        #expect(neighbors.next == last)
        #expect(HistoryPreviewRequest.neighbors(of: first.id, in: ordered).next == middle)
        #expect(HistoryPreviewRequest.neighbors(of: first.id, in: ordered).previous == nil)
        #expect(HistoryPreviewRequest.neighbors(of: last.id, in: ordered).next == nil)
        #expect(HistoryPreviewRequest.neighbors(of: middle.id, in: [first, last]).previous == nil)
    }

    @Test func creatingRequestAndLoaderDoesNotFetchAndPlainFilesAreRejected() async throws {
        let fixture = PreviewHTTPProtocol.register(data: try encoded(.png))
        defer { fixture.remove() }
        let loader = makeLoader()
        _ = try HistoryPreviewRequest(record: record(url: fixture.url))
        #expect(fixture.requests == 0)
        #expect(await loader.cachedImageCount == 0)
        #expect(throws: HistoryPreviewError.unsupportedImage) {
            try HistoryPreviewRequest(record: record(url: fixture.url, filename: "notes.txt", mime: "text/plain"))
        }
        #expect(throws: HistoryPreviewError.unsupportedImage) {
            try HistoryPreviewRequest(record: record(url: fixture.url, filename: "vector.svg", mime: "image/svg+xml"))
        }
        #expect(fixture.requests == 0)
    }

    @Test(arguments: ["file:///tmp/file.png", "data:image/png;base64,test", "https://person:secret@example.com/file.png", "https:///file.png"])
    func onlyHTTPLinksWithoutEmbeddedCredentialsAreAccepted(_ value: String) throws {
        #expect(throws: HistoryPreviewError.invalidURL) {
            try HistoryPreviewRequest(record: record(url: try #require(URL(string: value))))
        }
    }

    @Test(arguments: ["", "  ", "application/octet-stream", "APPLICATION/OCTET-STREAM; charset=binary"],
          ["photo.PNG", "photo.heic", "photo.jpeg"])
    func genericFileMIMEAllowsNativeImageSuffixesWithoutFetching(_ mime: String, _ filename: String) throws {
        let file = record(url: URL(string: "https://preview.test/photo")!, filename: filename, mime: mime)
        #expect(HistoryPreviewRequest.supports(file))
        #expect(try HistoryPreviewRequest(record: file).url == URL(string: file.url))
    }

    @Test(arguments: ["text/html", "text/plain", "application/pdf", "image/svg+xml", "image/unknown-format"])
    func explicitNonImageOrUnsupportedMIMEIsNotOverriddenByAPNGFilename(_ mime: String) throws {
        let file = record(url: URL(string: "https://preview.test/photo.png")!, mime: mime)
        #expect(!HistoryPreviewRequest.supports(file))
        #expect(throws: HistoryPreviewError.unsupportedImage) { try HistoryPreviewRequest(record: file) }
    }

    @Test(arguments: ["notes.txt", "document.pdf", "vector.svg", "no-extension"])
    func genericFileMIMEStillRequiresASupportedImageSuffix(_ filename: String) {
        #expect(!HistoryPreviewRequest.supports(record(url: URL(string: "https://preview.test/file")!,
                                                      filename: filename, mime: "application/octet-stream")))
    }

    @Test func genericBinaryRecordAndResponseCanLoadARealPNG() async throws {
        let fixture = PreviewHTTPProtocol.register(data: try encoded(.png), mime: "application/octet-stream")
        defer { fixture.remove() }
        let request = try HistoryPreviewRequest(record: record(url: fixture.url, mime: "application/octet-stream"))
        let image = try await makeLoader().load(request)
        #expect(image.image.width == 80 && image.image.height == 40)
        #expect(fixture.requests == 1)
    }

    @Test func validPublicImageLoadsWithoutCredentialsAndReusesBoundedMemoryCache() async throws {
        let fixture = PreviewHTTPProtocol.register(data: try encoded(.png))
        defer { fixture.remove() }
        let loader = makeLoader()
        let request = try HistoryPreviewRequest(record: record(url: fixture.url))
        let first = try await loader.load(request)
        #expect(first.image.width == 80 && first.image.height == 40)
        #expect(!first.isAnimation)
        #expect(fixture.requests == 1)
        #expect(fixture.lastRequest?.value(forHTTPHeaderField: "Authorization") == nil)
        #expect(fixture.lastRequest?.value(forHTTPHeaderField: "Cookie") == nil)
        _ = try await loader.load(request)
        #expect(fixture.requests == 1)
        await loader.clear()
        _ = try await loader.load(request)
        #expect(fixture.requests == 2)
        _ = try await loader.load(request, refresh: true)
        #expect(fixture.requests == 3)
    }

    @Test func decodedImageUsesRealFormatRatherThanFilenameOrResponseMIME() async throws {
        let bytes = try encoded(.gif, frames: 3)
        let fixture = PreviewHTTPProtocol.register(data: bytes, mime: "application/octet-stream")
        defer { fixture.remove() }
        let preview = try await makeLoader().load(HistoryPreviewRequest(record: record(url: fixture.url)))
        #expect(preview.isAnimation)
        #expect(preview.image.width == 80 && preview.image.height == 40)
        // Export keeps the validated animation, even when the URL suggests a different format.
        #expect(preview.source.type == .gif)
        #expect(preview.source.data == bytes)
        #expect(preview.source.filename(for: "../test.png") == "test.gif")
        #expect(preview.cost == preview.image.bytesPerRow * preview.image.height + bytes.count)
        #expect(preview.cost < 80 * 40 * 8)
    }

    @Test(arguments: [UTType.heic, .png, .jpeg])
    func nativeImageFormatsIncludingHEICAreSupportedAndDecodeComplete(_ type: UTType) async throws {
        let fixture = PreviewHTTPProtocol.register(data: try encoded(type), mime: type.preferredMIMEType ?? "application/octet-stream")
        defer { fixture.remove() }
        let file = record(url: fixture.url, filename: "photo.\(type.preferredFilenameExtension ?? "image")",
                          mime: type.preferredMIMEType ?? "application/octet-stream")
        #expect(HistoryPreviewRequest.supports(file))
        let preview = try await makeLoader().load(HistoryPreviewRequest(record: file))
        #expect(preview.image.width == 80 && preview.image.height == 40)
        #expect(!preview.isAnimation)
    }

    @Test func corruptLocalThumbnailIsIgnoredWithoutARequestAndValidThumbnailIsBounded() async throws {
        #expect(await HistoryPreviewLoader.thumbnail(Data("not a thumbnail".utf8)) == nil)
        #expect(await HistoryPreviewLoader.thumbnail(Data(repeating: 0, count: 2 * 1024 * 1024 + 1)) == nil)
        let image = try #require(await HistoryPreviewLoader.thumbnail(encoded(.jpeg, width: 1600, height: 900)))
        #expect(max(image.image.width, image.image.height) == 600)
    }

    @Test func highResolutionImageIsDownsampledBeforeDisplayAndPixelBudgetIsEnforced() async throws {
        let bytes = try encoded(.jpeg, width: 3000, height: 1800)
        let image = try await HistoryPreviewLoader.decode(bytes, limits: .init())
        #expect(max(image.image.width, image.image.height) == 2048)
        #expect(image.source.data == bytes)
        #expect(image.source.type == .jpeg)
        #expect(image.cost <= 2048 * 2048 * 4)
        await #expect(throws: HistoryPreviewError.tooLarge) {
            try await HistoryPreviewLoader.decode(bytes, limits: .init(maximumSourcePixels: 1_000_000))
        }
        await #expect(throws: HistoryPreviewError.tooLarge) {
            try await HistoryPreviewLoader.decode(bytes, limits: .init(maximumDownloadBytes: 16))
        }
    }

    @Test(arguments: [403, 404, 500])
    func responseErrorsAbortBeforeImageDecode(_ status: Int) async throws {
        let fixture = PreviewHTTPProtocol.register(data: try encoded(.png), status: status)
        defer { fixture.remove() }
        await #expect(throws: HistoryPreviewError.httpStatus(status)) {
            try await makeLoader().load(HistoryPreviewRequest(record: record(url: fixture.url)))
        }
    }

    @Test func advertisedOversizeAndChunkedOversizeAreBothRejected() async throws {
        // The one-byte body cannot exceed the stream cap. A tooLarge result therefore
        // verifies rejection of the advertised length before attempting image decoding.
        let advertised = PreviewHTTPProtocol.register(data: Data([1]), advertisedLength: 25 * 1024 * 1024)
        defer { advertised.remove() }
        let loader = makeLoader()
        await #expect(throws: HistoryPreviewError.tooLarge) {
            try await loader.load(HistoryPreviewRequest(record: record(url: advertised.url)))
        }
        #expect(await loader.cachedImageCount == 0)
        let chunked = PreviewHTTPProtocol.register(data: Data(repeating: 1, count: 40), advertisedLength: -1, chunkSize: 8)
        defer { chunked.remove() }
        await #expect(throws: HistoryPreviewError.tooLarge) {
            try await makeLoader(limits: .init(maximumDownloadBytes: 16)).load(HistoryPreviewRequest(record: record(url: chunked.url)))
        }
    }

    @Test func HTMLAndForgedImageResponsesNeverBecomeImagesOrCacheEntries() async throws {
        let html = PreviewHTTPProtocol.register(data: Data("<html>private sign in</html>".utf8), mime: "text/html")
        defer { html.remove() }
        await #expect(throws: HistoryPreviewError.unexpectedContent) {
            try await makeLoader().load(HistoryPreviewRequest(record: record(url: html.url)))
        }
        let forged = PreviewHTTPProtocol.register(data: Data("not a PNG".utf8), mime: "image/png")
        defer { forged.remove() }
        let loader = makeLoader()
        await #expect(throws: HistoryPreviewError.invalidImage) {
            try await loader.load(HistoryPreviewRequest(record: record(url: forged.url)))
        }
        #expect(await loader.cachedImageCount == 0)
    }

    @Test func cancellationStopsPendingNetworkWorkAndDoesNotPopulateCache() async throws {
        let fixture = PreviewHTTPProtocol.register(data: try encoded(.png), delay: 10)
        defer { fixture.remove() }
        let loader = makeLoader()
        let request = try HistoryPreviewRequest(record: record(url: fixture.url))
        let loading = Task { try await loader.load(request) }
        defer { loading.cancel() }
        for _ in 0..<100 where fixture.requests == 0 { try await Task.sleep(for: .milliseconds(10)) }
        #expect(fixture.requests == 1)
        let start = ContinuousClock.now
        loading.cancel()
        await #expect(throws: CancellationError.self) { try await loading.value }
        #expect(start.duration(to: .now) < .seconds(1))
        for _ in 0..<100 where fixture.cancellations == 0 { try await Task.sleep(for: .milliseconds(10)) }
        #expect(fixture.cancellations > 0)
        #expect(fixture.deliveredChunks == 0)
        #expect(await loader.cachedImageCount == 0)
    }

    @Test func cancellationBeforeLoadNeverStartsRequest() async throws {
        let fixture = PreviewHTTPProtocol.register(data: try encoded(.png))
        defer { fixture.remove() }
        let request = try HistoryPreviewRequest(record: record(url: fixture.url))
        let loader = makeLoader()
        let loading = Task {
            withUnsafeCurrentTask { $0?.cancel() }
            return try await loader.load(request)
        }
        await #expect(throws: CancellationError.self) { try await loading.value }
        #expect(fixture.requests == 0)
    }

    @Test func cacheEvictsOlderDecodedImagesWhenItsMemoryBudgetIsExceeded() async throws {
        let first = PreviewHTTPProtocol.register(data: try encoded(.png))
        let second = PreviewHTTPProtocol.register(data: try encoded(.png))
        defer { first.remove(); second.remove() }
        let loader = makeLoader(cacheBudget: 20_000)
        _ = try await loader.load(HistoryPreviewRequest(record: record(url: first.url)))
        _ = try await loader.load(HistoryPreviewRequest(record: record(url: second.url)))
        #expect(await loader.cachedImageCount == 1)
        _ = try await loader.load(HistoryPreviewRequest(record: record(url: first.url)))
        #expect(first.requests == 2)
        #expect(await loader.cachedImageCount == 1)
    }

    #if os(macOS)
    @Test func spaceKeyDismissRulesMatchQuickLookAndIgnoreModifiersRepeatsAndTextEditing() {
        #expect(HistoryPreviewKeyHandler.shouldDismissOnSpace(
            keyCode: HistoryPreviewKeyHandler.spaceKeyCode,
            characters: " ",
            modifiers: [],
            isRepeat: false,
            isEditingText: false
        ))
        // Caps Lock or numericPad/function flags should not block plain Space dismissal.
        #expect(HistoryPreviewKeyHandler.shouldDismissOnSpace(
            keyCode: HistoryPreviewKeyHandler.spaceKeyCode,
            characters: " ",
            modifiers: [.capsLock],
            isRepeat: false,
            isEditingText: false
        ))
        // Command/Option/Control/Shift combos must not dismiss.
        for modifier in [NSEvent.ModifierFlags.command, .option, .control, .shift] {
            #expect(!HistoryPreviewKeyHandler.shouldDismissOnSpace(
                keyCode: HistoryPreviewKeyHandler.spaceKeyCode,
                characters: " ",
                modifiers: modifier,
                isRepeat: false,
                isEditingText: false
            ))
        }
        // Key repeats (e.g. holding Space while opening preview) and text editing must not dismiss.
        #expect(!HistoryPreviewKeyHandler.shouldDismissOnSpace(
            keyCode: HistoryPreviewKeyHandler.spaceKeyCode,
            characters: " ",
            modifiers: [],
            isRepeat: true,
            isEditingText: false
        ))
        #expect(!HistoryPreviewKeyHandler.shouldDismissOnSpace(
            keyCode: HistoryPreviewKeyHandler.spaceKeyCode,
            characters: " ",
            modifiers: [],
            isRepeat: false,
            isEditingText: true
        ))
        // Non-Space keys (Esc, Return, zoom keys) must pass through untouched.
        for (keyCode, chars): (UInt16, String?) in [(53, "\u{1B}"), (36, "\r"), (24, "+"), (27, "-"), (29, "0"), (0, "a")] {
            #expect(!HistoryPreviewKeyHandler.shouldDismissOnSpace(
                keyCode: keyCode,
                characters: chars,
                modifiers: [],
                isRepeat: false,
                isEditingText: false
            ))
        }
    }

    @MainActor
    @Test func spaceDismissHostViewGuardsUnattachedAndNonKeyWindowsAndCleansUpMonitor() {
        _ = NSApplication.shared
        let host = SpaceDismissHostView()
        var dismissals = 0
        host.onDismiss = { dismissals += 1 }

        // Without an attached key window, Space must never dismiss.
        #expect(!host.handleKeyDown(
            keyCode: HistoryPreviewKeyHandler.spaceKeyCode,
            characters: " ",
            modifiers: [],
            isRepeat: false,
            eventWindowNumber: 0
        ))
        #expect(dismissals == 0)

        let window = NSWindow(
            contentRect: NSRect(x: -3000, y: -3000, width: 300, height: 200),
            styleMask: [.titled, .closable],
            backing: .buffered,
            defer: false
        )
        window.contentView?.addSubview(host)
        defer {
            host.removeFromSuperview()
            window.orderOut(nil)
        }

        // Even when attached to a window, a non-key window must not consume Space.
        #expect(!host.handleKeyDown(
            keyCode: HistoryPreviewKeyHandler.spaceKeyCode,
            characters: " ",
            modifiers: [],
            isRepeat: false,
            eventWindowNumber: window.windowNumber
        ))
        // Wrong window number must never match.
        #expect(!host.handleKeyDown(
            keyCode: HistoryPreviewKeyHandler.spaceKeyCode,
            characters: " ",
            modifiers: [],
            isRepeat: false,
            eventWindowNumber: window.windowNumber + 999
        ))
        #expect(dismissals == 0)
        host.tearDownMonitor()
    }
    #endif

    @MainActor
    @Test func historyCopyFormattingRendersAllFormatsAndPresetsWithoutMutatingGlobalPreferences() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("UPicHistoryCopyFormatting-\(UUID())")
        defer { try? FileManager.default.removeItem(at: directory) }
        let model = try AppModel(directory: directory, checkpoints: MemoryUploadCheckpointStore())
        let generation = try await model.store.accountGeneration()
        let dest = try await model.store.saveDestination(
            Destination(name: "OSS", pluginID: "app.upic.oss", urlSuffix: "?x-oss-process=style/thumb"),
            intent: .create,
            expectedGeneration: generation
        )
        let preset = OutputTemplatePreset(name: "BBCode", template: "[img alt=\"{filename}\"]{url}[/img]")
        try await model.store.updatePreferences(
            changes: [
                .outputFormat(.url),
                .outputTemplate("custom://{filename}@{url}"),
                .encodeURLPath(true),
                .customOutputTemplates([preset])
            ],
            expectedGeneration: generation
        )
        await model.refresh()

        let first = UploadRecord(
            destinationID: dest.id,
            destinationName: dest.name,
            pluginID: dest.pluginID,
            filename: "my photo.png",
            mimeType: "image/png",
            byteCount: 128,
            url: "https://cdn.example.com/dir/my photo.png"
        )
        let second = UploadRecord(
            destinationID: dest.id,
            destinationName: dest.name,
            pluginID: dest.pluginID,
            filename: "second.jpg",
            mimeType: "image/jpeg",
            byteCount: 256,
            url: "https://cdn.example.com/dir/second.jpg"
        )

        let expectedFirstURL = "https://cdn.example.com/dir/my%20photo.png?x-oss-process=style/thumb"
        let expectedSecondURL = "https://cdn.example.com/dir/second.jpg?x-oss-process=style/thumb"

        #expect(HistoryCopyFormatting.render(record: first, format: .url, model: model) == expectedFirstURL)
        #expect(HistoryCopyFormatting.render(record: first, format: .markdown, model: model) == "![my photo.png](<\(expectedFirstURL)>)")
        #expect(HistoryCopyFormatting.render(record: first, format: .html, model: model) == "<img src=\"\(expectedFirstURL)\" alt=\"my photo.png\" />")
        #expect(HistoryCopyFormatting.render(record: first, format: .custom, model: model) == "custom://my photo.png@\(expectedFirstURL)")
        #expect(HistoryCopyFormatting.render(record: first, format: .custom, customTemplate: preset.template, model: model)
                == "[img alt=\"my photo.png\"]\(expectedFirstURL)[/img]")
        // Whitespace-only custom preset falls back safely to the formatted URL.
        #expect(HistoryCopyFormatting.render(record: first, format: .custom, customTemplate: "  \n ", model: model) == expectedFirstURL)

        // Batch rendering preserves order and joins with newlines.
        let batchMarkdown = HistoryCopyFormatting.render(records: [first, second], format: .markdown, model: model)
        #expect(batchMarkdown == "![my photo.png](<\(expectedFirstURL)>)\n![second.jpg](<\(expectedSecondURL)>)")
        let batchPreset = HistoryCopyFormatting.render(records: [first, second], format: .custom, customTemplate: preset.template, model: model)
        #expect(batchPreset == "[img alt=\"my photo.png\"]\(expectedFirstURL)[/img]\n[img alt=\"second.jpg\"]\(expectedSecondURL)[/img]")

        // Global preferences must remain completely unchanged.
        #expect(model.snapshot.preferences.outputFormat == .url)
        #expect(model.snapshot.preferences.outputTemplate == "custom://{filename}@{url}")
        #expect(model.snapshot.preferences.customOutputTemplates == [preset])
    }

    private func makeLoader(limits: HistoryPreviewLimits = .init(), cacheBudget: Int = 32 * 1024 * 1024) -> HistoryPreviewLoader {
        HistoryPreviewLoader(limits: limits, cacheBudget: cacheBudget) {
            let config = URLSessionConfiguration.ephemeral
            config.protocolClasses = [PreviewHTTPProtocol.self]
            return config
        }
    }
    private func record(url: URL, filename: String = "photo.png", mime: String = "image/png") -> UploadRecord {
        UploadRecord(destinationID: UUID(), destinationName: "Fixture", pluginID: "fixture",
                     filename: filename, mimeType: mime, byteCount: 1, url: url.absoluteString)
    }
    private func encoded(_ type: UTType, width: Int = 80, height: Int = 40, frames: Int = 1) throws -> Data {
        let context = try #require(CGContext(data: nil, width: width, height: height, bitsPerComponent: 8,
                                            bytesPerRow: width * 4, space: CGColorSpaceCreateDeviceRGB(),
                                            bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue))
        let data = NSMutableData()
        let destination = try #require(CGImageDestinationCreateWithData(data, type.identifier as CFString, frames, nil))
        for frame in 0..<frames {
            context.setFillColor(CGColor(red: frame == 0 ? 0.8 : 0.1, green: 0.2, blue: 0.5, alpha: 1))
            context.fill(CGRect(x: 0, y: 0, width: width, height: height))
            CGImageDestinationAddImage(destination, try #require(context.makeImage()), nil)
        }
        try #require(CGImageDestinationFinalize(destination))
        return data as Data
    }
}

/// Exercises the production URLSession delegate with controlled HTTP responses. This fixture
/// only supplies headers/chunks: download limits, image decoding, and caching use real code.
private final class PreviewHTTPProtocol: URLProtocol, @unchecked Sendable {
    struct Plan: Sendable {
        let data: Data
        let mime: String
        let status: Int
        let length: Int
        let delay: TimeInterval
        let chunkSize: Int
    }
    struct Fixture: Sendable {
        let url: URL
        var requests: Int { registry.lock.withLock { registry.requests[url, default: 0] } }
        var cancellations: Int { registry.lock.withLock { registry.cancellations[url, default: 0] } }
        var deliveredChunks: Int { registry.lock.withLock { registry.chunks[url, default: 0] } }
        var lastRequest: URLRequest? { registry.lock.withLock { registry.lastRequest[url] } }
        func remove() { _ = registry.lock.withLock { registry.plans.removeValue(forKey: url) } }
    }
    private final class Registry: @unchecked Sendable {
        let lock = NSLock()
        var plans: [URL: Plan] = [:]
        var requests: [URL: Int] = [:]
        var cancellations: [URL: Int] = [:]
        var chunks: [URL: Int] = [:]
        var lastRequest: [URL: URLRequest] = [:]
    }
    private static let registry = Registry()
    private let lock = NSLock()
    private var stopped = false
    private var work: DispatchWorkItem?

    static func register(data: Data, mime: String = "image/png", status: Int = 200,
                         advertisedLength: Int? = nil, delay: TimeInterval = 0.03, chunkSize: Int = 4096) -> Fixture {
        let url = URL(string: "https://preview.test/\(UUID()).png")!
        registry.lock.withLock {
            registry.plans[url] = Plan(data: data, mime: mime, status: status,
                                      length: advertisedLength ?? data.count, delay: delay, chunkSize: chunkSize)
        }
        return Fixture(url: url)
    }
    override class func canInit(with request: URLRequest) -> Bool { request.url?.host == "preview.test" }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        guard let url = request.url else { return }
        guard let plan = Self.registry.lock.withLock({
            Self.registry.requests[url, default: 0] += 1
            Self.registry.lastRequest[url] = request
            return Self.registry.plans[url]
        }) else { return }
        var headers = ["Content-Type": plan.mime]
        if plan.length >= 0 { headers["Content-Length"] = String(plan.length) }
        let response = HTTPURLResponse(url: url, statusCode: plan.status, httpVersion: "HTTP/1.1", headerFields: headers)!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        let work = DispatchWorkItem { [weak self] in
            guard let self else { return }
            for start in stride(from: 0, to: plan.data.count, by: plan.chunkSize) {
                guard !self.lock.withLock({ self.stopped }) else { return }
                Self.registry.lock.withLock { Self.registry.chunks[url, default: 0] += 1 }
                self.client?.urlProtocol(self, didLoad: plan.data.subdata(in: start..<min(plan.data.count, start + plan.chunkSize)))
            }
            guard !self.lock.withLock({ self.stopped }) else { return }
            self.client?.urlProtocolDidFinishLoading(self)
        }
        lock.withLock { self.work = work }
        DispatchQueue.global().asyncAfter(deadline: .now() + plan.delay, execute: work)
    }
    override func stopLoading() {
        lock.withLock { stopped = true; work?.cancel(); work = nil }
        if let url = request.url { Self.registry.lock.withLock { Self.registry.cancellations[url, default: 0] += 1 } }
    }
}
