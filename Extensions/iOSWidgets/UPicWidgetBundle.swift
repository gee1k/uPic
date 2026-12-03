import SwiftUI
import WidgetKit

@main
struct UPicWidgetBundle: WidgetBundle {
    var body: some Widget {
        UPicRecentUploadsWidget()
        UPicUploadLiveActivity()
        UploadClipboardControlWidget()
        UploadLatestScreenshotControlWidget()
    }
}
