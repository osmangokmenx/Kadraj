#if DEBUG
import AppKit
import AVFoundation
import KadrajCore

/// An invented desktop, so tests, screenshots for the documentation and benchmarks never touch the real screen.
struct SyntheticDesktop: ScreenCapturing {
    static let windowIDs: [CGWindowID] = [9001, 9002]

    @MainActor static func windowFrames(in size: CGSize) -> [CGRect] {
        [CGRect(x: size.width * 0.13, y: size.height * 0.15, width: size.width * 0.44, height: size.height * 0.6),
         CGRect(x: size.width * 0.5, y: size.height * 0.33, width: size.width * 0.36, height: size.height * 0.5)]
    }

    private static func layouts() async -> DisplayLayout { await MainActor.run { DisplayLayout.current } }

    func snapshots(_ displays: [CGDirectDisplayID], options: CaptureOptions) async throws -> [DisplaySnapshot] {
        try await MainActor.run {
            try DisplayLayout.current.displays.filter { displays.contains($0.id) }.map { DisplaySnapshot(displayID: $0.id, image: SendableImage(try Self.desktop($0.frame.size, scale: $0.scale)), scale: $0.scale) }
        }
    }

    func region(_ rect: CGRect, display: CGDirectDisplayID, options: CaptureOptions) async throws -> SendableImage {
        guard let shot = try await snapshots([display], options: options).first, let image = shot.image.cgImage.croppedClamped(to: rect.scaled(by: shot.scale)) else { throw CaptureError.sourceGone }
        return SendableImage(image)
    }

    func windows() async throws -> [WindowInfo] {
        await MainActor.run {
            guard let display = DisplayLayout.current.displays.first else { return [] }
            return zip(Self.windowIDs, Self.windowFrames(in: display.frame.size)).reversed().map { WindowInfo(id: $0, frame: $1, title: $0 == 9001 ? "Trip Plan" : "Weekly Report", appName: $0 == 9001 ? "Notes" : "Charts", bundleID: "demo") }
        }
    }

    func window(_ id: CGWindowID) async throws -> DisplaySnapshot {
        try await MainActor.run {
            guard let display = DisplayLayout.current.displays.first, let index = Self.windowIDs.firstIndex(of: id) else { throw CaptureError.sourceGone }
            return DisplaySnapshot(displayID: display.id, image: SendableImage(try Self.windowImage(index, size: Self.windowFrames(in: display.frame.size)[index].size, scale: display.scale)), scale: display.scale)
        }
    }

    func frames(_ rect: CGRect, display: CGDirectDisplayID, options: CaptureOptions) async throws -> AsyncStream<SendableImage> {
        let scale = await MainActor.run { DisplayLayout.current.display(id: display)?.scale ?? 2 }
        let long = try await MainActor.run { SendableImage(try Self.article(width: rect.width, height: rect.height * 5, scale: scale)) }
        let height = Int(rect.height * scale), total = long.height
        return AsyncStream { continuation in
            let task = Task.detached {
                var y = 0
                while !Task.isCancelled, y + height <= total {
                    if let frame = long.cgImage.croppedClamped(to: CGRect(x: 0, y: y, width: long.width, height: height)) { continuation.yield(SendableImage(frame)) }
                    y += height / 6
                    try? await Task.sleep(for: .milliseconds(100))
                }
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }

    // MARK: Drawing

    @MainActor private static func draw(_ size: CGSize, scale: CGFloat, _ body: (CGContext) -> Void) throws -> CGImage {
        let bitmap = try Bitmap(width: Int((size.width * scale).rounded()), height: Int((size.height * scale).rounded())), context = bitmap.context
        context.translateBy(x: 0, y: CGFloat(bitmap.height))
        context.scaleBy(x: scale, y: -scale)
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(cgContext: context, flipped: true)
        body(context)
        NSGraphicsContext.restoreGraphicsState()
        return try bitmap.makeImage()
    }

    @MainActor private static func text(_ string: String, _ rect: CGRect, size: CGFloat, weight: NSFont.Weight = .regular, color: UInt32 = 0x1F2430) {
        (string as NSString).draw(with: rect, options: [.usesLineFragmentOrigin], attributes: [.font: NSFont.systemFont(ofSize: size, weight: weight), .foregroundColor: NSColor(RGBAColor(hex: color))])
    }

    @MainActor private static func fill(_ rect: CGRect, _ color: UInt32, radius: CGFloat = 0) {
        NSColor(RGBAColor(hex: color)).setFill()
        NSBezierPath(roundedRect: rect, xRadius: radius, yRadius: radius).fill()
    }

    @MainActor private static func place(_ image: CGImage, _ rect: CGRect, _ context: CGContext) {
        context.saveGState()
        context.translateBy(x: rect.minX, y: rect.maxY)
        context.scaleBy(x: 1, y: -1)
        context.draw(image, in: CGRect(origin: .zero, size: rect.size))
        context.restoreGState()
    }

    @MainActor private static var cache: [String: CGImage] = [:]

    @MainActor static func desktop(_ size: CGSize, scale: CGFloat) throws -> CGImage {
        let key = "\(size) \(scale)"
        if let hit = cache[key] { return hit }
        let image = try draw(size, scale: scale) { context in
            if let back = try? BackgroundRenderer.image(.gradient("tile"), size: size, images: { _ in nil }) { place(back, CGRect(origin: .zero, size: size), context) }
            for (index, frame) in windowFrames(in: size).enumerated() {
                context.saveGState()
                context.setShadow(offset: CGSize(width: 0, height: -14 * scale), blur: 34 * scale, color: CGColor(gray: 0, alpha: 0.4))
                if let window = try? windowImage(index, size: frame.size, scale: scale) { place(window, frame, context) }
                context.restoreGState()
            }
        }
        cache = [key: image]
        return image
    }

    @MainActor static func windowImage(_ index: Int, size: CGSize, scale: CGFloat) throws -> CGImage {
        try draw(size, scale: scale) { _ in
            let all = CGRect(origin: .zero, size: size)
            fill(all, 0xFFFFFF, radius: 14)
            fill(CGRect(x: 0, y: 0, width: size.width, height: 60), 0xF4F2EE, radius: 14)
            fill(CGRect(x: 0, y: 30, width: size.width, height: 22), 0xF4F2EE)
            fill(CGRect(x: 0, y: 52, width: size.width, height: 8), 0xFFFFFF)
            for (i, color) in [0xE8685A, 0xE9B949, 0x67B26F].enumerated() { fill(CGRect(x: 18 + CGFloat(i) * 21, y: 20, width: 12, height: 12), UInt32(color), radius: 6) }
            if index == 0 {
                text("Trip Plan", CGRect(x: 0, y: 16, width: size.width, height: 22).insetBy(dx: 120, dy: 0), size: 14, weight: .semibold)
                text("A weekend in Ayvalık", CGRect(x: 32, y: 84, width: size.width - 64, height: 40), size: 27, weight: .bold)
                let lines = ["Friday: take the 18:30 bus, arrive before midnight.", "Saturday morning: breakfast by the harbour.", "Saturday afternoon: boat to Cunda, old town walk.", "Booking code KDR-4821, paid until Thursday.", "Sunday: olive market, then home by 17:00."]
                for (i, line) in lines.enumerated() {
                    fill(CGRect(x: 34, y: 146 + CGFloat(i) * 38, width: 7, height: 7), 0x1FA6A2, radius: 3.5)
                    text(line, CGRect(x: 54, y: 138 + CGFloat(i) * 38, width: size.width - 86, height: 26), size: 16)
                }
                text("Bring sun cream, a light jacket and the camera.", CGRect(x: 32, y: 350, width: size.width - 64, height: 30), size: 16, color: 0x6B7280)
            } else {
                text("Weekly Report", CGRect(x: 0, y: 16, width: size.width, height: 22).insetBy(dx: 110, dy: 0), size: 14, weight: .semibold)
                text("Visitors", CGRect(x: 28, y: 78, width: 200, height: 30), size: 20, weight: .bold)
                let values: [CGFloat] = [0.42, 0.58, 0.5, 0.74, 0.66, 0.92, 0.8], width = (size.width - 56) / CGFloat(values.count), area = size.height - 190
                for (i, value) in values.enumerated() {
                    fill(CGRect(x: 28 + CGFloat(i) * width, y: 130 + area * (1 - value), width: width - 14, height: area * value), i == 5 ? 0xF0482E : 0xF2B8A8, radius: 6)
                    text(["Mon", "Tue", "Wed", "Thu", "Fri", "Sat", "Sun"][i], CGRect(x: 28 + CGFloat(i) * width, y: 140 + area, width: width, height: 20), size: 12, color: 0x6B7280)
                }
            }
        }
    }

    /// Cards with drawn charts beside the text, on wide pages.
    @MainActor private static func sidebar(_ area: CGRect) {
        fill(area, 0xF3F5F9)
        let colors: [UInt32] = [0x2E6F8E, 0xE07A4B, 0x6B5BC2, 0x3F9A78]
        for index in 0..<Int((area.height / 212).rounded(.up)) {
            let card = CGRect(x: area.minX + 24, y: 24 + CGFloat(index) * 212, width: area.width - 48, height: 188), color = colors[index % colors.count]
            fill(card, 0xFFFFFF, radius: 12)
            text(["Visitors", "Ferries", "Letters", "Harvest"][index % 4], CGRect(x: card.minX + 18, y: card.minY + 14, width: 160, height: 20), size: 14, weight: .semibold)
            text("\(120 + index * 37)", CGRect(x: card.maxX - 74, y: card.minY + 14, width: 60, height: 20), size: 14, weight: .bold, color: color)
            for bar in 0..<9 {
                let height = 24 + CGFloat((index * 29 + bar * 37 + bar * bar * 11) % 88)
                fill(CGRect(x: card.minX + 18 + CGFloat(bar) * 32.5, y: card.maxY - 18 - height, width: 22, height: height), color, radius: 4)
            }
        }
    }

    @MainActor static func article(width: CGFloat, height: CGFloat, scale: CGFloat) throws -> CGImage {
        try draw(CGSize(width: width, height: height), scale: scale) { _ in
            fill(CGRect(x: 0, y: 0, width: width, height: height), 0xFFFFFF)
            if width >= 800 { sidebar(CGRect(x: width - 372, y: 0, width: 372, height: height)) }
            let words = ["harbour", "olive", "morning", "ferry", "stone", "window", "garden", "letter", "island", "market", "quiet", "bridge"]
            var y: CGFloat = 24, n = 0
            while y < height - 40 {
                if n % 9 == 0 {
                    text("Chapter \(n / 9 + 1)", CGRect(x: 28, y: y, width: width - 56, height: 34), size: 22, weight: .bold)
                    y += 44
                }
                text((0..<9).map { words[(n * 5 + $0 * 7 + n * $0) % words.count] }.joined(separator: " "), CGRect(x: 28, y: y, width: width - 56, height: 22), size: 15)
                y += 27
                n += 1
            }
        }
    }
}

/// Moving picture and a quiet tone in place of the real screen.
nonisolated final class SyntheticScreenSource: ScreenSource, @unchecked Sendable {
    private let lock = NSLock()
    private var timers: [any DispatchSourceTimer] = []
    private let frames: [PixelBuffer]

    init(frames: [PixelBuffer]) { self.frames = frames }

    /// Frames of a scrolling page in the requested size.
    @MainActor static func make(pixels: CGSize) throws -> SyntheticScreenSource {
        let count = 12, step = 12, page = try SyntheticDesktop.article(width: pixels.width / 2, height: pixels.height / 2 + CGFloat(count * step), scale: 2)
        let frames = try (0..<count).map { index -> PixelBuffer in
            var buffer: CVPixelBuffer?
            CVPixelBufferCreate(nil, Int(pixels.width), Int(pixels.height), kCVPixelFormatType_32BGRA, [kCVPixelBufferMetalCompatibilityKey: true, kCVPixelBufferIOSurfacePropertiesKey: [:] as CFDictionary] as CFDictionary, &buffer)
            guard let buffer else { throw KadrajError.imageCreationFailed }
            CVPixelBufferLockBaseAddress(buffer, [])
            defer { CVPixelBufferUnlockBaseAddress(buffer, []) }
            let context = CGContext(data: CVPixelBufferGetBaseAddress(buffer), width: Int(pixels.width), height: Int(pixels.height), bitsPerComponent: 8, bytesPerRow: CVPixelBufferGetBytesPerRow(buffer), space: Bitmap.sRGB, bitmapInfo: Bitmap.bitmapInfo)
            if let crop = page.cropping(to: CGRect(x: 0, y: CGFloat(index * step), width: pixels.width, height: pixels.height)) { context?.draw(crop, in: CGRect(origin: .zero, size: pixels)) }
            return PixelBuffer(buffer)
        }
        return SyntheticScreenSource(frames: frames)
    }

    func start(_ request: ScreenSourceRequest, into hub: RecordingHub) async throws {
        let video = DispatchSource.makeTimerSource(queue: DispatchQueue(label: "synthetic.video"))
        nonisolated(unsafe) var index = 0
        video.schedule(deadline: .now(), repeating: 1 / Double(request.framesPerSecond))
        video.setEventHandler { @Sendable [frames] in
            let phase = index % (frames.count * 2 - 2)
            hub.screen(frames[phase < frames.count ? phase : frames.count * 2 - 2 - phase], at: RecordingHub.now())
            index += 1
        }
        video.resume()
        lock.withLock { timers = [video] }
    }

    func stop() async { lock.withLock { timers.forEach { $0.cancel() }; timers = [] } }
}
#endif
