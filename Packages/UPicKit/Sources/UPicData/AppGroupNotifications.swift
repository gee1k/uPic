import CoreFoundation
import Foundation

/// High-level category of a local, CloudKit, or cross-process change in the shared library.
public enum LibraryChangeKind: String, Equatable, Hashable, Sendable {
    case library
    case jobs
    case syncStatus
    case account
}

/// App-Group-prefixed Darwin notification names (zero open file descriptors,
/// safe across App / Share Extension / Finder Extension suspension on iOS and macOS).
public enum AppGroupNotificationName: String, Equatable, Hashable, CaseIterable, Sendable {
    case libraryChanged = "group.svend.uPic.libraryChanged"
    case jobsChanged = "group.svend.uPic.jobsChanged"
    case catalogChanged = "group.svend.uPic.catalogChanged"
}

/// Lightweight cross-process Darwin notification helper using `CFNotificationCenterGetDarwinNotifyCenter()`.
public enum AppGroupNotifications {
    public static func post(_ name: AppGroupNotificationName) {
        DarwinNotificationHub.shared.post(name.rawValue)
    }

    /// Observe cross-process Darwin notifications for `name`.
    /// Cancelling or terminating the returned stream cleanly unregisters the observer.
    public static func notifications(for name: AppGroupNotificationName) -> AsyncStream<Void> {
        AsyncStream(bufferingPolicy: .bufferingNewest(8)) { continuation in
            let cancel = observe(name) {
                continuation.yield(())
            }
            continuation.onTermination = { _ in
                cancel()
            }
        }
    }

    /// Register a callback for `name`, returning an idempotent cancellation closure.
    @discardableResult
    public static func observe(_ name: AppGroupNotificationName,
                               handler: @escaping @Sendable () -> Void) -> @Sendable () -> Void {
        let token = DarwinNotificationHub.shared.addObserver(for: name.rawValue, handler: handler)
        return {
            DarwinNotificationHub.shared.removeObserver(token, for: name.rawValue)
        }
    }

    static func activeObserverCount(for name: AppGroupNotificationName) -> Int {
        DarwinNotificationHub.shared.observerCount(for: name.rawValue)
    }
}

/// Thread-safe in-process fan-out broadcaster for `LibraryChangeKind`.
final class LibraryChangeBroadcaster: @unchecked Sendable {
    private let lock = NSLock()
    private var handlers: [UUID: @Sendable (LibraryChangeKind) -> Void] = [:]

    func subscribe(_ handler: @escaping @Sendable (LibraryChangeKind) -> Void) -> @Sendable () -> Void {
        let id = UUID()
        lock.withLock { handlers[id] = handler }
        return { [weak self] in
            self?.lock.withLock { _ = self?.handlers.removeValue(forKey: id) }
        }
    }

    func broadcast(_ kind: LibraryChangeKind) {
        let current = lock.withLock { Array(handlers.values) }
        for handler in current {
            handler(kind)
        }
    }

    func broadcast(_ kinds: [LibraryChangeKind]) {
        guard !kinds.isEmpty else { return }
        let current = lock.withLock { Array(handlers.values) }
        guard !current.isEmpty else { return }
        for kind in kinds {
            for handler in current {
                handler(kind)
            }
        }
    }

    var activeSubscriberCount: Int {
        lock.withLock { handlers.count }
    }
}

/// Immortal process-wide Darwin notification dispatcher. Because the singleton is never
/// deallocated, removing a CoreFoundation observer cannot race with an in-flight callback.
private final class DarwinNotificationHub: @unchecked Sendable {
    static let shared = DarwinNotificationHub()

    private let registrationLock = NSLock()
    private var registeredNames: Set<String> = []

    private let handlersLock = NSLock()
    private var handlers: [String: [UUID: @Sendable () -> Void]] = [:]

    private init() {}

    func post(_ name: String) {
        guard let center = CFNotificationCenterGetDarwinNotifyCenter() else { return }
        CFNotificationCenterPostNotification(center, CFNotificationName(name as CFString), nil, nil, true)
    }

    func addObserver(for name: String, handler: @escaping @Sendable () -> Void) -> UUID {
        let token = UUID()
        registrationLock.lock()
        defer { registrationLock.unlock() }
        handlersLock.withLock {
            var map = handlers[name] ?? [:]
            map[token] = handler
            handlers[name] = map
        }
        if !registeredNames.contains(name), let center = CFNotificationCenterGetDarwinNotifyCenter() {
            let observer = Unmanaged.passUnretained(self).toOpaque()
            CFNotificationCenterAddObserver(
                center,
                observer,
                darwinNotificationCallback,
                name as CFString,
                nil,
                .deliverImmediately
            )
            registeredNames.insert(name)
        }
        return token
    }

    func removeObserver(_ token: UUID, for name: String) {
        registrationLock.lock()
        defer { registrationLock.unlock() }
        let isEmpty = handlersLock.withLock { () -> Bool in
            handlers[name]?[token] = nil
            if handlers[name]?.isEmpty == true {
                handlers[name] = nil
                return true
            }
            return handlers[name] == nil
        }
        if isEmpty, registeredNames.contains(name), let center = CFNotificationCenterGetDarwinNotifyCenter() {
            let observer = Unmanaged.passUnretained(self).toOpaque()
            CFNotificationCenterRemoveObserver(
                center,
                observer,
                CFNotificationName(name as CFString),
                nil
            )
            registeredNames.remove(name)
        }
    }

    func observerCount(for name: String) -> Int {
        handlersLock.withLock { handlers[name]?.count ?? 0 }
    }

    fileprivate func dispatch(_ name: String) {
        let current = handlersLock.withLock { handlers[name].map { Array($0.values) } ?? [] }
        for handler in current {
            handler()
        }
    }
}

private let darwinNotificationCallback: CFNotificationCallback = { _, observer, name, _, _ in
    guard let observer, let name else { return }
    let hub = Unmanaged<DarwinNotificationHub>.fromOpaque(observer).takeUnretainedValue()
    hub.dispatch(name.rawValue as String)
}
