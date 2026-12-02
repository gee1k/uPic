import Foundation
import XCTest

final class FinderUploadInboxTests: XCTestCase {
    private var directory: URL!
    private var inbox: FinderUploadInbox!

    override func setUpWithError() throws {
        directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        inbox = FinderUploadInbox(directory: directory)
    }

    override func tearDownWithError() throws {
        if FileManager.default.fileExists(atPath: directory.path) { try FileManager.default.removeItem(at: directory) }
    }

    func testReceiptContainsNoPathsAndCanOnlyBeConsumedOnce() throws {
        let files = [URL(fileURLWithPath: "/tmp/旅行 100%?#.txt"), URL(fileURLWithPath: "/tmp/second.txt")]
        let url = try inbox.submit(files: files + [files[0]])
        XCTAssertFalse(url.absoluteString.contains("旅行"))
        XCTAssertEqual(try inbox.consume(url).files, files)
        XCTAssertThrowsError(try inbox.consume(url))
        XCTAssertTrue(try FileManager.default.contentsOfDirectory(atPath: directory.path).isEmpty)
    }

    func testConcurrentConsumersAdmitExactlyOneUpload() throws {
        let localInbox = try XCTUnwrap(inbox)
        let url = try localInbox.submit(files: [URL(fileURLWithPath: "/tmp/a.txt")])
        let results = ConsumptionResults()
        DispatchQueue.concurrentPerform(iterations: 20) { _ in
            if (try? localInbox.consume(url)) != nil { results.recordSuccess() }
        }
        XCTAssertEqual(results.count, 1)
    }

    func testForgedReceiptAndExpiredRecordDoNotAuthorizeUploads() throws {
        XCTAssertThrowsError(try inbox.consume(FinderUploadRequest.receiptURL(id: UUID())))
        let now = Date()
        let url = try inbox.submit(files: [URL(fileURLWithPath: "/tmp/a.txt")], now: now)
        XCTAssertThrowsError(try inbox.consume(url, now: now.addingTimeInterval(301)))
        XCTAssertThrowsError(try inbox.consume(url, now: now))
    }

    func testFutureRecordIsRejected() throws {
        let now = Date()
        let url = try inbox.submit(files: [URL(fileURLWithPath: "/tmp/a.txt")], now: now.addingTimeInterval(60))
        XCTAssertThrowsError(try inbox.consume(url, now: now))
    }

    func testSymlinkReceiptNeverReadsTargetAndIsConsumed() throws {
        let url = try inbox.submit(files: [URL(fileURLWithPath: "/tmp/a.txt")])
        let id = try FinderUploadRequest.receiptID(from: url)
        let record = directory.appendingPathComponent(id.uuidString + ".json")
        let target = directory.appendingPathComponent("keep.txt")
        try Data("untouched".utf8).write(to: target)
        try FileManager.default.removeItem(at: record)
        try FileManager.default.createSymbolicLink(at: record, withDestinationURL: target)
        XCTAssertThrowsError(try inbox.consume(url))
        XCTAssertEqual(try String(contentsOf: target, encoding: .utf8), "untouched")
        XCTAssertFalse(FileManager.default.fileExists(atPath: record.path))
    }

    func testOversizedAndWorldReadableRecordsAreRejected() throws {
        for oversized in [true, false] {
            let url = try inbox.submit(files: [URL(fileURLWithPath: "/tmp/a.txt")])
            let id = try FinderUploadRequest.receiptID(from: url)
            let record = directory.appendingPathComponent(id.uuidString + ".json")
            if oversized {
                try Data(repeating: 65, count: 70_000).write(to: record)
            } else {
                try FileManager.default.setAttributes([.posixPermissions: 0o644], ofItemAtPath: record.path)
            }
            XCTAssertThrowsError(try inbox.consume(url))
        }
    }

    func testSymlinkInboxDirectoryIsRejected() throws {
        let target = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: target, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        defer { try? FileManager.default.removeItem(at: target) }
        try FileManager.default.createSymbolicLink(at: directory, withDestinationURL: target)
        XCTAssertThrowsError(try inbox.submit(files: [URL(fileURLWithPath: "/tmp/a.txt")]))
    }
}

private final class ConsumptionResults: @unchecked Sendable {
    private let lock = NSLock()
    private var successes = 0
    func recordSuccess() { lock.lock(); defer { lock.unlock() }; successes += 1 }
    var count: Int { lock.lock(); defer { lock.unlock() }; return successes }
}
