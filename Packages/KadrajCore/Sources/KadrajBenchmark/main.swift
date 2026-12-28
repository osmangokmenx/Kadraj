import AppKit
import AVFoundation
import Darwin
import KadrajCore

// Measures the hot paths with synthetic input, so it needs no permission.
// Run it through `scripts/benchmark.sh`; results are only meaningful in a release build.

func now() -> Double { ProcessInfo.processInfo.systemUptime }

func cpuSeconds() -> Double {
    var usage = rusage()
    getrusage(RUSAGE_SELF, &usage)
    return Double(usage.ru_utime.tv_sec + usage.ru_stime.tv_sec) + Double(usage.ru_utime.tv_usec + usage.ru_stime.tv_usec) / 1e6
}

func footprint() -> Double {
    var info = task_vm_info_data_t()
    var count = mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.size / MemoryLayout<integer_t>.size)
    let result = withUnsafeMutablePointer(to: &info) { pointer in
        pointer.withMemoryRebound(to: integer_t.self, capacity: Int(count)) { task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &count) }
    }
    return result == KERN_SUCCESS ? Double(info.phys_footprint) / 1_048_576 : 0
}

func report(_ name: String, _ value: String) { print(name.padding(toLength: 46, withPad: " ", startingAt: 0) + value) }
func ms(_ seconds: Double) -> String { String(format: "%.2f ms", seconds * 1000) }
func median(_ values: [Double]) -> Double { values.sorted()[values.count / 2] }

func measure(_ name: String, runs: Int = 10, _ body: () throws -> Void) rethrows {
    try body()
    var times: [Double] = []
    for _ in 0..<runs {
        let start = now()
        try body()
        times.append(now() - start)
    }
    report(name, "median \(ms(median(times))), worst \(ms(times.max() ?? 0))")
}

func page(_ width: Int, _ height: Int) throws -> CGImage {
    let bitmap = try Bitmap(width: width, height: height)
    let context = bitmap.context
    context.setFillColor(CGColor(gray: 0.98, alpha: 1))
    context.fill(CGRect(x: 0, y: 0, width: width, height: height))
    NSGraphicsContext.current = NSGraphicsContext(cgContext: context, flipped: false)
    let words = ["ekran", "kaydı", "pencere", "görüntü", "seçim", "keskin", "metin", "renk", "kare", "ışık"]
    for line in 0..<(height / 40) {
        let text = (0..<24).map { words[(line * 7 + $0 * 3 + line * $0) % words.count] }.joined(separator: " ")
        NSAttributedString(string: "\(line)  \(text)", attributes: [.font: NSFont.systemFont(ofSize: 24), .foregroundColor: NSColor(white: 0.1, alpha: 1)])
            .draw(at: CGPoint(x: 40, y: CGFloat(height - 40 * (line + 1))))
    }
    return try bitmap.makeImage()
}

/// Frames of a scrolling document at full Retina size.
func scrollingFrames(width: Int, height: Int, count: Int) throws -> [PixelBuffer] {
    let long = try page(width, height + count * 24)
    return try (0..<count).map { i in
        var buffer: CVPixelBuffer?
        CVPixelBufferCreate(nil, width, height, kCVPixelFormatType_32BGRA, [kCVPixelBufferMetalCompatibilityKey: true, kCVPixelBufferIOSurfacePropertiesKey: [:] as CFDictionary] as CFDictionary, &buffer)
        guard let buffer else { throw KadrajError.imageCreationFailed }
        CVPixelBufferLockBaseAddress(buffer, [])
        defer { CVPixelBufferUnlockBaseAddress(buffer, []) }
        guard let context = CGContext(
            data: CVPixelBufferGetBaseAddress(buffer), width: width, height: height, bitsPerComponent: 8, bytesPerRow: CVPixelBufferGetBytesPerRow(buffer),
            space: Bitmap.sRGB, bitmapInfo: Bitmap.bitmapInfo
        ), let crop = long.cropping(to: CGRect(x: 0, y: i * 24, width: width, height: height)) else { throw KadrajError.imageCreationFailed }
        context.draw(crop, in: CGRect(x: 0, y: 0, width: width, height: height))
        return PixelBuffer(buffer)
    }
}

func tone(_ start: Double) -> AVAudioPCMBuffer? {
    guard let format = AVAudioFormat(standardFormatWithSampleRate: 48_000, channels: 2), let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 960) else { return nil }
    buffer.frameLength = 960
    for c in 0..<2 { for i in 0..<960 { buffer.floatChannelData?[c][i] = 0.2 * Float(sin(2 * .pi * 440 * (start + Double(i) / 48_000))) } }
    return buffer
}

/// Records in real time: every frame changes, the pointer moves, clicks ripple and both audio sources run.
func record(_ name: String, fps: Double, seconds: Double, framing: Bool, editable: Bool = false, output: URL) async throws {
    let width = 3024, height = 1964
    let frames = try scrollingFrames(width: width, height: height, count: 24)
    var style = RecordingStyle()
    if framing { style.framing = BackgroundStyle(fill: .gradient("strait"), padding: 40, cornerRadius: 12, shadow: 0.6) }
    let geometry = RecordingGeometry(sourceSize: CGSize(width: width / 2, height: height / 2), displayScale: 2, resolution: .native, codec: .hevc, framing: style.framing)
    let configuration = RecordingConfiguration(geometry: geometry, style: style, framesPerSecond: fps, audioSources: [.system, .microphone])
    let package = output.deletingPathExtension().appendingPathExtension(RecordingPackage.fileExtension)
    let sinks: [any RecordingSink] = editable ? [try RecordingPackageWriter(url: package, framesPerSecond: fps)] : []
    let engine = try RecordingEngine(configuration: configuration, workingFile: output, sinks: sinks)
    let before = cpuSeconds(), start = now()
    engine.start(clock: { ProcessInfo.processInfo.systemUptime })
    var next = 0, audio = 0, peak = 0.0
    while now() - start < seconds {
        let t = now() - start
        while Double(next) / fps <= t {
            let host = start + Double(next) / fps
            // Forth and back, so every frame differs from the previous one.
            let phase = next % (frames.count * 2 - 2), index = phase < frames.count ? phase : frames.count * 2 - 2 - phase
            engine.addScreen(frames[index], at: host)
            if next % 60 == 30 { engine.addClick(.left, down: true, point: CGPoint(x: 400, y: 300), at: host) }
            if next % 60 == 36 { engine.addClick(.left, down: false, point: CGPoint(x: 400, y: 300), at: host) }
            next += 1
        }
        engine.addPointer(CGPoint(x: 700 + 400 * sin(t * 2), y: 450 + 250 * cos(t * 1.4)), cursor: -1, at: start + t)
        while Double(audio) * 0.02 <= t {
            for source in AudioSource.allCases { if let buffer = tone(Double(audio) * 0.02) { engine.addAudio(buffer, from: source, at: start + Double(audio) * 0.02) } }
            audio += 1
        }
        peak = max(peak, footprint())
        usleep(1500)
    }
    let wall = now() - start, cpu = cpuSeconds() - before
    try await engine.finish(at: start + seconds)
    let s = engine.currentStatistics
    let size = (try? output.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0
    print("\n\(name): \(Int(geometry.outputPixels.width))×\(Int(geometry.outputPixels.height)) at \(Int(fps)) fps for \(Int(seconds)) s, both audio sources")
    report("  frames received / encoded", "\(s.received) / \(s.encoded)")
    report("  dropped (encoder, late, failed)", "\(s.droppedByEncoder), \(s.droppedLate), \(s.failedRenders)")
    report("  coalesced", "\(s.coalesced)")
    report("  frame time p50 / p95 / p99 / max", [0.5, 0.95, 0.99, 1].map { ms(s.percentile($0)) }.joined(separator: " / "))
    report("  CPU (one core = 100 %)", String(format: "%.0f %%", cpu / wall * 100))
    report("  peak memory, 543 MB of it test frames", String(format: "%.0f MB", peak))
    report("  file", String(format: "%.1f MB, %.1f Mbit/s", Double(size) / 1e6, Double(size) * 8 / 1e6 / seconds))
    if editable {
        let files = (try? FileManager.default.contentsOfDirectory(at: package, includingPropertiesForKeys: [.fileSizeKey])) ?? []
        let extra = files.reduce(0) { $0 + ((try? $1.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0) }
        report("  extra for the editable layers", String(format: "%.1f MB, %.0f MB per minute", Double(extra) / 1e6, Double(extra) / 1e6 / seconds * 60))
    }
}

let folder = FileManager.default.temporaryDirectory.appending(path: "KadrajBenchmark-\(UUID().uuidString)")
try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
defer { try? FileManager.default.removeItem(at: folder) }
let arguments = CommandLine.arguments
let seconds = arguments.firstIndex(of: "--seconds").flatMap { arguments.indices.contains($0 + 1) ? Double(arguments[$0 + 1]) : nil } ?? 10
let keep = arguments.firstIndex(of: "--keep").flatMap { arguments.indices.contains($0 + 1) ? URL(fileURLWithPath: arguments[$0 + 1]) : nil }

print("Kadraj benchmark, \(ProcessInfo.processInfo.operatingSystemVersionString), \(ProcessInfo.processInfo.activeProcessorCount) cores\n")
let retina = try page(3024, 1964)
let store = ImageStore(), id = store.add(retina)
var document = AnnotationDocument(baseImage: id, baseSize: CGSize(width: 3024, height: 1964), scale: 2)
for i in 0..<20 {
    let x = CGFloat(i % 5) * 500 + 100, y = CGFloat(i / 5) * 400 + 100
    document.append(Annotation(shape: .arrow(Segment(start: CGPoint(x: x, y: y), end: CGPoint(x: x + 300, y: y + 120), bend: CGPoint(x: x + 200, y: y)))))
}
document.append(Annotation(shape: .redaction(CGRect(x: 200, y: 900, width: 900, height: 200), .pixelate)))
document.background = BackgroundStyle()
let renderer = DocumentRenderer(images: store)
try measure("Flatten 3024×1964 with 21 items + background") { _ = try renderer.render(document) }
let effect = document.items[20].id
try measure("Pixelate 900×200 for the canvas") { _ = try renderer.effectImage(effect, document: document) }
try measure("Encode 3024×1964 PNG", runs: 5) { _ = try ImageExporter.encode(retina, options: .init(scale: 2)) }

let long = try page(2000, 9000)
let shots = (0..<30).compactMap { long.cropping(to: CGRect(x: 0, y: $0 * 240, width: 2000, height: 1600)) }.map { SendableImage($0) }
let stitcher = ScrollStitcher(directory: folder)
var stitchTimes: [Double] = []
for shot in shots {
    let start = now()
    _ = try await stitcher.add(shot)
    stitchTimes.append(now() - start)
}
let stitched = try await stitcher.result()
report("Stitch one 2000×1600 frame", "median \(ms(median(stitchTimes))), worst \(ms(stitchTimes.max() ?? 0)), result \(stitched.width)×\(stitched.height)")

let recordings = [("Recording", 60.0, false, false), ("Recording with framing", 60.0, true, false), ("Recording, kept editable", 60.0, false, true), ("Recording with framing, kept editable", 60.0, true, true), ("Recording", 120.0, false, false)]
for (name, fps, framing, editable) in recordings {
    let file = folder.appending(path: "\(Int(fps))-\(framing)\(editable ? "-editable" : "").mov")
    try await record(name, fps: fps, seconds: seconds, framing: framing, editable: editable, output: file)
    if let keep { try? FileManager.default.removeItem(at: keep.appending(path: file.lastPathComponent)); try FileManager.default.copyItem(at: file, to: keep.appending(path: file.lastPathComponent)) }
}

let gif = folder.appending(path: "out.gif"), gifStart = now()
try await GIFConverter.convert(folder.appending(path: "60-true.mov"), to: gif, framesPerSecond: 15, maxWidth: 960) { _ in }
let gifSize = Double((try? gif.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0) / 1e6
print("")
report("GIF of that recording, 960 px, 15 fps", String(format: "%.1f s, %.1f MB", now() - gifStart, gifSize))
