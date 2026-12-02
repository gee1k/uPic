#if os(macOS)
import AppKit
import UPicDomain

/// Reuses the service artwork shown in configuration views for native menus.
@MainActor public enum MacMenuImages {
    public static func destination(_ destination: Destination, pluginName: String? = nil) -> NSImage? {
        let service = StorageService.identify(destination, pluginName: pluginName)
        if let brand = service.brand, let data = StorageBrandAssets.png[brand], let image = NSImage(data: data) {
            let scale = 16 / max(image.size.width, image.size.height)
            image.size = NSSize(width: image.size.width * scale, height: image.size.height * scale)
            image.isTemplate = false
            return image
        }
        return symbol(service.pluginID == "app.upic.s3" ? "externaldrive" : "puzzlepiece.extension")
    }

    public static func symbol(_ name: String) -> NSImage? {
        let image = NSImage(systemSymbolName: name, accessibilityDescription: nil)?
            .withSymbolConfiguration(.init(pointSize: 16, weight: .regular))
        image?.size = NSSize(width: 16, height: 16)
        image?.isTemplate = true
        return image
    }
}
#endif
