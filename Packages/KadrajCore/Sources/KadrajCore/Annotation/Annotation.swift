import CoreGraphics
import Foundation

public enum ArrowStyle: String, Codable, CaseIterable, Sendable { case tapered, solid, open, double }
public enum TextStyle: String, Codable, CaseIterable, Sendable { case plain, label, outlined, serif, mono }
public enum TextAlignmentOption: String, Codable, CaseIterable, Sendable { case leading, center, trailing }
public enum RedactionMethod: String, Codable, CaseIterable, Sendable { case solid, pixelate, blur }
public enum CounterFormat: String, Codable, CaseIterable, Sendable { case number, letter, roman }

/// Visual attributes. Sizes are in document pixels.
public struct AnnotationStyle: Codable, Equatable, Sendable {
    public var color: RGBAColor
    public var lineWidth: CGFloat
    public var opacity: CGFloat
    public var shadow: Bool
    public var arrow: ArrowStyle
    public var dashed: Bool
    public var cornerRadius: CGFloat
    public var text: TextStyle
    public var fontSize: CGFloat
    public var alignment: TextAlignmentOption
    public var counterFormat: CounterFormat
    /// 0...1, strength of pixelate, blur and spotlight dimming.
    public var intensity: CGFloat

    public init(
        color: RGBAColor = RGBAColor(hex: 0xF0482E), lineWidth: CGFloat = 8, opacity: CGFloat = 1, shadow: Bool = true,
        arrow: ArrowStyle = .tapered, dashed: Bool = false, cornerRadius: CGFloat = 0, text: TextStyle = .plain,
        fontSize: CGFloat = 40, alignment: TextAlignmentOption = .leading, counterFormat: CounterFormat = .number, intensity: CGFloat = 0.5
    ) {
        self.color = color
        self.lineWidth = lineWidth
        self.opacity = opacity
        self.shadow = shadow
        self.arrow = arrow
        self.dashed = dashed
        self.cornerRadius = cornerRadius
        self.text = text
        self.fontSize = fontSize
        self.alignment = alignment
        self.counterFormat = counterFormat
        self.intensity = intensity
    }
}

/// A straight or bent segment. `bend` is the point the curve passes through at its middle.
public struct Segment: Codable, Equatable, Sendable {
    public var start: CGPoint
    public var end: CGPoint
    public var bend: CGPoint?

    public init(start: CGPoint, end: CGPoint, bend: CGPoint? = nil) {
        self.start = start
        self.end = end
        self.bend = bend
    }

    public var middle: CGPoint { bend ?? start.midpoint(to: end) }

    /// Quadratic control point that makes the curve pass through `bend`.
    public var control: CGPoint {
        guard let bend else { return start.midpoint(to: end) }
        return CGPoint(x: 2 * bend.x - (start.x + end.x) / 2, y: 2 * bend.y - (start.y + end.y) / 2)
    }

    public func point(at t: CGFloat) -> CGPoint {
        let c = control, u = 1 - t
        return CGPoint(x: u * u * start.x + 2 * u * t * c.x + t * t * end.x, y: u * u * start.y + 2 * u * t * c.y + t * t * end.y)
    }

    public func tangent(at t: CGFloat) -> CGVector {
        let c = control
        let dx = 2 * (1 - t) * (c.x - start.x) + 2 * t * (end.x - c.x)
        let dy = 2 * (1 - t) * (c.y - start.y) + 2 * t * (end.y - c.y)
        let length = hypot(dx, dy)
        guard length > 0.001 else {
            let fallback = max(0.001, start.distance(to: end))
            return CGVector(dx: (end.x - start.x) / fallback, dy: (end.y - start.y) / fallback)
        }
        return CGVector(dx: dx / length, dy: dy / length)
    }

    public func samples(_ count: Int = 32) -> [CGPoint] {
        bend == nil ? [start, end] : (0...count).map { point(at: CGFloat($0) / CGFloat(count)) }
    }

    public var length: CGFloat {
        let points = samples()
        return zip(points, points.dropFirst()).reduce(0) { $0 + $1.0.distance(to: $1.1) }
    }

    func mapped(_ transform: (CGPoint) -> CGPoint) -> Segment {
        Segment(start: transform(start), end: transform(end), bend: bend.map(transform))
    }
}

public struct TextContent: Codable, Equatable, Sendable {
    public var rect: CGRect
    public var string: String
    /// When set, text wraps at the rectangle's width; otherwise the box follows the text.
    public var wraps: Bool

    public init(rect: CGRect, string: String, wraps: Bool = false) {
        self.rect = rect
        self.string = string
        self.wraps = wraps
    }
}

public struct Annotation: Identifiable, Codable, Equatable, Sendable {
    public enum Shape: Codable, Equatable, Sendable {
        case arrow(Segment)
        case line(Segment)
        case rectangle(CGRect, filled: Bool)
        case ellipse(CGRect)
        case pencil([CGPoint])
        case highlightStroke([CGPoint])
        case highlightText([CGRect])
        case text(TextContent)
        case counter(center: CGPoint, radius: CGFloat, order: Int)
        case redaction(CGRect, RedactionMethod)
        case spotlight(CGRect, ellipse: Bool)
        case image(CGRect, id: UUID)
    }

    public var id: UUID
    public var shape: Shape
    public var style: AnnotationStyle
    /// Radians, clockwise on screen, around the centre of `frame`.
    public var rotation: CGFloat

    public init(id: UUID = UUID(), shape: Shape, style: AnnotationStyle = AnnotationStyle(), rotation: CGFloat = 0) {
        self.id = id
        self.shape = shape
        self.style = style
        self.rotation = rotation
    }

    // MARK: Geometry

    /// Geometric frame before rotation, without stroke width.
    public var frame: CGRect {
        switch shape {
        case .arrow(let s), .line(let s): Self.boundingBox(s.samples())
        case .rectangle(let r, _), .ellipse(let r), .redaction(let r, _), .spotlight(let r, _), .image(let r, _): r
        case .pencil(let p), .highlightStroke(let p): Self.boundingBox(p)
        case .highlightText(let rects): rects.reduce(CGRect.null) { $0.union($1) }
        case .text(let t): t.rect
        case .counter(let c, let r, _): CGRect(center: c, size: CGSize(width: r * 2, height: r * 2))
        }
    }

    /// Area that may contain drawn pixels, including stroke, shadow and rotation.
    public var drawingBounds: CGRect {
        var inset: CGFloat = 2
        switch shape {
        case .arrow: inset += ArrowGeometry.headLength(style.lineWidth) + style.lineWidth
        case .line, .rectangle, .ellipse, .pencil: inset += style.lineWidth
        case .highlightStroke: inset += highlighterWidth / 2 + 1
        case .text: inset += style.fontSize * 0.5
        case .counter: inset += 4
        case .highlightText, .redaction, .spotlight, .image: break
        }
        if castsShadow { inset += shadowBlur * 2 + 2 }
        return rotatedBox(frame.insetBy(dx: -inset, dy: -inset))
    }

    /// Axis-aligned box of the rotated frame. Used for snapping and marquee selection.
    public var visibleFrame: CGRect { rotatedBox(frame) }

    public var highlighterWidth: CGFloat { style.lineWidth * 3 }
    public var shadowBlur: CGFloat { max(3, min(style.lineWidth, 24) * 0.7) }
    public var castsShadow: Bool {
        guard style.shadow else { return false }
        switch shape {
        case .arrow, .line, .rectangle, .ellipse, .pencil, .counter: return true
        case .text: return style.text != .outlined
        case .highlightStroke, .highlightText, .redaction, .spotlight, .image: return false
        }
    }

    private func rotatedBox(_ rect: CGRect) -> CGRect {
        guard rotation != 0 else { return rect }
        let center = frame.center
        return Self.boundingBox(ResizeHandle.allCases.filter(\.isCorner).map { $0.position(in: rect).rotated(by: rotation, around: center) })
    }

    static func boundingBox(_ points: [CGPoint]) -> CGRect {
        guard let first = points.first else { return .zero }
        var low = first, high = first
        for p in points {
            low = CGPoint(x: min(low.x, p.x), y: min(low.y, p.y))
            high = CGPoint(x: max(high.x, p.x), y: max(high.y, p.y))
        }
        return CGRect(x: low.x, y: low.y, width: high.x - low.x, height: high.y - low.y)
    }

    public var isSegment: Bool {
        switch shape {
        case .arrow, .line: true
        default: false
        }
    }

    public var canRotate: Bool {
        switch shape {
        case .rectangle, .ellipse, .text, .image, .pencil: true
        default: false
        }
    }

    public var canResize: Bool {
        switch shape {
        case .arrow, .line, .highlightText: false
        default: true
        }
    }

    public var keepsAspect: Bool {
        switch shape {
        case .counter, .image, .text: true
        default: false
        }
    }

    public var isEffect: Bool {
        if case .redaction(_, let method) = shape { return method != .solid }
        return false
    }

    private func mapPoints(_ transform: (CGPoint) -> CGPoint, _ mapRect: (CGRect) -> CGRect) -> Shape {
        switch shape {
        case .arrow(let s): .arrow(s.mapped(transform))
        case .line(let s): .line(s.mapped(transform))
        case .rectangle(let r, let filled): .rectangle(mapRect(r), filled: filled)
        case .ellipse(let r): .ellipse(mapRect(r))
        case .pencil(let p): .pencil(p.map(transform))
        case .highlightStroke(let p): .highlightStroke(p.map(transform))
        case .highlightText(let r): .highlightText(r.map(mapRect))
        case .text(let t): .text(TextContent(rect: mapRect(t.rect), string: t.string, wraps: t.wraps))
        case .counter(let c, let r, let order):
            .counter(center: transform(c), radius: mapRect(CGRect(center: c, size: CGSize(width: r * 2, height: r * 2))).width / 2, order: order)
        case .redaction(let r, let m): .redaction(mapRect(r), m)
        case .spotlight(let r, let e): .spotlight(mapRect(r), ellipse: e)
        case .image(let r, let id): .image(mapRect(r), id: id)
        }
    }

    public mutating func translate(by delta: CGVector) {
        shape = mapPoints({ $0 + delta }, { $0.offsetBy(dx: delta.dx, dy: delta.dy) })
    }

    /// Maps the content from the current frame onto `target`.
    public mutating func setFrame(_ target: CGRect) {
        let source = frame
        let target = target.standardized
        let sx = source.width > 0.01 ? target.width / source.width : 1, sy = source.height > 0.01 ? target.height / source.height : 1
        let map: (CGPoint) -> CGPoint = { CGPoint(x: target.minX + ($0.x - source.minX) * sx, y: target.minY + ($0.y - source.minY) * sy) }
        if case .text(let content) = shape {
            // Corner drags scale the type; the box is measured again by the document.
            style.fontSize = (style.fontSize * sy).clamped(to: 6...2000)
            shape = .text(TextContent(rect: target, string: content.string, wraps: content.wraps))
            return
        }
        shape = mapPoints(map) { CGRect(from: map(CGPoint(x: $0.minX, y: $0.minY)), to: map(CGPoint(x: $0.maxX, y: $0.maxY))) }
    }

    /// New frame when `handle` is dragged to `point`, honouring rotation by keeping the opposite side still.
    public func frame(dragging handle: ResizeHandle, to point: CGPoint, keepAspect: Bool, fromCenter: Bool = false) -> CGRect {
        let original = frame, center = original.center
        let local = point.rotated(by: -rotation, around: center)
        var left = original.minX, right = original.maxX, top = original.minY, bottom = original.maxY
        let unit = handle.unit
        if unit.x == 0 { left = min(local.x, right - 1) }
        if unit.x == 1 { right = max(local.x, left + 1) }
        if unit.y == 0 { top = min(local.y, bottom - 1) }
        if unit.y == 1 { bottom = max(local.y, top + 1) }
        if fromCenter {
            if unit.x == 0 { right = 2 * center.x - left } else if unit.x == 1 { left = 2 * center.x - right }
            if unit.y == 0 { bottom = 2 * center.y - top } else if unit.y == 1 { top = 2 * center.y - bottom }
        }
        var width = right - left, height = bottom - top
        if keepAspect, original.width > 0, original.height > 0 {
            let aspect = original.width / original.height
            if handle.isCorner {
                if width / height > aspect { height = width / aspect } else { width = height * aspect }
            } else if unit.y == 0.5 {
                height = width / aspect
            } else {
                width = height * aspect
            }
            func origin(_ unitValue: CGFloat, low: CGFloat, high: CGFloat, mid: CGFloat, size: CGFloat) -> CGFloat {
                if fromCenter || unitValue == 0.5 { return mid - size / 2 }
                return unitValue == 0 ? high - size : low
            }
            left = origin(unit.x, low: original.minX, high: original.maxX, mid: center.x, size: width)
            top = origin(unit.y, low: original.minY, high: original.maxY, mid: center.y, size: height)
        }
        let result = CGRect(x: left, y: top, width: width, height: height)
        guard rotation != 0, !fromCenter else { return result }
        // The rotation centre moves with the frame, so shift the result to keep the anchor where it was.
        let anchorUnit = CGPoint(x: 1 - unit.x, y: 1 - unit.y)
        let before = CGPoint(x: original.minX + original.width * anchorUnit.x, y: original.minY + original.height * anchorUnit.y)
            .rotated(by: rotation, around: center)
        let after = CGPoint(x: result.minX + result.width * anchorUnit.x, y: result.minY + result.height * anchorUnit.y)
            .rotated(by: rotation, around: result.center)
        return result.offsetBy(dx: before.x - after.x, dy: before.y - after.y)
    }

    // MARK: Hit testing

    public func hitTest(_ point: CGPoint, tolerance: CGFloat) -> Bool {
        let local = point.rotated(by: -rotation, around: frame.center)
        let reach = style.lineWidth / 2 + tolerance
        switch shape {
        case .arrow(let s):
            return Self.distance(local, toPolyline: s.samples()) <= max(reach, ArrowGeometry.headLength(style.lineWidth) * 0.4)
        case .line(let s): return Self.distance(local, toPolyline: s.samples()) <= reach
        case .rectangle(let r, let filled):
            let outer = r.insetBy(dx: -reach, dy: -reach), inner = r.insetBy(dx: reach, dy: reach)
            return outer.contains(local) && (filled || inner.isNull || inner.isEmpty || !inner.contains(local))
        case .ellipse(let r):
            guard r.width > 1, r.height > 1 else { return r.insetBy(dx: -reach, dy: -reach).contains(local) }
            let dx = (local.x - r.midX) / (r.width / 2), dy = (local.y - r.midY) / (r.height / 2)
            return abs(hypot(dx, dy) - 1) * min(r.width, r.height) / 2 <= reach
        case .pencil(let p): return Self.distance(local, toPolyline: p) <= reach
        case .highlightStroke(let p): return Self.distance(local, toPolyline: p) <= highlighterWidth / 2 + tolerance
        case .highlightText(let rects): return rects.contains { $0.insetBy(dx: -tolerance, dy: -tolerance).contains(local) }
        case .counter(let c, let r, _): return c.distance(to: local) <= r + tolerance
        case .text(let t): return t.rect.insetBy(dx: -tolerance, dy: -tolerance).contains(local)
        case .redaction(let r, _), .spotlight(let r, _), .image(let r, _): return r.insetBy(dx: -tolerance, dy: -tolerance).contains(local)
        }
    }

    static func distance(_ p: CGPoint, toPolyline points: [CGPoint]) -> CGFloat {
        guard let first = points.first else { return .infinity }
        guard points.count > 1 else { return p.distance(to: first) }
        var best = CGFloat.infinity
        for (a, b) in zip(points, points.dropFirst()) {
            let dx = b.x - a.x, dy = b.y - a.y, squared = dx * dx + dy * dy
            let t = squared > 0 ? (((p.x - a.x) * dx + (p.y - a.y) * dy) / squared).clamped(to: 0...1) : 0
            best = min(best, p.distance(to: CGPoint(x: a.x + t * dx, y: a.y + t * dy)))
        }
        return best
    }
}

public enum ArrowGeometry {
    public static func headLength(_ width: CGFloat) -> CGFloat { 12 + width * 3.2 }
    public static func headHalfWidth(_ width: CGFloat) -> CGFloat { 6 + width * 1.5 }
}
