import AppIntents
import SwiftUI
import WidgetKit

struct UploadClipboardControlWidget: ControlWidget {
    var body: some ControlWidgetConfiguration {
        StaticControlConfiguration(kind: UPicWidgetKinds.uploadClipboardControl) {
            ControlWidgetButton(action: TriggerClipboardUploadControlIntent()) {
                Label("Upload Clipboard", systemImage: "doc.on.clipboard")
            }
        }
        .displayName("Upload Clipboard")
        .description("Upload an image, link, or text from your clipboard with uPic.")
    }
}

struct UploadLatestScreenshotControlWidget: ControlWidget {
    var body: some ControlWidgetConfiguration {
        StaticControlConfiguration(kind: UPicWidgetKinds.uploadScreenshotControl) {
            ControlWidgetButton(action: TriggerLatestScreenshotUploadControlIntent()) {
                Label("Upload Screenshot", systemImage: "camera.viewfinder")
            }
        }
        .displayName("Upload Latest Screenshot")
        .description("Upload your most recent screenshot and copy its link with uPic.")
    }
}
