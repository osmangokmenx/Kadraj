#if DEBUG
import AppKit
import AVFoundation
import KadrajCore

/// Makes a finished recording with separate layers out of drawings, computed movement and generated sound. The demo mode
/// and the tests use it, so neither needs the screen, the camera or a microphone.
nonisolated enum SyntheticRecording {
    struct Result: Sendable {
        let movie: URL
        let layers: URL
        let scale: CGFloat
    }

    /// Where the invented pointer goes: time, position in points, whether it clicks on arrival. An entry is where the pointer has
    /// arrived by its time.
    private static let path: [(time: Double, point: CGPoint, click: Bool)] = [
        (0, CGPoint(x: 500, y: 420), false), (1.6, CGPoint(x: 210, y: 180), true), (3.4, CGPoint(x: 640, y: 250), true), (5.2, CGPoint(x: 720, y: 430), false),
        (6.8, CGPoint(x: 330, y: 340), true), (8.6, CGPoint(x: 150, y: 460), true), (12, CGPoint(x: 480, y: 300), false)
    ]

    static func pointer(_ time: Double) -> CGPoint {
        guard let next = path.firstIndex(where: { $0.time > time }), next > 0 else { return path[path.count - 1].point }
        let from = path[next - 1], to = path[next], p = ((time - from.time) / min(0.9, to.time - from.time)).clamped(to: 0...1), eased = p * p * (3 - 2 * p)
        return CGPoint(x: from.point.x + (to.point.x - from.point.x) * eased, y: from.point.y + (to.point.y - from.point.y) * eased - sin(.pi * eased) * 24)
    }

    static func make(in folder: URL, size: CGSize = CGSize(width: 960, height: 600), scale: CGFloat = 2, seconds: Double = 10, framesPerSecond: Double = 60) async throws -> Result {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let room: CGFloat = 900, page = SendableImage(try await SyntheticDesktop.article(width: size.width, height: size.height + room, scale: scale))
        let arrow = SendableImage(try await MainActor.run { try arrowImage() })
        return try await Task.detached(priority: .userInitiated) {
            let working = folder.appending(path: "synthetic-\(UUID().uuidString).mov"), layers = working.deletingPathExtension().appendingPathExtension(RecordingPackage.fileExtension)
            var style = RecordingStyle()
            style.pointer = .dot
            style.pointerSize = 1.25
            let geometry = RecordingGeometry(sourceSize: size, displayScale: scale, resolution: .native, codec: .hevc, framing: nil)
            let engine = try RecordingEngine(
                configuration: RecordingConfiguration(geometry: geometry, style: style, framesPerSecond: framesPerSecond, audioSources: [.system, .microphone]), workingFile: working,
                sinks: [try RecordingPackageWriter(url: layers, framesPerSecond: framesPerSecond)]
            )
            engine.addCursor(0, image: arrow.cgImage, info: CursorInfo(width: 20, height: 24, hotX: 3, hotY: 3))
            let pixels = CGSize(width: size.width * scale, height: size.height * scale), base = 100.0
            var last = -1, sound = 0
            // The pointer sets off at the previous entry's time and takes at most 0.9 s.
            var clicks = path.indices.dropFirst().filter { path[$0].click }.map { (time: path[$0 - 1].time + 0.95, point: path[$0].point) }
            for index in 0..<Int(seconds * framesPerSecond) {
                let time = Double(index) / framesPerSecond
                // Reads for a while, then scrolls on.
                let stage = (time / 3.5).rounded(.down), p = ((time - stage * 3.5 - 2.3) / 1.2).clamped(to: 0...1), offset = Int((min(room, (stage + p * p * (3 - 2 * p)) * 260) * scale).rounded())
                if offset != last {
                    try engine.addScreen(frame(page.cgImage, offset, pixels), at: base + time)
                    last = offset
                }
                engine.addPointer(pointer(time), cursor: 0, at: base + time)
                if let click = clicks.first, time >= click.time {
                    engine.addClick(.left, down: true, point: click.point, at: base + time)
                    engine.addClick(.left, down: false, point: click.point, at: base + time + 0.12)
                    clicks.removeFirst()
                }
                while Double(sound) / 48_000 < time {
                    engine.addAudio(try voice(sound, 960), from: .microphone, at: base + Double(sound) / 48_000)
                    engine.addAudio(try chime(sound, 960), from: .system, at: base + Double(sound) / 48_000)
                    sound += 960
                }
                engine.tick(now: base + time)
            }
            try await engine.finish(at: base + seconds)
            let movie = working.deletingPathExtension().appendingPathExtension("mp4")
            try await MovieFinalizer.remux(working, to: movie)
            try? FileManager.default.removeItem(at: working)
            return Result(movie: movie, layers: layers, scale: scale)
        }.value
    }

    private static func frame(_ page: CGImage, _ offset: Int, _ pixels: CGSize) throws -> PixelBuffer {
        var buffer: CVPixelBuffer?
        CVPixelBufferCreate(nil, Int(pixels.width), Int(pixels.height), kCVPixelFormatType_32BGRA, [kCVPixelBufferMetalCompatibilityKey: true, kCVPixelBufferIOSurfacePropertiesKey: [:] as CFDictionary] as CFDictionary, &buffer)
        guard let buffer, let crop = page.cropping(to: CGRect(x: 0, y: CGFloat(offset), width: pixels.width, height: pixels.height)) else { throw KadrajError.imageCreationFailed }
        CVPixelBufferLockBaseAddress(buffer, [])
        defer { CVPixelBufferUnlockBaseAddress(buffer, []) }
        CGContext(data: CVPixelBufferGetBaseAddress(buffer), width: Int(pixels.width), height: Int(pixels.height), bitsPerComponent: 8, bytesPerRow: CVPixelBufferGetBytesPerRow(buffer), space: Bitmap.sRGB, bitmapInfo: Bitmap.bitmapInfo)?
            .draw(crop, in: CGRect(origin: .zero, size: pixels))
        return PixelBuffer(buffer)
    }

    @MainActor private static func arrowImage() throws -> CGImage {
        guard let image = LayerPicture.make(CGSize(width: 20, height: 24), 2, {
            let path = NSBezierPath()
            path.move(to: CGPoint(x: 3, y: 3))
            for point in [CGPoint(x: 3, y: 19), CGPoint(x: 7.4, y: 15.2), CGPoint(x: 10.4, y: 21.6), CGPoint(x: 13.2, y: 20.3), CGPoint(x: 10.3, y: 14.2), CGPoint(x: 16, y: 14)] { path.line(to: point) }
            path.close()
            NSColor.black.setFill()
            path.fill()
            NSColor.white.setStroke()
            path.lineWidth = 1.4
            path.stroke()
        }) else { throw KadrajError.imageCreationFailed }
        return image
    }

    private static func buffer(_ start: Int, _ frames: Int, _ value: (Double) -> Double) throws -> AVAudioPCMBuffer {
        guard let format = AVAudioFormat(standardFormatWithSampleRate: 48_000, channels: 1), let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(frames)), let samples = buffer.floatChannelData?[0] else { throw KadrajError.encodingFailed }
        buffer.frameLength = AVAudioFrameCount(frames)
        for index in 0..<frames { samples[index] = Float(value(Double(start + index) / 48_000)) }
        return buffer
    }

    /// Rises and falls like somebody speaking in sentences.
    private static func voice(_ start: Int, _ frames: Int) throws -> AVAudioPCMBuffer {
        try buffer(start, frames) { t in
            let sentence = max(0, sin(t * 0.9 + 0.4)), syllable = pow(abs(sin(t * 9.1) * sin(t * 5.3 + 1)), 0.7)
            return 0.42 * sentence * syllable * (sin(2 * .pi * 170 * t) + 0.5 * sin(2 * .pi * 340 * t) + 0.3 * sin(2 * .pi * 510 * t)) / 1.5
        }
    }

    private static func chime(_ start: Int, _ frames: Int) throws -> AVAudioPCMBuffer {
        try buffer(start, frames) { t in
            let since = t.truncatingRemainder(dividingBy: 4)
            return 0.25 * exp(-since * 5) * sin(2 * .pi * 880 * t)
        }
    }
}
#endif
