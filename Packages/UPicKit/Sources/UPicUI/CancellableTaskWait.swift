import Foundation
import Synchronization

/// Stop waiting without cancelling a shared preparation task. Its own work may
/// still be needed by the app's monitor or another upload request.
func waitForSharedTask(_ task: Task<Void, Never>) async throws {
    let waiter = SharedTaskWaiter()
    try await withTaskCancellationHandler {
        try await withCheckedThrowingContinuation { continuation in
            waiter.install(continuation)
            Task {
                await task.value
                waiter.finish(cancelled: false)
            }
        }
    } onCancel: {
        waiter.finish(cancelled: true)
    }
}

private final class SharedTaskWaiter: Sendable {
    private struct State {
        var finished = false
        var cancelled = false
        var continuation: CheckedContinuation<Void, any Error>?
    }
    private let state = Mutex(State())

    func install(_ continuation: CheckedContinuation<Void, any Error>) {
        let outcome = state.withLock { value -> Bool? in
            if value.finished { return value.cancelled }
            value.continuation = continuation
            return nil
        }
        if let outcome { resume(continuation, cancelled: outcome) }
    }

    func finish(cancelled: Bool) {
        let continuation = state.withLock { value -> CheckedContinuation<Void, any Error>? in
            guard !value.finished else { return nil }
            value.finished = true; value.cancelled = cancelled
            let continuation = value.continuation
            value.continuation = nil
            return continuation
        }
        if let continuation { resume(continuation, cancelled: cancelled) }
    }

    private func resume(_ continuation: CheckedContinuation<Void, any Error>, cancelled: Bool) {
        if cancelled { continuation.resume(throwing: CancellationError()) }
        else { continuation.resume() }
    }
}
