import CoreGraphics

/// Places a window picture with real transparency on a backdrop. The shadow follows the window's own shape.
public enum WindowComposer {
    public enum Backdrop: Sendable {
        case transparent
        case color(RGBAColor)
        case gradient(String)
        case image(SendableImage)
    }

    public static func compose(_ window: CGImage, scale: CGFloat, backdrop: Backdrop, padding: CGFloat, shadow: Bool) throws -> CGImage {
        let spec = BackgroundRenderer.shadow(strength: 0.6, scale: scale)
        var inset = (padding * scale).rounded()
        if case .transparent = backdrop {
            guard shadow else { return window }
            // Just enough room for the shadow; nothing else would be visible.
            inset = (spec.blur + spec.offset).rounded(.up)
        }
        let size = CGSize(width: CGFloat(window.width) + inset * 2, height: CGFloat(window.height) + inset * 2)
        let bitmap = try Bitmap(width: Int(size.width), height: Int(size.height), colorSpace: window.colorSpace)
        let context = bitmap.context, all = CGRect(origin: .zero, size: size)
        let picture: CGImage? = switch backdrop {
        case .transparent: nil
        case .color(let color): try BackgroundRenderer.image(.solid(color), size: size, images: { _ in nil }, colorSpace: Bitmap.usable(window.colorSpace))
        case .gradient(let id): try BackgroundRenderer.image(.gradient(id), size: size, images: { _ in nil }, colorSpace: Bitmap.usable(window.colorSpace))
        case .image(let image): image.cgImage
        }
        if let picture {
            context.interpolationQuality = .high
            context.saveGState()
            context.clip(to: all)
            context.draw(picture, in: BackgroundRenderer.aspectFill(CGSize(width: picture.width, height: picture.height), in: all))
            context.restoreGState()
        }
        if shadow { context.setShadow(offset: CGSize(width: 0, height: -spec.offset), blur: spec.blur, color: CGColor(gray: 0, alpha: spec.opacity)) }
        context.interpolationQuality = .none
        context.draw(window, in: CGRect(x: inset, y: inset, width: CGFloat(window.width), height: CGFloat(window.height)))
        return try bitmap.makeImage()
    }
}
