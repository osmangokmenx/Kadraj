import CoreGraphics
import Foundation

/// Raw rows on disk. Only the strip being written is in memory, however long the capture gets.
final class StripStore {
    struct Strip { var offset: Int; var rows: Int }

    let width: Int
    let rowBytes: Int
    let colorSpace: CGColorSpace
    private let url: URL
    private let handle: FileHandle
    private var strips: [Strip] = []
    private var end = 0

    init(width: Int, colorSpace: CGColorSpace, directory: URL) throws {
        self.width = width
        self.colorSpace = colorSpace
        rowBytes = width * 4
        url = directory.appending(path: "strips-\(UUID().uuidString).raw")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        guard FileManager.default.createFile(atPath: url.path, contents: nil) else { throw KadrajError.fileNotReadable }
        handle = try FileHandle(forUpdating: url)
    }

    deinit {
        try? handle.close()
        try? FileManager.default.removeItem(at: url)
    }

    var totalRows: Int { strips.reduce(0) { $0 + $1.rows } }

    private func write(_ bitmap: Bitmap, rows: Range<Int>) throws -> Strip {
        var data = Data(capacity: rows.count * rowBytes)
        for y in rows { data.append(bitmap.row(y), count: rowBytes) }
        do {
            try handle.seek(toOffset: UInt64(end))
            try handle.write(contentsOf: data)
        } catch {
            throw DiskSpace.isOutOfSpace(error) ? KadrajError.diskFull : error
        }
        let strip = Strip(offset: end, rows: rows.count)
        end += data.count
        return strip
    }

    func append(_ bitmap: Bitmap, rows: Range<Int>) throws { if !rows.isEmpty { strips.append(try write(bitmap, rows: rows)) } }
    func prepend(_ bitmap: Bitmap, rows: Range<Int>) throws { if !rows.isEmpty { strips.insert(try write(bitmap, rows: rows), at: 0) } }

    /// Joins extra rows above and below with the stored strips into one memory-mapped image.
    func assemble(header: (Bitmap, Range<Int>)?, footer: (Bitmap, Range<Int>)?) throws -> CGImage {
        let output = url.deletingPathExtension().appendingPathExtension("out")
        guard FileManager.default.createFile(atPath: output.path, contents: nil) else { throw KadrajError.fileNotReadable }
        // The mapping keeps the data alive after the file is unlinked.
        defer { try? FileManager.default.removeItem(at: output) }
        let writer = try FileHandle(forWritingTo: output)
        var rows = 0
        do {
            func add(_ part: (Bitmap, Range<Int>)?) throws {
                guard let (bitmap, range) = part else { return }
                for y in range { try writer.write(contentsOf: Data(bytes: bitmap.row(y), count: rowBytes)) }
                rows += range.count
            }
            try add(header)
            for strip in strips {
                var remaining = strip.rows * rowBytes
                try handle.seek(toOffset: UInt64(strip.offset))
                while remaining > 0 {
                    guard let chunk = try handle.read(upToCount: min(remaining, 8 << 20)), !chunk.isEmpty else { throw KadrajError.fileNotReadable }
                    try writer.write(contentsOf: chunk)
                    remaining -= chunk.count
                }
                rows += strip.rows
            }
            try add(footer)
            try writer.close()
        } catch {
            try? writer.close()
            throw DiskSpace.isOutOfSpace(error) ? KadrajError.diskFull : error
        }
        let data = try Data(contentsOf: output, options: .alwaysMapped)
        guard rows > 0, let provider = CGDataProvider(data: data as CFData), let image = CGImage(
            width: width, height: rows, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: rowBytes, space: colorSpace,
            bitmapInfo: CGBitmapInfo(rawValue: Bitmap.bitmapInfo), provider: provider, decode: nil, shouldInterpolate: true, intent: .defaultIntent
        ) else { throw KadrajError.imageCreationFailed }
        return image
    }
}
