#if os(iOS)
import Darwin
import Foundation
import XCTest
import UPicDomain

/// Executes Foundation's real iOS assertion branch in the signed app host.
/// Only disposable local locks are used; no StoreKit, Photos, or cloud I/O.
final class FileRuntimeActivityHostedTests: XCTestCase {
    @MainActor func testNativeCriticalScopePreservesThreadAndReleasesLock() throws {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("upic-runtime-host-\(UUID())")
        defer { try? FileManager.default.removeItem(at: file) }
        let thread = Thread.current
        try FileRuntimeActivity.critical(reason: "uPic Runtime Verification") { activity in
            XCTAssertTrue(Thread.current === thread)
            let descriptor = open(file.path, O_CREAT | O_RDWR, 0o600)
            XCTAssertGreaterThanOrEqual(descriptor, 0)
            defer { _ = flock(descriptor, LOCK_UN); Darwin.close(descriptor) }
            try activity.acquireLock(descriptor)
            try FileRuntimeActivity.checkCurrent()
        }
        let probe = open(file.path, O_RDWR)
        defer { _ = flock(probe, LOCK_UN); Darwin.close(probe) }
        XCTAssertEqual(flock(probe, LOCK_EX | LOCK_NB), 0)
    }

    func testNativeAsyncScopeCancelsWorkerBeforeReleasingRuntime() async throws {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("upic-runtime-async-host-\(UUID())")
        defer { try? FileManager.default.removeItem(at: file) }
        let probe = RuntimeHostedProbe()
        let worker = Task {
            try await FileRuntimeActivity.perform(reason: "uPic Async Runtime Verification") {
                let descriptor = open(file.path, O_CREAT | O_RDWR, 0o600)
                guard descriptor >= 0 else { throw POSIXError(.EIO) }
                defer { _ = flock(descriptor, LOCK_UN); Darwin.close(descriptor); probe.didRelease() }
                guard flock(descriptor, LOCK_EX | LOCK_NB) == 0 else { throw POSIXError(.EIO) }
                probe.didAcquire()
                try await Task.sleep(for: .seconds(10))
            }
        }
        let deadline = ContinuousClock.now.advanced(by: .seconds(3))
        while !probe.acquired, ContinuousClock.now < deadline { try await Task.sleep(for: .milliseconds(10)) }
        worker.cancel()
        do { try await worker.value; XCTFail("The real worker must observe cancellation") }
        catch is CancellationError {}
        XCTAssertTrue(probe.acquired, "Foundation must grant runtime before critical work starts")
        XCTAssertTrue(probe.released, "Worker cleanup must complete before the scope returns")
        let descriptor = open(file.path, O_RDWR)
        defer { _ = flock(descriptor, LOCK_UN); Darwin.close(descriptor) }
        XCTAssertEqual(flock(descriptor, LOCK_EX | LOCK_NB), 0)
    }
}

private final class RuntimeHostedProbe: @unchecked Sendable {
    private let lock = NSLock()
    private var didAcquireValue = false
    private var didReleaseValue = false
    var acquired: Bool { lock.withLock { didAcquireValue } }
    var released: Bool { lock.withLock { didReleaseValue } }
    func didAcquire() { lock.withLock { didAcquireValue = true } }
    func didRelease() { lock.withLock { didReleaseValue = true } }
}
#endif
