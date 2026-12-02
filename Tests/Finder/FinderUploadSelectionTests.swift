import Foundation
import XCTest

final class FinderUploadSelectionTests: XCTestCase {
    func testNoSelectionDoesNotCreateARequest() throws {
        XCTAssertEqual(try FinderUploadSelection.files(from: nil), [])
        XCTAssertEqual(try FinderUploadSelection.files(from: []), [])
    }

    func testPreservesNativeURLsUnicodePunctuationAndSelectionOrder() throws {
        let first = URL(fileURLWithPath: "/tmp/旅行, 100% & #?.png")
        let second = URL(fileURLWithPath: "/Volumes/External/second.jpg")
        XCTAssertEqual(try FinderUploadSelection.files(from: [first, second, first]), [first, second])
    }

    func testRejectsNonFileRemoteFileAndInjectedQueryURLs() {
        for text in ["https://example.com/image.png", "upic://files?/tmp/a.png",
                     "file://untrusted.example/tmp/a.png", "file:///tmp/a.png?path=/tmp/b.png",
                     "file:///tmp/a.png#fragment"] {
            XCTAssertThrowsError(try FinderUploadSelection.files(from: [URL(string: text)!]))
        }
    }

    func testOverLimitDoesNotSilentlyUploadSubset() throws {
        let files = (0..<101).map { URL(fileURLWithPath: "/tmp/\($0).png") }
        XCTAssertThrowsError(try FinderUploadSelection.files(from: files))
        XCTAssertEqual(try FinderUploadSelection.files(from: Array(files.prefix(100))).count, 100)
    }

    func testExactContainingApplicationUsesEmbeddedInstallation() {
        let extensionURL = URL(fileURLWithPath: "/tmp/review/uPic.app/Contents/PlugIns/uPic-Finder.appex")
        XCTAssertEqual(FinderUploadSelection.containingApplication(for: extensionURL), URL(fileURLWithPath: "/tmp/review/uPic.app", isDirectory: true))
        for path in ["/tmp/uPic-Finder.appex", "/tmp/uPic.app/uPic-Finder.appex",
                     "/tmp/uPic.app/Contents/Other/uPic-Finder.appex", "/tmp/uPic.app/Contents/PlugIns/plugin.bundle"] {
            XCTAssertNil(FinderUploadSelection.containingApplication(for: URL(fileURLWithPath: path)))
        }
    }

    func testNativeCallbackAcceptsOnlyExpectedHostIdentityAndInstallation() {
        let expected = URL(fileURLWithPath: "/tmp/review/uPic.app", isDirectory: true)
        XCTAssertTrue(FinderUploadSelection.isExpectedApplication(bundleIdentifier: "com.svend.uPic.macos",
            bundleURL: expected, expectedApplication: expected))
        XCTAssertFalse(FinderUploadSelection.isExpectedApplication(bundleIdentifier: nil,
            bundleURL: expected, expectedApplication: expected))
        XCTAssertFalse(FinderUploadSelection.isExpectedApplication(bundleIdentifier: "untrusted.app",
            bundleURL: expected, expectedApplication: expected))
        XCTAssertFalse(FinderUploadSelection.isExpectedApplication(bundleIdentifier: "com.svend.uPic.macos",
            bundleURL: nil, expectedApplication: expected))
        XCTAssertFalse(FinderUploadSelection.isExpectedApplication(bundleIdentifier: "com.svend.uPic.macos",
            bundleURL: URL(fileURLWithPath: "/Applications/uPic.app"), expectedApplication: expected))
        XCTAssertFalse(FinderUploadSelection.isExpectedApplication(bundleIdentifier: "com.svend.uPic.macos",
            bundleURL: URL(string: "https://example.com/uPic.app"), expectedApplication: expected))
    }
}
