import CoreGraphics

public enum StrokeSmoothing {
    /// Removes jitter: drops near-duplicate points, averages neighbours and simplifies, keeping both ends exact.
    public static func smooth(_ points: [CGPoint], tolerance: CGFloat) -> [CGPoint] {
        guard points.count > 2, let first = points.first, let last = points.last else { return points }
        var filtered = [first]
        for p in points.dropFirst() where p.distance(to: filtered[filtered.count - 1]) >= tolerance * 0.5 { filtered.append(p) }
        if filtered[filtered.count - 1] != last { filtered.append(last) }
        guard filtered.count > 2 else { return filtered }
        for _ in 0..<2 {
            var next = filtered
            for i in 1..<(filtered.count - 1) {
                next[i] = CGPoint(
                    x: (filtered[i - 1].x + 2 * filtered[i].x + filtered[i + 1].x) / 4,
                    y: (filtered[i - 1].y + 2 * filtered[i].y + filtered[i + 1].y) / 4
                )
            }
            filtered = next
        }
        return simplify(filtered, tolerance: tolerance * 0.35)
    }

    /// Ramer–Douglas–Peucker, iterative so long strokes cannot overflow the stack.
    static func simplify(_ points: [CGPoint], tolerance: CGFloat) -> [CGPoint] {
        guard points.count > 2 else { return points }
        var keep = [Bool](repeating: false, count: points.count)
        keep[0] = true
        keep[points.count - 1] = true
        var stack = [(0, points.count - 1)]
        while let (low, high) = stack.popLast() {
            guard high > low + 1 else { continue }
            var worst = tolerance, index = -1
            for i in (low + 1)..<high {
                let d = Annotation.distance(points[i], toPolyline: [points[low], points[high]])
                if d > worst { worst = d; index = i }
            }
            if index > 0 {
                keep[index] = true
                stack.append((low, index))
                stack.append((index, high))
            }
        }
        return zip(points, keep).compactMap { $1 ? $0 : nil }
    }

    /// Smooth curve through the points (centripetal-like Catmull–Rom converted to Béziers).
    public static func path(_ points: [CGPoint]) -> CGPath {
        let path = CGMutablePath()
        guard let first = points.first else { return path }
        path.move(to: first)
        if points.count == 1 {
            path.addLine(to: CGPoint(x: first.x + 0.01, y: first.y))
            return path
        }
        for i in 0..<(points.count - 1) {
            let p0 = points[max(0, i - 1)], p1 = points[i], p2 = points[i + 1], p3 = points[min(points.count - 1, i + 2)]
            path.addCurve(
                to: p2,
                control1: CGPoint(x: p1.x + (p2.x - p0.x) / 6, y: p1.y + (p2.y - p0.y) / 6),
                control2: CGPoint(x: p2.x - (p3.x - p1.x) / 6, y: p2.y - (p3.y - p1.y) / 6)
            )
        }
        return path
    }

    /// Text lines crossed by a highlighter stroke, clipped to the horizontal span of the stroke.
    public static func snapToLines(_ stroke: [CGPoint], lines: [CGRect], width: CGFloat) -> [CGRect] {
        guard stroke.count > 1 else { return [] }
        let box = Annotation.boundingBox(stroke)
        let reach = box.insetBy(dx: 0, dy: -width / 2)
        let touched = lines.filter { line in
            let overlapY = min(line.maxY, reach.maxY) - max(line.minY, reach.minY)
            let overlapX = min(line.maxX, box.maxX) - max(line.minX, box.minX)
            return overlapY > line.height * 0.45 && overlapX > min(line.width, line.height) * 0.4
        }.sorted { $0.minY < $1.minY }
        return touched.map { line in
            var left = max(line.minX, box.minX), right = min(line.maxX, box.maxX)
            // Snap to the line's ends when the stroke nearly reaches them.
            if left - line.minX < line.height * 0.6 { left = line.minX }
            if line.maxX - right < line.height * 0.6 { right = line.maxX }
            return CGRect(x: left, y: line.minY, width: right - left, height: line.height).insetBy(dx: -line.height * 0.08, dy: -line.height * 0.06)
        }
    }
}
