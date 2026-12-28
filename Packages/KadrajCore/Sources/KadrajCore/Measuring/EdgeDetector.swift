import CoreGraphics
import Foundation

/// Finds boundaries in a frozen picture of a display. All positions are pixels with a top-left origin; a boundary at `n`
/// lies between pixel `n - 1` and pixel `n`. Safe to use from any thread: the picture never changes.
public final class EdgeDetector: Sendable {
    public static let tolerances = 2...96
    private let bitmap: Bitmap
    public var size: CGSize { CGSize(width: bitmap.width, height: bitmap.height) }

    public init(_ image: CGImage) throws { bitmap = try Bitmap(image: image) }

    /// Largest difference in any colour channel.
    @inline(__always) private static func difference(_ a: UnsafePointer<UInt8>, _ b: UnsafePointer<UInt8>) -> Int {
        max(abs(Int(a[0]) - Int(b[0])), abs(Int(a[1]) - Int(b[1])), abs(Int(a[2]) - Int(b[2])))
    }

    /// Steps from a pixel until the colour changes by more than `tolerance`. The comparison colour follows slow changes, so a
    /// gradient or soft shade does not count as an edge while a hairline does. Returns the number of matching pixels.
    @inline(__always) private func walk(_ x: Int, _ y: Int, by step: Int, limit: Int, tolerance: Int) -> Int {
        var p = UnsafePointer(bitmap.row(y) + x * 4)
        // Fixed point with 8 extra bits.
        var b = Int(p[0]) << 8, g = Int(p[1]) << 8, r = Int(p[2]) << 8
        let allowed = tolerance << 8
        for count in 0..<limit {
            p += step
            let db = (Int(p[0]) << 8) - b, dg = (Int(p[1]) << 8) - g, dr = (Int(p[2]) << 8) - r
            if abs(db) > allowed || abs(dg) > allowed || abs(dr) > allowed { return count }
            b += db / 8
            g += dg / 8
            r += dr / 8
        }
        return limit
    }

    /// The even stretch around a pixel, to the nearest boundaries on all four sides. The picture's border always counts.
    public func reach(x: Int, y: Int, tolerance: Int) -> CGRect? {
        guard x >= 0, y >= 0, x < bitmap.width, y < bitmap.height else { return nil }
        let left = x - walk(x, y, by: -4, limit: x, tolerance: tolerance), right = x + 1 + walk(x, y, by: 4, limit: bitmap.width - 1 - x, tolerance: tolerance)
        let top = y - walk(x, y, by: -bitmap.bytesPerRow, limit: y, tolerance: tolerance), bottom = y + 1 + walk(x, y, by: bitmap.bytesPerRow, limit: bitmap.height - 1 - y, tolerance: tolerance)
        return CGRect(x: left, y: top, width: right - left, height: bottom - top)
    }

    /// How much is going on in an area, from 0 for even ground to 1 for text and other fine structure.
    public func detail(in rect: CGRect) -> Double {
        let r = rect.integral.intersection(CGRect(x: 1, y: 1, width: bitmap.width - 1, height: bitmap.height - 1))
        guard !r.isNull, r.width >= 2, r.height >= 2 else { return 0 }
        var hits = 0, samples = 0
        for y in stride(from: Int(r.minY), to: Int(r.maxY), by: 2) {
            let row = bitmap.row(y)
            for x in stride(from: Int(r.minX), to: Int(r.maxX), by: 2) {
                let pixel = UnsafePointer(row + x * 4)
                if Self.difference(pixel, pixel - 4) > 14 || Self.difference(pixel, pixel - bitmap.bytesPerRow) > 14 { hits += 1 }
                samples += 1
            }
        }
        return min(1, Double(hits) / Double(max(1, samples)) * 8)
    }

    /// Moves each side onto the strongest boundary within `radius` pixels. Sides without one stay where they are.
    public func snapped(_ rect: CGRect, radius: Int, tolerance: Int) -> CGRect {
        let bounds = CGRect(origin: .zero, size: size), r = rect.standardized.integral.intersection(bounds)
        guard !r.isNull, r.width >= 2, r.height >= 2 else { return rect }
        let x0 = Int(r.minX), x1 = Int(r.maxX), y0 = Int(r.minY), y1 = Int(r.maxY)
        let left = boundary(near: x0, along: y0..<y1, vertical: true, radius: min(radius, (x1 - x0) / 2), tolerance: tolerance)
        let right = boundary(near: x1, along: y0..<y1, vertical: true, radius: min(radius, (x1 - x0) / 2), tolerance: tolerance)
        let top = boundary(near: y0, along: x0..<x1, vertical: false, radius: min(radius, (y1 - y0) / 2), tolerance: tolerance)
        let bottom = boundary(near: y1, along: x0..<x1, vertical: false, radius: min(radius, (y1 - y0) / 2), tolerance: tolerance)
        guard right > left, bottom > top else { return r }
        return CGRect(x: left, y: top, width: right - left, height: bottom - top)
    }

    private func boundary(near position: Int, along span: Range<Int>, vertical: Bool, radius: Int, tolerance: Int) -> Int {
        let end = vertical ? bitmap.width : bitmap.height
        // Corners may be round, so only the middle part of a side has to match.
        let margin = span.count / 8, inner = (span.lowerBound + margin)..<(span.upperBound - margin), stride = max(1, inner.count / 192)
        var best = position, bestScore = 0.0
        for candidate in max(0, position - radius)...min(end, position + radius) {
            var score: Double
            if candidate == 0 || candidate == end {
                score = 0.9
            } else {
                var hits = 0, samples = 0, strength = 0
                var at = inner.lowerBound
                while at < inner.upperBound {
                    let pixel = vertical ? bitmap.row(at) + candidate * 4 : bitmap.row(candidate) + at * 4
                    let step = Self.difference(UnsafePointer(pixel), UnsafePointer(pixel - (vertical ? 4 : bitmap.bytesPerRow)))
                    if step > tolerance { hits += 1 }
                    strength += step
                    samples += 1
                    at += stride
                }
                guard samples > 0, hits * 2 >= samples else { continue }
                score = Double(hits) / Double(samples) + Double(strength) / Double(samples) / 255
            }
            // Of two equal edges the nearer one is meant.
            score -= Double(abs(candidate - position)) / Double(max(1, radius)) * 0.25
            if score > bestScore { (best, bestScore) = (candidate, score) }
        }
        return best
    }
}
