import XCTest
@testable import UPicUI

final class CancellableTaskWaitTests: XCTestCase {
    func testCancellationStopsWaitingWithoutCancellingSharedPreparation() async {
        let gate = PreparationGate()
        let shared = Task { await gate.wait() }
        let cancelled = expectation(description: "Cancellation returns before shared preparation finishes")
        let waiter = Task {
            do {
                try await waitForSharedTask(shared)
                XCTFail("Cancelled waiter must not report success")
            } catch is CancellationError { cancelled.fulfill() }
            catch { XCTFail("Unexpected error: \(error)") }
        }
        waiter.cancel()
        await fulfillment(of: [cancelled], timeout: 2)
        XCTAssertFalse(shared.isCancelled)
        await gate.release()
        await shared.value
        await waiter.value
    }

    func testCompletedTaskRemainsReusableAfterAnotherWaiterWasCancelled() async throws {
        let shared = Task {}
        await shared.value
        let cancelled = Task {
            do { try await waitForSharedTask(shared) } catch is CancellationError {} catch { XCTFail("Unexpected error") }
        }
        cancelled.cancel()
        await cancelled.value
        try await waitForSharedTask(shared)
        XCTAssertFalse(shared.isCancelled)
    }
}

private actor PreparationGate {
    private var open = false
    private var continuation: CheckedContinuation<Void, Never>?
    func wait() async {
        guard !open else { return }
        await withCheckedContinuation { continuation = $0 }
    }
    func release() { open = true; continuation?.resume(); continuation = nil }
}
