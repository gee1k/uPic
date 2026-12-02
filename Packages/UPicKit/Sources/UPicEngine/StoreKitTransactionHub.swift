import Foundation
import StoreKit

/// One StoreKit update connection for the containing application's lifetime.
/// Subscribers receive verified events synchronously; ownership snapshots are
/// never cached or replayed by this hub. Extensions never subscribe.
@MainActor final class StoreKitTransactionHub {
    static let shared = StoreKitTransactionHub()

    private struct Subscriber {
        weak var entitlements: Entitlements?
    }
    private struct Event: Hashable {
        let transactionID: UInt64
        let signedDate: Date
        let revocationDate: Date?

        init(_ transaction: Transaction) {
            transactionID = transaction.id
            signedDate = transaction.signedDate
            revocationDate = transaction.revocationDate
        }
    }

    private var subscribers: [ObjectIdentifier: Subscriber] = [:]
    private var listener: Task<Void, Never>?
    // Only overlapping completion operations are deduplicated. finish() has
    // no success result; a later redelivery must remain eligible for retry.
    private var finishing: [Event: Task<Void, Never>] = [:]

    private init() {}

    func subscribe(_ entitlements: Entitlements) {
        subscribers[ObjectIdentifier(entitlements)] = Subscriber(entitlements: entitlements)
        guard listener == nil else { return }
        listener = Task { [weak self] in
            for await result in Transaction.updates {
                guard !Task.isCancelled else { return }
                guard case .verified(let transaction) = result else { continue }
                await self?.receive(transaction)
            }
        }
    }

    func unsubscribe(_ entitlements: Entitlements) {
        subscribers.removeValue(forKey: ObjectIdentifier(entitlements))
        // Keep the process-wide iterator alive when a view/model closes.
        // Rebuilding its StoreKit connection can miss external approval events.
    }

    /// Purchase results and external updates share delivery and completion.
    /// Unverified or unrelated products never reach the completion operation.
    @discardableResult
    func receive(_ transaction: Transaction) async -> Bool {
        guard dispatch(transaction) else { return false }
        let event = Event(transaction)
        if let task = finishing[event] {
            await task.value
            return true
        }
        let task = Task<Void, Never> { [weak self] in
            await transaction.finish()
            self?.finishing.removeValue(forKey: event)
        }
        finishing[event] = task
        await task.value
        return true
    }

    /// No strong subscriber reference crosses an asynchronous finish call.
    private func dispatch(_ transaction: Transaction) -> Bool {
        var accepted = false
        var expired: [ObjectIdentifier] = []
        for (identifier, subscriber) in subscribers {
            guard let entitlements = subscriber.entitlements else {
                expired.append(identifier)
                continue
            }
            if entitlements.acceptVerifiedTransaction(transaction) { accepted = true }
        }
        for identifier in expired { subscribers.removeValue(forKey: identifier) }
        return accepted
    }

    /// Await already-delivered transactions before a test resets its shared
    /// StoreKit environment. This does not stop the application's iterator.
    func drainFinishingTransactions() async {
        while !finishing.isEmpty {
            let tasks = Array(finishing.values)
            for task in tasks { await task.value }
        }
    }
}
