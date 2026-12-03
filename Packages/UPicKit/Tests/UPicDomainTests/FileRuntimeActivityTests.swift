import Foundation
import Darwin
import Testing
@testable import UPicDomain

private final class RuntimeProbe: @unchecked Sendable {
    private let lock = NSLock()
    private var value = false
    private var releasedWhileProtected = false
    var entered: Bool { lock.withLock { value } }
    var releaseWasProtected: Bool { lock.withLock { releasedWhileProtected } }
    func enter() { lock.withLock { value = true } }
    func release(protected: Bool) { lock.withLock { releasedWhileProtected = protected } }
}

@Suite struct FileRuntimeActivityTests {
    @Test func deniedRuntimeNeverEntersCriticalWork() throws {
        let probe = RuntimeProbe()
        #expect(throws: CancellationError.self) {
            try FileRuntimeActivity.critical(reason: "denied", factory: { _ in throw CancellationError() }) { _ in
                probe.enter()
            }
        }
        #expect(!probe.entered)
    }

    @Test func deniedRuntimeNeverStartsAsyncWork() async throws {
        let probe = RuntimeProbe()
        await #expect(throws: CancellationError.self) {
            try await FileRuntimeActivity.perform(reason: "denied", factory: { _ in throw CancellationError() }) {
                probe.enter()
            }
        }
        #expect(!probe.entered)
    }

    @Test func expiryAbortsContendedLockWithoutTakingIt() throws {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("runtime-lock-\(UUID())")
        defer { try? FileManager.default.removeItem(at: file) }
        let owner = open(file.path, O_CREAT | O_RDWR, 0o600)
        let waiter = open(file.path, O_RDWR)
        defer { _ = flock(owner, LOCK_UN); Darwin.close(owner); Darwin.close(waiter) }
        #expect(flock(owner, LOCK_EX | LOCK_NB) == 0)
        let activity = FileRuntimeActivity(granted: true)
        final class ExpiryClock: @unchecked Sendable {
            let started = DispatchSemaphore(value: 0)
            let finished = DispatchSemaphore(value: 0)
            private let lock = NSLock()
            private var instant: ContinuousClock.Instant?
            var expiredAt: ContinuousClock.Instant? { lock.withLock { instant } }
            func markExpired() { lock.withLock { instant = ContinuousClock.now } }
        }
        let clock = ExpiryClock()
        // Use a dedicated thread rather than DispatchQueue.global() so CPU saturation
        // from concurrent test suites cannot starve expiry past acquireLock's deadline.
        Thread.detachNewThread {
            clock.started.signal()
            usleep(20_000)
            clock.markExpired()
            activity.expire()
            clock.finished.signal()
        }
        clock.started.wait()
        defer { clock.finished.wait() }
        let start = ContinuousClock.now
        #expect(throws: CancellationError.self) {
            try FileRuntimeActivity.critical(reason: "waiting", factory: { _ in activity }) { scope in
                try scope.acquireLock(waiter, timeout: 5)
            }
        }
        let finishedAt = ContinuousClock.now
        let expiredAt = try #require(clock.expiredAt)
        #expect(expiredAt.duration(to: finishedAt) < .seconds(1))
        #expect(start.duration(to: finishedAt) < .seconds(4))
        #expect(activity.isFinished)
        #expect(flock(waiter, LOCK_EX | LOCK_NB) != 0 && errno == EWOULDBLOCK)
    }

    @Test func contendedLockHasFiniteDeadlineEvenWithoutExpiry() throws {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("runtime-timeout-\(UUID())")
        defer { try? FileManager.default.removeItem(at: file) }
        let owner = open(file.path, O_CREAT | O_RDWR, 0o600), waiter = open(file.path, O_RDWR)
        defer { _ = flock(owner, LOCK_UN); Darwin.close(owner); Darwin.close(waiter) }
        #expect(flock(owner, LOCK_EX | LOCK_NB) == 0)
        let activity = FileRuntimeActivity(granted: true)
        defer { activity.finish() }
        let start = ContinuousClock.now
        #expect(throws: POSIXError.self) { try activity.acquireLock(waiter, timeout: 0.03) }
        #expect(start.duration(to: .now) < .seconds(1))
    }

    @Test(arguments: [false, true])
    func expirationAndCallerCancellationReleaseRealLockBeforeActivityEnds(expire: Bool) async throws {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("runtime-async-\(UUID())")
        defer { try? FileManager.default.removeItem(at: file) }
        let activity = FileRuntimeActivity(granted: true)
        let probe = RuntimeProbe()
        let task = Task {
            try await FileRuntimeActivity.perform(reason: "upload", factory: { _ in activity }) {
                let descriptor = open(file.path, O_CREAT | O_RDWR, 0o600)
                defer { Darwin.close(descriptor) }
                try activity.acquireLock(descriptor)
                defer {
                    _ = flock(descriptor, LOCK_UN)
                    probe.release(protected: !activity.isFinished)
                }
                probe.enter()
                try await Task.sleep(for: .seconds(60))
            }
        }
        let deadline = ContinuousClock.now.advanced(by: .seconds(3))
        while !probe.entered && ContinuousClock.now < deadline { try await Task.sleep(for: .milliseconds(1)) }
        #expect(probe.entered)
        if expire { activity.expire() } else { task.cancel() }
        await #expect(throws: CancellationError.self) { try await task.value }
        #expect(probe.releaseWasProtected)
        #expect(activity.isFinished)
        let descriptor = open(file.path, O_RDWR)
        defer { _ = flock(descriptor, LOCK_UN); Darwin.close(descriptor) }
        #expect(flock(descriptor, LOCK_EX | LOCK_NB) == 0)
    }

    @Test func expiredSynchronousScopeStopsNestedFileHelpers() throws {
        let activity = FileRuntimeActivity(granted: true)
        #expect(throws: CancellationError.self) {
            try FileRuntimeActivity.critical(reason: "catalog", factory: { _ in activity }) { _ in
                activity.expire()
                try FileRuntimeActivity.checkCurrent()
            }
        }
        #expect(activity.isFinished)
        // Thread-local lifetime must not leak into unrelated later work.
        try FileRuntimeActivity.checkCurrent()
    }
}
