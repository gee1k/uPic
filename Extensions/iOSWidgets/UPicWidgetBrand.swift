import SwiftUI

enum UPicWidgetBrandPalette {
    static let brandSky = Color(red: 0.16, green: 0.72, blue: 1.0)
    static let brandAzure = Color(red: 0.04, green: 0.49, blue: 1.0)
    /// Higher-luminance cyan-azure for crisp legibility on pure-black Dynamic Island surfaces.
    static let islandSky = Color(red: 0.25, green: 0.77, blue: 1.0)

    static let brandGradient = LinearGradient(
        colors: [brandSky, brandAzure],
        startPoint: .topLeading,
        endPoint: .bottomTrailing
    )

    static let islandGradient = LinearGradient(
        colors: [islandSky, brandAzure],
        startPoint: .leading,
        endPoint: .trailing
    )
}

/// Exact four-lobe uPic cloud silhouette with curved-base upward arrow,
/// matching `Brand/MacUploadGlyph.swift` so small Dynamic Island and widget
/// marks stay 100% faithful to uPic's brand identity at any resolution.
struct UPicCloudGlyphShape: Shape {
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

    static let aspectRatio: CGFloat = 15.56779688779793 / 22.0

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

    func path(in rect: CGRect) -> Path {
        let fittedWidth = min(rect.width, rect.height / Self.aspectRatio)
        let fittedHeight = fittedWidth * Self.aspectRatio
        let originX = rect.midX - fittedWidth / 2
        let originY = rect.midY - fittedHeight / 2

        func point(_ nx: CGFloat, _ ny: CGFloat) -> CGPoint {
            CGPoint(x: originX + nx * fittedWidth, y: originY + ny * fittedHeight)
        }

        var path = Path()
        guard let first = Self.contour.first else { return path }
        path.move(to: point(first.x, first.y))
        for index in 0..<Self.contour.count {
            let start = Self.contour[index]
            let end = Self.contour[(index + 1) % Self.contour.count]
            if start.hasFrom || end.hasTo {
                let control1 = start.hasFrom ? point(start.cfx, start.cfy) : point(start.x, start.y)
                let control2 = end.hasTo ? point(end.ctx, end.cty) : point(end.x, end.y)
                path.addCurve(to: point(end.x, end.y), control1: control1, control2: control2)
            } else {
                path.addLine(to: point(end.x, end.y))
            }
        }
        path.closeSubpath()
        return path
    }
}

/// Crisp white continuous squircle tile carrying uPic's full-color layered blue cloud artwork,
/// mirroring the iOS Home Screen AppIcon so Lock Screen & Dynamic Island Live Activities are
/// immediately recognizable as uPic.
struct UPicWidgetAppIconTile: View {
    let size: CGFloat
    var badgeSymbol: String? = nil
    var badgeColor: Color = UPicWidgetBrandPalette.brandAzure
    var onDarkSurface: Bool = false

    var body: some View {
        let radius = size * 0.24
        ZStack {
            RoundedRectangle(cornerRadius: radius, style: .continuous)
                .fill(.white)
            Image("WidgetBrandCloud")
                .resizable()
                .interpolation(.high)
                .scaledToFit()
                .frame(width: size * 0.86, height: size * 0.86)
                .offset(x: size * 0.004, y: -size * 0.014)
            RoundedRectangle(cornerRadius: radius, style: .continuous)
                .strokeBorder(
                    onDarkSurface ? Color.white.opacity(0.18) : Color.black.opacity(0.08),
                    lineWidth: size >= 32 ? 0.75 : 0.5
                )
        }
        .frame(width: size, height: size)
        .shadow(
            color: onDarkSurface ? .clear : Color.black.opacity(0.08),
            radius: size * 0.12,
            y: size * 0.04
        )
        .overlay(alignment: .bottomTrailing) {
            if let badgeSymbol, size >= 30 {
                let badgeSize = max(15, size * 0.42)
                ZStack {
                    Circle()
                        .fill(onDarkSurface ? Color.black : Color.white)
                        .frame(width: badgeSize + 2.5, height: badgeSize + 2.5)
                    Image(systemName: badgeSymbol)
                        .symbolRenderingMode(.palette)
                        .foregroundStyle(.white, badgeColor)
                        .font(.system(size: badgeSize * 0.84, weight: .bold))
                }
                .offset(x: 4, y: 4)
            }
        }
        .accessibilityHidden(true)
    }
}
