import CoreGraphics
import Foundation

public enum BackgroundRenderer {
    /// Draws a gradient into `rect` of a context with a top-left origin.
    public static func draw(_ spec: GradientSpec, in rect: CGRect, context: CGContext) {
        context.saveGState()
        defer { context.restoreGState() }
        context.clip(to: rect)
        let options: CGGradientDrawingOptions = [.drawsBeforeStartLocation, .drawsAfterEndLocation]
        let direction = CGVector(dx: cos(spec.angle), dy: sin(spec.angle))
        let half = (abs(direction.dx) * rect.width + abs(direction.dy) * rect.height) / 2
        if let gradient = CGGradient(colorsSpace: Bitmap.sRGB, colors: [spec.start.cgColor, spec.end.cgColor] as CFArray, locations: [0, 1]) {
            context.drawLinearGradient(
                gradient, start: CGPoint(x: rect.midX - direction.dx * half, y: rect.midY - direction.dy * half),
                end: CGPoint(x: rect.midX + direction.dx * half, y: rect.midY + direction.dy * half), options: options
            )
        }
        for glow in spec.glows {
            // Several stops approximate a soft falloff without a visible rim.
            let stops: [CGFloat] = [0, 0.25, 0.5, 0.75, 1]
            let colors = stops.map { glow.color.withAlpha(0.9 * pow(cos($0 * .pi / 2), 2)).cgColor }
            guard let gradient = CGGradient(colorsSpace: Bitmap.sRGB, colors: colors as CFArray, locations: stops) else { continue }
            let center = CGPoint(x: rect.minX + rect.width * glow.x, y: rect.minY + rect.height * glow.y)
            context.drawRadialGradient(gradient, startCenter: center, startRadius: 0, endCenter: center, endRadius: max(rect.width, rect.height) * glow.radius, options: [])
        }
    }

    /// A finished backdrop. Gradients get a faint dither so large areas do not band.
    public static func image(_ fill: BackgroundFill, size: CGSize, images: (UUID) -> CGImage?, colorSpace: CGColorSpace? = nil) throws -> CGImage? {
        guard fill != .none else { return nil }
        let bitmap = try Bitmap(width: Int(size.width), height: Int(size.height), colorSpace: colorSpace ?? Bitmap.sRGB)
        let rect = CGRect(origin: .zero, size: size)
        switch fill {
        case .none: return nil
        case .solid(let color):
            bitmap.context.setFillColor(color.cgColor)
            bitmap.context.fill(rect)
        case .gradient(let id):
            bitmap.context.translateBy(x: 0, y: size.height)
            bitmap.context.scaleBy(x: 1, y: -1)
            draw(.named(id), in: rect, context: bitmap.context)
            dither(bitmap)
        case .image(let id):
            guard let image = images(id) else { return nil }
            bitmap.context.interpolationQuality = .high
            bitmap.context.draw(image, in: aspectFill(CGSize(width: image.width, height: image.height), in: rect))
        }
        return try bitmap.makeImage()
    }

    public static func aspectFill(_ size: CGSize, in rect: CGRect) -> CGRect {
        guard size.width > 0, size.height > 0 else { return rect }
        let factor = max(rect.width / size.width, rect.height / size.height)
        return CGRect(center: rect.center, size: CGSize(width: size.width * factor, height: size.height * factor))
    }

    private static func dither(_ bitmap: Bitmap) {
        // Deterministic noise keeps exports reproducible.
        var state: UInt32 = 0x9E37_79B9
        for y in 0..<bitmap.height {
            let row = bitmap.row(y)
            for x in 0..<bitmap.width {
                state ^= state << 13
                state ^= state >> 17
                state ^= state << 5
                let offset = Int(state & 3) - 1
                guard offset != 0, offset != 2 else { continue }
                let p = row + x * 4
                for k in 0..<3 { p[k] = UInt8((Int(p[k]) + offset).clamped(to: 0...255)) }
            }
        }
    }

    public struct ShadowSpec: Sendable, Equatable {
        public var blur: CGFloat
        public var offset: CGFloat
        public var opacity: CGFloat
    }

    public static func shadow(strength: CGFloat, scale: CGFloat) -> ShadowSpec {
        let s = strength.clamped(to: 0...1)
        return ShadowSpec(blur: (12 + 48 * s) * scale, offset: (4 + 14 * s) * scale, opacity: s == 0 ? 0 : 0.18 + 0.4 * s)
    }
}
