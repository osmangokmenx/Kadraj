import AVFoundation
import ImageIO
import XCTest
@testable import KadrajCore

final class AudioMixerTests: XCTestCase {
    func onset(_ samples: [Float], start: Int = 0, threshold: Float = 0.05) -> Int? { stride(from: 0, to: samples.count, by: 2).first { abs(samples[$0]) > threshold }.map { $0 / 2 + start } }

    func testDifferentFormatsAreMixedInPlace() throws {
        let mixer = try AudioMixer(sources: [.system, .microphone], separate: false)
        // The microphone is mono at 44.1 kHz and beeps at 0.5 s; the system tone starts at 1 s.
        for i in 0..<100 { try mixer.add(Synthetic.tone(440, start: Double(i) * 0.02, frames: 960) { $0 >= 1 }, from: .system, mediaTime: Double(i) * 0.02) }
        for i in 0..<200 { try mixer.add(Synthetic.tone(880, start: Double(i) * 0.01, frames: 441, rate: 44_100, channels: 1) { $0 >= 0.5 && $0 < 0.6 }, from: .microphone, mediaTime: Double(i) * 0.01) }
        let samples = mixer.drain(deadline: 0, finalEnd: 2).flatMap(\.chunk.samples)
        XCTAssertEqual(samples.count, 2 * 96_000)
        XCTAssertEqual(try XCTUnwrap(onset(samples)), 24_000, accuracy: 100)
        XCTAssertEqual(try XCTUnwrap(onset(Array(samples[(2 * 40_000)...]), start: 40_000)), 48_000, accuracy: 100)
    }

    func testClockDriftStaysInSync() throws {
        // A microphone that runs 0.05 % slow for ten minutes would end 300 ms late if buffers were just joined.
        let mixer = try AudioMixer(sources: [.microphone], separate: false)
        let real = 1024 / 48_000 * 1.0005
        var worst = 0.0, emitted = 0
        for i in 0..<Int(600 / real) {
            let time = Double(i) * real
            try mixer.add(Synthetic.tone(200, start: time, frames: 1024), from: .microphone, mediaTime: time)
            for (_, chunk) in mixer.drain(deadline: time - 1) { emitted = chunk.start + chunk.frames }
            worst = max(worst, abs(Double(emitted) / 48_000 - time - real))
        }
        XCTAssertLessThan(worst, 0.05)
        XCTAssertEqual(mixer.realignments, 0, "Drift is absorbed without audible jumps")
    }

    func testGapsAndDeviceChange() throws {
        let mixer = try AudioMixer(sources: [.microphone], separate: false)
        try mixer.add(Synthetic.tone(300, start: 0, frames: 4800), from: .microphone, mediaTime: 0)
        try mixer.add(Synthetic.tone(300, start: 0, frames: 1600, rate: 16_000, channels: 1), from: .microphone, mediaTime: 0.5)
        let samples = mixer.drain(deadline: 0, finalEnd: 1).flatMap(\.chunk.samples)
        XCTAssertEqual(samples[2 * 15_000], 0)
        XCTAssertEqual(try XCTUnwrap(onset(Array(samples[(2 * 10_000)...]), start: 10_000)), 24_000, accuracy: 150)
    }

    func testLoudSourcesDoNotClip() throws {
        let mixer = try AudioMixer(sources: [.system, .microphone], separate: false)
        for source in AudioSource.allCases { for i in 0..<50 { try mixer.add(Synthetic.tone(220, start: Double(i) * 0.02, frames: 960, amplitude: 0.95), from: source, mediaTime: Double(i) * 0.02) } }
        let samples = mixer.drain(deadline: 0, finalEnd: 1).flatMap(\.chunk.samples)
        XCTAssertLessThanOrEqual(samples.map(abs).max() ?? 2, 0.971)
        // A clipped sine has long runs at its maximum; a limited one still has a rounded top.
        let settled = Array(samples[(2 * 24_000)...])
        let flat = zip(settled, settled.dropFirst(2)).filter { abs($0 - $1) < 1e-5 && abs($0) > 0.9 }.count
        XCTAssertLessThan(Double(flat) / Double(settled.count), 0.02)
    }

    func testSilentSourceDoesNotBlock() throws {
        let mixer = try AudioMixer(sources: [.system, .microphone], separate: true)
        try mixer.add(Synthetic.tone(300, start: 0, frames: 48_000), from: .system, mediaTime: 0)
        let chunks = mixer.drain(deadline: 0.5)
        XCTAssertEqual(Set(chunks.map(\.track)), [0, 1])
        XCTAssertGreaterThan(chunks[0].chunk.frames, 20_000)
    }

    func testLevels() {
        XCTAssertEqual(AudioLevel.level(peak: 0), 0)
        XCTAssertEqual(AudioLevel.level(peak: 1), 1)
        XCTAssertEqual(AudioLevel.level(peak: 0.0447), 0.5, accuracy: 0.01)
    }
}

final class CompositorTests: TemporaryFolderTestCase {
    let size = CGSize(width: 480, height: 300)
    func geometry(_ framing: BackgroundStyle? = nil) -> RecordingGeometry { RecordingGeometry(sourceSize: size, displayScale: 2, resolution: .native, codec: .hevc, framing: framing) }
    func screen(_ text: String = "Küçük metin: ığüşöç 0123456789") throws -> PixelBuffer {
        try Synthetic.buffer(960, 600) { context in
            context.setFillColor(CGColor(gray: 0.98, alpha: 1))
            context.fill(CGRect(x: 0, y: 0, width: 960, height: 600))
            for i in 0..<14 { Synthetic.text("\(i)  " + text, at: CGPoint(x: 30, y: 24 + CGFloat(i) * 40), size: 22, in: context) }
            context.setFillColor(RGBAColor(hex: 0x3366CC).cgColor)
            context.fill(CGRect(x: 760, y: 60, width: 140, height: 80))
        }
    }

    func compositor(_ style: RecordingStyle, _ geometry: RecordingGeometry) throws -> FrameCompositor {
        let c = try FrameCompositor(geometry: geometry, style: style)
        c.setCursor(0, image: try Synthetic.arrow(), info: CursorInfo(width: 24, height: 24, hotX: 3, hotY: 2))
        return c
    }

    func testContentIsCopiedExactly() throws {
        var style = RecordingStyle()
        style.pointer = .hidden
        let source = try screen(), c = try compositor(style, geometry())
        XCTAssertTrue(c.isPassthrough(source, scene: SceneState()))
        XCTAssertEqual(difference(try Synthetic.bitmap(c.render(source: source, webcam: nil, scene: SceneState())), try Synthetic.bitmap(source)), 0)
    }

    func testPointerHotSpotLandsOnThePosition() throws {
        var style = RecordingStyle()
        style.pointerSize = 1
        let source = try Synthetic.buffer(960, 600) { $0.setFillColor(CGColor(gray: 1, alpha: 1)); $0.fill(CGRect(x: 0, y: 0, width: 960, height: 600)) }
        var scene = SceneState()
        scene.pointer = .init(position: CGPoint(x: 100, y: 80), cursor: 0, opacity: 1, pressScale: 1)
        let result = try Synthetic.bitmap(compositor(style, geometry()).render(source: source, webcam: nil, scene: scene))
        var first: (Int, Int)?
        for y in 0..<600 where first == nil { for x in 0..<960 where result.color(x: x, y: y).luminance < 0.5 { first = (x, y); break } }
        let tip = try XCTUnwrap(first)
        XCTAssertEqual(tip.0, 200, accuracy: 3)
        XCTAssertEqual(tip.1, 160, accuracy: 4)
    }

    func testFramingKeepsContentSharpInside() throws {
        var style = RecordingStyle()
        style.framing = BackgroundStyle(fill: .solid(RGBAColor(hex: 0x204060)), padding: 40, cornerRadius: 12, shadow: 0)
        style.pointer = .hidden
        let g = geometry(style.framing), source = try screen()
        let result = try Synthetic.bitmap(compositor(style, g).render(source: source, webcam: nil, scene: SceneState()))
        XCTAssertEqual(result.width, 1120)
        XCTAssertEqual(result.color(x: 10, y: 10).hexString, "#204060")
        XCTAssertEqual(result.color(x: 81, y: 81).hexString, "#204060", "Rounded corner")
        let inside = try XCTUnwrap(result.makeImage().cropping(to: CGRect(x: 110, y: 110, width: 900, height: 540)))
        let original = try XCTUnwrap(Synthetic.bitmap(source).makeImage().cropping(to: CGRect(x: 30, y: 30, width: 900, height: 540)))
        XCTAssertEqual(try difference(inside, original), 0)
    }

    func testViewportZoomsContentAndPointerTogether() throws {
        var style = RecordingStyle()
        style.pointer = .dot
        style.pointerSize = 1
        let source = try screen()
        var scene = SceneState()
        scene.pointer = .init(position: CGPoint(x: 415, y: 50), cursor: 0, opacity: 1, pressScale: 1)
        scene.viewport = Viewport(scale: 2, centerX: 0.75, centerY: 0.25)
        let result = try Synthetic.bitmap(compositor(style, geometry()).render(source: source, webcam: nil, scene: scene))
        // Source pixel (830, 100) → ((830 - 480) * 2, 100 * 2).
        let c = result.color(x: 700, y: 200)
        XCTAssertGreaterThan(c.red, 0.8, "Pointer dot follows the zoom")
        XCTAssertEqual(result.color(x: 580, y: 140).hexString, "#3366CC")
    }

    func testFullSceneForTheEye() throws {
        var style = RecordingStyle()
        style.framing = BackgroundStyle(fill: .gradient("strait"), padding: 48, cornerRadius: 14, shadow: 0.7)
        style.webcam = WebcamLayout()
        style.keystrokes = .all
        let g = geometry(style.framing), c = try compositor(style, g)
        let camera = try Synthetic.buffer(640, 360) { context in
            context.setFillColor(RGBAColor(hex: 0xC98B5B).cgColor)
            context.fill(CGRect(x: 0, y: 0, width: 640, height: 360))
            context.setFillColor(RGBAColor(hex: 0x4F6B3A).cgColor)
            context.fillEllipse(in: CGRect(x: 230, y: 60, width: 180, height: 220))
            Synthetic.text("L", at: CGPoint(x: 170, y: 150), size: 60, in: context)
        }
        var scene = SceneState()
        scene.pointer = .init(position: CGPoint(x: 300, y: 130), cursor: 0, opacity: 1, pressScale: 0.85)
        scene.ripples = [.init(position: CGPoint(x: 300, y: 130), progress: 0.25, isSecondary: false), .init(position: CGPoint(x: 380, y: 200), progress: 0.4, isSecondary: true)]
        scene.keystroke = .init(label: "⇧⌘K ×2", opacity: 1)
        let result = try Synthetic.bitmap(c.render(source: screen(), webcam: camera, scene: scene)).makeImage()
        keepImage(result, as: "scene.png")
        let rect = WebcamLayout().rect(in: g.outputPixels), bitmap = try Bitmap(image: result)
        XCTAssertEqual(bitmap.color(x: Int(rect.midX), y: Int(rect.midY)).hexString, "#4F6B3A")
        XCTAssertFalse(c.isPassthrough(try screen(), scene: SceneState()))
    }
}

final class RecordingEngineTests: TemporaryFolderTestCase {
    let points = CGSize(width: 320, height: 200)

    func configuration(_ change: (inout RecordingStyle) -> Void = { _ in }, fps: Double = 60, audio: Set<AudioSource> = [], separate: Bool = false, framing: BackgroundStyle? = nil) -> RecordingConfiguration {
        var style = RecordingStyle()
        style.framing = framing
        change(&style)
        return RecordingConfiguration(
            geometry: RecordingGeometry(sourceSize: points, displayScale: 2, resolution: .native, codec: .hevc, framing: framing), style: style, framesPerSecond: fps,
            audioSources: audio, separateTracks: separate
        )
    }

    func flat(_ gray: CGFloat, mark: Int = 0) throws -> PixelBuffer {
        try Synthetic.buffer(640, 400) { context in
            context.setFillColor(CGColor(gray: gray, alpha: 1))
            context.fill(CGRect(x: 0, y: 0, width: 640, height: 400))
            if mark > 0 { context.setFillColor(CGColor(gray: 0.5, alpha: 1)); context.fill(CGRect(x: mark % 600, y: 380, width: 20, height: 10)) }
        }
    }

    /// Presentation time and centre brightness of every frame.
    func video(_ url: URL) async throws -> [(time: Double, level: Double)] {
        let asset = AVURLAsset(url: url), track = try await asset.loadTracks(withMediaType: .video)[0]
        let reader = try AVAssetReader(asset: asset), output = AVAssetReaderTrackOutput(track: track, outputSettings: [kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA])
        reader.add(output)
        XCTAssertTrue(reader.startReading())
        var result: [(time: Double, level: Double)] = []
        while let sample = output.copyNextSampleBuffer() {
            guard let buffer = CMSampleBufferGetImageBuffer(sample) else { continue }
            let small = try GIFConverter.scaled(buffer, width: 32, height: 20)
            result.append((CMSampleBufferGetPresentationTimeStamp(sample).seconds, small.color(x: 16, y: 10).red))
        }
        return result
    }

    func audio(_ url: URL, track index: Int = 0) async throws -> [Float] {
        let asset = AVURLAsset(url: url), track = try await asset.loadTracks(withMediaType: .audio)[index]
        let reader = try AVAssetReader(asset: asset)
        let output = AVAssetReaderTrackOutput(track: track, outputSettings: [AVFormatIDKey: kAudioFormatLinearPCM, AVLinearPCMBitDepthKey: 32, AVLinearPCMIsFloatKey: true, AVLinearPCMIsNonInterleaved: false, AVLinearPCMIsBigEndianKey: false, AVNumberOfChannelsKey: 1, AVSampleRateKey: 48_000])
        reader.add(output)
        XCTAssertTrue(reader.startReading())
        var samples: [Float] = []
        while let sample = output.copyNextSampleBuffer(), let block = CMSampleBufferGetDataBuffer(sample) {
            var chunk = [Float](repeating: 0, count: CMBlockBufferGetDataLength(block) / 4)
            let bytes = chunk.count * 4
            _ = chunk.withUnsafeMutableBytes { raw in raw.baseAddress.map { CMBlockBufferCopyDataBytes(block, atOffset: 0, dataLength: bytes, destination: $0) } }
            samples += chunk
        }
        return samples
    }

    /// Flashes the screen and beeps at the same host times, with pauses, clock drift and a device change. Every flash has
    /// to stay within one frame of its beep.
    func testSyncOverALongRecordingWithPauses() async throws {
        let fps = 30.0, engine = try RecordingEngine(configuration: configuration(fps: fps, audio: [.system, .microphone]), workingFile: folder.appending(path: "w.mov"))
        let base = 5000.0, length = 180.0
        let pauses = [(40.2, 47.7), (100.05, 101.3)]
        func beat(_ t: Double) -> Bool { t.truncatingRemainder(dividingBy: 10) < 0.2 && t > 5 }
        let dark = try flat(0.05), light = try flat(0.95)
        engine.addPointer(CGPoint(x: 5, y: 5), cursor: -1, at: base)
        let step = 1 / fps
        var system = 0, micTime = 0.0, state = false
        for i in 0..<Int(length * fps) {
            let t = Double(i) * step
            for p in pauses {
                if t >= p.0, t - step < p.0 { engine.pause(at: base + p.0) }
                if t >= p.1, t - step < p.1 { engine.resume(at: base + p.1) }
            }
            if i == 0 || beat(t) != state { state = beat(t); engine.addScreen(state ? light : dark, at: base + t) }
            while Double(system) / 48_000 < t {
                let start = Double(system) / 48_000
                engine.addAudio(try Synthetic.tone(600, start: start, frames: 960, amplitude: 0.4, active: beat), from: .system, at: base + start)
                system += 960
            }
            // The microphone's clock is 0.02 % off, and the device changes half way.
            while micTime < t {
                let rate = micTime < 90 ? 44_100.0 : 48_000
                engine.addAudio(try Synthetic.tone(900, start: micTime, frames: 1024, rate: rate, channels: 1, amplitude: 0.02), from: .microphone, at: base + micTime)
                micTime += 1024 / rate * 1.0002
            }
            engine.tick(now: base + t)
        }
        try await engine.finish(at: base + length)
        let mp4 = folder.appending(path: "o.mp4")
        try await MovieFinalizer.remux(engine.workingFile, to: mp4)

        let expected = length - 7.5 - 1.25
        let info = await MovieFinalizer.info(mp4)
        XCTAssertEqual(try XCTUnwrap(info).duration, expected, accuracy: 0.05)
        let frames = try await video(mp4), sound = try await audio(mp4)
        var flashes: [Double] = []
        for (a, b) in zip(frames, frames.dropFirst()) where a.level < 0.5 && b.level > 0.5 { flashes.append(b.time) }
        var beeps: [Double] = [], quiet = 48_000
        for (i, value) in sound.enumerated() {
            if abs(value) > 0.15 { if quiet > 4800 { beeps.append(Double(i) / 48_000) }; quiet = 0 } else { quiet += 1 }
        }
        XCTAssertEqual(flashes.count, beeps.count)
        XCTAssertGreaterThanOrEqual(flashes.count, 14)
        let offsets = zip(flashes, beeps).map { $0 - $1 }
        print("BENCH sync offsets ms:", offsets.map { ($0 * 1000).rounded() })
        for offset in offsets { XCTAssertLessThanOrEqual(abs(offset), step + 0.002) }
        XCTAssertEqual(engine.currentStatistics.dropped, 0)
    }

    func testFrameTimesAndDropAccounting() async throws {
        let engine = try RecordingEngine(configuration: configuration(), workingFile: folder.appending(path: "w.mov"))
        for i in 0..<120 {
            engine.addScreen(try flat(1, mark: i * 4 + 1), at: 10 + Double(i) / 60)
            engine.tick(now: 10 + Double(i) / 60 + 0.005)
        }
        try await engine.finish(at: 12)
        let s = engine.currentStatistics
        XCTAssertEqual(s.received, 120)
        XCTAssertEqual(s.encoded + s.dropped + s.coalesced, 120, accuracy: 1)
        XCTAssertEqual(s.dropped, 0)
        let times = try await video(engine.workingFile).map(\.time)
        XCTAssertEqual(times.count, s.encoded, "The encoder never discards a frame it accepted")
        for (i, t) in times.prefix(110).enumerated() { XCTAssertEqual(t, Double(i) / 60, accuracy: 0.001) }
    }

    func testStillScreenCostsAlmostNothing() async throws {
        let engine = try RecordingEngine(configuration: configuration(), workingFile: folder.appending(path: "w.mov"))
        engine.addScreen(try flat(0.4), at: 0)
        for i in 0..<600 { engine.tick(now: Double(i) / 60) }
        try await engine.finish(at: 10)
        XCTAssertLessThan(engine.currentStatistics.encoded, 25)
        let info = await MovieFinalizer.info(engine.workingFile)
        XCTAssertEqual(try XCTUnwrap(info).duration, 10, accuracy: 0.05)
    }

    func testScreenChangedDuringPauseAppearsOnResume() async throws {
        let engine = try RecordingEngine(configuration: configuration(), workingFile: folder.appending(path: "w.mov"))
        engine.addScreen(try flat(0.1), at: 0)
        for i in 0..<60 { engine.tick(now: Double(i) / 60) }
        engine.pause(at: 1)
        engine.addScreen(try flat(0.9), at: 2)
        XCTAssertEqual(engine.elapsed(at: 3), 1)
        engine.resume(at: 4)
        for i in 0..<60 { engine.tick(now: 4 + Double(i) / 60) }
        try await engine.finish(at: 5)
        let frames = try await video(engine.workingFile)
        XCTAssertLessThan(try XCTUnwrap(frames.last { $0.time < 0.98 }).level, 0.3)
        XCTAssertGreaterThan(try XCTUnwrap(frames.first { $0.time > 1.02 }).level, 0.7)
    }

    /// The same inputs through the live engine and through the offline renderer.
    func testLiveAndOfflineRenderingMatch() async throws {
        let framing = BackgroundStyle(fill: .gradient("tile"), padding: 20, cornerRadius: 10, shadow: 0.5)
        let packageURL = folder.appending(path: "p.kadrajrec")
        let config = configuration({ $0.keystrokes = .all; $0.webcam = WebcamLayout(size: 0.3) }, audio: [.system], framing: framing)
        let package = try RecordingPackageWriter(url: packageURL, framesPerSecond: 60)
        let engine = try RecordingEngine(configuration: config, workingFile: folder.appending(path: "w.mov"), sinks: [package])
        engine.addCursor(0, image: try Synthetic.arrow(), info: CursorInfo(width: 24, height: 24, hotX: 3, hotY: 2))
        var frames: [(Double, PixelBuffer)] = [], cameras: [(Double, PixelBuffer)] = []
        let base = 700.0
        for i in 0..<150 {
            let t = Double(i) / 60, host = base + t
            if i % 3 == 0 {
                let frame = try Synthetic.buffer(640, 400) { context in
                    context.setFillColor(CGColor(gray: 0.95, alpha: 1))
                    context.fill(CGRect(x: 0, y: 0, width: 640, height: 400))
                    Synthetic.text("Kare \(i)", at: CGPoint(x: 40, y: 40 + i), size: 30, in: context)
                }
                frames.append((t, frame))
                engine.addScreen(frame, at: host)
            }
            if i % 2 == 0 {
                let camera = try Synthetic.buffer(160, 120) { $0.setFillColor(CGColor(srgbRed: 0.2, green: CGFloat(i) / 150, blue: 0.5, alpha: 1)); $0.fill(CGRect(x: 0, y: 0, width: 160, height: 120)) }
                cameras.append((t, camera))
                engine.addWebcam(camera, at: host)
            }
            engine.addPointer(CGPoint(x: 40 + Double(i) * 1.5, y: 100 + 30 * sin(t * 4) + Double(i % 2) * 2), cursor: 0, at: host)
            if i == 60 { engine.addClick(.left, down: true, point: CGPoint(x: 130, y: 100), at: host) }
            if i == 70 { engine.addClick(.left, down: false, point: CGPoint(x: 145, y: 100), at: host) }
            if i == 90 { engine.addKey(label: "⌘S", isShortcut: true, at: host) }
            engine.addAudio(try Synthetic.tone(500, start: t, frames: 800), from: .system, at: host)
            engine.tick(now: host)
        }
        let document = try await engine.finish(at: base + 2.5)
        let offline = try EditRenderer(document: document, geometry: config.geometry, cursors: [0: Synthetic.arrow()])
        let live = AVURLAsset(url: engine.workingFile)
        let generator = AVAssetImageGenerator(asset: live)
        generator.requestedTimeToleranceBefore = .zero
        generator.requestedTimeToleranceAfter = .zero
        for t in [0.3, 1.05, 1.2, 1.6, 2.2] {
            // Ask for the exact time of a frame that exists.
            let shown = try await generator.image(at: CMTime(seconds: t, preferredTimescale: 60_000))
            let time = shown.actualTime.seconds
            let expected = try XCTUnwrap(offline.frame(at: time, source: XCTUnwrap(frames.last { $0.0 <= time + 1e-4 }?.1), webcam: cameras.last { $0.0 <= time + 1e-4 }?.1))
            let expectedImage = try Synthetic.bitmap(expected).makeImage()
            XCTAssertLessThan(try difference(shown.image, expectedImage), 1.2, "at \(time)")
            if t == 1.05 { keepImage(shown.image, as: "live.png"); keepImage(expectedImage, as: "offline.png") }
        }

        // The package holds the clean sources.
        let reader = try RecordingPackageReader(url: packageURL)
        XCTAssertEqual(Set(reader.document.media.map(\.role)), [.screen, .webcam, .systemAudio])
        XCTAssertEqual(reader.document.events, document.events)
        XCTAssertEqual(reader.cursorImages().count, 1)
        let maybeFrame = try await reader.frame(.screen, at: 1.0)
        let clean = try XCTUnwrap(maybeFrame)
        XCTAssertLessThan(difference(try Synthetic.bitmap(clean), try Synthetic.bitmap(XCTUnwrap(frames.last { $0.0 <= 1.0 }).1)), 1.5, "No cursor, frame or webcam in the raw track")
        let sound = try AVAudioFile(forReading: XCTUnwrap(reader.file(.systemAudio)))
        XCTAssertEqual(Double(sound.length) / 48_000, 2.5, accuracy: 0.01)

        // The package renders like the recording did.
        let source = try await VideoSource(package: packageURL, url: engine.workingFile)
        XCTAssertTrue(source.isLayered)
        let edit = try VideoExporter(source: source, document: source.document, options: VideoExportOptions()).composition()
        let composed = AVAssetImageGenerator(asset: edit.composition)
        composed.videoComposition = edit.videoComposition
        composed.requestedTimeToleranceBefore = .zero
        composed.requestedTimeToleranceAfter = .zero
        for t in [0.5, 1.2, 1.7, 2.0] {
            let shown = try await generator.image(at: CMTime(seconds: t, preferredTimescale: 60_000)), again = try await composed.image(at: CMTime(seconds: t, preferredTimescale: 60_000))
            XCTAssertLessThan(try difference(shown.image, again.image), 2, "at \(t)")
            if t == 1.2 { keepImage(again.image, as: "package.png") }
        }
    }

    func testKeystrokesAreIgnoredWhenOff() async throws {
        let engine = try RecordingEngine(configuration: configuration(), workingFile: folder.appending(path: "w.mov"))
        engine.addScreen(try flat(0.5), at: 0)
        engine.addKey(label: "p", isShortcut: false, at: 0.1)
        engine.tick(now: 0.5)
        let document = try await engine.finish(at: 0.6)
        XCTAssertTrue(document.events.keys.isEmpty)
        let shortcuts = try RecordingEngine(configuration: configuration({ $0.keystrokes = .shortcuts }), workingFile: folder.appending(path: "w2.mov"))
        shortcuts.addScreen(try flat(0.5), at: 0)
        shortcuts.addKey(label: "p", isShortcut: false, at: 0.1)
        shortcuts.addKey(label: "⌘C", isShortcut: true, at: 0.2)
        let second = try await shortcuts.finish(at: 0.6)
        XCTAssertEqual(second.events.keys.map(\.label), ["⌘C"], "Plain typing is not kept in shortcut mode")
    }

    func testSeparateTracks() async throws {
        let engine = try RecordingEngine(configuration: configuration(audio: [.system, .microphone], separate: true), workingFile: folder.appending(path: "w.mov"))
        engine.addScreen(try flat(0.5), at: 0)
        for i in 0..<100 {
            engine.addAudio(try Synthetic.tone(400, start: Double(i) * 0.02, frames: 960), from: .system, at: Double(i) * 0.02)
            engine.addAudio(try Synthetic.tone(400, start: 0, frames: 960, amplitude: 0), from: .microphone, at: Double(i) * 0.02)
            engine.tick(now: Double(i) * 0.02)
        }
        try await engine.finish(at: 2)
        let first = try await audio(engine.workingFile, track: 0), second = try await audio(engine.workingFile, track: 1)
        XCTAssertGreaterThan(first.map(abs).max() ?? 0, 0.2)
        XCTAssertLessThan(second.map(abs).max() ?? 1, 0.01)
    }

    func testInterruptedRecordingIsRecoverable() async throws {
        let recovery = RecordingRecovery(folder: folder.appending(path: "InProgress"))
        let working = try recovery.newWorkingFile(), engine = try RecordingEngine(configuration: configuration(audio: [.system]), workingFile: working)
        for i in 0..<480 {
            engine.addScreen(try flat(0.5, mark: i + 1), at: Double(i) / 60)
            engine.addAudio(try Synthetic.tone(400, start: Double(i) / 60, frames: 800), from: .system, at: Double(i) / 60)
            engine.tick(now: Double(i) / 60)
        }
        // Simulate a crash: take the file exactly as it is on disk, without closing it.
        try await Task.sleep(for: .milliseconds(300))
        let crashed = recovery.folder.appending(path: "recording-crashed.mov")
        try FileManager.default.copyItem(at: working, to: crashed)
        try Data("junk".utf8).write(to: recovery.folder.appending(path: "recording-empty.mov"))
        let layers = recovery.folder.appending(path: "recording-crashed.\(RecordingPackage.fileExtension)"), fresh = recovery.folder.appending(path: "recording-new.\(RecordingPackage.fileExtension)")
        for package in [layers, fresh] { try FileManager.default.createDirectory(at: package, withIntermediateDirectories: true) }
        for old in [crashed, layers, recovery.folder.appending(path: "recording-empty.mov")] { try FileManager.default.setAttributes([.creationDate: Date(timeIntervalSinceNow: -7200)], ofItemAtPath: old.path) }
        let found = await recovery.leftovers(before: Date(timeIntervalSinceNow: -3600))
        XCTAssertEqual(found.map(\.lastPathComponent), ["recording-crashed.mov"])
        XCTAssertFalse(FileManager.default.fileExists(atPath: layers.path), "Unfinished layers are useless")
        XCTAssertTrue(FileManager.default.fileExists(atPath: fresh.path), "A recording that is just starting is left alone")
        XCTAssertTrue(FileManager.default.fileExists(atPath: working.path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: recovery.folder.appending(path: "recording-empty.mov").path))
        let output = folder.appending(path: "recovered.mp4")
        try await MovieFinalizer.remux(crashed, to: output)
        let info = await MovieFinalizer.info(output)
        XCTAssertGreaterThan(try XCTUnwrap(info).duration, 4)
        engine.cancel()
        XCTAssertFalse(FileManager.default.fileExists(atPath: working.path))
    }

    func testLowDiskIsReportedOnceAndTheFileStaysGood() async throws {
        let engine = try RecordingEngine(configuration: configuration(), workingFile: folder.appending(path: "w.mov"), minimumFreeSpace: .max)
        let issues = Issues()
        engine.onIssue { issues.add($0) }
        engine.addScreen(try flat(0.5), at: 100)
        for i in 0..<400 { engine.tick(now: 100 + Double(i) / 60) }
        XCTAssertEqual(issues.all, [.lowDiskSpace])
        try await engine.finish(at: 106)
        let info = await MovieFinalizer.info(engine.workingFile)
        XCTAssertNotNil(info)
    }

    func testBrokenExtraOutputDoesNotHurtTheRecording() async throws {
        let package = folder.appending(path: "broken.kadrajrec"), file = folder.appending(path: "good.mov")
        let engine = try RecordingEngine(configuration: configuration(), workingFile: file, sinks: [RecordingPackageWriter(url: package, framesPerSecond: 60)])
        // A folder where the movie should go makes the writer fail.
        try FileManager.default.createDirectory(at: package.appending(path: "screen.mov"), withIntermediateDirectories: true)
        engine.start(clock: { 100 })
        for i in 0..<30 { engine.addScreen(try flat(0.5, mark: i), at: 100 + Double(i) / 60) }
        _ = try await engine.finish(at: 100.5)
        let frames = try await video(file)
        XCTAssertGreaterThan(frames.count, 1)
        XCTAssertFalse(FileManager.default.fileExists(atPath: package.path), "Nothing half finished is left")
    }

    func testFinishingWithoutFrames() async throws {
        let engine = try RecordingEngine(configuration: configuration(), workingFile: folder.appending(path: "w.mov"))
        do {
            try await engine.finish(at: 1)
            XCTFail("Expected an error")
        } catch { XCTAssertEqual(error as? KadrajError, .nothingRecorded) }
    }

    func testRealTimeClock() async throws {
        let engine = try RecordingEngine(configuration: configuration(), workingFile: folder.appending(path: "w.mov"))
        let start = ProcessInfo.processInfo.systemUptime
        engine.addScreen(try flat(0.5), at: start)
        engine.start { ProcessInfo.processInfo.systemUptime }
        for i in 0..<60 {
            engine.addPointer(CGPoint(x: Double(i) * 4, y: 50), cursor: -1, at: ProcessInfo.processInfo.systemUptime)
            try await Task.sleep(for: .milliseconds(10))
        }
        try await engine.finish(at: ProcessInfo.processInfo.systemUptime)
        XCTAssertGreaterThan(engine.currentStatistics.encoded, 10)
    }

    private final class Issues: @unchecked Sendable {
        private let lock = NSLock()
        private var values: [RecordingIssue] = []
        func add(_ issue: RecordingIssue) { lock.withLock { values.append(issue) } }
        var all: [RecordingIssue] { lock.withLock { values } }
    }
}

final class GIFTests: TemporaryFolderTestCase {
    func frames(_ url: URL) throws -> (images: [CGImage], delays: [Double]) {
        let source = try XCTUnwrap(CGImageSourceCreateWithURL(url as CFURL, nil))
        var images: [CGImage] = [], delays: [Double] = []
        for i in 0..<CGImageSourceGetCount(source) {
            images.append(try XCTUnwrap(CGImageSourceCreateImageAtIndex(source, i, nil)))
            let p = CGImageSourceCopyPropertiesAtIndex(source, i, nil) as? [CFString: Any], gif = p?[kCGImagePropertyGIFDictionary] as? [CFString: Any]
            delays.append(gif?[kCGImagePropertyGIFUnclampedDelayTime] as? Double ?? 0)
        }
        return (images, delays)
    }

    func scene(_ i: Int) throws -> CGImage {
        try Synthetic.image(320, 200) { context in
            let gradient = GradientSpec.named("ember")
            BackgroundRenderer.draw(gradient, in: CGRect(x: 0, y: 0, width: 320, height: 200), context: context)
            context.setFillColor(CGColor(gray: 1, alpha: 1))
            context.fill(CGRect(x: 30, y: 30, width: 200, height: 120))
            Synthetic.text("Kadraj GIF", at: CGPoint(x: 45, y: 50), size: 24, in: context)
            context.setFillColor(RGBAColor(hex: 0x2B6CB0).cgColor)
            context.fill(CGRect(x: 40 + i * 5, y: 110, width: 24, height: 24))
        }
    }

    func testFramesDecodeCorrectly() throws {
        var histogram = GIFPalette.Histogram()
        let images = try (0..<20).map(scene)
        for image in images { histogram.add(try Bitmap(image: image)) }
        let url = folder.appending(path: "a.gif"), writer = try GIFWriter(url: url, width: 320, height: 200, palette: GIFPalette(histogram))
        for (i, image) in images.enumerated() { try writer.add(Bitmap(image: image), at: Double(i) / 15) }
        try writer.finish(at: 20.0 / 15)
        keep(url, as: "sample.gif")
        let decoded = try frames(url)
        XCTAssertEqual(decoded.images.count, 20)
        XCTAssertEqual(decoded.delays.reduce(0, +), 20.0 / 15, accuracy: 0.011, "Rounded delays must not add up to a drift")
        for i in [0, 7, 19] { XCTAssertLessThan(try difference(decoded.images[i], images[i]), 5, "frame \(i)") }
        // Only the moving square is stored after the first frame.
        let size = try Data(contentsOf: url).count
        XCTAssertLessThan(size, 95_000)
    }

    func testStillFramesAreMerged() throws {
        var histogram = GIFPalette.Histogram()
        let image = try Bitmap(image: scene(0))
        histogram.add(image)
        let url = folder.appending(path: "a.gif"), writer = try GIFWriter(url: url, width: 320, height: 200, palette: GIFPalette(histogram))
        for i in 0..<30 { try writer.add(image, at: Double(i) / 15) }
        try writer.finish(at: 2)
        let decoded = try frames(url)
        XCTAssertEqual(decoded.images.count, 1)
        XCTAssertEqual(decoded.delays[0], 2, accuracy: 0.01)
    }

    func testLZWWithNoiseFillsTheTable() throws {
        // Random data forces the code table to overflow and reset several times.
        var state: UInt32 = 1
        let image = try Synthetic.image(256, 256) { _ in }, bitmap = try Bitmap(image: image)
        for y in 0..<256 { for i in 0..<256 {
            state = state &* 1_664_525 &+ 1_013_904_223
            let p = bitmap.row(y) + i * 4, v = UInt8(state >> 24)
            p[0] = v; p[1] = v; p[2] = v; p[3] = 255
        } }
        var histogram = GIFPalette.Histogram()
        histogram.add(bitmap)
        let url = folder.appending(path: "n.gif"), writer = try GIFWriter(url: url, width: 256, height: 256, palette: GIFPalette(histogram))
        try writer.add(bitmap, at: 0)
        try writer.finish(at: 0.1)
        XCTAssertLessThan(try difference(XCTUnwrap(frames(url).images.first), bitmap.makeImage()), 8)
    }

    func movie(seconds: Double) async throws -> URL {
        let url = folder.appending(path: "m.mov")
        let writer = try MovieWriter(url: url, configuration: .init(size: CGSize(width: 320, height: 200), framesPerSecond: 30, codec: .h264, bitRate: 4_000_000, audioTracks: 0))
        for i in 0..<Int(seconds * 30) {
            let image = try scene(i % 30)
            let buffer = try Synthetic.buffer(320, 200) { $0.translateBy(x: 0, y: 200); $0.scaleBy(x: 1, y: -1); $0.draw(image, in: CGRect(x: 0, y: 0, width: 320, height: 200)) }
            _ = try writer.append(buffer, at: Double(i) / 30, patience: 1)
        }
        try await writer.finish(at: seconds, frameDuration: 1.0 / 30)
        return url
    }

    func testMovieConversion() async throws {
        let source = try await movie(seconds: 2), url = folder.appending(path: "c.gif")
        let progress = Progress()
        try await GIFConverter.convert(source, to: url, framesPerSecond: 15, maxWidth: 160) { progress.add($0) }
        let decoded = try frames(url)
        XCTAssertEqual(decoded.images[0].width, 160)
        XCTAssertEqual(decoded.images.count, 30, accuracy: 2)
        XCTAssertEqual(decoded.delays.reduce(0, +), 2, accuracy: 0.02)
        XCTAssertEqual(progress.values.last, 1)
        XCTAssertEqual(progress.values, progress.values.sorted())
    }

    func testCancelRemovesThePartialFile() async throws {
        let source = try await movie(seconds: 4), url = folder.appending(path: "c.gif")
        let task = Task { try await GIFConverter.convert(source, to: url, framesPerSecond: 30, maxWidth: 320) { _ in } }
        try await Task.sleep(for: .milliseconds(60))
        task.cancel()
        do {
            try await task.value
            XCTFail("Expected cancellation")
        } catch { XCTAssertEqual(error as? KadrajError, .cancelled) }
        XCTAssertFalse(FileManager.default.fileExists(atPath: url.path))
    }

    private final class Progress: @unchecked Sendable {
        private let lock = NSLock()
        private var stored: [Double] = []
        func add(_ value: Double) { lock.withLock { stored.append(value) } }
        var values: [Double] { lock.withLock { stored } }
    }
}
