import Foundation
import Darwin

/// Finite iOS runtime for work that owns App Group file locks. Foundation's
/// expiring activity is safe in both the containing app and an app extension.
/// The activity remains open until the actual worker has released its locks.
public final class FileRuntimeActivity: @unchecked Sendable {
    public typealias Factory = @Sendable (String) throws -> FileRuntimeActivity

    private let condition = NSCondition()
    private var granted: Bool
    private var expired = false
    private var finished = false
    private var cancellation: (@Sendable () -> Void)?
    private static let threadKey = "com.svend.uPic.file-runtime-activity"

    init(granted: Bool) { self.granted = granted }

    /// Acquire runtime before opening a critical section. Denied/expired runtime
    /// must not be treated as permission to start new file operations.
    public static func begin(reason: String) throws -> FileRuntimeActivity {
        #if os(iOS)
        let activity = FileRuntimeActivity(granted: false)
        ProcessInfo.processInfo.performExpiringActivity(withReason: reason) { expired in
            if expired { activity.expire(); return }
            activity.holdAssertion()
        }
        do { try activity.waitForGrant() }
        catch { activity.finish(); throw error }
        return activity
        #else
        return FileRuntimeActivity(granted: true)
        #endif
    }

    /// Preserve the caller's thread/actor for synchronous persistence operations.
    /// In particular, recursive transaction locks must not move to another queue.
    public static func critical<T>(reason: String, factory: Factory = begin,
                                   _ operation: (FileRuntimeActivity) throws -> T) throws -> T {
        let activity = try factory(reason)
        defer { activity.finish() }
        try activity.check()
        let dictionary = Thread.current.threadDictionary
        let previous = dictionary[threadKey]
        dictionary[threadKey] = activity
        defer {
            if let previous { dictionary[threadKey] = previous }
            else { dictionary.removeObject(forKey: threadKey) }
        }
        return try operation(activity)
    }

    /// Cancellation reaches the real worker, not just a caller awaiting it. The
    /// worker's defers release file locks before finish ends the runtime assertion.
    public static func perform<T: Sendable>(reason: String, factory: Factory = begin,
        _ operation: @escaping @Sendable () async throws -> T) async throws -> T {
        try Task.checkCancellation()
        let activity = try factory(reason)
        defer { activity.finish() }
        try activity.check()
        let worker = Task {
            try activity.check()
            return try await operation()
        }
        activity.onExpiration { worker.cancel() }
        return try await withTaskCancellationHandler {
            try await worker.value
        } onCancel: { worker.cancel() }
    }

    /// Check between bounded I/O operations and while waiting for a shared lock.
    public func check() throws {
        condition.lock()
        let allowed = granted && !expired && !finished
        condition.unlock()
        if !allowed { throw CancellationError() }
    }

    /// Synchronous helpers deep inside a critical section can observe expiry
    /// without passing an OS lifetime token through business interfaces.
    public static func checkCurrent() throws {
        try (Thread.current.threadDictionary[threadKey] as? FileRuntimeActivity)?.check()
    }

    var isFinished: Bool {
        condition.lock()
        defer { condition.unlock() }
        return finished
    }

    /// A blocking flock can strand a process during suspension. Poll only within
    /// a finite deadline and check expiry before and immediately after acquisition.
    public func acquireLock(_ descriptor: Int32, timeout: TimeInterval = 2) throws {
        let deadline = ContinuousClock.now.advanced(by: .seconds(timeout))
        while true {
            try check()
            if flock(descriptor, LOCK_EX | LOCK_NB) == 0 {
                do { try check(); return }
                catch { _ = flock(descriptor, LOCK_UN); throw error }
            }
            let code = errno
            guard code == EWOULDBLOCK || code == EINTR else {
                throw POSIXError(POSIXErrorCode(rawValue: code) ?? .EIO)
            }
            guard ContinuousClock.now < deadline else { throw POSIXError(.ETIMEDOUT) }
            usleep(5_000)
        }
    }

    public func finish() {
        condition.lock()
        finished = true
        cancellation = nil
        condition.broadcast()
        condition.unlock()
    }

    func onExpiration(_ action: @escaping @Sendable () -> Void) {
        condition.lock()
        cancellation = action
        let shouldCancel = expired
        condition.unlock()
        if shouldCancel { action() }
    }

    func expire() {
        condition.lock()
        expired = true
        let action = cancellation
        condition.broadcast()
        condition.unlock()
        action?()
    }

    private func waitForGrant() throws {
        condition.lock()
        defer { condition.unlock() }
        let deadline = Date(timeIntervalSinceNow: 2)
        while !granted && !expired && !finished {
            if !condition.wait(until: deadline) { throw CancellationError() }
        }
        guard granted, !expired, !finished else { throw CancellationError() }
    }

    private func holdAssertion() {
        condition.lock()
        if !expired && !finished {
            granted = true
            condition.broadcast()
            // Returning after launching an async Task would end protection too
            // early. Expiration cancels work; the worker then releases its locks.
            while !finished { condition.wait() }
        }
        condition.unlock()
    }
}
