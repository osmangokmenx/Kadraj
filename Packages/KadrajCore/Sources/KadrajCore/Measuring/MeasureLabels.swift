import CoreGraphics
import Foundation

/// Decides where the numbers go: next to what they measure, not on each other, not under the toolbar, and on calm ground
/// where there is some. Everything in points of one display.
public enum MeasureLabels {
    private static let gap: CGFloat = 8

    /// Frames in the order of `measures`. Earlier ones choose first, so a label does not move because another was added.
    /// `detail` says how busy the picture is there, from 0 to 1.
    public static func layout(_ measures: [ScreenMeasure], sizes: [CGSize], scale: CGFloat, in bounds: CGRect, avoiding obstacles: [CGRect] = [], detail: (CGRect) -> Double = { _ in 0 }) -> [CGRect] {
        var taken = obstacles, result: [CGRect] = []
        for (index, (measure, size)) in zip(measures, sizes).enumerated() {
            let others = measures.prefix(index).map { $0.rect.scaled(by: 1 / scale) }
            let frame = place(measure, size: size, scale: scale, in: bounds, avoiding: taken, others: others, detail: detail)
            taken.append(frame)
            result.append(frame)
        }
        return result
    }

    public static func place(_ measure: ScreenMeasure, size: CGSize, scale: CGFloat, in bounds: CGRect, avoiding taken: [CGRect] = [], others: [CGRect] = [], detail: (CGRect) -> Double = { _ in 0 }) -> CGRect {
        var best = CGRect.zero, lowest = Double.infinity
        for (index, frame) in places(measure, size: size, scale: scale, in: bounds).enumerated() {
            // The usual place wins unless another one is clearly better.
            var cost = Double(index) * 0.04
            let near = frame.insetBy(dx: -4, dy: -4)
            for item in taken {
                let shared = near.intersection(item)
                if !shared.isNull { cost += 10 + 10 * Double(shared.width * shared.height / (size.width * size.height)) }
            }
            // Lines of other measurements.
            for item in others where near.intersects(item) && !item.contains(near) { cost += 1.5 }
            if cost < lowest { cost += detail(frame) * 3 }
            if cost < lowest { (best, lowest) = (frame, cost) }
        }
        return best
    }

    /// Possible places, the usual one first, all completely inside `bounds`.
    static func places(_ measure: ScreenMeasure, size: CGSize, scale: CGFloat, in bounds: CGRect) -> [CGRect] {
        let r = measure.rect.scaled(by: 1 / scale), w = size.width, h = size.height
        let below = r.maxY + gap, above = r.minY - gap - h, right = r.maxX + gap, left = r.minX - gap - w
        let midX = r.midX - w / 2, midY = r.midY - h / 2
        var points: [CGPoint]
        switch measure.shape {
        case .gaps(let point, _):
            // Up and to the left first; the magnifier sits on the other side of the pointer.
            let x = point.x / scale, y = point.y / scale
            points = [CGPoint(x: x - gap - w, y: y - gap - h), CGPoint(x: x + gap, y: y - gap - h), CGPoint(x: x - gap - w, y: y + gap), CGPoint(x: x + gap, y: y + gap)]
            points += [CGPoint(x: midX, y: below), CGPoint(x: midX, y: above), CGPoint(x: right, y: midY), CGPoint(x: left, y: midY)]
        case .area where r.width == 0:
            points = [CGPoint(x: right, y: midY), CGPoint(x: left, y: midY), CGPoint(x: midX, y: below), CGPoint(x: midX, y: above)]
        case .area where r.height == 0:
            points = [CGPoint(x: midX, y: below), CGPoint(x: midX, y: above), CGPoint(x: right, y: midY), CGPoint(x: left, y: midY)]
        case .area:
            points = [CGPoint(x: midX, y: below), CGPoint(x: midX, y: above), CGPoint(x: r.maxX - w, y: below), CGPoint(x: r.minX, y: below), CGPoint(x: r.maxX - w, y: above), CGPoint(x: r.minX, y: above), CGPoint(x: right, y: midY), CGPoint(x: left, y: midY)]
            // Fills the display: inside is the only free place.
            if r.width > w + gap * 2, r.height > h + gap * 2 {
                points += [CGPoint(x: midX, y: r.maxY - gap - h), CGPoint(x: midX, y: r.minY + gap), CGPoint(x: r.maxX - gap - w, y: r.maxY - gap - h), CGPoint(x: r.minX + gap, y: r.minY + gap), CGPoint(x: midX, y: midY)]
            }
        }
        let area = bounds.insetBy(dx: 4, dy: 4), frames = points.map { CGRect(origin: $0, size: size) }, inside = frames.filter(area.contains)
        // Nothing fits as it is: moved in from the edge, still better than cut off.
        return inside.isEmpty ? frames.map { frame in
            CGRect(x: frame.minX.clamped(to: area.minX...max(area.minX, area.maxX - w)), y: frame.minY.clamped(to: area.minY...max(area.minY, area.maxY - h)), width: w, height: h)
        } : inside
    }
}
