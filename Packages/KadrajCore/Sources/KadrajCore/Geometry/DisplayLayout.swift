import CoreGraphics

public struct DisplayInfo: Equatable, Sendable, Identifiable {
    public var id: UInt32
    /// AppKit global points, origin bottom-left.
    public var frame: CGRect
    public var scale: CGFloat

    public init(id: UInt32, frame: CGRect, scale: CGFloat) {
        self.id = id
        self.frame = frame
        self.scale = scale
    }

    public var localBounds: CGRect { CGRect(origin: .zero, size: frame.size) }
    public var pixelSize: CGSize { CGSize(width: (frame.width * scale).rounded(), height: (frame.height * scale).rounded()) }
}

/// Converts between AppKit, Core Graphics and per-display coordinates.
public struct DisplayLayout: Equatable, Sendable {
    public var displays: [DisplayInfo]
    /// Height of the display whose AppKit origin is (0, 0).
    public var primaryHeight: CGFloat

    public init(displays: [DisplayInfo]) {
        self.displays = displays
        primaryHeight = displays.first { $0.frame.origin == .zero }?.frame.height ?? displays.first?.frame.height ?? 0
    }

    /// The flip is its own inverse, so the same call converts both ways.
    public func flipped(_ rect: CGRect) -> CGRect {
        CGRect(x: rect.minX, y: primaryHeight - rect.maxY, width: rect.width, height: rect.height)
    }

    public func flipped(_ point: CGPoint) -> CGPoint { CGPoint(x: point.x, y: primaryHeight - point.y) }

    public func display(containing point: CGPoint) -> DisplayInfo? {
        if let hit = displays.first(where: { $0.frame.contains(point) }) { return hit }
        return displays.min { $0.frame.distance(to: point) < $1.frame.distance(to: point) }
    }

    public func display(id: UInt32) -> DisplayInfo? { displays.first { $0.id == id } }

    /// The display that shows most of `rect` (AppKit global).
    public func display(showing rect: CGRect) -> DisplayInfo? {
        let best = displays.max { $0.frame.intersection(rect).area < $1.frame.intersection(rect).area }
        guard let best, best.frame.intersects(rect) else { return display(containing: rect.center) }
        return best
    }

    public func local(_ rect: CGRect, in display: DisplayInfo) -> CGRect {
        CGRect(x: rect.minX - display.frame.minX, y: display.frame.maxY - rect.maxY, width: rect.width, height: rect.height)
    }

    public func local(_ point: CGPoint, in display: DisplayInfo) -> CGPoint {
        CGPoint(x: point.x - display.frame.minX, y: display.frame.maxY - point.y)
    }

    public func global(_ rect: CGRect, from display: DisplayInfo) -> CGRect {
        CGRect(x: rect.minX + display.frame.minX, y: display.frame.maxY - rect.maxY, width: rect.width, height: rect.height)
    }

    /// Local points to whole pixels of that display.
    public func pixels(_ rect: CGRect, in display: DisplayInfo) -> CGRect {
        rect.pixelAligned(scale: display.scale).scaled(by: display.scale)
            .intersection(CGRect(origin: .zero, size: display.pixelSize))
    }
}

extension CGRect {
    public var area: CGFloat { isNull || isInfinite ? 0 : width * height }
    public var center: CGPoint { CGPoint(x: midX, y: midY) }

    public init(center: CGPoint, size: CGSize) {
        self.init(x: center.x - size.width / 2, y: center.y - size.height / 2, width: size.width, height: size.height)
    }

    public init(from a: CGPoint, to b: CGPoint) {
        self.init(x: min(a.x, b.x), y: min(a.y, b.y), width: abs(a.x - b.x), height: abs(a.y - b.y))
    }

    public func scaled(by factor: CGFloat) -> CGRect {
        CGRect(x: minX * factor, y: minY * factor, width: width * factor, height: height * factor)
    }

    public func distance(to point: CGPoint) -> CGFloat {
        let dx = max(minX - point.x, 0, point.x - maxX)
        let dy = max(minY - point.y, 0, point.y - maxY)
        return hypot(dx, dy)
    }

    /// Rounds every edge to the nearest physical pixel.
    public func pixelAligned(scale: CGFloat) -> CGRect {
        let left = (minX * scale).rounded() / scale, top = (minY * scale).rounded() / scale
        let right = (maxX * scale).rounded() / scale, bottom = (maxY * scale).rounded() / scale
        return CGRect(x: left, y: top, width: right - left, height: bottom - top)
    }

    /// Moves the rectangle inside `bounds` without resizing unless it is larger than them.
    public func pushed(inside bounds: CGRect) -> CGRect {
        var result = self
        result.size.width = min(width, bounds.width)
        result.size.height = min(height, bounds.height)
        result.origin.x = result.minX.clamped(to: bounds.minX...max(bounds.minX, bounds.maxX - result.width))
        result.origin.y = result.minY.clamped(to: bounds.minY...max(bounds.minY, bounds.maxY - result.height))
        return result
    }

    /// Largest rectangle of `aspect` (width / height) centred in this one.
    public func fitted(aspect: CGFloat) -> CGRect {
        guard aspect > 0, width > 0, height > 0 else { return self }
        let size = width / height > aspect
            ? CGSize(width: height * aspect, height: height) : CGSize(width: width, height: width / aspect)
        return CGRect(center: center, size: size)
    }
}

extension CGPoint {
    public static func + (lhs: CGPoint, rhs: CGVector) -> CGPoint { CGPoint(x: lhs.x + rhs.dx, y: lhs.y + rhs.dy) }
    public static func - (lhs: CGPoint, rhs: CGPoint) -> CGVector { CGVector(dx: lhs.x - rhs.x, dy: lhs.y - rhs.y) }
    public func distance(to other: CGPoint) -> CGFloat { hypot(x - other.x, y - other.y) }
    public func midpoint(to other: CGPoint) -> CGPoint { CGPoint(x: (x + other.x) / 2, y: (y + other.y) / 2) }

    public func rotated(by angle: CGFloat, around center: CGPoint) -> CGPoint {
        guard angle != 0 else { return self }
        let dx = x - center.x, dy = y - center.y
        return CGPoint(x: center.x + dx * cos(angle) - dy * sin(angle), y: center.y + dx * sin(angle) + dy * cos(angle))
    }
}
