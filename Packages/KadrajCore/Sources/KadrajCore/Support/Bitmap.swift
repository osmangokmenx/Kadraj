import CoreGraphics
import Foundation

/// A plain BGRA8 premultiplied bitmap. Used where pixels have to be read or written directly.
public final class Bitmap: @unchecked Sendable {
    public let width: Int
    public let height: Int
    public let bytesPerRow: Int
    public let colorSpace: CGColorSpace
    public let context: CGContext
    private let base: UnsafeMutableRawPointer

    public static let bitmapInfo = CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue
    public static let sRGB = CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB()

    /// Returns a space that can back a bitmap context: RGB spaces are kept, everything else becomes sRGB.
    public static func usable(_ space: CGColorSpace?) -> CGColorSpace {
        guard let space, space.model == .rgb, space.supportsOutput else { return sRGB }
        return space
    }

    public init(width: Int, height: Int, colorSpace: CGColorSpace? = nil) throws {
        guard width > 0, height > 0, width <= 200_000, height <= 200_000 else { throw KadrajError.imageCreationFailed }
        let space = Bitmap.usable(colorSpace)
        guard let context = CGContext(
            data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
            space: space, bitmapInfo: Bitmap.bitmapInfo
        ), let data = context.data else { throw KadrajError.imageCreationFailed }
        self.width = width
        self.height = height
        self.colorSpace = space
        self.context = context
        self.bytesPerRow = context.bytesPerRow
        self.base = data
    }

    public convenience init(image: CGImage, colorSpace: CGColorSpace? = nil) throws {
        try self.init(width: image.width, height: image.height, colorSpace: colorSpace ?? image.colorSpace)
        context.setBlendMode(.copy)
        context.interpolationQuality = .none
        context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
        context.setBlendMode(.normal)
    }

    /// Row 0 is the top row.
    public func row(_ y: Int) -> UnsafeMutablePointer<UInt8> {
        (base + y * bytesPerRow).assumingMemoryBound(to: UInt8.self)
    }

    public func makeImage() throws -> CGImage {
        guard let image = context.makeImage() else { throw KadrajError.imageCreationFailed }
        return image
    }

    /// Straight (un-premultiplied) components in the bitmap's own colour space.
    public func pixel(x: Int, y: Int) -> (red: UInt8, green: UInt8, blue: UInt8, alpha: UInt8) {
        guard x >= 0, y >= 0, x < width, y < height else { return (0, 0, 0, 0) }
        let p = row(y) + x * 4
        let alpha = Int(p[3])
        guard alpha > 0 else { return (0, 0, 0, 0) }
        func straight(_ value: UInt8) -> UInt8 { UInt8(min(255, (Int(value) * 255 + alpha / 2) / alpha)) }
        return (straight(p[2]), straight(p[1]), straight(p[0]), UInt8(alpha))
    }

    public func color(x: Int, y: Int) -> RGBAColor {
        let p = pixel(x: x, y: y)
        let components = [p.red, p.green, p.blue, p.alpha].map { CGFloat($0) / 255 }
        guard let source = CGColor(colorSpace: colorSpace, components: components) else { return .black }
        return RGBAColor(source)
    }
}

extension CGImage {
    /// Crops with a rectangle in top-left pixel coordinates, clamped to the image.
    public func croppedClamped(to rect: CGRect) -> CGImage? {
        let bounds = CGRect(x: 0, y: 0, width: width, height: height)
        let target = rect.integral.intersection(bounds)
        guard !target.isNull, target.width >= 1, target.height >= 1 else { return nil }
        return cropping(to: target)
    }

    public func resized(to size: CGSize, quality: CGInterpolationQuality = .high) throws -> CGImage {
        let bitmap = try Bitmap(width: max(1, Int(size.width.rounded())), height: max(1, Int(size.height.rounded())), colorSpace: colorSpace)
        bitmap.context.interpolationQuality = quality
        bitmap.context.draw(self, in: CGRect(x: 0, y: 0, width: bitmap.width, height: bitmap.height))
        return try bitmap.makeImage()
    }

    /// Copies the pixels so the result does not keep a large parent image or capture surface alive.
    public func detached() throws -> CGImage { try Bitmap(image: self).makeImage() }
}
