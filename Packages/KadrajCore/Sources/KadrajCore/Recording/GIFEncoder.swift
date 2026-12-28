import AVFoundation
import CoreGraphics
import CoreVideo
import Foundation

/// 255 colours chosen for a whole animation, plus one transparent entry.
struct GIFPalette: Sendable {
    private(set) var colors: [SIMD3<Int32>]
    /// Nearest palette entry for every 15-bit colour.
    private var lookup: [UInt8]
    static let transparent: UInt8 = 255

    /// Colour statistics on a 15-bit grid.
    struct Histogram {
        var counts = [Int](repeating: 0, count: 32_768)
        var sums = [SIMD3<Int>](repeating: .zero, count: 32_768)

        mutating func add(_ bitmap: Bitmap, step: Int = 1) {
            for y in stride(from: 0, to: bitmap.height, by: step) {
                let row = bitmap.row(y)
                for x in stride(from: 0, to: bitmap.width, by: step) {
                    let p = row + x * 4
                    let index = Int(p[2] >> 3) << 10 | Int(p[1] >> 3) << 5 | Int(p[0] >> 3)
                    counts[index] += 1
                    sums[index] &+= SIMD3(Int(p[2]), Int(p[1]), Int(p[0]))
                }
            }
        }
    }

    private struct Entry { var color: SIMD3<Float>; var weight: Float }
    /// Green differences are the most visible, blue ones the least.
    private static let importance = SIMD3<Float>(0.55, 0.77, 0.34)

    init(_ histogram: Histogram) {
        let entries = histogram.counts.indices.compactMap { index -> Entry? in
            let count = histogram.counts[index]
            guard count > 0 else { return nil }
            let mean = SIMD3<Float>(histogram.sums[index]) / Float(count)
            // The root keeps small but important colours, such as a red button on a white page.
            return Entry(color: mean, weight: Float(count).squareRoot())
        }
        var boxes = [entries]
        func spread(_ box: [Entry]) -> (axis: Int, score: Float) {
            var low = SIMD3<Float>(repeating: 999), high = SIMD3<Float>(repeating: -1), weight: Float = 0
            for e in box {
                low = pointwiseMin(low, e.color)
                high = pointwiseMax(high, e.color)
                weight += e.weight
            }
            let range = (high - low) * Self.importance
            let axis = range.x >= range.y && range.x >= range.z ? 0 : range.y >= range.z ? 1 : 2
            return (axis, range[axis] * weight.squareRoot())
        }
        var scores = boxes.map(spread)
        while boxes.count < 255, let widest = scores.indices.filter({ boxes[$0].count > 1 }).max(by: { scores[$0].score < scores[$1].score }), scores[widest].score > 0 {
            let axis = scores[widest].axis
            let sorted = boxes[widest].sorted { $0.color[axis] < $1.color[axis] }
            let half = sorted.reduce(0) { $0 + $1.weight } / 2
            var running: Float = 0, cut = 1
            for (i, e) in sorted.enumerated() {
                running += e.weight
                if running >= half { cut = (i + 1).clamped(to: 1...(sorted.count - 1)); break }
            }
            boxes[widest] = Array(sorted[..<cut])
            boxes.append(Array(sorted[cut...]))
            scores[widest] = spread(boxes[widest])
            scores.append(spread(boxes[boxes.count - 1]))
        }
        var centers = boxes.filter { !$0.isEmpty }.map { box -> SIMD3<Float> in
            let total = box.reduce(0) { $0 + $1.weight }
            return box.reduce(SIMD3<Float>.zero) { $0 + $1.color * $1.weight } / max(total, 1)
        }
        // A few k-means rounds move the colours to where they are really needed.
        for _ in 0..<4 where !centers.isEmpty {
            var sums = [SIMD3<Float>](repeating: .zero, count: centers.count), weights = [Float](repeating: 0, count: centers.count)
            for e in entries {
                let nearest = Self.nearest(e.color, centers)
                sums[nearest] += e.color * e.weight
                weights[nearest] += e.weight
            }
            for i in centers.indices where weights[i] > 0 { centers[i] = sums[i] / weights[i] }
        }
        if centers.isEmpty { centers = [.zero] }
        colors = centers.map { SIMD3<Int32>(Int32($0.x.rounded()), Int32($0.y.rounded()), Int32($0.z.rounded())) }
        lookup = (0..<32_768).map { index in
            let color = SIMD3<Float>(Float((index >> 10) & 31), Float((index >> 5) & 31), Float(index & 31)) * (255.0 / 31)
            return UInt8(Self.nearest(color, centers))
        }
    }

    private static func nearest(_ color: SIMD3<Float>, _ centers: [SIMD3<Float>]) -> Int {
        var best = Float.infinity, index = 0
        for (i, c) in centers.enumerated() {
            let d = (c - color) * importance, distance = (d * d).sum()
            if distance < best { best = distance; index = i }
        }
        return index
    }

    @inline(__always)
    func index(_ r: Int32, _ g: Int32, _ b: Int32) -> UInt8 {
        lookup[Int(r.clamped(to: 0...255) >> 3) << 10 | Int(g.clamped(to: 0...255) >> 3) << 5 | Int(b.clamped(to: 0...255) >> 3)]
    }
}

/// Streaming GIF writer: shared palette, only the changed rectangle per frame, unchanged pixels transparent.
final class GIFWriter {
    private let handle: FileHandle
    private let palette: GIFPalette
    private let width: Int
    private let height: Int
    /// What a viewer currently shows, as source colours.
    private var shown: [UInt32]
    private var hasFrame = false
    private var pending: (rect: (x: Int, y: Int, w: Int, h: Int), data: [UInt8], start: Double)?
    private var written = 0
    private(set) var frameCount = 0

    /// Ordered 8×8 threshold matrix. A fixed pattern does not shimmer and leaves still areas unchanged.
    private static let bayer: [Int32] = {
        func value(_ x: Int, _ y: Int) -> Int32 {
            let a = x ^ y, b = y
            var v = 0
            for bit in 0..<3 {
                v |= ((a >> (2 - bit)) & 1) << (bit * 2 + 1) | ((b >> (2 - bit)) & 1) << (bit * 2)
            }
            return Int32(v)
        }
        return (0..<64).map { value($0 % 8, $0 / 8) }
    }()

    init(url: URL, width: Int, height: Int, palette: GIFPalette) throws {
        guard width <= 65_535, height <= 65_535 else { throw KadrajError.imageTooLarge(maxDimension: 65_535) }
        guard FileManager.default.createFile(atPath: url.path, contents: nil) else { throw KadrajError.fileNotReadable }
        handle = try FileHandle(forWritingTo: url)
        self.width = width
        self.height = height
        self.palette = palette
        shown = [UInt32](repeating: 0, count: width * height)
        var header = Data("GIF89a".utf8)
        func word(_ v: Int) { header.append(UInt8(v & 255)); header.append(UInt8(v >> 8 & 255)) }
        word(width)
        word(height)
        header += [0xF7, 0, 0]
        for i in 0..<256 {
            let c = i < palette.colors.count ? palette.colors[i] : .zero
            header += [UInt8(c.x.clamped(to: 0...255)), UInt8(c.y.clamped(to: 0...255)), UInt8(c.z.clamped(to: 0...255))]
        }
        header += [0x21, 0xFF, 0x0B] + Array("NETSCAPE2.0".utf8) + [3, 1, 0, 0, 0]
        try write(header)
    }

    private func write(_ data: Data) throws {
        do { try handle.write(contentsOf: data) } catch { throw DiskSpace.isOutOfSpace(error) ? KadrajError.diskFull : error }
    }

    func add(_ bitmap: Bitmap, at time: Double) throws {
        var indices = [UInt8](repeating: GIFPalette.transparent, count: width * height)
        var minX = width, minY = height, maxX = -1, maxY = -1
        let first = !hasFrame
        indices.withUnsafeMutableBufferPointer { out in
            shown.withUnsafeMutableBufferPointer { shown in
                Self.bayer.withUnsafeBufferPointer { bayer in
                    for y in 0..<height {
                        let row = bitmap.row(y)
                        for x in 0..<width {
                            let p = row + x * 4, position = y * width + x
                            let b = Int32(p[0]), g = Int32(p[1]), r = Int32(p[2])
                            if !first {
                                let old = shown[position]
                                let db = abs(Int32(old & 255) - b), dg = abs(Int32(old >> 8 & 255) - g), dr = abs(Int32(old >> 16 & 255) - r)
                                // Differences this small are compression noise from the source movie.
                                if db + dg + dr <= 9 { continue }
                            }
                            shown[position] = UInt32(b) | UInt32(g) << 8 | UInt32(r) << 16
                            let plain = palette.index(r, g, b), c = palette.colors[Int(plain)]
                            let error = abs(c.x - r) + abs(c.y - g) + abs(c.z - b)
                            if error > 3 {
                                // Dither only where the palette misses, so flat areas and text stay clean.
                                let amount = (bayer[(y & 7) * 8 + (x & 7)] - 32) * min(error + 8, 30) / 44
                                out[position] = palette.index(r + amount, g + amount, b + amount)
                            } else {
                                out[position] = plain
                            }
                            minX = min(minX, x); maxX = max(maxX, x)
                            minY = min(minY, y); maxY = max(maxY, y)
                        }
                    }
                }
            }
        }
        guard maxX >= 0 else { return }
        hasFrame = true
        try flush(until: time)
        let w = maxX - minX + 1, h = maxY - minY + 1
        var data = [UInt8]()
        data.reserveCapacity(w * h)
        for y in minY...maxY { data += indices[(y * width + minX)..<(y * width + maxX + 1)] }
        pending = ((minX, minY, w, h), data, time)
    }

    private func flush(until time: Double) throws {
        guard let frame = pending else { return }
        pending = nil
        // Delays are whole hundredths. Rounding the end time instead of each delay keeps the total exact.
        let delay = max(2, Int((time * 100).rounded()) - written)
        written += delay
        var block = Data([0x21, 0xF9, 4, 0b0000_0101, UInt8(min(delay, 65_535) & 255), UInt8(min(delay, 65_535) >> 8), GIFPalette.transparent, 0, 0x2C])
        for value in [frame.rect.x, frame.rect.y, frame.rect.w, frame.rect.h] { block += [UInt8(value & 255), UInt8(value >> 8)] }
        block += [0, 8]
        let compressed = LZW.compress(frame.data)
        var offset = 0
        while offset < compressed.count {
            let count = min(255, compressed.count - offset)
            block.append(UInt8(count))
            block.append(contentsOf: compressed[offset..<(offset + count)])
            offset += count
        }
        block.append(0)
        try write(block)
        frameCount += 1
    }

    func finish(at end: Double) throws {
        try flush(until: end)
        try write(Data([0x3B]))
        try handle.close()
    }
}

enum LZW {
    /// GIF-flavoured LZW for 8-bit indices.
    static func compress(_ input: [UInt8]) -> [UInt8] {
        let clear = 256, stop = 257
        var output = [UInt8]()
        output.reserveCapacity(input.count / 4 + 16)
        var bits: UInt32 = 0, bitCount: UInt32 = 0, size: UInt32 = 9
        func emit(_ code: Int) {
            bits |= UInt32(code) << bitCount
            bitCount += size
            while bitCount >= 8 {
                output.append(UInt8(truncatingIfNeeded: bits))
                bits >>= 8
                bitCount -= 8
            }
        }
        // Open-addressing table: key = prefix << 8 | byte.
        let mask = 16_383
        var keys = [Int32](repeating: -1, count: mask + 1), codes = [Int16](repeating: 0, count: mask + 1)
        var next = 258
        emit(clear)
        guard var prefix = input.first.map(Int.init) else {
            emit(stop)
            if bitCount > 0 { output.append(UInt8(truncatingIfNeeded: bits)) }
            return output
        }
        input.withUnsafeBufferPointer { input in
            keys.withUnsafeMutableBufferPointer { keys in
                codes.withUnsafeMutableBufferPointer { codes in
                    for i in 1..<max(1, input.count) {
                        let byte = Int(input[i]), key = Int32(prefix << 8 | byte)
                        var slot = (prefix &* 0x9E5 ^ byte &* 0x6D) & mask
                        while keys[slot] != -1, keys[slot] != key { slot = (slot + 1) & mask }
                        if keys[slot] == key {
                            prefix = Int(codes[slot])
                            continue
                        }
                        emit(prefix)
                        if next < 4096 {
                            keys[slot] = key
                            codes[slot] = Int16(next)
                            if next == 1 << size, size < 12 { size += 1 }
                            next += 1
                        } else {
                            emit(clear)
                            for j in keys.indices { keys[j] = -1 }
                            next = 258
                            size = 9
                        }
                        prefix = byte
                    }
                }
            }
        }
        emit(prefix)
        if next == 1 << size, size < 12 { size += 1 }
        emit(stop)
        if bitCount > 0 { output.append(UInt8(truncatingIfNeeded: bits)) }
        return output
    }
}

public enum GIFConverter {
    /// Converts a movie in two passes: colours first, then frames. Cancelling the task removes the partial file.
    public static func convert(
        _ movie: URL, to target: URL, framesPerSecond: Double, maxWidth: Int, progress: @escaping @Sendable (Double) -> Void
    ) async throws {
        let asset = AVURLAsset(url: movie)
        guard let track = try await asset.loadTracks(withMediaType: .video).first else { throw KadrajError.fileNotReadable }
        let duration = try await asset.load(.duration).seconds, natural = try await track.load(.naturalSize)
        let factor = min(1, CGFloat(maxWidth) / natural.width)
        try await convert(
            Input(asset: asset, tracks: [track], composition: nil, start: 0, duration: duration, width: max(2, Int((natural.width * factor).rounded())), height: max(2, Int((natural.height * factor).rounded()))),
            to: target, framesPerSecond: framesPerSecond, progress: progress
        )
    }

    /// Converts an edit without an intermediate movie. The composition already has the size of the GIF.
    static func convert(_ edit: EditComposition, range: ClosedRange<Double>, to target: URL, framesPerSecond: Double, progress: @escaping @Sendable (Double) -> Void) async throws {
        let size = edit.renderer.geometry.outputPixels
        try await convert(
            Input(asset: edit.composition, tracks: edit.composition.tracks(withMediaType: .video), composition: edit.videoComposition, start: range.lowerBound, duration: range.upperBound - range.lowerBound, width: Int(size.width), height: Int(size.height)),
            to: target, framesPerSecond: framesPerSecond, progress: progress
        )
    }

    private struct Stall: Error {}

    private struct Input: @unchecked Sendable {
        let asset: AVAsset
        let tracks: [AVAssetTrack]
        let composition: AVVideoComposition?
        let start: Double
        let duration: Double
        let width: Int
        let height: Int
    }

    private static func convert(_ input: Input, to target: URL, framesPerSecond: Double, progress: @escaping @Sendable (Double) -> Void) async throws {
        let duration = input.duration, width = input.width, height = input.height
        try await Task.detached(priority: .userInitiated) {
            var attempt = 1
            while true {
                do { return try write() } catch is Stall where attempt < 3 { attempt += 1 } catch {
                    try? FileManager.default.removeItem(at: target)
                    throw error is CancellationError ? KadrajError.cancelled : error is Stall ? KadrajError.fileNotReadable : error
                }
            }
            @Sendable func write() throws {
                var histogram = GIFPalette.Histogram()
                let sampleStep = max(1 / framesPerSecond, duration / 60)
                try read(input, interval: sampleStep) { bitmap, time in
                    histogram.add(bitmap, step: max(1, width / 640))
                    progress(min(1, time / max(duration, 0.01)) * 0.3)
                }
                let writer = try GIFWriter(url: target, width: width, height: height, palette: GIFPalette(histogram))
                try read(input, interval: 1 / framesPerSecond) { bitmap, time in
                    try writer.add(bitmap, at: time)
                    progress(0.3 + min(1, time / max(duration, 0.01)) * 0.7)
                }
                try writer.finish(at: duration)
                progress(1)
            }
        }.cancellable()
    }

    /// The system's reader can wait forever for a frame when other programs keep the video hardware busy. Stopping it from
    /// outside is the only way to get control back.
    private final class StallGuard: @unchecked Sendable {
        private let lock = NSLock()
        private var waitingSince: TimeInterval?
        private var stalled = false
        private let timer = DispatchSource.makeTimerSource(queue: .global(qos: .utility))

        init(_ reader: AVAssetReader, limit: TimeInterval) {
            nonisolated(unsafe) let reader = reader
            timer.schedule(deadline: .now() + 0.5, repeating: 0.5)
            timer.setEventHandler { [weak self] in
                guard let self, expired(limit) else { return }
                reader.cancelReading()
            }
            timer.resume()
        }

        deinit { timer.cancel() }

        private func expired(_ limit: TimeInterval) -> Bool {
            lock.withLock {
                guard !stalled, let waitingSince, ProcessInfo.processInfo.systemUptime - waitingSince > limit else { return false }
                stalled = true
                return true
            }
        }

        var hasStalled: Bool { lock.withLock { stalled } }

        func next(_ output: AVAssetReaderOutput) -> CMSampleBuffer? {
            lock.withLock { waitingSince = ProcessInfo.processInfo.systemUptime }
            defer { lock.withLock { waitingSince = nil } }
            return output.copyNextSampleBuffer()
        }
    }

    /// Calls `body` on a fixed grid with the frame visible at each moment.
    private static func read(_ input: Input, interval: Double, body: (Bitmap, Double) throws -> Void) throws {
        let duration = input.duration, settings = [kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA]
        let reader = try AVAssetReader(asset: input.asset), output: AVAssetReaderOutput
        if let composition = input.composition {
            let composed = AVAssetReaderVideoCompositionOutput(videoTracks: input.tracks, videoSettings: settings)
            composed.videoComposition = composition
            output = composed
            reader.timeRange = CMTimeRange(start: EditComposition.time(input.start), end: EditComposition.time(input.start + duration))
        } else {
            guard let track = input.tracks.first else { throw KadrajError.fileNotReadable }
            output = AVAssetReaderTrackOutput(track: track, outputSettings: settings)
        }
        output.alwaysCopiesSampleData = false
        reader.add(output)
        guard reader.startReading() else { throw reader.error ?? KadrajError.fileNotReadable }
        let watch = StallGuard(reader, limit: 10)
        defer { if reader.status == .reading { reader.cancelReading() } }
        var step = 0, current: CMSampleBuffer?, currentBitmap: Bitmap?
        var next = watch.next(output)
        while Double(step) * interval < duration - 0.001 {
            try Task.checkCancellation()
            let time = Double(step) * interval
            while let candidate = next, CMSampleBufferGetPresentationTimeStamp(candidate).seconds - input.start <= time + 0.001 {
                if CMSampleBufferGetImageBuffer(candidate) != nil {
                    current = candidate
                    currentBitmap = nil
                }
                next = watch.next(output)
            }
            if watch.hasStalled { throw Stall() }
            if currentBitmap == nil, let buffer = (current ?? next).flatMap(CMSampleBufferGetImageBuffer) { currentBitmap = try scaled(buffer, width: input.width, height: input.height) }
            if let currentBitmap { try autoreleasepool { try body(currentBitmap, time) } }
            step += 1
        }
        if reader.status == .failed { throw reader.error ?? KadrajError.fileNotReadable }
    }

    static func scaled(_ buffer: CVPixelBuffer, width: Int, height: Int) throws -> Bitmap {
        CVPixelBufferLockBaseAddress(buffer, .readOnly)
        defer { CVPixelBufferUnlockBaseAddress(buffer, .readOnly) }
        guard let base = CVPixelBufferGetBaseAddress(buffer), let context = CGContext(
            data: base, width: CVPixelBufferGetWidth(buffer), height: CVPixelBufferGetHeight(buffer), bitsPerComponent: 8, bytesPerRow: CVPixelBufferGetBytesPerRow(buffer),
            space: Bitmap.sRGB, bitmapInfo: CGImageAlphaInfo.noneSkipFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue
        ), let image = context.makeImage() else { throw KadrajError.imageCreationFailed }
        let bitmap = try Bitmap(width: width, height: height, colorSpace: Bitmap.sRGB)
        bitmap.context.interpolationQuality = .high
        bitmap.context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
        return bitmap
    }
}

extension Task where Failure == any Error {
    /// Waits for a detached task and forwards cancellation to it.
    func cancellable() async throws -> Success {
        try await withTaskCancellationHandler { try await value } onCancel: { cancel() }
    }
}
