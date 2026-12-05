#if os(macOS)
import AppKit
import UPicDomain

/// Reuses the service artwork shown in configuration views for native menus.
@MainActor public enum MacMenuImages {
    private static var brandCache: [String: NSImage] = [:]
    private static var symbolCache: [String: NSImage] = [:]

    public static func destination(_ destination: Destination, pluginName: String? = nil) -> NSImage? {
        let service = StorageService.identify(destination, pluginName: pluginName)
        if let brand = service.brand {
            if let cached = brandCache[brand] {
                return cached
            }
            if let data = StorageBrandAssets.png[brand], let image = NSImage(data: data) {
                let scale = 16 / max(image.size.width, image.size.height)
                image.size = NSSize(width: image.size.width * scale, height: image.size.height * scale)
                image.isTemplate = false
                brandCache[brand] = image
                return image
            }
        }
        return symbol(service.pluginID == "app.upic.s3" ? "externaldrive" : service.fallbackSymbol)
    }

    public static func symbol(_ name: String) -> NSImage? {
        if let cached = symbolCache[name] {
            return cached
        }
        guard let image = NSImage(systemSymbolName: name, accessibilityDescription: nil)?
            .withSymbolConfiguration(.init(pointSize: 16, weight: .regular)) else {
            return nil
        }
        image.size = NSSize(width: 16, height: 16)
        image.isTemplate = true
        symbolCache[name] = image
        return image
    }
}
#endif
