import AppKit
import CoreGraphics
import Foundation

public enum MeasureUnit: String, Codable, CaseIterable, Sendable { case points, pixels }

public enum MeasureAxis: String, Codable, CaseIterable, Sendable {
    case horizontal, vertical
    public var other: MeasureAxis { self == .horizontal ? .vertical : .horizontal }
}

/// One measured thing, in whole pixels of its display with a top-left origin.
public struct ScreenMeasure: Equatable, Sendable, Identifiable {
    public enum Shape: Equatable, Sendable {
        /// Free space around a pixel, to the nearest boundaries.
        case gaps(CGPoint, CGRect)
        /// A dragged area. Without width or height it is a distance.
        case area(CGRect)
    }

    public var id: UUID
    public var shape: Shape
    /// Free space is shown in this direction only. `nil` shows both. Areas ignore it.
    public var axis: MeasureAxis?
    public init(id: UUID = UUID(), _ shape: Shape, axis: MeasureAxis? = nil) {
        self.id = id
        self.shape = shape
        self.axis = axis
    }

    public var rect: CGRect {
        switch shape {
        case .gaps(let point, let rect) where axis == .horizontal: CGRect(x: rect.minX, y: point.y, width: rect.width, height: 0)
        case .gaps(let point, let rect) where axis == .vertical: CGRect(x: point.x, y: rect.minY, width: 0, height: rect.height)
        case .gaps(_, let rect), .area(let rect): rect
        }
    }

    /// "120 × 44 px", or one number for a distance.
    public func text(scale: CGFloat, unit: MeasureUnit, locale: Locale = .current) -> String {
        func number(_ pixels: CGFloat) -> String {
            let value = unit == .pixels ? Double(pixels) : Double(pixels / scale)
            return value.formatted(.number.precision(.fractionLength(0...2)).grouping(.never).locale(locale))
        }
        let size = rect.size, suffix = unit == .pixels ? "px" : "pt"
        let values = [size.width, size.height].filter { $0 > 0 }
        return "\((values.isEmpty ? [0] : values).map(number).joined(separator: " × ")) \(suffix)"
    }

    /// Lines to draw, in pixels: the measured distances with short end marks, or the outline of an area.
    public func lines(scale: CGFloat) -> [(start: CGPoint, end: CGPoint)] {
        let mark = (4 * scale).rounded(), r = rect
        func across(_ y: CGFloat) -> [(CGPoint, CGPoint)] {
            [(CGPoint(x: r.minX, y: y), CGPoint(x: r.maxX, y: y)), (CGPoint(x: r.minX, y: y - mark), CGPoint(x: r.minX, y: y + mark)), (CGPoint(x: r.maxX, y: y - mark), CGPoint(x: r.maxX, y: y + mark))]
        }
        func down(_ x: CGFloat) -> [(CGPoint, CGPoint)] {
            [(CGPoint(x: x, y: r.minY), CGPoint(x: x, y: r.maxY)), (CGPoint(x: x - mark, y: r.minY), CGPoint(x: x + mark, y: r.minY)), (CGPoint(x: x - mark, y: r.maxY), CGPoint(x: x + mark, y: r.maxY))]
        }
        switch shape {
        case .gaps(let point, _): return (axis == .vertical ? [] : across(point.y + 0.5)) + (axis == .horizontal ? [] : down(point.x + 0.5))
        case .area where r.height == 0: return across(r.minY)
        case .area where r.width == 0: return down(r.minX)
        case .area:
            let corners = [CGPoint(x: r.minX, y: r.minY), CGPoint(x: r.maxX, y: r.minY), CGPoint(x: r.maxX, y: r.maxY), CGPoint(x: r.minX, y: r.maxY)]
            return corners.indices.map { (corners[$0], corners[($0 + 1) % 4]) }
        }
    }
}

/// Draws measurements into a picture the way they look on screen.
public enum MeasureRenderer {
    public static let accent = RGBAColor(hex: 0x3B82F6)
    public static let ink = RGBAColor(hex: 0x16181D)
    static func font(_ scale: CGFloat) -> NSFont { .monospacedDigitSystemFont(ofSize: 12 * scale, weight: .medium) }

    public static func render(_ measurements: [ScreenMeasure], on image: CGImage, scale: CGFloat, unit: MeasureUnit, locale: Locale = .current) throws -> CGImage {
        let detector = try EdgeDetector(image), bitmap = try Bitmap(image: image), context = bitmap.context
        context.translateBy(x: 0, y: CGFloat(bitmap.height))
        context.scaleBy(x: 1, y: -1)
        let bounds = CGRect(x: 0, y: 0, width: CGFloat(bitmap.width) / scale, height: CGFloat(bitmap.height) / scale)
        for measurement in measurements {
            if case .area(let rect) = measurement.shape {
                context.setFillColor(accent.withAlpha( 0.14).cgColor)
                context.fill(rect)
            }
            let path = CGMutablePath()
            for line in measurement.lines(scale: scale) {
                path.move(to: line.start)
                path.addLine(to: line.end)
            }
            // A light casing keeps the line visible on a background of its own colour.
            for (color, width) in [(RGBAColor(hex: 0xFFFFFF, alpha: 0.85), 3.0), (accent, 1.5)] {
                context.addPath(path)
                context.setLineCap(.square)
                context.setStrokeColor(color.cgColor)
                context.setLineWidth(width * scale)
                context.strokePath()
            }
        }
        // Labels last, so no line crosses a number.
        NSGraphicsContext.saveGraphicsState()
        defer { NSGraphicsContext.restoreGraphicsState() }
        NSGraphicsContext.current = NSGraphicsContext(cgContext: context, flipped: true)
        let texts = measurements.map { NSAttributedString(string: $0.text(scale: scale, unit: unit, locale: locale), attributes: [.font: font(scale), .foregroundColor: NSColor.white]) }
        let sizes = texts.map { CGSize(width: ceil($0.size().width / scale) + 18, height: 24) }
        let places = MeasureLabels.layout(measurements, sizes: sizes, scale: scale, in: bounds) { detector.detail(in: $0.scaled(by: scale)) }
        for (text, place) in zip(texts, places) {
            let size = text.size(), frame = place.scaled(by: scale)
            context.addPath(CGPath(roundedRect: frame, cornerWidth: 7 * scale, cornerHeight: 7 * scale, transform: nil))
            context.setFillColor(ink.cgColor)
            context.fillPath()
            text.draw(at: CGPoint(x: frame.midX - size.width / 2, y: frame.midY - size.height / 2))
        }
        return try bitmap.makeImage()
    }
}
