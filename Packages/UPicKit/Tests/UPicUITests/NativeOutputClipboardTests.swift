#if os(iOS)
import Foundation
import Testing
import UIKit
import UPicEngine
@testable import UPicUI

/// Requires the signed Utility app host. A background UI-test runner cannot
/// read another foreground app's pasteboard, so inspect the actual native copy
/// from its owning foreground process. Only synthetic values are copied.
@Suite(.serialized) @MainActor
struct NativeOutputClipboardTests {
    @Test func successfulCopyWritesExactLinkAndUnicodeTemplateBytes() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("uPic-Copy-\(UUID())")
        let model = try AppModel(directory: directory, checkpoints: MemoryUploadCheckpointStore())
        let previousItems = UIPasteboard.general.items
        defer { UIPasteboard.general.items = previousItems }
        let values = ["https://clipboard-fixture.invalid/image.png?key=a%2Fb",
                      "![旅行-e\u{301}](https://clipboard-fixture.invalid/image.png)\r\nsecond line"]
        for value in values {
            #expect(model.copy(value))
            let copied = try #require(UIPasteboard.general.string)
            #expect(Data(copied.utf8) == Data(value.utf8))
        }
    }

    @Test func invalidCopyKeepsPreviousSyntheticClipboardValue() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("uPic-Copy-\(UUID())")
        let model = try AppModel(directory: directory, checkpoints: MemoryUploadCheckpointStore())
        let previousItems = UIPasteboard.general.items
        defer { UIPasteboard.general.items = previousItems }
        let sentinel = "https://clipboard-fixture.invalid/keep-this-link"
        UIPasteboard.general.string = sentinel
        let changes = UIPasteboard.general.changeCount
        #expect(!model.copy(" \t\n\u{3000}"))
        #expect(model.error != nil)
        #expect(UIPasteboard.general.changeCount == changes)
        #expect(UIPasteboard.general.string == sentinel)
    }
}
#endif
