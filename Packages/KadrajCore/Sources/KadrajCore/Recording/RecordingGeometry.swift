import CoreGraphics
import Foundation

/// Pixel sizes of a recording, decided once before it starts.
public struct RecordingGeometry: Equatable, Sendable {
    /// Recorded region in points.
    public var sourceSize: CGSize
    /// Size requested from the capture stream; also the size of the content inside the output.
    public var contentPixels: CGSize
    public var outputPixels: CGSize
    /// Where the content sits in the output, origin top-left.
    public var contentRect: CGRect
    /// Output pixels per source point.
    public var scale: CGFloat
    /// Part of the source that fills the content, 0...1.
    public var crop: CGRect

    public init(sourceSize: CGSize, displayScale: CGFloat, resolution: ResolutionLimit, codec: VideoCodecChoice, framing: BackgroundStyle?, crop: CGRect? = nil) {
        let limit: CGSize = codec == .h264 ? CGSize(width: 4096, height: 2304) : CGSize(width: 8192, height: 8192)
        let crop = crop ?? CGRect(x: 0, y: 0, width: 1, height: 1), region = CGSize(width: sourceSize.width * crop.width, height: sourceSize.height * crop.height)
        var background = framing
        background?.autoBalance = false
        func even(_ value: CGFloat) -> CGFloat { max(2, (value / 2).rounded() * 2) }
        func build(_ factor: CGFloat) -> (CGSize, BackgroundStyle.Layout) {
            let scale = displayScale * factor
            let content = CGSize(width: even(region.width * scale), height: even(region.height * scale))
            var layout = background?.layout(content: content, scale: scale) ?? .init(size: content, content: CGRect(origin: .zero, size: content))
            layout.size = CGSize(width: even(layout.size.width), height: even(layout.size.height))
            return (content, layout)
        }
        var (content, layout) = build(1)
        // The height limit describes the shorter side, so portrait recordings are treated the same way.
        let short = min(layout.size.width, layout.size.height)
        var factor = resolution.maxHeight.map { min(1, CGFloat($0) / short) } ?? 1
        let long = max(layout.size.width, layout.size.height)
        factor = min(factor, limit.width / max(long, 1), limit.height / max(short, 1), 1)
        if factor < 1 { (content, layout) = build(factor) }
        self.sourceSize = sourceSize
        contentPixels = content
        outputPixels = layout.size
        contentRect = layout.content
        scale = content.width / max(region.width, 1)
        self.crop = crop
    }

    /// Unit crop whose edges fall on whole, even pixel sizes, so an unscaled export copies pixels exactly.
    public static func alignedCrop(_ rect: CGRect, pixels: CGSize) -> CGRect? {
        func axis(_ low: CGFloat, _ high: CGFloat, _ total: CGFloat) -> (CGFloat, CGFloat) {
            let size = min(max(16, ((high - low) * total / 2).rounded() * 2), (total / 2).rounded(.down) * 2)
            let start = (low * total).rounded().clamped(to: 0...(total - size))
            return (start / total, size / total)
        }
        guard pixels.width >= 16, pixels.height >= 16 else { return nil }
        let (x, width) = axis(rect.minX, rect.maxX, pixels.width), (y, height) = axis(rect.minY, rect.maxY, pixels.height)
        return width > 0.999 && height > 0.999 ? nil : CGRect(x: x, y: y, width: width, height: height)
    }

    /// Average bit rate for the encoder. Grows with area and, more slowly, with the frame rate.
    public static func bitRate(size: CGSize, framesPerSecond: Double, codec: VideoCodecChoice, quality: VideoQuality) -> Int {
        let bitsPerPixel: Double = switch quality {
        case .compact: 0.045
        case .standard: 0.09
        case .high: 0.17
        }
        let rate = size.width * size.height * 30 * pow(framesPerSecond / 30, 0.6) * bitsPerPixel * (codec == .h264 ? 1.6 : 1)
        return Int(rate.clamped(to: 1_500_000...120_000_000))
    }
}
