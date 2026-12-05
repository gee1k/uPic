import CoreGraphics
import Foundation
import ImageIO
import Testing
import UniformTypeIdentifiers
@testable import UPicUI

@Suite
struct ThumbnailImageCacheTests {
    @MainActor
    @Test func diskLoadDownsamplesOffMainActorAndPopulatesSynchronousCache() async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("UPicThumbCache-\(UUID())", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }

        let fileURL = dir.appendingPathComponent("thumb.png")
        try encodedPNG(width: 1200, height: 600).write(to: fileURL)

        let cache = ThumbnailImageCache(totalCostLimit: 16 * 1024 * 1024, countLimit: 64)
        let key = ThumbnailImageCache.Key(
            generation: UUID(),
            recordID: UUID(),
            thumbnailName: "thumb.png",
            updatedAt: Date(timeIntervalSince1970: 1_700_000_000),
            maxPixelSize: 240
        )

        #expect(cache.cachedImage(for: key) == nil)

        let probe = LoadProbe()
        let loaded = await cache.load(
            key: key,
            diskURL: {
                probe.recordDiskCall()
                return fileURL
            },
            fallbackData: {
                probe.recordFallbackCall()
                return nil
            }
        )

        let image = try #require(loaded)
        #expect(Int(image.size.width.rounded()) == 240)
        #expect(Int(image.size.height.rounded()) == 120)
        #expect(probe.diskCalls == 1)
        #expect(probe.fallbackCalls == 0)
        #expect(probe.sawMainThread == false)

        // O(1) synchronous cache hit after decode.
        let cached = try #require(cache.cachedImage(for: key))
        #expect(Int(cached.size.width.rounded()) == 240)
        #expect(Int(cached.size.height.rounded()) == 120)

        // Subsequent async load must return directly from cache without disk I/O.
        let second = try #require(await cache.load(
            key: key,
            diskURL: {
                probe.recordDiskCall()
                return fileURL
            },
            fallbackData: {
                probe.recordFallbackCall()
                return nil
            }
        ))
        #expect(Int(second.size.width.rounded()) == 240)
        #expect(probe.diskCalls == 1)
        #expect(probe.fallbackCalls == 0)
    }

    @MainActor
    @Test func fallbackDataDecodesOffMainActorWhenDiskFileIsMissing() async throws {
        let png = try encodedPNG(width: 800, height: 400)
        let cache = ThumbnailImageCache()
        let key = ThumbnailImageCache.Key(
            generation: UUID(),
            recordID: UUID(),
            thumbnailName: "missing.png",
            updatedAt: Date(timeIntervalSince1970: 1_700_000_100),
            maxPixelSize: 200
        )

        let probe = LoadProbe()
        let missingURL = FileManager.default.temporaryDirectory.appendingPathComponent("does-not-exist-\(UUID()).png")
        let loaded = await cache.load(
            key: key,
            diskURL: {
                probe.recordDiskCall()
                return missingURL
            },
            fallbackData: {
                probe.recordFallbackCall()
                return png
            }
        )

        let image = try #require(loaded)
        #expect(Int(image.size.width.rounded()) == 200)
        #expect(Int(image.size.height.rounded()) == 100)
        #expect(probe.diskCalls == 1)
        #expect(probe.fallbackCalls == 1)
        #expect(probe.sawMainThread == false)
        #expect(cache.cachedImage(for: key) != nil)
    }

    @Test func concurrentLoadsDeduplicateInFlightDecodeAndPartialCancellationPreservesRemainingWaiters() async throws {
        let png = try encodedPNG(width: 400, height: 200)
        let cache = ThumbnailImageCache()
        let key = ThumbnailImageCache.Key(
            generation: UUID(),
            recordID: UUID(),
            thumbnailName: "shared.png",
            updatedAt: Date(timeIntervalSince1970: 1_700_000_200),
            maxPixelSize: 160
        )

        let gate = AsyncGate()
        let probe = LoadProbe()

        let tasks: [Task<(width: Int, height: Int)?, Never>] = (0..<6).map { _ in
            Task {
                guard let img = await cache.load(
                    key: key,
                    diskURL: { nil },
                    fallbackData: {
                        probe.recordFallbackCall()
                        await gate.wait()
                        return png
                    }
                ) else {
                    return nil
                }
                return (Int(img.size.width.rounded()), Int(img.size.height.rounded()))
            }
        }

        // Wait until the single in-flight loader enters fallbackData.
        for _ in 0..<200 where probe.fallbackCalls == 0 {
            try await Task.sleep(for: .milliseconds(5))
        }
        #expect(probe.fallbackCalls == 1)

        // Cancel two of the six concurrent waiters while the decode is blocked.
        tasks[0].cancel()
        tasks[1].cancel()
        let cancelled0 = await tasks[0].value
        let cancelled1 = await tasks[1].value
        #expect(cancelled0 == nil)
        #expect(cancelled1 == nil)

        // Unblock the shared in-flight decode; remaining four waiters must all succeed.
        await gate.open()
        for index in 2..<6 {
            let dims = try #require(await tasks[index].value)
            #expect(dims.width == 160)
            #expect(dims.height == 80)
        }
        #expect(probe.fallbackCalls == 1)
        #expect(cache.cachedImage(for: key) != nil)
    }

    @Test func cancellingAllWaitersCancelsInFlightTaskWithoutCaching() async throws {
        let png = try encodedPNG(width: 300, height: 300)
        let cache = ThumbnailImageCache()
        let key = ThumbnailImageCache.Key(
            generation: UUID(),
            recordID: UUID(),
            thumbnailName: "cancel-all.png",
            updatedAt: Date(timeIntervalSince1970: 1_700_000_300),
            maxPixelSize: 120
        )

        let probe = LoadProbe()
        let task = Task<Bool, Never> {
            let result = await cache.load(
                key: key,
                diskURL: { nil },
                fallbackData: {
                    probe.recordFallbackCall()
                    try? await Task.sleep(for: .seconds(5))
                    if Task.isCancelled {
                        probe.markCancelled()
                        return nil
                    }
                    return png
                }
            )
            return result != nil
        }

        for _ in 0..<200 where probe.fallbackCalls == 0 {
            try await Task.sleep(for: .milliseconds(5))
        }
        task.cancel()
        #expect(await task.value == false)

        for _ in 0..<200 where !probe.wasCancelled {
            try await Task.sleep(for: .milliseconds(5))
        }
        #expect(probe.wasCancelled)
        #expect(cache.cachedImage(for: key) == nil)
    }

    @Test func invalidationEvictsGenerationsSelectivelyAndClearsAll() async throws {
        let png = try encodedPNG(width: 120, height: 120)
        let cache = ThumbnailImageCache()
        let genA = UUID()
        let genB = UUID()

        let keyA = ThumbnailImageCache.Key(generation: genA, recordID: UUID(), thumbnailName: "a.png", updatedAt: .now, maxPixelSize: 120)
        let keyB = ThumbnailImageCache.Key(generation: genB, recordID: UUID(), thumbnailName: "b.png", updatedAt: .now, maxPixelSize: 120)
        let keyNil = ThumbnailImageCache.Key(generation: nil, recordID: UUID(), thumbnailName: "nil.png", updatedAt: .now, maxPixelSize: 120)

        _ = try #require(await cache.load(key: keyA, fallbackData: { png }))
        _ = try #require(await cache.load(key: keyB, fallbackData: { png }))
        _ = try #require(await cache.load(key: keyNil, fallbackData: { png }))

        #expect(cache.cachedImage(for: keyA) != nil)
        #expect(cache.cachedImage(for: keyB) != nil)
        #expect(cache.cachedImage(for: keyNil) != nil)

        cache.invalidate(exceptGeneration: genA)
        #expect(cache.cachedImage(for: keyA) != nil)
        #expect(cache.cachedImage(for: keyB) == nil)
        #expect(cache.cachedImage(for: keyNil) == nil)

        // An in-flight load for another generation must be cancelled by invalidate(exceptGeneration:).
        let gate = AsyncGate()
        let probe = LoadProbe()
        let staleKey = ThumbnailImageCache.Key(generation: genB, recordID: UUID(), thumbnailName: "stale.png", updatedAt: .now, maxPixelSize: 120)
        let inFlightStale = Task<Bool, Never> {
            let image = await cache.load(
                key: staleKey,
                fallbackData: {
                    probe.recordFallbackCall()
                    await gate.wait()
                    return png
                }
            )
            return image != nil
        }
        for _ in 0..<200 where probe.fallbackCalls == 0 {
            try await Task.sleep(for: .milliseconds(5))
        }
        cache.invalidate(exceptGeneration: genA)
        await gate.open()
        #expect(await inFlightStale.value == false)
        #expect(cache.cachedImage(for: staleKey) == nil)
        #expect(cache.cachedImage(for: keyA) != nil)

        cache.invalidateAll()
        #expect(cache.cachedImage(for: keyA) == nil)
    }

    @Test func byteBudgetEnforcesCostEvictionAndCorruptDataReturnsNil() async throws {
        let png = try encodedPNG(width: 200, height: 200)
        let singleCost = 200 * 200 * 4
        let cache = ThumbnailImageCache(totalCostLimit: singleCost + 1024, countLimit: 100)

        let key1 = ThumbnailImageCache.Key(generation: UUID(), recordID: UUID(), thumbnailName: "1.png", updatedAt: .now, maxPixelSize: 200)
        let key2 = ThumbnailImageCache.Key(generation: UUID(), recordID: UUID(), thumbnailName: "2.png", updatedAt: .now, maxPixelSize: 200)
        let corruptKey = ThumbnailImageCache.Key(generation: UUID(), recordID: UUID(), thumbnailName: "bad.png", updatedAt: .now, maxPixelSize: 200)

        #expect(await cache.load(key: corruptKey, fallbackData: { Data("not-an-image".utf8) }) == nil)
        #expect(cache.cachedImage(for: corruptKey) == nil)

        _ = try #require(await cache.load(key: key1, fallbackData: { png }))
        #expect(cache.cachedImage(for: key1) != nil)

        _ = try #require(await cache.load(key: key2, fallbackData: { png }))
        #expect(cache.cachedImage(for: key2) != nil)
        #expect(cache.cachedImage(for: key1) == nil)
    }

    private func encodedPNG(width: Int, height: Int) throws -> Data {
        let context = try #require(CGContext(
            data: nil,
            width: width,
            height: height,
            bitsPerComponent: 8,
            bytesPerRow: width * 4,
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue
        ))
        context.setFillColor(CGColor(red: 0.2, green: 0.6, blue: 0.9, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        let cgImage = try #require(context.makeImage())
        let data = NSMutableData()
        let destination = try #require(CGImageDestinationCreateWithData(data, UTType.png.identifier as CFString, 1, nil))
        CGImageDestinationAddImage(destination, cgImage, nil)
        try #require(CGImageDestinationFinalize(destination))
        return data as Data
    }
}

private final class LoadProbe: @unchecked Sendable {
    private let lock = NSLock()
    private var _diskCalls = 0
    private var _fallbackCalls = 0
    private var _sawMainThread = false
    private var _wasCancelled = false

    var diskCalls: Int { lock.withLock { _diskCalls } }
    var fallbackCalls: Int { lock.withLock { _fallbackCalls } }
    var sawMainThread: Bool { lock.withLock { _sawMainThread } }
    var wasCancelled: Bool { lock.withLock { _wasCancelled } }

    func recordDiskCall() {
        let isMain = Thread.isMainThread
        lock.withLock {
            _diskCalls += 1
            if isMain { _sawMainThread = true }
        }
    }

    func recordFallbackCall() {
        let isMain = Thread.isMainThread
        lock.withLock {
            _fallbackCalls += 1
            if isMain { _sawMainThread = true }
        }
    }

    func markCancelled() {
        lock.withLock { _wasCancelled = true }
    }
}

private actor AsyncGate {
    private var isOpen = false
    private var waiters: [CheckedContinuation<Void, Never>] = []

    func wait() async {
        guard !isOpen else { return }
        await withCheckedContinuation { continuation in
            waiters.append(continuation)
        }
    }

    func open() {
        isOpen = true
        let pending = waiters
        waiters.removeAll()
        for continuation in pending {
            continuation.resume()
        }
    }
}
