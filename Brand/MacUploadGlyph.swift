#if os(macOS)
import AppKit

/// The small monochrome uPic mark used by the macOS menu bar and status menu.
/// Exact vector contour extracted from the original uPic statusIcon artwork
/// (four-lobe cloud silhouette with the signature curved-base upload arrow).
enum MacUploadGlyph {
    private struct ContourPoint {
        let x: CGFloat
        let y: CGFloat
        let hasFrom: Bool
        let cfx: CGFloat
        let cfy: CGFloat
        let hasTo: Bool
        let ctx: CGFloat
        let cty: CGFloat
    }

    private static let aspectRatio: CGFloat = 15.56779688779793 / 22.0

    private static let contour: [ContourPoint] = [
        ContourPoint(x: 0.77951, y: 1.00000, hasFrom: true,  cfx: 0.66204, cfy: 0.99994, hasTo: false, ctx: 0.77951, cty: 1.00000),
        ContourPoint(x: 0.56291, y: 0.70194, hasFrom: true,  cfx: 0.56288, cfy: 0.69985, hasTo: true,  ctx: 0.56596, cty: 0.86776),
        ContourPoint(x: 0.56449, y: 0.69633, hasFrom: true,  cfx: 0.56553, cfy: 0.69483, hasTo: true,  ctx: 0.56345, cty: 0.69782),
        ContourPoint(x: 0.56843, y: 0.69399, hasFrom: false, cfx: 0.56843, cfy: 0.69399, hasTo: true,  ctx: 0.56695, cty: 0.69399),
        ContourPoint(x: 0.68602, y: 0.69399, hasFrom: true,  cfx: 0.68824, cfy: 0.69401, hasTo: false, ctx: 0.68602, cty: 0.69399),
        ContourPoint(x: 0.69108, y: 0.68922, hasFrom: true,  cfx: 0.69191, cfy: 0.68632, hasTo: true,  ctx: 0.69024, cty: 0.69212),
        ContourPoint(x: 0.68982, y: 0.68083, hasFrom: false, cfx: 0.68982, cfy: 0.68083, hasTo: true,  ctx: 0.69141, cty: 0.68300),
        ContourPoint(x: 0.50178, y: 0.41536, hasFrom: true,  cfx: 0.49968, cfy: 0.41244, hasTo: false, ctx: 0.50178, cty: 0.41536),
        ContourPoint(x: 0.49420, y: 0.41536, hasFrom: false, cfx: 0.49420, cfy: 0.41536, hasTo: true,  ctx: 0.49630, cty: 0.41244),
        ContourPoint(x: 0.30616, y: 0.68083, hasFrom: true,  cfx: 0.30457, cfy: 0.68300, hasTo: false, ctx: 0.30616, cty: 0.68083),
        ContourPoint(x: 0.30490, y: 0.68922, hasFrom: true,  cfx: 0.30574, cfy: 0.69212, hasTo: true,  ctx: 0.30407, cty: 0.68632),
        ContourPoint(x: 0.30996, y: 0.69399, hasFrom: false, cfx: 0.30996, cfy: 0.69399, hasTo: true,  ctx: 0.30774, cty: 0.69401),
        ContourPoint(x: 0.42754, y: 0.69399, hasFrom: true,  cfx: 0.43047, cfy: 0.69415, hasTo: false, ctx: 0.42754, cty: 0.69399),
        ContourPoint(x: 0.43286, y: 0.70164, hasFrom: true,  cfx: 0.42992, cfy: 0.86734, hasTo: true,  ctx: 0.43280, cty: 0.69750),
        ContourPoint(x: 0.21676, y: 1.00000, hasFrom: true,  cfx: 0.09699, cfy: 0.99955, hasTo: true,  ctx: 0.33408, cty: 0.99956),
        ContourPoint(x: 0.00000, y: 0.69268, hasFrom: true,  cfx: 0.00000, cfy: 0.58419, hasTo: true,  ctx: 0.00000, cty: 0.86213),
        ContourPoint(x: 0.09978, y: 0.43415, hasFrom: true,  cfx: 0.09933, cfy: 0.42487, hasTo: true,  ctx: 0.03975, cty: 0.48884),
        ContourPoint(x: 0.09910, y: 0.40605, hasFrom: true,  cfx: 0.09910, cfy: 0.18180, hasTo: true,  ctx: 0.09910, cty: 0.41550),
        ContourPoint(x: 0.38626, y: 0.00000, hasFrom: true,  cfx: 0.47064, cfy: 0.00000, hasTo: true,  ctx: 0.22767, cty: 0.00000),
        ContourPoint(x: 0.59906, y: 0.13340, hasFrom: true,  cfx: 0.61601, cfy: 0.12739, hasTo: true,  ctx: 0.54652, cty: 0.05146),
        ContourPoint(x: 0.65203, y: 0.12420, hasFrom: true,  cfx: 0.76706, cfy: 0.12420, hasTo: true,  ctx: 0.63376, cty: 0.12420),
        ContourPoint(x: 0.86887, y: 0.41048, hasFrom: true,  cfx: 0.94602, cfy: 0.45766, hasTo: true,  ctx: 0.86122, cty: 0.25056),
        ContourPoint(x: 1.00000, y: 0.69268, hasFrom: true,  cfx: 1.00000, cfy: 0.86241, hasTo: true,  ctx: 1.00000, cty: 0.56625),
        ContourPoint(x: 0.78266, y: 1.00000, hasFrom: false, cfx: 0.78266, cfy: 1.00000, hasTo: true,  ctx: 0.90269, cty: 1.00000),
    ]

    @MainActor static func image(size: CGFloat = 20, template: Bool = true) -> NSImage {
        let dark = NSApplication.shared.effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
        let ink = template ? NSColor.black : (dark ? NSColor(white: 0.90, alpha: 1) : NSColor(white: 0.15, alpha: 1))
        let image = NSImage(size: NSSize(width: size, height: size), flipped: false) { rect in
            guard let context = NSGraphicsContext.current?.cgContext else { return false }
            context.saveGState()
            defer { context.restoreGState() }
            let width = rect.width
            let height = width * aspectRatio
            let originX = rect.minX
            let originY = rect.minY + (rect.height - height) / 2
            func point(_ nx: CGFloat, _ ny: CGFloat) -> CGPoint {
                CGPoint(x: originX + nx * width, y: originY + (1 - ny) * height)
            }
            context.setFillColor(ink.cgColor)
            context.beginPath()
            context.move(to: point(contour[0].x, contour[0].y))
            for index in 0..<contour.count {
                let start = contour[index]
                let end = contour[(index + 1) % contour.count]
                if start.hasFrom || end.hasTo {
                    let control1 = start.hasFrom ? point(start.cfx, start.cfy) : point(start.x, start.y)
                    let control2 = end.hasTo ? point(end.ctx, end.cty) : point(end.x, end.y)
                    context.addCurve(to: point(end.x, end.y), control1: control1, control2: control2)
                } else {
                    context.addLine(to: point(end.x, end.y))
                }
            }
            context.closePath()
            context.fillPath()
            return true
        }
        image.isTemplate = template
        image.accessibilityDescription = "uPic"
        return image
    }
}
#endif
