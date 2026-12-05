import CoreGraphics
import Foundation
import ImageIO
#if os(macOS)
import AppKit
typealias PlatformImage = NSImage
#else
import UIKit
typealias PlatformImage = UIImage
#endif

/// Thread-safe, byte-budgeted decoded-image cache for history and upload thumbnails.
/// Reads disk files and downsamples via ImageIO completely off `@MainActor`,
/// deduplicates concurrent in-flight loads per key, and clears automatically on
/// iOS memory warnings or library generation changes.
final class ThumbnailImageCache: NSObject, NSCacheDelegate, @unchecked Sendable {
    static let shared = ThumbnailImageCache()
    static let defaultTotalCostLimit = 48 * 1024 * 1024
    static let defaultCountLimit = 400

    struct Key: Hashable, Sendable {
        let generation: UUID?
        let recordID: UUID
        let thumbnailName: String
        let updatedAt: Date
        let maxPixelSize: Int

        init(generation: UUID?, recordID: UUID, thumbnailName: String, updatedAt: Date, maxPixelSize: Int) {
            self.generation = generation
            self.recordID = recordID
            self.thumbnailName = thumbnailName
            self.updatedAt = updatedAt
            self.maxPixelSize = max(1, maxPixelSize)
        }
    }

    private final class KeyBox: NSObject {
        let key: Key

        init(_ key: Key) {
            self.key = key
        }

        override var hash: Int { key.hashValue }

        override func isEqual(_ object: Any?) -> Bool {
            guard let other = object as? KeyBox else { return false }
            return key == other.key
        }
    }

    private final class CacheEntry: NSObject {
        let id: UInt64
        let key: Key
        let cgImage: CGImage
        let cost: Int

        init(id: UInt64, key: Key, cgImage: CGImage, cost: Int) {
            self.id = id
            self.key = key
            self.cgImage = cgImage
            self.cost = cost
        }
    }

    private final class WaiterBox: @unchecked Sendable {
        var cancelled = false
        var continuation: CheckedContinuation<CGImage?, Never>?
    }

    private final class InFlightLoad: @unchecked Sendable {
        let id = UUID()
        let key: Key
        var task: Task<Void, Never>?
        var cancelled = false
        var waiters: [UUID: WaiterBox] = [:]

        init(key: Key) {
            self.key = key
        }
    }

    private let cache: NSCache<KeyBox, CacheEntry>
    private let lock = NSLock()
    private var nextEntryID: UInt64 = 0
    private var trackedKeys: [UUID?: [Key: UInt64]] = [:]
    private var inFlight: [Key: InFlightLoad] = [:]
    #if os(iOS)
    private nonisolated(unsafe) var memoryWarningObserver: (any NSObjectProtocol)?
    #endif

    init(totalCostLimit: Int = ThumbnailImageCache.defaultTotalCostLimit,
         countLimit: Int = ThumbnailImageCache.defaultCountLimit) {
        let cache = NSCache<KeyBox, CacheEntry>()
        cache.totalCostLimit = max(0, totalCostLimit)
        cache.countLimit = max(0, countLimit)
        self.cache = cache
        super.init()
        self.cache.delegate = self
        #if os(iOS)
        self.memoryWarningObserver = NotificationCenter.default.addObserver(
            forName: UIApplication.didReceiveMemoryWarningNotification,
            object: nil,
            queue: nil
        ) { [weak self] _ in
            self?.invalidateAll()
        }
        #endif
    }

    deinit {
        #if os(iOS)
        if let memoryWarningObserver {
            NotificationCenter.default.removeObserver(memoryWarningObserver)
        }
        #endif
        let drained: [(Task<Void, Never>?, [CheckedContinuation<CGImage?, Never>])] = lock.withLock {
            let loads = Array(inFlight.values)
            inFlight.removeAll()
            return loads.map { drainLocked($0) }
        }
        for (task, continuations) in drained {
            task?.cancel()
            for continuation in continuations {
                continuation.resume(returning: nil)
            }
        }
    }

    /// O(1) synchronous lookup for SwiftUI view initialization and `body` rendering.
    func cachedImage(for key: Key) -> PlatformImage? {
        guard let entry = cache.object(forKey: KeyBox(key)) else { return nil }
        return Self.platformImage(from: entry.cgImage)
    }

    /// Loads, downsamples, and caches the decoded thumbnail off `@MainActor`.
    /// Concurrent callers requesting the same `key` share a single in-flight decode.
    func load(
        key: Key,
        diskURL: @escaping @Sendable () -> URL? = { nil },
        fallbackData: @escaping @Sendable () async -> Data? = { nil }
    ) async -> sending PlatformImage? {
        guard !Task.isCancelled else { return nil }
        if let entry = cache.object(forKey: KeyBox(key)) {
            return Self.platformImage(from: entry.cgImage)
        }

        let waiterID = UUID()
        let waiter = WaiterBox()
        let cgImage: CGImage? = await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                enum Registration {
                    case immediate(CGImage?)
                    case joined
                    case started(InFlightLoad)
                }

                let registration: Registration = lock.withLock {
                    if waiter.cancelled {
                        return .immediate(nil)
                    }
                    waiter.continuation = continuation
                    if let existing = inFlight[key] {
                        existing.waiters[waiterID] = waiter
                        return .joined
                    }
                    let load = InFlightLoad(key: key)
                    load.waiters[waiterID] = waiter
                    inFlight[key] = load
                    return .started(load)
                }

                switch registration {
                case .immediate(let image):
                    continuation.resume(returning: image)
                case .joined:
                    break
                case .started(let load):
                    let task = Task.detached(priority: .userInitiated) { [self] in
                        let decoded = await self.performDecode(
                            key: key,
                            diskURL: diskURL,
                            fallbackData: fallbackData
                        )
                        self.complete(load: load, result: decoded)
                    }
                    let shouldCancel: Bool = lock.withLock {
                        if load.cancelled {
                            return true
                        }
                        load.task = task
                        return false
                    }
                    if shouldCancel {
                        task.cancel()
                    }
                }
            }
        } onCancel: {
            let (continuation, taskToCancel): (CheckedContinuation<CGImage?, Never>?, Task<Void, Never>?) = lock.withLock {
                waiter.cancelled = true
                let pending = waiter.continuation
                waiter.continuation = nil
                var cancelTask: Task<Void, Never>?
                if let existing = inFlight[key], existing.waiters.removeValue(forKey: waiterID) != nil {
                    if existing.waiters.isEmpty {
                        inFlight.removeValue(forKey: key)
                        existing.cancelled = true
                        cancelTask = existing.task
                        existing.task = nil
                    }
                }
                return (pending, cancelTask)
            }
            taskToCancel?.cancel()
            continuation?.resume(returning: nil)
        }

        guard let cgImage else { return nil }
        return Self.platformImage(from: cgImage)
    }

    func invalidateAll() {
        let drained: [(Task<Void, Never>?, [CheckedContinuation<CGImage?, Never>])] = lock.withLock {
            trackedKeys.removeAll()
            let loads = Array(inFlight.values)
            inFlight.removeAll()
            return loads.map { drainLocked($0) }
        }
        cache.removeAllObjects()
        for (task, continuations) in drained {
            task?.cancel()
            for continuation in continuations {
                continuation.resume(returning: nil)
            }
        }
    }

    func invalidate(exceptGeneration generation: UUID?) {
        let (keysToRemove, drained): ([Key], [(Task<Void, Never>?, [CheckedContinuation<CGImage?, Never>])]) = lock.withLock {
            var removeKeys: [Key] = []
            for gen in Array(trackedKeys.keys) where gen != generation {
                if let entries = trackedKeys.removeValue(forKey: gen) {
                    removeKeys.append(contentsOf: entries.keys)
                }
            }
            var cancelledLoads: [InFlightLoad] = []
            for key in Array(inFlight.keys) where key.generation != generation {
                if let load = inFlight.removeValue(forKey: key) {
                    cancelledLoads.append(load)
                }
            }
            return (removeKeys, cancelledLoads.map { drainLocked($0) })
        }
        for key in keysToRemove {
            cache.removeObject(forKey: KeyBox(key))
        }
        for (task, continuations) in drained {
            task?.cancel()
            for continuation in continuations {
                continuation.resume(returning: nil)
            }
        }
    }

    func cache(_ cache: NSCache<AnyObject, AnyObject>, willEvictObject obj: Any) {
        guard let entry = obj as? CacheEntry else { return }
        lock.withLock {
            guard trackedKeys[entry.key.generation]?[entry.key] == entry.id else { return }
            trackedKeys[entry.key.generation]?.removeValue(forKey: entry.key)
            if trackedKeys[entry.key.generation]?.isEmpty == true {
                trackedKeys.removeValue(forKey: entry.key.generation)
            }
        }
    }

    private func drainLocked(_ load: InFlightLoad) -> (Task<Void, Never>?, [CheckedContinuation<CGImage?, Never>]) {
        load.cancelled = true
        let task = load.task
        load.task = nil
        let continuations = load.waiters.values.compactMap { box -> CheckedContinuation<CGImage?, Never>? in
            let continuation = box.continuation
            box.continuation = nil
            return continuation
        }
        load.waiters.removeAll()
        return (task, continuations)
    }

    private func performDecode(
        key: Key,
        diskURL: @Sendable () -> URL?,
        fallbackData: @Sendable () async -> Data?
    ) async -> CGImage? {
        guard !Task.isCancelled else { return nil }
        let maxPixelSize = max(1, key.maxPixelSize)
        if let url = diskURL(),
           let image = Self.downsample(url: url, maxPixelSize: maxPixelSize) {
            return image
        }
        guard !Task.isCancelled else { return nil }
        guard let data = await fallbackData(), !data.isEmpty else { return nil }
        guard !Task.isCancelled else { return nil }
        return Self.downsample(data: data, maxPixelSize: maxPixelSize)
    }

    private func complete(load: InFlightLoad, result: CGImage?) {
        if let result {
            store(cgImage: result, for: load)
        }
        let (delivered, continuations): (CGImage?, [CheckedContinuation<CGImage?, Never>]) = lock.withLock {
            guard inFlight[load.key]?.id == load.id else { return (nil, []) }
            inFlight.removeValue(forKey: load.key)
            load.task = nil
            let pending = load.waiters.values.compactMap { box -> CheckedContinuation<CGImage?, Never>? in
                let continuation = box.continuation
                box.continuation = nil
                return continuation
            }
            load.waiters.removeAll()
            return (load.cancelled ? nil : result, pending)
        }
        for continuation in continuations {
            continuation.resume(returning: delivered)
        }
    }

    private func store(cgImage: CGImage, for load: InFlightLoad) {
        let cost = max(1, cgImage.width * cgImage.height * 4)
        let entry: CacheEntry? = lock.withLock {
            guard !load.cancelled else { return nil }
            nextEntryID &+= 1
            let id = nextEntryID
            trackedKeys[load.key.generation, default: [:]][load.key] = id
            return CacheEntry(id: id, key: load.key, cgImage: cgImage, cost: cost)
        }
        guard let entry else { return }
        let box = KeyBox(load.key)
        cache.setObject(entry, forKey: box, cost: cost)

        // If an invalidation raced while setObject was executing, remove the stale entry.
        let stillTracked = lock.withLock {
            trackedKeys[load.key.generation]?[load.key] == entry.id
        }
        if !stillTracked, cache.object(forKey: box) === entry {
            cache.removeObject(forKey: box)
        }
    }

    private static func downsample(url: URL, maxPixelSize: Int) -> CGImage? {
        let sourceOptions: [CFString: Any] = [kCGImageSourceShouldCache: false]
        guard let source = CGImageSourceCreateWithURL(url as CFURL, sourceOptions as CFDictionary) else {
            return nil
        }
        return createThumbnail(from: source, maxPixelSize: maxPixelSize)
    }

    private static func downsample(data: Data, maxPixelSize: Int) -> CGImage? {
        let sourceOptions: [CFString: Any] = [kCGImageSourceShouldCache: false]
        guard let source = CGImageSourceCreateWithData(data as CFData, sourceOptions as CFDictionary) else {
            return nil
        }
        return createThumbnail(from: source, maxPixelSize: maxPixelSize)
    }

    private static func createThumbnail(from source: CGImageSource, maxPixelSize: Int) -> CGImage? {
        let thumbnailOptions: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: max(1, maxPixelSize),
            kCGImageSourceShouldCacheImmediately: true
        ]
        guard let image = CGImageSourceCreateThumbnailAtIndex(source, 0, thumbnailOptions as CFDictionary),
              image.width > 0, image.height > 0 else {
            return nil
        }
        return image
    }

    private static func platformImage(from cgImage: CGImage) -> PlatformImage {
        #if os(macOS)
        NSImage(cgImage: cgImage, size: NSSize(width: cgImage.width, height: cgImage.height))
        #else
        UIImage(cgImage: cgImage)
        #endif
    }
}
