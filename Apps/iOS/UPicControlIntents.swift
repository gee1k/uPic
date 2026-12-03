#if os(iOS)
import AppIntents
import Foundation

/// Control Center action shared between `uPic-iOS-Widgets` (which renders the
/// `ControlWidgetButton`) and `uPic-iOS` (which executes `perform()` in the
/// containing app process when `openAppWhenRun = true`).
struct TriggerClipboardUploadControlIntent: AppIntent {
    static let title: LocalizedStringResource = "Upload Clipboard"
    static let description = IntentDescription("Opens uPic and immediately uploads the current clipboard content.")
    static let isDiscoverable = false
    static let openAppWhenRun = true

    @MainActor
    func perform() async throws -> some IntentResult {
        #if !UPIC_WIDGET_EXTENSION
        if let model = AppEnvironment.model {
            await UPicIOSQuickActions.performClipboardUpload(model: model)
        }
        #endif
        return .result()
    }
}

/// Control Center action shared between `uPic-iOS-Widgets` (which renders the
/// `ControlWidgetButton`) and `uPic-iOS` (which executes `perform()` in the
/// containing app process when `openAppWhenRun = true`).
struct TriggerLatestScreenshotUploadControlIntent: AppIntent {
    static let title: LocalizedStringResource = "Upload Latest Screenshot"
    static let description = IntentDescription("Opens uPic and immediately uploads your latest screenshot.")
    static let isDiscoverable = false
    static let openAppWhenRun = true

    @MainActor
    func perform() async throws -> some IntentResult {
        #if !UPIC_WIDGET_EXTENSION
        if let model = AppEnvironment.model {
            await UPicIOSQuickActions.performLatestScreenshotUpload(model: model)
        }
        #endif
        return .result()
    }
}
#endif
