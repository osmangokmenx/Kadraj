import AVFoundation
import XCTest
@testable import KadrajCore

final class EditListTests: XCTestCase {
    func list() -> EditList {
        EditList(segments: [EditSegment(sourceStart: 0, sourceDuration: 4), EditSegment(sourceStart: 6, sourceDuration: 4, speed: 2), EditSegment(sourceStart: 10, sourceDuration: 2, speed: 0.5)])
    }

    func testTimeMappingWithCutsAndSpeed() throws {
        let edits = list()
        XCTAssertEqual(edits.duration, 4 + 2 + 4)
        XCTAssertEqual(try XCTUnwrap(edits.resolve(5)).source, 8)
        XCTAssertEqual(try XCTUnwrap(edits.resolve(8)).source, 11)
        XCTAssertEqual(try XCTUnwrap(edits.resolve(10)).source, 12, "The very end still has a picture")
        XCTAssertNil(edits.resolve(10.01))
        XCTAssertNil(edits.resolve(-0.01))
        XCTAssertEqual(edits.output(at: 5), 4, "Cut material maps to the cut")
        // There and back again, for every moment, and always forwards.
        var last = -1.0
        for i in 0...1000 {
            let time = Double(i) / 100, source = try XCTUnwrap(edits.resolve(time)).source
            XCTAssertEqual(edits.output(at: source), time, accuracy: 1e-9)
            XCTAssertGreaterThanOrEqual(source, last)
            last = source
        }
    }

    func testSplitDeleteAndTrim() throws {
        var edits = EditList.full(duration: 10)
        let second = try XCTUnwrap(edits.split(at: 4))
        XCTAssertEqual(edits.duration, 10)
        XCTAssertNil(edits.split(at: 4.05), "Too close to an edge")
        XCTAssertNil(edits.split(at: 11))
        let third = try XCTUnwrap(edits.split(at: 6))
        XCTAssertTrue(edits.remove(second))
        XCTAssertEqual(edits.duration, 8)
        XCTAssertEqual(try XCTUnwrap(edits.resolve(5)).source, 7)
        // A cut can be opened again, but only up to the neighbour.
        edits.trim(third, start: 1, sourceDuration: 10)
        XCTAssertEqual(edits.segments[1].sourceStart, 4)
        edits.trim(third, end: 99, sourceDuration: 10)
        XCTAssertEqual(edits.duration, 10)
        edits.trim(third, end: 0, sourceDuration: 10)
        XCTAssertEqual(edits.segments[1].sourceDuration, EditSegment.minimumDuration, accuracy: 1e-9)
        XCTAssertTrue(edits.remove(third))
        XCTAssertFalse(edits.remove(edits.segments[0].id), "Something always remains")
    }

    func testRemovingEverythingBeforeOrAfter() throws {
        var edits = list()
        edits.removeAll(before: 5)
        XCTAssertEqual(edits.duration, 5, accuracy: 1e-9)
        XCTAssertEqual(try XCTUnwrap(edits.resolve(0)).source, 8, accuracy: 1e-9)
        edits.removeAll(after: 3)
        XCTAssertEqual(edits.duration, 3, accuracy: 1e-9)
        XCTAssertEqual(try XCTUnwrap(edits.resolve(3)).source, 11, accuracy: 1e-9)
        // At the very ends there is nothing to remove, or nothing that may be.
        let before = edits
        edits.removeAll(before: 0)
        edits.removeAll(after: edits.duration)
        XCTAssertEqual(edits, before)
        edits.removeAll(after: 0)
        XCTAssertFalse(edits.segments.isEmpty)
        XCTAssertGreaterThan(edits.duration, 0)
    }

    func testPiecesJoinWhatPlaysWithoutACut() throws {
        var edits = EditList.full(duration: 10)
        let whole = edits.pieces
        let second = try XCTUnwrap(edits.split(at: 4))
        XCTAssertEqual(edits.pieces, whole, "A split alone changes nothing that plays")
        edits.segments[1].volume = 0.5
        XCTAssertEqual(edits.pieces, whole, "Volume does not need a new cut")
        edits.segments[1].speed = 2
        XCTAssertEqual(edits.pieces.count, 2)
        XCTAssertTrue(edits.remove(second))
        XCTAssertEqual(edits.pieces.map(\.end), [4])
    }

    func testZoomsEaseAndStayInside() throws {
        var edits = EditList.full(duration: 10)
        let id = try XCTUnwrap(edits.addZoom(at: 2, length: 3, scale: 3, center: CGPoint(x: 1, y: 0)))
        XCTAssertEqual(edits.viewport(at: 1.99), .identity)
        XCTAssertEqual(edits.viewport(at: 3.5).scale, 3, accuracy: 1e-9)
        XCTAssertEqual(edits.viewport(at: 5), .identity)
        var last = 1.0, biggest = 0.0
        for i in 0...60 {
            let view = edits.viewport(at: 2 + Double(i) / 100), area = view.visible
            XCTAssertGreaterThanOrEqual(view.scale, last - 1e-9)
            XCTAssertTrue(CGRect(x: -1e-9, y: -1e-9, width: 1 + 2e-9, height: 1 + 2e-9).contains(area))
            XCTAssertEqual(area.maxX, 1, accuracy: 1e-9, "The corner being zoomed into does not move")
            biggest = max(biggest, view.scale - last)
            last = view.scale
        }
        XCTAssertLessThan(biggest, 0.09, "No jumps")
        XCTAssertLessThan(edits.viewport(at: 2.02).scale, 1.001, "Starts gently")
        XCTAssertNil(edits.addZoom(at: 3), "Zooms do not overlap")
        edits.moveZoom(id, to: 9)
        XCTAssertEqual(edits.zoomSpans[0].start, 7, accuracy: 1e-9)
        edits.resizeZoom(id, start: 9.9)
        XCTAssertEqual(edits.zoomSpans[0].start, 9.5, accuracy: 1e-9)
    }

    func testNeighbouringZoomsPanDirectly() throws {
        var edits = EditList.full(duration: 10)
        edits.zooms = [ZoomSegment(start: 1, end: 3, scale: 2, centerX: 0.25, centerY: 0.5), ZoomSegment(start: 3, end: 5, scale: 2, centerX: 0.75, centerY: 0.5)]
        for i in 0...60 { XCTAssertEqual(edits.viewport(at: 2.9 + Double(i) / 100).scale, 2, accuracy: 1e-6) }
        XCTAssertEqual(edits.viewport(at: 3.3).centerX, 0.5, accuracy: 1e-6)
    }

    func testZoomsFollowTheirContent() throws {
        var edits = EditList.full(duration: 10)
        edits.addZoom(at: 6, length: 2)
        edits.split(at: 3)
        edits.remove(edits.segments[0].id)
        XCTAssertEqual(edits.zoomSpans[0].start, 3, accuracy: 1e-9)
        edits.segments[0].speed = 2
        XCTAssertEqual(edits.zoomSpans[0].start, 1.5, accuracy: 1e-9)
        XCTAssertEqual(edits.zoomSpans[0].end, 2.5, accuracy: 1e-9)
        edits.trim(edits.segments[0].id, end: 5, sourceDuration: 10)
        XCTAssertTrue(edits.zoomSpans.isEmpty, "Hidden while its content is cut")
        edits.trim(edits.segments[0].id, end: 10, sourceDuration: 10)
        XCTAssertEqual(edits.zoomSpans.count, 1, "And back with it")
    }

    func testValidationRepairsDamage() throws {
        var edits = EditList(segments: [EditSegment(sourceStart: 5, sourceDuration: 50, speed: 99, volume: -1), EditSegment(sourceStart: -2, sourceDuration: 8), EditSegment(sourceStart: .nan, sourceDuration: 1)])
        edits.zooms = [ZoomSegment(start: 3, end: 1), ZoomSegment(start: 1, end: 3, scale: 900, centerX: 7)]
        edits.crop = CGRect(x: 0.5, y: -1, width: 9, height: 9)
        let safe = try XCTUnwrap(edits.validated(sourceDuration: 10))
        XCTAssertEqual(safe.segments.map(\.sourceStart), [0, 6])
        XCTAssertEqual(safe.segments.map(\.sourceEnd), [6, 10])
        XCTAssertEqual(safe.segments[1].speed, 4)
        XCTAssertEqual(safe.segments[1].volume, 0)
        XCTAssertEqual(safe.zooms.count, 1)
        XCTAssertEqual(safe.zooms[0].scale, 5)
        XCTAssertEqual(safe.crop, CGRect(x: 0.5, y: 0, width: 0.5, height: 1))
        XCTAssertNil(EditList(segments: []).validated(sourceDuration: 10))
    }

    func testOlderDocumentsWithoutNewFieldsOpen() throws {
        let json = #"{"segments":[{"id":"\#(UUID().uuidString)","sourceStart":0,"sourceDuration":3}]}"#
        let edits = try JSONDecoder().decode(EditList.self, from: Data(json.utf8))
        XCTAssertEqual(edits.segments[0].volume, 1)
        XCTAssertEqual(edits.segments[0].speed, 1)
        XCTAssertTrue(edits.zooms.isEmpty)
        XCTAssertNil(edits.crop)
    }

    func testSnapping() {
        XCTAssertEqual(TimeSnap.snap(1.04, to: [0, 1, 2], within: 0.05).target, 1)
        XCTAssertNil(TimeSnap.snap(1.2, to: [0, 1, 2], within: 0.05).target)
    }
}

final class VideoEditingTests: TemporaryFolderTestCase {
    /// Four seconds at 30 fps. The left half gets brighter with time, the right half has fine text, and a tone plays
    /// from second 2 to 2.2.
    func movie(_ width: Int = 480, _ height: Int = 300, transform: CGAffineTransform? = nil, seconds: Double = 4) async throws -> URL {
        let file = folder.appending(path: "source-\(UUID().uuidString).mov")
        let writer = try AVAssetWriter(outputURL: file, fileType: .mov)
        let video = AVAssetWriterInput(mediaType: .video, outputSettings: [AVVideoCodecKey: AVVideoCodecType.h264, AVVideoWidthKey: width, AVVideoHeightKey: height,
            AVVideoColorPropertiesKey: [AVVideoColorPrimariesKey: AVVideoColorPrimaries_ITU_R_709_2, AVVideoTransferFunctionKey: AVVideoTransferFunction_IEC_sRGB, AVVideoYCbCrMatrixKey: AVVideoYCbCrMatrix_ITU_R_709_2],
            AVVideoCompressionPropertiesKey: [AVVideoAverageBitRateKey: 8_000_000]])
        if let transform { video.transform = transform }
        let adaptor = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: video, sourcePixelBufferAttributes: nil)
        let audio = AVAssetWriterInput(mediaType: .audio, outputSettings: [AVFormatIDKey: kAudioFormatMPEG4AAC, AVSampleRateKey: 48_000, AVNumberOfChannelsKey: 2, AVEncoderBitRateKey: 160_000])
        // Otherwise the writer holds one input back until the other one catches up, and this loop feeds them in turns.
        video.expectsMediaDataInRealTime = true
        audio.expectsMediaDataInRealTime = true
        writer.add(video)
        writer.add(audio)
        writer.startWriting()
        writer.startSession(atSourceTime: .zero)
        func wait(_ input: AVAssetWriterInput) async throws { while !input.isReadyForMoreMediaData { try await Task.sleep(for: .milliseconds(1)) } }
        for i in 0..<Int(seconds * 30) {
            let level = Self.level(Double(i) / 30, seconds)
            let frame = try Synthetic.buffer(width, height) { context in
                context.setFillColor(CGColor(gray: 1, alpha: 1))
                context.fill(CGRect(x: 0, y: 0, width: width, height: height))
                context.setFillColor(CGColor(srgbRed: level, green: level, blue: level, alpha: 1))
                context.fill(CGRect(x: 0, y: 0, width: width / 2, height: height))
                context.setFillColor(CGColor(srgbRed: 1, green: 0, blue: 0, alpha: 1))
                context.fill(CGRect(x: 0, y: 0, width: 40, height: 40))
                Synthetic.text("Ölçü 123", at: CGPoint(x: width / 2 + 10, y: 60), size: 18, in: context)
            }
            try await wait(video)
            XCTAssertTrue(adaptor.append(frame.buffer, withPresentationTime: CMTime(value: Int64(i), timescale: 30)))
            if i % 3 == 0 {
                try await wait(audio)
                let start = Double(i) / 30
                XCTAssertTrue(audio.append(try AudioMixer.sampleBuffer(AudioChunk(start: Int((start * 48_000).rounded()), samples: Self.samples(start, 4800)))))
            }
        }
        video.markAsFinished()
        audio.markAsFinished()
        await writer.finishWriting()
        XCTAssertEqual(writer.status, .completed)
        return file
    }

    static func level(_ time: Double, _ seconds: Double) -> Double { 0.1 + 0.8 * time / seconds }
    static func samples(_ start: Double, _ frames: Int) -> [Float] {
        (0..<frames).flatMap { i -> [Float] in
            let t = start + Double(i) / 48_000, value = t >= 2 && t < 2.2 ? Float(sin(t * 2 * .pi * 880) * 0.5) : 0
            return [value, value]
        }
    }

    func frames(_ url: URL) async throws -> [(time: Double, picture: Bitmap)] {
        let asset = AVURLAsset(url: url), reader = try AVAssetReader(asset: asset)
        let track = try await asset.loadTracks(withMediaType: .video)[0]
        let output = AVAssetReaderTrackOutput(track: track, outputSettings: [kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA])
        reader.add(output)
        reader.startReading()
        var result: [(Double, Bitmap)] = []
        while let sample = output.copyNextSampleBuffer() {
            guard let buffer = CMSampleBufferGetImageBuffer(sample) else { continue }
            result.append((CMSampleBufferGetPresentationTimeStamp(sample).seconds, try Synthetic.bitmap(PixelBuffer(buffer))))
        }
        return result
    }

    func sound(_ url: URL) async throws -> [Float] {
        let asset = AVURLAsset(url: url), reader = try AVAssetReader(asset: asset)
        let output = AVAssetReaderTrackOutput(track: try await asset.loadTracks(withMediaType: .audio)[0], outputSettings: AudioMixer.readerSettings)
        reader.add(output)
        reader.startReading()
        var result: [Float] = []
        while let sample = output.copyNextSampleBuffer() { if let chunk = AudioMixer.chunk(sample, offset: 0) { result += chunk.samples } }
        return result
    }

    func burst(_ samples: [Float]) -> (start: Double, end: Double)? {
        let loud = stride(from: 0, to: samples.count, by: 2).filter { abs(samples[$0]) > 0.1 }
        guard let first = loud.first, let last = loud.last else { return nil }
        return (Double(first / 2) / 48_000, Double(last / 2) / 48_000)
    }

    var fast: VideoExportOptions {
        var options = VideoExportOptions()
        options.codec = .h264
        options.framesPerSecond = 30
        return options
    }

    func testExportWithCutsAndSpeedKeepsPictureAndSoundTogether() async throws {
        let source = try await VideoSource(movie: movie())
        XCTAssertFalse(source.isLayered)
        XCTAssertEqual(source.duration, 4, accuracy: 0.05)
        var document = source.document
        // 0–1 normal, 1–1.5 removed, 1.5–4 at half and double speed around the tone.
        document.edits.segments = [EditSegment(sourceStart: 0, sourceDuration: 1), EditSegment(sourceStart: 1.5, sourceDuration: 1, speed: 0.5), EditSegment(sourceStart: 2.5, sourceDuration: 1.5, speed: 2)]
        let target = folder.appending(path: "cut.mp4"), seen = Values()
        try await VideoExporter(source: source, document: document, options: fast).export(to: target) { seen.add($0) }
        let result = try await frames(target)
        XCTAssertEqual(result.count, 113, accuracy: 2, "3.75 s at 30 fps")
        for frame in result {
            let expected = try XCTUnwrap(document.edits.resolve(min(frame.time, document.edits.duration))).source
            // One source frame is 0.0067 of brightness; compression adds a little.
            XCTAssertEqual(Double(frame.picture.color(x: 100, y: 200).red), Self.level(expected, 4), accuracy: 0.02, "at \(frame.time)")
        }
        // The tone starts at source 2.0 → 1 + 0.5 / 0.5 = 2.0 and lasts 0.4 s.
        let heard = try await sound(target), tone = try XCTUnwrap(burst(heard))
        XCTAssertEqual(tone.start, 2.0, accuracy: 0.04)
        XCTAssertEqual(tone.end, 2.4, accuracy: 0.05)
        XCTAssertEqual(seen.all.last, 1)
        XCTAssertEqual(seen.all, seen.all.sorted())
    }

    func testPitchVolumeAndMute() async throws {
        let source = try await VideoSource(movie: movie())
        var document = source.document
        document.edits.segments = [EditSegment(sourceStart: 1.5, sourceDuration: 1, speed: 0.5, volume: 0.5)]
        let slow = folder.appending(path: "slow.mp4")
        try await VideoExporter(source: source, document: document, options: fast).export(to: slow)
        let samples = try await sound(slow), tone = try XCTUnwrap(burst(samples))
        let part = Array(samples[Int((tone.start + 0.1) * 96_000)..<Int((tone.start + 0.3) * 96_000)])
        let crossings = stride(from: 2, to: part.count - 1, by: 2).filter { part[$0 - 2] < 0 && part[$0] >= 0 }.count
        XCTAssertEqual(Double(crossings) / 0.2, 880, accuracy: 25, "Slower, but not lower")
        XCTAssertEqual(part.map(abs).max() ?? 0, 0.25, accuracy: 0.07)
        document.edits.segments[0].isMuted = true
        let quiet = folder.appending(path: "quiet.mp4")
        try await VideoExporter(source: source, document: document, options: fast).export(to: quiet)
        let silence = try await sound(quiet)
        XCTAssertNil(burst(silence))
    }

    func testPreviewAndExportShowTheSameFrames() async throws {
        let source = try await VideoSource(movie: movie())
        var document = source.document
        document.style.framing = BackgroundStyle(fill: .gradient("strait"), padding: 30, cornerRadius: 10, shadow: 0.5)
        document.edits.crop = RecordingGeometry.alignedCrop(CGRect(x: 0.1, y: 0.1, width: 0.8, height: 0.8), pixels: source.pixelSize)
        document.edits.split(at: 1)
        document.edits.segments[1].speed = 2
        document.edits.addZoom(at: 0.5, length: 1.6, scale: 2, center: CGPoint(x: 0.8, y: 0.3))
        var options = fast
        options.quality = .high
        let exporter = VideoExporter(source: source, document: document, options: options), target = folder.appending(path: "same.mp4")
        try await exporter.export(to: target)
        let composition = try exporter.composition()
        let generator = AVAssetImageGenerator(asset: composition.composition)
        generator.videoComposition = composition.videoComposition
        generator.requestedTimeToleranceBefore = .zero
        generator.requestedTimeToleranceAfter = .zero
        let result = try await frames(target)
        for index in [0, 17, 20, 33, 45, 60, result.count - 1] {
            let shown = try await generator.image(at: CMTime(seconds: result[index].time, preferredTimescale: 60_000)).image
            XCTAssertEqual(shown.width, result[index].picture.width)
            XCTAssertLessThan(difference(try Bitmap(image: shown, colorSpace: Bitmap.sRGB), result[index].picture), 2.5, "frame \(index)")
            if index == 33 { keepImage(shown, as: "edit-preview.png"); keepImage(try XCTUnwrap(result[index].picture.makeImage()), as: "edit-export.png") }
        }
    }

    func testCropAndUnscaledExportCopyPixels() async throws {
        let file = try await movie(), source = try await VideoSource(movie: file)
        var document = source.document
        document.edits.crop = RecordingGeometry.alignedCrop(CGRect(x: 0.5, y: 0, width: 0.5, height: 0.5), pixels: source.pixelSize)
        let exporter = VideoExporter(source: source, document: document, options: fast)
        XCTAssertEqual(exporter.outputSize, CGSize(width: 240, height: 150))
        let composition = try exporter.composition(), original = try await frames(file)[0].picture
        let generator = AVAssetImageGenerator(asset: composition.composition)
        generator.videoComposition = composition.videoComposition
        let shown = try await generator.image(at: .zero).image, wanted = try XCTUnwrap(original.makeImage().cropping(to: CGRect(x: 240, y: 0, width: 240, height: 150)))
        XCTAssertLessThan(try difference(shown, wanted), 0.6)
    }

    func testRotatedMoviesAreShownUpright() async throws {
        // The red square sits in the stored top left corner.
        let corners: [(CGFloat, CGPoint)] = [(.pi / 2, CGPoint(x: 280, y: 20)), (.pi, CGPoint(x: 460, y: 280)), (-.pi / 2, CGPoint(x: 20, y: 460))]
        for (angle, corner) in corners {
            let source = try await VideoSource(movie: movie(transform: CGAffineTransform(rotationAngle: angle), seconds: 0.5))
            let composition = try VideoExporter(source: source, document: source.document, options: fast).composition()
            let generator = AVAssetImageGenerator(asset: composition.composition)
            generator.videoComposition = composition.videoComposition
            let shown = try Bitmap(image: try await generator.image(at: .zero).image, colorSpace: Bitmap.sRGB)
            XCTAssertEqual(shown.width > shown.height, angle == .pi)
            let color = shown.color(x: Int(corner.x), y: Int(corner.y))
            XCTAssertGreaterThan(color.red, 0.9, "\(angle)")
            XCTAssertLessThan(color.green, 0.15, "\(angle)")
        }
    }

    func testWaveformFollowsTheSound() async throws {
        let wave = try await Waveform.load(try await VideoSource(movie: try await movie()))
        let loaded = try XCTUnwrap(wave)
        XCTAssertFalse(loaded.isSilent)
        XCTAssertGreaterThan(loaded.peak(from: 2.05, to: 2.15), 0.4, "The tone sits where it is heard")
        XCTAssertLessThan(loaded.peak(from: 0, to: 1.8), 0.02)
        XCTAssertLessThan(loaded.peak(from: 2.4, to: 4), 0.02)
        XCTAssertEqual(loaded.peak(from: 1000, to: 1001), 0, "Nothing outside the video")
        XCTAssertTrue(Waveform(peaks: [0, 0]).isSilent)
        XCTAssertEqual(Waveform(peaks: [0.1, 0.9, 0.2]).peak(from: 0, to: 0.02), 0.9)
    }

    func testGIFExportAndSizeEstimate() async throws {
        let source = try await VideoSource(movie: movie())
        var document = source.document
        document.edits.segments[0].speed = 2
        var options = VideoExportOptions()
        options.format = .gif
        options.gifMaxWidth = 240
        options.gifFramesPerSecond = 10
        let target = folder.appending(path: "edit.gif"), exporter = VideoExporter(source: source, document: document, options: options)
        try await exporter.export(to: target)
        let image = try XCTUnwrap(CGImageSourceCreateWithURL(target as CFURL, nil))
        XCTAssertEqual(CGImageSourceGetCount(image), 20, accuracy: 1)
        XCTAssertEqual(CGImageSourceCreateImageAtIndex(image, 0, nil)?.width, 240)
        let estimate = try await exporter.estimatedBytes(in: folder), real = try XCTUnwrap(target.resourceValues(forKeys: [.fileSizeKey]).fileSize)
        XCTAssertEqual(Double(estimate) / Double(real), 1, accuracy: 0.35)
    }

    func testCancelLeavesNothingBehindAndKeepsTheOldFile() async throws {
        let source = try await VideoSource(movie: movie()), target = folder.appending(path: "old.mp4")
        try Data("old".utf8).write(to: target)
        let before = try FileManager.default.contentsOfDirectory(atPath: folder.path).sorted()
        let task = Task { [fast] in try await VideoExporter(source: source, document: source.document, options: fast).export(to: target) }
        try await Task.sleep(for: .milliseconds(30))
        task.cancel()
        do {
            try await task.value
            XCTFail("Should have been cancelled")
        } catch { XCTAssertEqual(error as? KadrajError, .cancelled) }
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: folder.path).sorted(), before)
        XCTAssertEqual(try Data(contentsOf: target), Data("old".utf8))
    }

    func testProjectRoundTripAndForeignFiles() async throws {
        let file = try await movie(seconds: 1), source = try await VideoSource(movie: file), store = VideoProjectStore(folder: folder.appending(path: "project"))
        XCTAssertNil(try store.load(for: source))
        var document = source.document
        document.edits.split(at: 0.5)
        document.edits.addZoom(at: 0.2)
        document.edits.crop = CGRect(x: 0, y: 0, width: 0.5, height: 1)
        try store.save(document)
        XCTAssertEqual(try store.load(for: source)?.edits, document.edits)
        let id = UUID()
        try store.saveImage(Synthetic.solid(8, 8, RGBAColor(hex: 0xFF0000)), id: id)
        XCTAssertEqual(store.image(id)?.width, 8)
        try store.reset()
        XCTAssertNil(try store.load(for: source))
        do {
            let text = folder.appending(path: "fake.mp4")
            try Data("not a movie".utf8).write(to: text)
            _ = try await VideoSource(movie: text)
            XCTFail("Not a movie")
        } catch { XCTAssertEqual(error as? KadrajError, .fileNotReadable) }
        XCTAssertNotEqual(VideoSource.projectKey(for: file), VideoSource.projectKey(for: folder))
    }

    private final class Values: @unchecked Sendable {
        private let lock = NSLock()
        private var stored: [Double] = []
        func add(_ value: Double) { lock.withLock { stored.append(value) } }
        var all: [Double] { lock.withLock { stored } }
    }
}
