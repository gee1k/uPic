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
