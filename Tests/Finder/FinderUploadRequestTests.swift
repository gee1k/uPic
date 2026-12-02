import Foundation
import XCTest

final class FinderUploadRequestTests: XCTestCase {
    func testRoundTripRetainsBatchIdentityOrderAndSpecialCharacters() throws {
        let first = URL(fileURLWithPath: "/Users/me/Downloads/旅行, 100% & #?.png")
        let second = URL(fileURLWithPath: "/Volumes/Disk/second\nfile.txt")
        let request = try FinderUploadRequest(files: [first, second, first])
        XCTAssertEqual(request.files, [first, second])
        XCTAssertEqual(try FinderUploadRequest.receiptID(from: FinderUploadRequest.receiptURL(id: request.id)), request.id)
        XCTAssertFalse(FinderUploadRequest.receiptURL(id: request.id).absoluteString.contains("files"))
    }

    func testRejectsUnauthorizedURLShapesAndAmbiguousParameters() throws {
        let valid = FinderUploadRequest.receiptURL(id: UUID())
        let raw = valid.absoluteString
        for input in [raw.replacingOccurrences(of: "upic:", with: "https:"),
                      raw.replacingOccurrences(of: "finder-upload?", with: "finder-upload/path?"),
                      raw.replacingOccurrences(of: "finder-upload?", with: "finder-upload:123?"),
                      raw.replacingOccurrences(of: "finder-upload?", with: "user@finder-upload?"),
                      raw + "#fragment", raw + "&v=2", raw + "&extra=1",
                      raw.replacingOccurrences(of: "v=2", with: "v=1")] {
            XCTAssertThrowsError(try FinderUploadRequest.receiptID(from: try XCTUnwrap(URL(string: input))))
        }
    }

    func testRejectsEmptyExcessiveAndNonLocalSelections() {
        XCTAssertThrowsError(try FinderUploadRequest(files: []))
        XCTAssertThrowsError(try FinderUploadRequest(files: (0..<101).map { URL(fileURLWithPath: "/tmp/\($0)") }))
        for input in ["https://example.com/a", "file://remote.example/tmp/a", "file://user@localhost/tmp/a",
                      "file:///tmp/a?b", "file:///tmp/a#b"] {
            XCTAssertThrowsError(try FinderUploadRequest(files: [URL(string: input)!]))
        }
        XCTAssertThrowsError(try FinderUploadRequest(files: [URL(fileURLWithPath: "/")]))
    }

    func testRejectsMalformedPayloadAndInvalidPathBeforeFilesAreUsed() throws {
        func encode(_ json: String) -> String {
            Data(json.utf8).base64EncodedString().replacingOccurrences(of: "+", with: "-")
                .replacingOccurrences(of: "/", with: "_").replacingOccurrences(of: "=", with: "")
        }
        for payload in ["!", "a", "W10", "bnVsbA", encode("[\"relative\"]"),
                        encode("[\"/\"]"), encode("[\"/tmp/a\\u0000b\"]")] {
            var components = URLComponents(string: "upic://finder-upload")!
            components.queryItems = [.init(name: "v", value: "1"), .init(name: "request", value: UUID().uuidString),
                                     .init(name: "files", value: payload)]
            XCTAssertThrowsError(try FinderUploadRequest.receiptID(from: try XCTUnwrap(components.url)))
        }
    }

    func testSizeLimitsRejectWholeRequestWithoutSilentlyTakingSubset() {
        XCTAssertThrowsError(try FinderUploadRequest(files: [URL(fileURLWithPath: "/" + String(repeating: "a", count: 4_096))]))
        let files = (0..<100).map { URL(fileURLWithPath: "/tmp/\($0)" + String(repeating: "a", count: 800)) }
        XCTAssertThrowsError(try FinderUploadRequest(files: files))
        let huge = URL(string: "upic://finder-upload?" + String(repeating: "a", count: 100_000))!
        XCTAssertThrowsError(try FinderUploadRequest.receiptID(from: huge))
    }
}
