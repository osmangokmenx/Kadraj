import CoreGraphics

public struct SnapGuide: Equatable, Sendable {
    public var isVertical: Bool
    public var position: CGFloat
    public var start: CGFloat
    public var end: CGFloat
}

/// Aligns a moving rectangle with its neighbours and the canvas.
public enum SnapEngine {
    public static func snap(
        _ rect: CGRect, to others: [CGRect], canvas: CGRect, tolerance: CGFloat
    ) -> (delta: CGVector, guides: [SnapGuide]) {
        let targets = others + [canvas]
        func best(_ own: [CGFloat], _ lines: (CGRect) -> [CGFloat]) -> CGFloat? {
            var result: CGFloat?
            for target in targets {
                for line in lines(target) {
                    for edge in own {
                        let distance = line - edge
                        if abs(distance) <= tolerance, abs(distance) < abs(result ?? .infinity) { result = distance }
                    }
                }
            }
            return result
        }
        let vertical: (CGRect) -> [CGFloat] = { [$0.minX, $0.midX, $0.maxX] }
        let horizontal: (CGRect) -> [CGFloat] = { [$0.minY, $0.midY, $0.maxY] }
        let dx = best(vertical(rect), vertical), dy = best(horizontal(rect), horizontal)
        let moved = rect.offsetBy(dx: dx ?? 0, dy: dy ?? 0)

        var guides: [SnapGuide] = []
        func collect(isVertical: Bool, own: [CGFloat], lines: (CGRect) -> [CGFloat]) {
            for edge in own {
                let matching = targets.filter { lines($0).contains { abs($0 - edge) < 0.01 } }
                guard !matching.isEmpty else { continue }
                let spans = matching + [moved]
                let low = spans.map { isVertical ? $0.minY : $0.minX }.min() ?? 0
                let high = spans.map { isVertical ? $0.maxY : $0.maxX }.max() ?? 0
                guides.append(SnapGuide(isVertical: isVertical, position: edge, start: low, end: high))
            }
        }
        if dx != nil { collect(isVertical: true, own: vertical(moved), lines: vertical) }
        if dy != nil { collect(isVertical: false, own: horizontal(moved), lines: horizontal) }
        return (CGVector(dx: dx ?? 0, dy: dy ?? 0), guides)
    }
}
