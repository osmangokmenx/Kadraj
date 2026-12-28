import CoreGraphics

public enum ResizeHandle: Int, CaseIterable, Sendable, Codable {
    case topLeft, top, topRight, right, bottomRight, bottom, bottomLeft, left

    /// Unit position inside a rectangle with a top-left origin.
    public var unit: CGPoint {
        switch self {
        case .topLeft: CGPoint(x: 0, y: 0)
        case .top: CGPoint(x: 0.5, y: 0)
        case .topRight: CGPoint(x: 1, y: 0)
        case .right: CGPoint(x: 1, y: 0.5)
        case .bottomRight: CGPoint(x: 1, y: 1)
        case .bottom: CGPoint(x: 0.5, y: 1)
        case .bottomLeft: CGPoint(x: 0, y: 1)
        case .left: CGPoint(x: 0, y: 0.5)
        }
    }

    public var isCorner: Bool { unit.x != 0.5 && unit.y != 0.5 }

    public func position(in rect: CGRect) -> CGPoint {
        CGPoint(x: rect.minX + rect.width * unit.x, y: rect.minY + rect.height * unit.y)
    }
}

public struct SelectionModifiers: OptionSet, Sendable {
    public let rawValue: Int
    public init(rawValue: Int) { self.rawValue = rawValue }
    /// Space: move the selection instead of resizing it.
    public static let move = SelectionModifiers(rawValue: 1)
    /// Shift: keep one axis fixed.
    public static let axisLock = SelectionModifiers(rawValue: 2)
    /// Option: grow from the centre.
    public static let fromCenter = SelectionModifiers(rawValue: 4)
}

/// Area-selection state machine in display-local points with a top-left origin.
public struct SelectionModel: Equatable, Sendable {
    public enum Phase: Equatable, Sendable {
        case idle
        case drawing(anchor: CGPoint)
        case moving(grab: CGPoint, original: CGRect)
        case resizing(handle: ResizeHandle, original: CGRect)
    }

    private enum Axis: Equatable, Sendable { case horizontal, vertical }

    public let bounds: CGRect
    public let scale: CGFloat
    public private(set) var rect: CGRect?
    public private(set) var phase: Phase = .idle
    public private(set) var aspect: CGFloat?
    private var lastPoint: CGPoint = .zero
    private var lockOrigin: CGPoint?
    private var lockedAxis: Axis?
    private var effectivePoint: CGPoint = .zero

    public init(bounds: CGRect, scale: CGFloat, rect: CGRect? = nil) {
        self.bounds = bounds
        self.scale = scale
        self.rect = rect.map { $0.pushed(inside: bounds).pixelAligned(scale: scale) }
    }

    public var isInteracting: Bool { phase != .idle }
    public var hasUsableSelection: Bool { rect.map { $0.width >= 2 && $0.height >= 2 } ?? false }
    public var pixelSize: CGSize {
        rect.map { CGSize(width: ($0.width * scale).rounded(), height: ($0.height * scale).rounded()) } ?? .zero
    }

    // MARK: Hit testing

    public func handle(at point: CGPoint, tolerance: CGFloat = 9) -> ResizeHandle? {
        guard let rect else { return nil }
        let corners = ResizeHandle.allCases.filter(\.isCorner)
        if let corner = corners.min(by: { $0.position(in: rect).distance(to: point) < $1.position(in: rect).distance(to: point) }),
           corner.position(in: rect).distance(to: point) <= tolerance * 1.4 {
            return corner
        }
        let inX = point.x > rect.minX && point.x < rect.maxX, inY = point.y > rect.minY && point.y < rect.maxY
        if inX, abs(point.y - rect.minY) <= tolerance { return .top }
        if inX, abs(point.y - rect.maxY) <= tolerance { return .bottom }
        if inY, abs(point.x - rect.minX) <= tolerance { return .left }
        if inY, abs(point.x - rect.maxX) <= tolerance { return .right }
        return nil
    }

    // MARK: Pointer

    public mutating func beginDrawing(at point: CGPoint) {
        let start = clamp(point)
        phase = .drawing(anchor: start)
        rect = CGRect(origin: start, size: .zero)
        reset(to: start)
    }

    /// Picks up a handle or the body of the current selection, or starts a new one.
    public mutating func beginAdjusting(at point: CGPoint) {
        if let rect, let handle = handle(at: point) {
            phase = .resizing(handle: handle, original: rect)
            reset(to: point)
        } else if let rect, rect.contains(point) {
            phase = .moving(grab: point, original: rect)
            reset(to: point)
        } else {
            beginDrawing(at: point)
        }
    }

    private mutating func reset(to point: CGPoint) {
        lastPoint = point
        effectivePoint = point
        lockOrigin = nil
        lockedAxis = nil
    }

    public mutating func drag(to rawPoint: CGPoint, modifiers: SelectionModifiers = []) {
        let delta = rawPoint - lastPoint
        lastPoint = rawPoint

        if modifiers.contains(.move), let current = rect {
            translate(current, by: delta)
            return
        }
        var point = rawPoint
        if modifiers.contains(.axisLock) {
            let origin = lockOrigin ?? effectivePoint
            lockOrigin = origin
            if lockedAxis == nil, origin.distance(to: rawPoint) >= 3 {
                lockedAxis = abs(rawPoint.x - origin.x) >= abs(rawPoint.y - origin.y) ? .horizontal : .vertical
            }
            switch lockedAxis {
            case .horizontal: point.y = origin.y
            case .vertical: point.x = origin.x
            case nil: point = origin
            }
        } else {
            lockOrigin = nil
            lockedAxis = nil
        }
        effectivePoint = point
        apply(point, fromCenter: modifiers.contains(.fromCenter))
    }

    private mutating func translate(_ current: CGRect, by delta: CGVector) {
        let moved = current.offsetBy(dx: delta.dx, dy: delta.dy).pushed(inside: bounds).pixelAligned(scale: scale)
        let applied = CGVector(dx: moved.minX - current.minX, dy: moved.minY - current.minY)
        rect = moved
        effectivePoint.x += applied.dx
        effectivePoint.y += applied.dy
        lockOrigin = lockOrigin.map { $0 + applied }
        switch phase {
        case .drawing(let anchor): phase = .drawing(anchor: anchor + applied)
        case .resizing(let handle, let original):
            phase = .resizing(handle: handle, original: original.offsetBy(dx: applied.dx, dy: applied.dy))
        case .moving(let grab, let original): phase = .moving(grab: grab, original: original.offsetBy(dx: applied.dx, dy: applied.dy))
        case .idle: break
        }
    }

    private mutating func apply(_ rawPoint: CGPoint, fromCenter: Bool) {
        let point = clamp(rawPoint)
        switch phase {
        case .idle: return
        case .moving(let grab, let original):
            rect = original.offsetBy(dx: rawPoint.x - grab.x, dy: rawPoint.y - grab.y).pushed(inside: bounds).pixelAligned(scale: scale)
        case .drawing(let anchor):
            rect = fromCenter ? centred(on: anchor, corner: point) : spanning(anchor, point)
        case .resizing(let handle, let original):
            rect = resized(original, handle: handle, to: point, fromCenter: fromCenter)
        }
    }

    private func spanning(_ anchor: CGPoint, _ point: CGPoint) -> CGRect {
        guard let aspect else { return CGRect(from: anchor, to: point).pixelAligned(scale: scale) }
        let sx: CGFloat = point.x < anchor.x ? -1 : 1, sy: CGFloat = point.y < anchor.y ? -1 : 1
        let roomX = sx > 0 ? bounds.maxX - anchor.x : anchor.x - bounds.minX
        let roomY = sy > 0 ? bounds.maxY - anchor.y : anchor.y - bounds.minY
        let width = min(max(abs(point.x - anchor.x), abs(point.y - anchor.y) * aspect), roomX, roomY * aspect)
        return CGRect(from: anchor, to: CGPoint(x: anchor.x + sx * width, y: anchor.y + sy * width / aspect)).pixelAligned(scale: scale)
    }

    private func centred(on center: CGPoint, corner: CGPoint) -> CGRect {
        let limitX = min(center.x - bounds.minX, bounds.maxX - center.x), limitY = min(center.y - bounds.minY, bounds.maxY - center.y)
        var halfWidth = min(abs(corner.x - center.x), limitX)
        var halfHeight = min(abs(corner.y - center.y), limitY)
        if let aspect {
            halfWidth = min(max(abs(corner.x - center.x), abs(corner.y - center.y) * aspect), limitX, limitY * aspect)
            halfHeight = halfWidth / aspect
        }
        return CGRect(center: center, size: CGSize(width: halfWidth * 2, height: halfHeight * 2)).pixelAligned(scale: scale)
    }

    private func resized(_ original: CGRect, handle: ResizeHandle, to point: CGPoint, fromCenter: Bool) -> CGRect {
        let unit = handle.unit
        if fromCenter {
            let corner = CGPoint(x: unit.x == 0.5 ? original.maxX : point.x, y: unit.y == 0.5 ? original.maxY : point.y)
            return centred(on: original.center, corner: corner)
        }
        if let aspect, !handle.isCorner {
            // Edge handles keep the ratio by growing the other axis around its centre.
            let horizontal = unit.y == 0.5
            var size = original.size
            if horizontal {
                size.width = abs(point.x - (unit.x == 0 ? original.maxX : original.minX))
                size.height = size.width / aspect
            } else {
                size.height = abs(point.y - (unit.y == 0 ? original.maxY : original.minY))
                size.width = size.height * aspect
            }
            let fit = min(1, bounds.width / max(size.width, 1), bounds.height / max(size.height, 1))
            size = CGSize(width: size.width * fit, height: size.height * fit)
            let origin = horizontal
                ? CGPoint(x: unit.x == 0 ? original.maxX - size.width : original.minX, y: original.midY - size.height / 2)
                : CGPoint(x: original.midX - size.width / 2, y: unit.y == 0 ? original.maxY - size.height : original.minY)
            return CGRect(origin: origin, size: size).pushed(inside: bounds).pixelAligned(scale: scale)
        }
        if handle.isCorner {
            let opposite = CGPoint(x: unit.x == 0 ? original.maxX : original.minX, y: unit.y == 0 ? original.maxY : original.minY)
            return spanning(opposite, point)
        }
        var left = original.minX, right = original.maxX, top = original.minY, bottom = original.maxY
        switch handle {
        case .left: left = point.x
        case .right: right = point.x
        case .top: top = point.y
        default: bottom = point.y
        }
        return CGRect(from: CGPoint(x: left, y: top), to: CGPoint(x: right, y: bottom)).pixelAligned(scale: scale)
    }

    public mutating func end() {
        phase = .idle
        lockOrigin = nil
        lockedAxis = nil
        if let rect, rect.width < 2 || rect.height < 2 { self.rect = nil }
    }

    // MARK: Direct edits

    public mutating func select(_ newRect: CGRect?) {
        phase = .idle
        rect = newRect.map { $0.standardized.pushed(inside: bounds).pixelAligned(scale: scale) }
    }

    /// Moves by whole pixels, or grows the bottom-right corner when `resizing`.
    public mutating func nudge(dx: Int, dy: Int, resizing: Bool = false) {
        guard let current = rect else { return }
        let step = CGVector(dx: CGFloat(dx) / scale, dy: CGFloat(dy) / scale)
        if resizing {
            var width = (current.width + step.dx).clamped(to: 1...max(1, bounds.maxX - current.minX))
            var height = (current.height + step.dy).clamped(to: 1...max(1, bounds.maxY - current.minY))
            if let aspect {
                if dx != 0 { height = width / aspect } else { width = height * aspect }
                guard current.minX + width <= bounds.maxX, current.minY + height <= bounds.maxY else { return }
            }
            rect = CGRect(origin: current.origin, size: CGSize(width: width, height: height)).pixelAligned(scale: scale)
        } else {
            translate(current, by: step)
        }
    }

    /// Sets an exact size in pixels, keeping the centre when possible.
    public mutating func setPixelSize(width: Int?, height: Int?) {
        let current = rect ?? CGRect(center: bounds.center, size: .zero)
        var size = current.size
        if let width { size.width = CGFloat(max(1, width)) / scale }
        if let height { size.height = CGFloat(max(1, height)) / scale }
        if let aspect {
            if width != nil { size.height = size.width / aspect } else { size.width = size.height * aspect }
        }
        size.width = min(size.width, bounds.width)
        size.height = min(size.height, bounds.height)
        // Aligning the origin first keeps the requested pixel count exact.
        var origin = CGPoint(x: current.midX - size.width / 2, y: current.midY - size.height / 2)
        origin = CGPoint(x: (origin.x * scale).rounded() / scale, y: (origin.y * scale).rounded() / scale)
        rect = CGRect(origin: origin, size: size).pushed(inside: bounds).pixelAligned(scale: scale)
    }

    public mutating func setAspect(_ value: CGFloat?) {
        aspect = value
        guard let value, let current = rect, current.width > 0, current.height > 0 else { return }
        rect = current.fitted(aspect: value).pushed(inside: bounds).pixelAligned(scale: scale)
    }

    private func clamp(_ point: CGPoint) -> CGPoint {
        CGPoint(x: point.x.clamped(to: bounds.minX...bounds.maxX), y: point.y.clamped(to: bounds.minY...bounds.maxY))
    }
}
