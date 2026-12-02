import CloudKit
import Foundation
import SwiftData
import Testing
@testable import UPicData

struct NativeAccountObservationTests {
    private func directory() throws -> URL {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("UPicAccountEvent-\(UUID())")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        return directory
    }

    @Test func accountEventRevokesProofBeforeLocalReadAndRejectsStaleVerification() throws {
        let directory = try directory(); defer { try? FileManager.default.removeItem(at: directory) }
        let center = NotificationCenter()
        // No CloudKit identifier: exercise the real proof/transaction logic without
        // opening a cloud store or querying any real account.
        let persistence = try NativePersistence.open(directory: directory, cloudContainerIdentifier: nil,
            allowsCloudSync: true, notificationCenter: center)
        let epoch = persistence.accountEpoch
        try persistence.activateAccount("synthetic-A", verified: true, expectedAccountEpoch: epoch)
        let before = try persistence.withSelection { $0 }
        #expect(try persistence.withSelection { persistence.isAccountVerified($0) })
        try persistence.transaction { context, _ in
            let row = NativeMetadata(); row.key = "preserved"; row.value = Data([1]); context.insert(row)
        }

        center.post(name: .CKAccountChanged, object: nil)

        // Simulate an identity request remaining unavailable: no re-verification.
        // Local access must still withdraw the previous account's mirror proof.
        try persistence.transaction { context, selection in
            #expect(!persistence.isAccountVerified(selection))
            #expect(selection.active == before.active && selection.generation == before.generation)
            let count = try context.fetchCount(FetchDescriptor<NativeMetadata>())
            #expect(count == 1)
            let receipt = NativeJob(); receipt.id = UUID(); receipt.completionRecord = Data([2]); context.insert(receipt)
        }
        #expect(throws: LibraryError.accountChanged) {
            try persistence.activateAccount("synthetic-A", verified: true, expectedAccountEpoch: epoch)
        }
        #expect(try !persistence.withSelection { persistence.isAccountVerified($0) })
        try persistence.activateAccount("synthetic-A", verified: true, expectedAccountEpoch: persistence.accountEpoch)
        #expect(try persistence.withSelection { persistence.isAccountVerified($0) })
    }

    @Test func eventInsideTransactionRollsBackBeforeSavingAndLeavesLocalAccessAvailable() throws {
        let directory = try directory(); defer { try? FileManager.default.removeItem(at: directory) }
        let center = NotificationCenter()
        let persistence = try NativePersistence.open(directory: directory, cloudContainerIdentifier: nil,
            allowsCloudSync: true, notificationCenter: center)
        try persistence.activateAccount("synthetic-A", verified: true, expectedAccountEpoch: persistence.accountEpoch)
        let generation = try persistence.withSelection { $0.generation }

        #expect(throws: LibraryError.accountChanged) {
            try persistence.transaction(expectedGeneration: generation) { context, _ in
                let row = NativeMetadata(); row.key = "must-roll-back"; context.insert(row)
                center.post(name: .CKAccountChanged, object: nil)
            }
        }
        try persistence.transaction(expectedGeneration: generation) { context, selection in
            #expect(!persistence.isAccountVerified(selection))
            let count = try context.fetchCount(FetchDescriptor<NativeMetadata>())
            #expect(count == 0)
            let row = NativeMetadata(); row.key = "saved-locally"; context.insert(row)
        }
        #expect(try persistence.transaction { context, _ in try context.fetchCount(FetchDescriptor<NativeMetadata>()) } == 1)
    }
}
