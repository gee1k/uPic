import Foundation
import XCTest

final class FinderFolderAccessTests: XCTestCase {
    func testOnlyImmediateFoldersAreRequestedWithoutBroadeningSelection() throws {
        let first = URL(fileURLWithPath: "/tmp/fixture-a/旅行, 100% & #.txt")
        let second = URL(fileURLWithPath: "/tmp/fixture-b/b.txt")
        let folders = try FinderFolderAuthorization.folders(for: [first, second, first])
        XCTAssertEqual(folders, [first, second].map { FinderFolderAuthorization.canonical($0.deletingLastPathComponent()) })
        XCTAssertThrowsError(try FinderFolderAuthorization.folders(for: [URL(fileURLWithPath: "/root-file.txt")]))
        XCTAssertFalse(FinderFolderAuthorization.accepts(URL(fileURLWithPath: "/tmp"), expected: folders[0]))
        XCTAssertFalse(FinderFolderAuthorization.accepts(URL(fileURLWithPath: "/"), expected: folders[0]))
        XCTAssertFalse(FinderFolderAuthorization.accepts(URL(string: "https://example.com")!, expected: folders[0]))
        XCTAssertFalse(FinderFolderAuthorization.accepts(URL(string: "file://untrusted.example" + folders[0].path)!, expected: folders[0]))
        XCTAssertFalse(FinderFolderAuthorization.accepts(URL(string: folders[0].absoluteString + "?path=/tmp")!, expected: folders[0]))
        XCTAssertTrue(FinderFolderAuthorization.accepts(folders[0], expected: folders[0]))
    }

    func testDirectoriesAndSymlinksRejectCompleteBatchBeforeHandoff() throws {
        let root = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let file = root.appendingPathComponent("valid.txt")
        try Data("public fixture".utf8).write(to: file)
        let link = root.appendingPathComponent("link.txt")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: file)
        XCTAssertNoThrow(try FinderFolderAuthorization.validateRegularFiles([file]))
        XCTAssertThrowsError(try FinderFolderAuthorization.validateRegularFiles([file, root]))
        XCTAssertThrowsError(try FinderFolderAuthorization.validateRegularFiles([file, link]))
    }

    func testReadOnlyGrantPersistsAndCanBeReusedWithoutNewSelection() throws {
        let root = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let folder = root.appendingPathComponent("input", isDirectory: true)
        let storage = root.appendingPathComponent("permissions/grants.json")
        let tracker = Tracker()
        let operations = tracker.operations(folder: folder)
        let first = FinderFolderAccess(storage: storage, operations: operations)
        let lease = try first.saveGrant(folder, expected: folder)
        XCTAssertEqual(tracker.active, 1)
        lease.release(); XCTAssertEqual(tracker.active, 0)
        let restarted = FinderFolderAccess(storage: storage, operations: operations)
        let reused = try XCTUnwrap(restarted.acquire(folder: folder))
        XCTAssertEqual(tracker.active, 1)
        reused.release(); XCTAssertEqual(tracker.active, 0)
        XCTAssertNil(restarted.acquire(folder: root))
    }

    func testMismatchedBookmarkCannotAuthorizeAnotherDirectory() throws {
        let root = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let folder = root.appendingPathComponent("input", isDirectory: true)
        let storage = root.appendingPathComponent("grants.json")
        let tracker = Tracker()
        let access = FinderFolderAccess(storage: storage, operations: tracker.operations(folder: folder))
        let lease = try access.saveGrant(folder, expected: folder); lease.release()
        var poisoned = tracker.operations(folder: folder)
        poisoned.resolve = { _ in FinderFolderAccess.Bookmark(url: root, stale: false) }
        XCTAssertNil(FinderFolderAccess(storage: storage, operations: poisoned).acquire(folder: folder))
        XCTAssertEqual(tracker.active, 0)
        XCTAssertThrowsError(try access.saveGrant(root, expected: folder))
        XCTAssertThrowsError(try access.saveGrant(URL(fileURLWithPath: "/"), expected: URL(fileURLWithPath: "/")))
    }

    func testScopeFailureAndCancelledBatchReleaseEarlierPermissionsExactlyOnce() throws {
        let root = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let tracker = Tracker()
        let storage = root.appendingPathComponent("grants.json")
        let access = FinderFolderAccess(storage: storage, operations: tracker.operations(folder: root))
        let earlier = try access.saveGrant(root, expected: root)
        var denied = tracker.operations(folder: root)
        denied.start = { _ in false }
        XCTAssertNil(FinderFolderAccess(storage: storage, operations: denied).acquire(folder: root))
        let batch = FinderAccessLease { earlier.release() }
        batch.release(); batch.release(); earlier.release()
        XCTAssertEqual(tracker.active, 0)
        XCTAssertEqual(tracker.starts, tracker.stops)
    }

    func testStaleGrantIsRefreshedWhileItsScopeIsHeld() throws {
        let root = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let tracker = Tracker()
        let storage = root.appendingPathComponent("grants.json")
        let access = FinderFolderAccess(storage: storage, operations: tracker.operations(folder: root))
        let initial = try access.saveGrant(root, expected: root); initial.release()
        var stale = tracker.operations(folder: root)
        stale.resolve = { _ in FinderFolderAccess.Bookmark(url: root, stale: true) }
        stale.create = { _ in
            XCTAssertEqual(tracker.active, 1)
            return Data("refreshed".utf8)
        }
        let reused = try XCTUnwrap(FinderFolderAccess(storage: storage, operations: stale).acquire(folder: root))
        reused.release(); XCTAssertEqual(tracker.active, 0)
        let saved = try JSONDecoder().decode([String: Data].self, from: Data(contentsOf: storage))
        XCTAssertEqual(saved[FinderFolderAuthorization.canonical(root).path], Data("refreshed".utf8))
    }

    func testMainActorLeaseReleasesSafelyOnNativeBackgroundCallback() async {
        let tracker = Tracker()
        let scope = await MainActor.run {
            tracker.started()
            let single = FinderAccessLease { tracker.stopped() }
            // Reproduce the picker-created aggregate lease from the crash.
            return FinderAccessLease { single.release() }
        }
        await Task.detached { scope.release(); scope.release() }.value
        XCTAssertEqual(tracker.active, 0)
        XCTAssertEqual(tracker.starts, 1)
        XCTAssertEqual(tracker.stops, 1)
    }

    func testMainActorLeaseDeinitializesSafelyOnBackgroundQueue() async {
        let tracker = Tracker()
        let holder = await MainActor.run {
            tracker.started()
            return LeaseHolder(FinderAccessLease { tracker.stopped() })
        }
        await Task.detached { holder.drop() }.value
        XCTAssertEqual(tracker.active, 0)
        XCTAssertEqual(tracker.starts, tracker.stops)
    }

    private func temporaryDirectory() throws -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("FinderPermissions-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    private final class Tracker: @unchecked Sendable {
        private let lock = NSLock()
        private var activeCount = 0, startCount = 0, stopCount = 0
        var active: Int { lock.lock(); defer { lock.unlock() }; return activeCount }
        var starts: Int { lock.lock(); defer { lock.unlock() }; return startCount }
        var stops: Int { lock.lock(); defer { lock.unlock() }; return stopCount }
        func started() { lock.lock(); defer { lock.unlock() }; activeCount += 1; startCount += 1 }
        func stopped() { lock.lock(); defer { lock.unlock() }; activeCount -= 1; stopCount += 1 }
        func operations(folder: URL) -> FinderFolderAccess.Operations {
            FinderFolderAccess.Operations(create: { _ in Data("synthetic bookmark".utf8) },
                resolve: { _ in FinderFolderAccess.Bookmark(url: folder, stale: false) },
                start: { _ in self.started(); return true },
                stop: { _ in self.stopped() })
        }
    }

    private final class LeaseHolder: @unchecked Sendable {
        private let lock = NSLock()
        private var lease: FinderAccessLease?
        init(_ lease: FinderAccessLease) { self.lease = lease }
        func drop() { lock.lock(); lease = nil; lock.unlock() }
    }
}
