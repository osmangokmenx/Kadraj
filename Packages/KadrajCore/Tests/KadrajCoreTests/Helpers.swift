import AppKit
import AVFoundation
import XCTest
@testable import KadrajCore

enum Synthetic {
    /// Draws with a top-left origin.
    static func image(_ width: Int, _ height: Int, space: CGColorSpace? = nil, _ draw: (CGContext) -> Void) throws -> CGImage {
        let bitmap = try Bitmap(width: width, height: height, colorSpace: space)
        bitmap.context.translateBy(x: 0, y: CGFloat(height))
        bitmap.context.scaleBy(x: 1, y: -1)
        draw(bitmap.context)
        return try bitmap.makeImage()
    }

    static func solid(_ width: Int, _ height: Int, _ color: RGBAColor) throws -> CGImage {
        try image(width, height) { context in
            context.setFillColor(color.cgColor)
            context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        }
    }

    static func text(_ string: String, at point: CGPoint, size: CGFloat, color: NSColor = .black, in context: CGContext) {
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(cgContext: context, flipped: true)
        NSAttributedString(string: string, attributes: [.font: NSFont.systemFont(ofSize: size), .foregroundColor: color]).draw(at: point)
        NSGraphicsContext.restoreGraphicsState()
    }

    /// A long page of distinct lines.
    static func page(width: Int, height: Int, repeated: Bool = false) throws -> CGImage {
        try image(width, height) { context in
            context.setFillColor(CGColor(gray: 1, alpha: 1))
            context.fill(CGRect(x: 0, y: 0, width: width, height: height))
            var y = 10, line = 0
            while y < height {
                if repeated {
                    // Identical rows with a small unique number, like a table.
                    context.setFillColor(CGColor(gray: 0.92, alpha: 1))
                    context.fill(CGRect(x: 10, y: y, width: width - 20, height: 26))
                    text("Row item", at: CGPoint(x: 20, y: CGFloat(y) + 4), size: 14, in: context)
                    text("\(line * 37 + 1000)", at: CGPoint(x: width - 90, y: y + 4), size: 14, in: context)
                } else {
                    let words = (0..<8).map { ["kare", "ekran", "pencere", "görüntü", "ışık", "seçim", "metin", "renk", "alan"][(line * 7 + $0 * 5 + line * line) % 9] }
                    text("\(line) " + words.joined(separator: " "), at: CGPoint(x: 12 + (line * 13) % 40, y: y), size: 15, in: context)
                }
                y += 34
                line += 1
            }
        }
    }

    static func buffer(_ width: Int, _ height: Int, _ draw: (CGContext) -> Void) throws -> PixelBuffer {
        var buffer: CVPixelBuffer?
        CVPixelBufferCreate(nil, width, height, kCVPixelFormatType_32BGRA, [kCVPixelBufferMetalCompatibilityKey: true, kCVPixelBufferIOSurfacePropertiesKey: [:] as CFDictionary] as CFDictionary, &buffer)
        let result = try XCTUnwrap(buffer)
        CVPixelBufferLockBaseAddress(result, [])
        defer { CVPixelBufferUnlockBaseAddress(result, []) }
        let context = try XCTUnwrap(CGContext(
            data: CVPixelBufferGetBaseAddress(result), width: width, height: height, bitsPerComponent: 8, bytesPerRow: CVPixelBufferGetBytesPerRow(result),
            space: Bitmap.sRGB, bitmapInfo: Bitmap.bitmapInfo
        ))
        context.translateBy(x: 0, y: CGFloat(height))
        context.scaleBy(x: 1, y: -1)
        draw(context)
        return PixelBuffer(result)
    }

    static func bitmap(_ buffer: PixelBuffer) throws -> Bitmap { try GIFConverter.scaled(buffer.buffer, width: buffer.width, height: buffer.height) }

    static func tone(_ frequency: Double, start: Double, frames: Int, rate: Double = 48_000, channels: AVAudioChannelCount = 2, amplitude: Float = 0.3, active: (Double) -> Bool = { _ in true }) throws -> AVAudioPCMBuffer {
        let format = try XCTUnwrap(AVAudioFormat(standardFormatWithSampleRate: rate, channels: channels))
        let buffer = try XCTUnwrap(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(frames)))
        buffer.frameLength = AVAudioFrameCount(frames)
        for i in 0..<frames {
            let t = start + Double(i) / rate
            let value = active(t) ? amplitude * Float(sin(2 * .pi * frequency * t)) : 0
            for c in 0..<Int(channels) { buffer.floatChannelData?[c][i] = value }
        }
        return buffer
    }

    static func arrow() throws -> CGImage {
        try image(96, 96) { context in
            context.scaleBy(x: 4, y: 4)
            context.addLines(between: [(3, 2), (3, 18), (7, 14.5), (9.5, 20.5), (12, 19.4), (9.6, 13.6), (15, 13.3)].map { CGPoint(x: $0.0, y: $0.1) })
            context.closePath()
            context.setFillColor(CGColor(gray: 0.05, alpha: 1))
            context.setStrokeColor(CGColor(gray: 1, alpha: 1))
            context.setLineWidth(1.4)
            context.drawPath(using: .fillStroke)
        }
    }
}

class TemporaryFolderTestCase: XCTestCase {
    private(set) var folder = URL(fileURLWithPath: "/")

    override func setUpWithError() throws {
        folder = FileManager.default.temporaryDirectory.appending(path: "KadrajTests-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws { try? FileManager.default.removeItem(at: folder) }

    /// Keeps an artefact for visual inspection when `KADRAJ_TEST_OUTPUT` is set.
    func keep(_ url: URL, as name: String) {
        guard let path = ProcessInfo.processInfo.environment["KADRAJ_TEST_OUTPUT"] else { return }
        let target = URL(fileURLWithPath: path).appending(path: name)
        try? FileManager.default.removeItem(at: target)
        try? FileManager.default.copyItem(at: url, to: target)
    }

    func keepImage(_ image: CGImage, as name: String) {
        let url = folder.appending(path: name)
        try? ImageExporter.write(image, options: .init(), to: url)
        keep(url, as: name)
    }
}

/// Mean absolute difference per channel.
func difference(_ a: Bitmap, _ b: Bitmap) -> Double {
    guard a.width == b.width, a.height == b.height else { return .infinity }
    var sum = 0
    for y in 0..<a.height {
        let p = a.row(y), q = b.row(y)
        for i in 0..<(a.width * 4) { sum += abs(Int(p[i]) - Int(q[i])) }
    }
    return Double(sum) / Double(a.width * a.height * 4)
}

func difference(_ a: CGImage, _ b: CGImage) throws -> Double { difference(try Bitmap(image: a, colorSpace: Bitmap.sRGB), try Bitmap(image: b, colorSpace: Bitmap.sRGB)) }
