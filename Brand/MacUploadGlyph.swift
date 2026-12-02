#if os(macOS)
import AppKit

/// The small monochrome uPic mark used by system entry points. The same vector
/// source is compiled into the host and Finder extension without an SDK import.
enum MacUploadGlyph {
    @MainActor static func image(size: CGFloat = 18, template: Bool = true) -> NSImage {
        // Finder serializes extension menu images and loses AppKit's template
        // tinting. Resolve that entry's ink for each menu request instead.
        let dark = NSApplication.shared.effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
        let ink = template ? NSColor.black : (dark ? NSColor(white: 0.90, alpha: 1) : NSColor(white: 0.15, alpha: 1))
        let image = NSImage(size: NSSize(width: size, height: size), flipped: false) { rect in
            guard let context = NSGraphicsContext.current?.cgContext else { return false }
            context.saveGState()
            defer { context.restoreGState() }
            context.scaleBy(x: rect.width / 24, y: rect.height / 24)
            context.setFillColor(ink.cgColor)
            // A filled cloud has the same optical weight as neighbouring menu
            // bar symbols. The arrow is real negative space, so template tint
            // and Finder's resolved colour both preserve its contrast.
            context.move(to: CGPoint(x: 6, y: 5))
            context.addCurve(to: CGPoint(x: 5.2, y: 14), control1: CGPoint(x: -0.4, y: 5), control2: CGPoint(x: -0.4, y: 13.2))
            context.addCurve(to: CGPoint(x: 16.8, y: 17.2), control1: CGPoint(x: 4.5, y: 22), control2: CGPoint(x: 14.6, y: 23))
            context.addCurve(to: CGPoint(x: 21.5, y: 13), control1: CGPoint(x: 20.1, y: 18.3), control2: CGPoint(x: 23.3, y: 16))
            context.addCurve(to: CGPoint(x: 18.4, y: 5), control1: CGPoint(x: 25.3, y: 9.9), control2: CGPoint(x: 23.1, y: 5))
            context.closePath()
            // Slightly rounded shoulders avoid fragile sharp points at 16 pt.
            context.move(to: CGPoint(x: 10.5, y: 5))
            context.addLine(to: CGPoint(x: 10.5, y: 10))
            context.addLine(to: CGPoint(x: 8.4, y: 10))
            context.addQuadCurve(to: CGPoint(x: 8.1, y: 10.7), control: CGPoint(x: 7.7, y: 10))
            context.addLine(to: CGPoint(x: 11.5, y: 14.4))
            context.addQuadCurve(to: CGPoint(x: 12.5, y: 14.4), control: CGPoint(x: 12, y: 14.9))
            context.addLine(to: CGPoint(x: 15.9, y: 10.7))
            context.addQuadCurve(to: CGPoint(x: 15.6, y: 10), control: CGPoint(x: 16.3, y: 10))
            context.addLine(to: CGPoint(x: 13.5, y: 10))
            context.addLine(to: CGPoint(x: 13.5, y: 5))
            context.closePath()
            context.drawPath(using: .eoFill)
            return true
        }
        image.isTemplate = template
        image.accessibilityDescription = "uPic"
        return image
    }
}
#endif
