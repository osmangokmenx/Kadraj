import CoreGraphics
import Foundation

/// Lossy privacy effects. The output depends only on coarse, quantised cell averages, so two different originals with
/// the same averages give identical results and no filter can recover what was underneath.
public enum PixelEffects {
    public static func cellSize(for region: CGSize, intensity: CGFloat, scale: CGFloat) -> Int {
        let minimum = max(6, 5 * scale)
        let maximum = max(minimum + 1, min(64 * scale, min(region.width, region.height) / 2))
        return max(4, Int((minimum + (maximum - minimum) * intensity.clamped(to: 0...1) * 0.6).rounded()))
    }

    struct Grid {
        var columns: Int
        var rows: Int
        /// BGRA per cell.
        var values: [UInt8]
    }

    static func grid(_ bitmap: Bitmap, cell: Int) -> Grid {
        let columns = max(1, (bitmap.width + cell - 1) / cell), rows = max(1, (bitmap.height + cell - 1) / cell)
        var values = [UInt8](repeating: 0, count: columns * rows * 4)
        for cy in 0..<rows {
            let y0 = cy * cell, y1 = min(bitmap.height, y0 + cell)
            for cx in 0..<columns {
                let x0 = cx * cell, x1 = min(bitmap.width, x0 + cell)
                var b = 0, g = 0, r = 0, a = 0
                for y in y0..<y1 {
                    var p = bitmap.row(y) + x0 * 4
                    for _ in x0..<x1 {
                        b += Int(p[0]); g += Int(p[1]); r += Int(p[2]); a += Int(p[3])
                        p += 4
                    }
                }
                let count = max(1, (y1 - y0) * (x1 - x0)), out = (cy * columns + cx) * 4
                // Five bits per channel: discards the fine differences that averaging would still leak.
                func quantise(_ sum: Int) -> UInt8 { UInt8(min(255, ((sum / count) >> 3) * 255 / 31)) }
                let alpha = quantise(a)
                values[out] = min(quantise(b), alpha)
                values[out + 1] = min(quantise(g), alpha)
                values[out + 2] = min(quantise(r), alpha)
                values[out + 3] = alpha
            }
        }
        return Grid(columns: columns, rows: rows, values: values)
    }

    public static func pixelate(_ image: CGImage, cell: Int) throws -> CGImage {
        let source = try Bitmap(image: image)
        let grid = grid(source, cell: max(2, cell))
        let output = try Bitmap(width: source.width, height: source.height, colorSpace: source.colorSpace)
        let cell = max(2, cell)
        grid.values.withUnsafeBufferPointer { values in
            for y in 0..<output.height {
                let row = output.row(y)
                let line = (y / cell) * grid.columns
                for x in 0..<output.width {
                    let from = (line + x / cell) * 4, to = x * 4
                    row[to] = values[from]
                    row[to + 1] = values[from + 1]
                    row[to + 2] = values[from + 2]
                    row[to + 3] = values[from + 3]
                }
            }
        }
        return try output.makeImage()
    }

    /// A soft blur drawn from the coarse grid with smooth interpolation, never from the original pixels.
    public static func blur(_ image: CGImage, cell: Int) throws -> CGImage {
        let source = try Bitmap(image: image)
        let cell = max(2, cell)
        let grid = grid(source, cell: cell)
        let output = try Bitmap(width: source.width, height: source.height, colorSpace: source.colorSpace)
        func smooth(_ t: Float) -> Float { t * t * (3 - 2 * t) }
        var xIndex = [(Int, Int, Float)](), yIndex = [(Int, Int, Float)]()
        func axis(_ length: Int, _ cells: Int) -> [(Int, Int, Float)] {
            (0..<length).map { position in
                let centre = (Float(position) + 0.5) / Float(cell) - 0.5
                let low = Int(centre.rounded(.down))
                return (low.clamped(to: 0...(cells - 1)), (low + 1).clamped(to: 0...(cells - 1)), smooth(centre - Float(low)))
            }
        }
        xIndex = axis(output.width, grid.columns)
        yIndex = axis(output.height, grid.rows)
        grid.values.withUnsafeBufferPointer { values in
            for y in 0..<output.height {
                let row = output.row(y), (y0, y1, fy) = yIndex[y]
                for x in 0..<output.width {
                    let (x0, x1, fx) = xIndex[x]
                    let a = (y0 * grid.columns + x0) * 4, b = (y0 * grid.columns + x1) * 4
                    let c = (y1 * grid.columns + x0) * 4, d = (y1 * grid.columns + x1) * 4
                    for k in 0..<4 {
                        let top = Float(values[a + k]) * (1 - fx) + Float(values[b + k]) * fx
                        let bottom = Float(values[c + k]) * (1 - fx) + Float(values[d + k]) * fx
                        row[x * 4 + k] = UInt8(top * (1 - fy) + bottom * fy + 0.5)
                    }
                }
            }
        }
        return try output.makeImage()
    }
}
