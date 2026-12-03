import AppIntents
import Foundation
import UIKit
import WidgetKit

/// Interactive Home Screen widget action: copies the tapped recent upload's
/// pre-formatted link straight to the system pasteboard without opening uPic
/// or loading SwiftData inside the 30 MB widget extension process.
struct CopyRecentUploadLinkIntent: AppIntent {
    static let title: LocalizedStringResource = "Copy Recent Upload Link"
    static let description = IntentDescription("Copies the formatted link of a recent uPic upload to the clipboard.")
    static let isDiscoverable = false
    static let openAppWhenRun = false

    @Parameter(title: "Record ID")
    var itemID: String

    @Parameter(title: "Formatted Link")
    var formattedLink: String

    init() {
        self.itemID = ""
        self.formattedLink = ""
    }

    init(itemID: UUID, formattedLink: String) {
        self.itemID = itemID.uuidString
        self.formattedLink = formattedLink
    }

    @MainActor
    func perform() async throws -> some IntentResult {
        let trimmed = formattedLink.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return .result() }
        UIPasteboard.general.string = formattedLink
        if let uuid = UUID(uuidString: itemID) {
            UPicWidgetSnapshotStore.recordCopied(itemID: uuid)
        }
        WidgetCenter.shared.reloadTimelines(ofKind: UPicWidgetKinds.recentUploads)
        return .result()
    }
}

/// Lightweight Control Center action that hands off to the containing iOS app via
/// its sandbox-safe `upic://upload-clipboard` route so clipboard reading, upload
/// execution, and Live Activity updates run in the main app process.
struct TriggerClipboardUploadControlIntent: AppIntent {
    static let title: LocalizedStringResource = "Upload Clipboard"
    static let description = IntentDescription("Opens uPic and immediately uploads the current clipboard content.")
    static let isDiscoverable = false
    static let openAppWhenRun = true

    func perform() async throws -> some IntentResult & OpensIntent {
        .result(opensIntent: OpenURLIntent(URL(string: "upic://upload-clipboard")!))
    }
}

/// Lightweight Control Center action that hands off to the containing iOS app via
/// its sandbox-safe `upic://upload-latest-screenshot` route so PhotoKit access,
/// upload execution, and Live Activity updates run in the main app process.
struct TriggerLatestScreenshotUploadControlIntent: AppIntent {
    static let title: LocalizedStringResource = "Upload Latest Screenshot"
    static let description = IntentDescription("Opens uPic and immediately uploads your latest screenshot.")
    static let isDiscoverable = false
    static let openAppWhenRun = true

    func perform() async throws -> some IntentResult & OpensIntent {
        .result(opensIntent: OpenURLIntent(URL(string: "upic://upload-latest-screenshot")!))
    }
}
