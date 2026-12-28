import CoreGraphics
import Foundation

/// Compact description of a frame: every row reduced to a few averaged luminance bins.
public struct FrameSignature: Sendable {
    public static let bins = 48
    public private(set) var rows: Int
    private(set) var values: [UInt8]

    public init(rows: Int = 0, values: [UInt8] = []) {
        self.rows = rows
        self.values = values
    }

    public init(_ bitmap: Bitmap) {
        let bins = Self.bins, width = bitmap.width
        rows = bitmap.height
        var output = [UInt8](repeating: 0, count: bitmap.height * bins)
        let edges = (0...bins).map { $0 * width / bins }
        output.withUnsafeMutableBufferPointer { out in
            for y in 0..<bitmap.height {
                let row = bitmap.row(y)
                for bin in 0..<bins {
                    var sum = 0
                    let low = edges[bin], high = max(low + 1, min(width, edges[bin + 1]))
                    // Every pixel counts, otherwise thin text strokes disappear between samples.
                    for x in low..<high {
                        let p = row + x * 4
                        sum += Int(p[0]) * 29 + Int(p[1]) * 150 + Int(p[2]) * 77
                    }
                    out[y * bins + bin] = UInt8(truncatingIfNeeded: (sum / (high - low)) >> 8)
                }
            }
        }
        values = output
    }

    func slice(_ range: Range<Int>) -> FrameSignature {
        FrameSignature(rows: range.count, values: Array(values[(range.lowerBound * Self.bins)..<(range.upperBound * Self.bins)]))
    }

    mutating func append(_ other: FrameSignature) {
        rows += other.rows
        values += other.values
    }

    mutating func prepend(_ other: FrameSignature) {
        rows += other.rows
        values = other.values + values
    }

    /// How much a row stands out from flat colour and from the row above it.
    func texture() -> [Float] {
        var result = [Float](repeating: 0, count: rows)
        let bins = Self.bins
        values.withUnsafeBufferPointer { v in
            for y in 0..<rows {
                var low = 255, high = 0, vertical = 0
                for b in 0..<bins {
                    let value = Int(v[y * bins + b])
                    low = min(low, value)
                    high = max(high, value)
                    if y > 0 { vertical += abs(value - Int(v[(y - 1) * bins + b])) }
                }
                result[y] = Float(high - low) + Float(vertical) / Float(bins)
            }
        }
        return result
    }

    /// Mean absolute difference of two rows, with large differences capped so moving content cannot dominate.
    @inline(__always)
    static func difference(_ a: UnsafePointer<UInt8>, _ b: UnsafePointer<UInt8>) -> Int32 {
        var total: Int32 = 0
        var offset = 0
        while offset < bins {
            let x = UnsafeRawPointer(a + offset).loadUnaligned(as: SIMD16<UInt8>.self)
            let y = UnsafeRawPointer(b + offset).loadUnaligned(as: SIMD16<UInt8>.self)
            let high = pointwiseMax(x, y), low = pointwiseMin(x, y)
            let d = pointwiseMin(high &- low, SIMD16<UInt8>(repeating: 60))
            total += Int32(SIMD16<UInt16>(truncatingIfNeeded: d).wrappedSum())
            offset += 16
        }
        return total
    }
}

struct FrameMatch: Equatable, Sendable {
    /// Rows the content moved: positive when the page scrolled down.
    var shift: Int
    var header: Int
    var footer: Int
    /// Mean difference per bin, 0...255. Lower is better.
    var error: Float
}

enum FrameMatcher {
    enum Outcome: Equatable {
        case still
        case moved(FrameMatch)
        case lost
    }

    static let minimumOverlap = 24
    static let maximumError: Float = 7

    /// Finds how far `current` moved relative to `previous`. `expected` breaks ties between repeated content.
    static func match(previous: FrameSignature, current: FrameSignature, expected: Int) -> Outcome {
        let h = min(previous.rows, current.rows), bins = FrameSignature.bins
        guard h > minimumOverlap * 2 else { return .lost }
        let texture = current.texture()
        return previous.values.withUnsafeBufferPointer { prev -> Outcome in
            current.values.withUnsafeBufferPointer { cur -> Outcome in
                guard let p = prev.baseAddress, let c = cur.baseAddress else { return .lost }
                // Rows that did not change in place.
                let limit = Int32(bins * 2)
                var still = [Bool](repeating: false, count: h)
                var moving = 0
                for y in 0..<h {
                    still[y] = FrameSignature.difference(p + y * bins, c + y * bins) <= limit
                    if !still[y] { moving += 1 }
                }
                if moving <= max(2, h / 200) { return .still }
                var header = 0, footer = 0
                while header < h, still[header] { header += 1 }
                while footer < h - header, still[h - 1 - footer] { footer += 1 }

                // Informative rows of the moving region, thinned evenly to bound the work.
                let informative = (header..<(h - footer)).filter { texture[$0] > 6 }
                guard informative.count >= 6 else { return .lost }
                let step = max(1, informative.count / 700)
                let probes = stride(from: 0, to: informative.count, by: step).map { informative[$0] }

                let region = h - header - footer
                let reach = region - minimumOverlap
                guard reach > 0 else { return .lost }
                var best = (cost: Float.infinity, shift: 0, error: Float.infinity)
                var costs = [Float](repeating: .infinity, count: 2 * reach + 1)
                for shift in -reach...reach where shift != 0 {
                    // Content row y of the current frame was at y + shift before.
                    let low = max(header, header - shift), high = min(h - footer, h - footer - shift)
                    var sum: Int64 = 0, count = 0
                    // Abandon a shift as soon as it cannot win.
                    let budget = best.cost.isFinite ? Int64((best.cost + 4) * Float(bins * probes.count)) : Int64.max
                    for y in probes where y >= low && y < high {
                        sum += Int64(FrameSignature.difference(p + (y + shift) * bins, c + y * bins))
                        count += 1
                        if sum > budget { break }
                    }
                    let needed = max(4, min(12, probes.count / 8))
                    guard count >= needed else { continue }
                    if sum > budget { continue }
                    let error = Float(sum) / Float(count * bins)
                    // Small overlaps match by accident more easily, so they have to be cleaner.
                    let cost = error + 1.5 * Float(needed) / Float(count)
                    costs[shift + reach] = cost
                    if cost < best.cost { best = (cost, shift, error) }
                }
                guard best.error <= maximumError else { return .lost }
                // Repeated content gives several equally good shifts: take the one closest to the current speed.
                var chosen = best
                for index in costs.indices where costs[index] <= best.cost + 0.35 {
                    let shift = index - reach
                    if abs(shift - expected) < abs(chosen.shift - expected) { chosen = (costs[index], shift, costs[index]) }
                }
                return .moved(FrameMatch(shift: chosen.shift, header: header, footer: footer, error: chosen.error))
            }
        }
    }

    /// Looks for a frame inside the already stitched content, used after the match with the previous frame is lost.
    static func locate(_ frame: FrameSignature, in canvas: FrameSignature, header: Int, footer: Int, near: Int, window: Int) -> Int? {
        let bins = FrameSignature.bins, h = frame.rows
        let texture = frame.texture()
        let informative = (header..<max(header, h - footer)).filter { texture[$0] > 6 }
        guard informative.count >= 12 else { return nil }
        let probes = stride(from: 0, to: informative.count, by: max(1, informative.count / 300)).map { informative[$0] }
        let low = max(-h + minimumOverlap, near - window), high = min(canvas.rows - minimumOverlap, near + window)
        guard low < high else { return nil }
        var best: (error: Float, offset: Int)?, second = Float.infinity
        canvas.values.withUnsafeBufferPointer { canvasValues in
            frame.values.withUnsafeBufferPointer { frameValues in
                guard let a = canvasValues.baseAddress, let b = frameValues.baseAddress else { return }
                for offset in low...high {
                    var sum: Int64 = 0, count = 0
                    for y in probes where y + offset >= 0 && y + offset < canvas.rows {
                        sum += Int64(FrameSignature.difference(a + (y + offset) * bins, b + y * bins))
                        count += 1
                    }
                    guard count >= max(12, probes.count / 4) else { continue }
                    let error = Float(sum) / Float(count * bins)
                    if error < (best?.error ?? .infinity) {
                        if let best, abs(best.offset - offset) > 2 { second = best.error }
                        best = (error, offset)
                    } else if abs((best?.offset ?? offset) - offset) > 2 {
                        second = min(second, error)
                    }
                }
            }
        }
        guard let best, best.error <= 4, second > best.error + 0.5 else { return nil }
        return best.offset
    }
}
