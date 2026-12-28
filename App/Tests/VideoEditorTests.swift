import AppKit
import AVFoundation
import KadrajCore
import XCTest
@testable import Kadraj

@MainActor
final class VideoEditorTests: XCTestCase {
    private var app: AppController { TestApp.shared }
    private static var recording: SyntheticRecording.Result?
    private var item: CaptureItem?

    override func setUp() async throws {
        app.settings.value.history.enabled = true
        app.settings.value.videoExport = VideoExportOptions()
        TestApp.cleanUp()
    }

    override func tearDown() async throws {
        for editor in app.windows.videoEditors { editor.close() }
        if let item { await app.library.delete(item) }
        item = nil
        TestApp.cleanUp()
    }

    /// Copies of one synthetic recording, because making it takes a moment.
    private func files() async throws -> (movie: URL, layers: URL) {
        if Self.recording == nil {
            Self.recording = try await SyntheticRecording.make(in: Brand.supportFolder.appending(path: "Fixture"), size: CGSize(width: 480, height: 300), scale: 2, seconds: 6, framesPerSecond: 30)
        }
        let made = try XCTUnwrap(Self.recording), base = made.movie.deletingLastPathComponent().appending(path: UUID().uuidString)
        let movie = base.appendingPathExtension("mp4"), layers = base.appendingPathExtension(RecordingPackage.fileExtension)
        try FileManager.default.copyItem(at: made.movie, to: movie)
        try FileManager.default.copyItem(at: made.layers, to: layers)
        return (movie, layers)
    }

    private func open(layered: Bool = true) async throws -> VideoEditorWindowController {
        let files = try await files()
        let item = try await app.library.addRecording(files.movie, kind: .recording, scale: 2, layers: layered ? files.layers : nil)
        if !layered { try FileManager.default.removeItem(at: files.layers) }
        self.item = item
        app.editVideo(item)
        await TestApp.wait(15, "the editor") { self.app.windows.videoEditors.first?.model.isReady == true }
        return try XCTUnwrap(app.windows.videoEditors.first)
    }

    private func settle(_ model: VideoEditorModel) async { await TestApp.wait(15, "the preview") { model.player.isIdle && model.player.composition?.renderer.document.edits.pieces == model.edits.pieces } }

    private func timeline(_ editor: VideoEditorWindowController) throws -> TimelineContent {
        func find(_ view: NSView) -> TimelineContent? { view as? TimelineContent ?? view.subviews.lazy.compactMap(find).first }
        editor.window?.layoutIfNeeded()
        return try XCTUnwrap(editor.window?.contentView.flatMap(find))
    }

    private func key(_ characters: String, _ code: UInt16, _ flags: NSEvent.ModifierFlags = []) throws -> NSEvent {
        try XCTUnwrap(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: flags, timestamp: 0, windowNumber: 0, context: nil, characters: characters, charactersIgnoringModifiers: characters, isARepeat: false, keyCode: code))
    }

    // MARK: Window

    func testBarAndUndoReachTheEditor() async throws {
        let editor = try await open(), window = try XCTUnwrap(editor.window), content = try XCTUnwrap(window.contentView), frame = try XCTUnwrap(content.superview)
        window.layoutIfNeeded()
        for x in stride(from: 90.0, to: Double(frame.bounds.width) - 12, by: 10) {
            let hit = frame.hitTest(CGPoint(x: x, y: Double(frame.bounds.height) - 26))
            XCTAssertEqual(hit?.isDescendant(of: content), true, "\(x)")
            XCTAssertEqual(hit?.mouseDownCanMoveWindow, false, "\(x)")
            XCTAssertTrue(WindowTests.belongsToBar(hit, content), "\(x) belongs to \(hit.map { "\(type(of: $0)) \($0.frame)" } ?? "nothing")")
        }
        let model = editor.model
        model.seek(to: 2, exact: true)
        model.split()
        XCTAssertTrue(model.history.canUndo)
        XCTAssertEqual(window.firstResponder?.tryToPerform(#selector(ContentWindow.undoCommand(_:)), with: nil), true)
        XCTAssertFalse(model.history.canUndo)
        // In full screen nothing may lie on top of the bar.
        editor.windowWillEnterFullScreen(Notification(name: NSWindow.willEnterFullScreenNotification))
        XCTAssertEqual(window.toolbar?.isVisible, false)
        editor.windowWillExitFullScreen(Notification(name: NSWindow.willExitFullScreenNotification))
        XCTAssertEqual(window.toolbar?.isVisible, true)
    }

    // MARK: Opening

    func testLayeredAndFlatRecordingsOpen() async throws {
        let editor = try await open()
        XCTAssertTrue(editor.model.source.isLayered)
        XCTAssertFalse(editor.model.hasChanges)
        XCTAssertEqual(editor.model.duration, 6, accuracy: 0.1)
        // A second request brings the same window forward.
        app.editVideo(try XCTUnwrap(item))
        try await Task.sleep(for: .milliseconds(200))
        XCTAssertEqual(app.windows.videoEditors.count, 1)
        editor.close()
        await app.library.delete(try XCTUnwrap(item))
        let flat = try await open(layered: false)
        XCTAssertFalse(flat.model.source.isLayered)
        XCTAssertEqual(flat.model.source.pixelSize, CGSize(width: 960, height: 600))
        await TestApp.wait(10, "the waveform") { flat.model.waveform != nil }
        XCTAssertEqual(flat.model.waveform?.isSilent, false)
    }

    func testMovieFilesOpenAndDeletingClosesTheEditor() async throws {
        let files = try await files()
        app.open([files.movie])
        await TestApp.wait(15, "the editor") { self.app.windows.videoEditors.first?.model.isReady == true }
        let editor = try XCTUnwrap(app.windows.videoEditors.first)
        XCTAssertNil(editor.model.itemID)
        editor.close()
        XCTAssertTrue(app.windows.videoEditors.isEmpty)
        _ = try await open()
        await app.library.delete(try XCTUnwrap(item))
        await TestApp.wait { self.app.windows.videoEditors.isEmpty }
    }

    func testCardsOfferEditing() async throws {
        let files = try await files()
        let item = try await app.library.addRecording(files.movie, kind: .recording, scale: 2, layers: files.layers)
        self.item = item
        XCTAssertTrue(item.isEditableVideo)
        let card = app.cards.show(item, displayID: nil)
        app.cards.perform(.edit, on: card)
        await TestApp.wait(15, "the editor") { self.app.windows.videoEditors.first?.model.isReady == true }
        XCTAssertTrue(app.cards.cards.isEmpty)
    }

    // MARK: Editing

    func testKeysSplitDeleteAndUndo() async throws {
        let editor = try await open(), model = editor.model
        model.seek(to: 2, exact: true)
        XCTAssertTrue(editor.handle(try key("s", 1)))
        model.seek(to: 4, exact: true)
        XCTAssertTrue(editor.handle(try key("s", 1)))
        XCTAssertEqual(model.edits.segments.count, 3)
        model.selection = .section(model.edits.segments[1].id)
        XCTAssertTrue(editor.handle(try key("\u{7F}", 51)))
        XCTAssertEqual(model.duration, 4, accuracy: 0.1)
        XCTAssertEqual(model.time, 2, accuracy: 0.05, "The playhead waits at the cut")
        await settle(model)
        XCTAssertEqual(model.player.time, 2, accuracy: 0.05)
        model.seek(to: 3, exact: true)
        model.undo()
        XCTAssertEqual(model.time, 5, accuracy: 0.05, "Stays on the same picture although the video became longer")
        await settle(model)
        XCTAssertEqual(model.player.time, 5, accuracy: 0.05)
        model.redo()
        XCTAssertEqual(model.edits.segments.count, 2)
        for _ in 0..<3 { model.undo() }
        XCTAssertFalse(model.hasChanges)
        // Commands stay with the menu.
        XCTAssertFalse(editor.handle(try key("z", 6, .command)))
        model.seek(to: 1, exact: true)
        XCTAssertTrue(editor.handle(try key("i", 34)))
        XCTAssertEqual(model.duration, 5, accuracy: 0.1)
        XCTAssertEqual(model.time, 0, accuracy: 0.01)
        XCTAssertTrue(editor.handle(try key("m", 46)))
        XCTAssertEqual(model.edits.segments.first?.gain, 0)
    }

    func testPlayingAndStepping() async throws {
        let editor = try await open(), model = editor.model
        await settle(model)
        XCTAssertTrue(editor.handle(try key(" ", 49)))
        await TestApp.wait(10, "playback") { model.time > 0.4 }
        XCTAssertTrue(model.isPlaying)
        // A change in the middle of playback goes on playing.
        model.editStyle { $0.pointerSize = 2 }
        await TestApp.wait(10, "more playback") { model.time > 1 }
        XCTAssertTrue(model.isPlaying)
        XCTAssertTrue(editor.handle(try key(" ", 49)))
        XCTAssertFalse(model.isPlaying)
        model.seek(to: 1, exact: true)
        XCTAssertTrue(editor.handle(try key("", 124)))
        XCTAssertEqual(model.time, 1 + model.frameDuration, accuracy: 1e-6)
        model.seek(to: 5.8, exact: true)
        await settle(model)
        model.togglePlay()
        await TestApp.wait(10, "the end") { !model.isPlaying }
        XCTAssertEqual(model.time, model.duration, accuracy: 0.01)
    }

    func testTimelineTrimsMovesAndSnaps() async throws {
        let editor = try await open(), model = editor.model, line = try timeline(editor)
        func at(_ time: Double, _ y: CGFloat) -> CGPoint { CGPoint(x: line.x(time), y: y) }
        let track = TimelineContent.track.midY, lane = TimelineContent.zoomLane.midY
        // Scrubbing.
        line.press(at: at(3, 5))
        line.move(to: at(1, 5))
        line.release()
        XCTAssertEqual(model.time, 1, accuracy: 0.02)
        // Trimming the end snaps to the playhead.
        model.seek(to: 5, exact: true)
        line.press(at: at(model.duration, track))
        line.move(to: at(5.02, track))
        XCTAssertEqual(model.duration, 5, accuracy: 1e-6)
        line.move(to: at(5.02, track), flags: .command)
        XCTAssertGreaterThan(model.duration, 5.005)
        line.move(to: at(5, track))
        line.release()
        XCTAssertEqual(model.duration, 5, accuracy: 1e-6)
        await settle(model)
        // The whole drag is one step.
        model.undo()
        XCTAssertFalse(model.hasChanges)
        await settle(model)
        // Trimming the start.
        line.press(at: at(0, track))
        line.move(to: at(1.5, track), flags: .command)
        line.release()
        XCTAssertEqual(try XCTUnwrap(model.edits.segments.first).sourceStart, 1.5, accuracy: 0.05)
        XCTAssertEqual(model.time, 0, accuracy: 1e-6)
        model.undo()
        // Moving a zoom.
        model.seek(to: 1, exact: true)
        model.addZoom()
        let before = try XCTUnwrap(model.edits.zooms.first)
        line.press(at: at((before.start + before.end) / 2, lane))
        line.move(to: at((before.start + before.end) / 2 + 1.2, lane), flags: .command)
        line.release()
        let moved = try XCTUnwrap(model.edits.zooms.first)
        XCTAssertEqual(moved.start, before.start + 1.2, accuracy: 0.02)
        XCTAssertEqual(moved.end - moved.start, before.end - before.start, accuracy: 1e-6)
        line.press(at: at(moved.end, lane))
        line.move(to: at(moved.end - 0.7, lane), flags: .command)
        line.release()
        XCTAssertEqual(try XCTUnwrap(model.edits.zooms.first).end, moved.end - 0.7, accuracy: 0.05)
        XCTAssertEqual(line.accessibilityChildren()?.count, 3, "Playhead, section and zoom")
    }

    func testCropWithKeys() async throws {
        let editor = try await open(), model = editor.model
        XCTAssertTrue(editor.handle(try key("c", 8)))
        model.cropAspect = .square
        XCTAssertEqual(try XCTUnwrap(model.cropping?.rect).width, 600, accuracy: 1)
        XCTAssertTrue(editor.handle(try key("", 123)))
        XCTAssertTrue(editor.handle(try key("\r", 36)))
        XCTAssertNil(model.cropping)
        XCTAssertEqual(model.croppedAspect, 1, accuracy: 0.01)
        await TestApp.wait(10, "the cropped preview") { model.player.composition?.videoComposition.renderSize == CGSize(width: 600, height: 600) }
        XCTAssertTrue(editor.handle(try key("c", 8)))
        XCTAssertTrue(editor.handle(try key("\u{1B}", 53)))
        XCTAssertEqual(model.croppedAspect, 1, accuracy: 0.01, "Esc keeps the crop from before")
        model.undo()
        XCTAssertNil(model.edits.crop)
    }

    // MARK: Saving

    func testEditsSurviveClosing() async throws {
        let editor = try await open(), original = editor.model.source.url, size = DiskSpace.size(of: original)
        editor.model.seek(to: 2, exact: true)
        editor.model.split()
        editor.model.updateSection { $0.speed = 2 }
        editor.model.editStyle { $0.pointer = .hidden }
        let saved = await editor.confirmClose()
        XCTAssertTrue(saved)
        XCTAssertEqual(editor.model.saveState, .saved)
        let edits = editor.model.edits
        editor.close()
        app.editVideo(try XCTUnwrap(item))
        await TestApp.wait(15, "the editor") { self.app.windows.videoEditors.first?.model.isReady == true }
        let again = try XCTUnwrap(app.windows.videoEditors.first).model
        XCTAssertEqual(again.edits, edits)
        XCTAssertEqual(again.style.pointer, .hidden)
        XCTAssertEqual(DiskSpace.size(of: original), size, "The recording itself is never written to")
        again.startOver()
        XCTAssertFalse(again.hasChanges)
        again.undo()
        XCTAssertEqual(again.edits, edits)
    }

    func testFailedSavingIsShownAndKeepsTheEdits() async throws {
        let editor = try await open(), model = editor.model, folder = model.store.folder
        try FileManager.default.setAttributes([.posixPermissions: 0o500], ofItemAtPath: folder.path)
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: folder.path) }
        model.toggleMute()
        let worked = await model.save()
        XCTAssertFalse(worked)
        if case .failed(let reason) = model.saveState { XCTAssertFalse(reason.isEmpty) } else { XCTFail("not reported") }
        XCTAssertTrue(app.windows.hasUnsavedEditors)
        XCTAssertEqual(model.edits.segments.first?.isMuted, true)
        try FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: folder.path)
        let retried = await model.save()
        XCTAssertTrue(retried)
        XCTAssertFalse(app.windows.hasUnsavedEditors)
    }

    // MARK: Exporting

    private func exporter(_ model: VideoEditorModel) throws -> VideoExportModel {
        let export = VideoExportModel(editor: model), folder = Brand.supportFolder.appending(path: "Exports-\(UUID().uuidString)")
        export.folder = folder
        addTeardownBlock { try? FileManager.default.removeItem(at: folder) }
        return export
    }

    private func picture(_ asset: AVAsset, _ composition: AVVideoComposition?, at time: Double) async throws -> CGImage {
        nonisolated(unsafe) let generator = AVAssetImageGenerator(asset: asset)
        generator.videoComposition = composition
        generator.requestedTimeToleranceBefore = .zero
        generator.requestedTimeToleranceAfter = .zero
        return try await generator.image(at: EditTime.media(time)).image
    }

    func testExportMatchesThePreview() async throws {
        let editor = try await open(), model = editor.model
        model.seek(to: 2, exact: true)
        model.split()
        model.updateSection { $0.speed = 2 }
        model.seek(to: 1, exact: true)
        model.addZoom()
        model.setBackground { $0.fill = .gradient("strait") }
        await settle(model)
        await TestApp.wait { model.player.composition?.renderer.document == model.document }
        let export = try exporter(model)
        export.start()
        await TestApp.wait(40, "the export") { if case .done = export.phase { true } else { false } }
        guard case .done(let file) = export.phase else { return XCTFail("\(export.phase)") }
        let result = AVURLAsset(url: file), length = try await result.load(.duration).seconds
        XCTAssertEqual(length, model.duration, accuracy: 0.05)
        let shown = try XCTUnwrap(model.player.composition)
        for time in [0.5, 2.0, 3.2] {
            // The preview draws any moment, a file only has whole frames: compare at the moment the frame stands for.
            let frame = (time * 30).rounded() / 30
            let one = try await picture(shown.composition, shown.videoComposition, at: frame), two = try await picture(result, nil, at: frame + 1.0 / 90)
            XCTAssertEqual(one.width, two.width)
            XCTAssertLessThan(try difference(one, two), 1.5, "at \(time)")
        }
    }

    /// Mean difference of all colour values, 0 to 255.
    private func difference(_ a: CGImage, _ b: CGImage) throws -> Double {
        func bytes(_ image: CGImage) throws -> [UInt8] {
            var data = [UInt8](repeating: 0, count: 480 * 300 * 4)
            let context = try XCTUnwrap(CGContext(data: &data, width: 480, height: 300, bitsPerComponent: 8, bytesPerRow: 480 * 4, space: CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
            context.draw(image, in: CGRect(x: 0, y: 0, width: 480, height: 300))
            return data
        }
        let one = try bytes(a), two = try bytes(b)
        return Double(zip(one, two).reduce(0) { $0 + abs(Int($1.0) - Int($1.1)) }) / Double(one.count)
    }

    func testCancelledExportLeavesNothing() async throws {
        let editor = try await open(), export = try exporter(editor.model)
        export.start()
        await TestApp.wait(20, "progress") { if case .exporting(let value) = export.phase { value > 0.05 } else { export.phase != .options } }
        await export.cancelAndWait()
        XCTAssertEqual(export.phase, .options)
        XCTAssertEqual((try? FileManager.default.contentsOfDirectory(atPath: export.folder.path)) ?? [], [])
    }

    func testEstimateIsCloseForScreenContent() async throws {
        let folder = Brand.supportFolder.appending(path: "Estimate")
        defer { try? FileManager.default.removeItem(at: folder) }
        let made = try await SyntheticRecording.make(in: folder, seconds: 14), source = try await VideoSource(package: made.layers, url: made.movie)
        for format in [RecordingFormat.mp4, .gif] {
            var document = source.document, options = VideoExportOptions()
            options.format = format
            document.edits.addZoom(at: 5)
            let exporter = VideoExporter(source: source, document: document, options: options), file = folder.appending(path: "out.\(options.fileExtension)")
            let began = Date(), estimate = try await exporter.estimatedBytes(in: folder), took = Date().timeIntervalSince(began)
            try await exporter.export(to: file)
            let real = DiskSpace.size(of: file)
            print("ESTIMATE \(format) \(estimate) real \(real) in \(took) s, export \(Date().timeIntervalSince(began) - took) s")
            XCTAssertEqual(Double(estimate) / Double(real), 1, accuracy: 0.35)
        }
    }

    func testFullDiskIsNoticedBeforeExporting() async throws {
        let editor = try await open(), export = try exporter(editor.model)
        export.freeSpace = { _ in 1_000_000 }
        export.measure()
        await TestApp.wait(20, "the estimate") { export.estimate != nil }
        XCTAssertTrue(export.lacksSpace)
        export.start()
        XCTAssertEqual(export.phase, .options, "Does not start what cannot finish")
        export.freeSpace = { _ in 10_000_000_000 }
        export.start()
        XCTAssertTrue(export.isRunning)
        await export.cancelAndWait()
    }

    // MARK: From the recorder

    func testRecorderKeepsLayersOnlyWhenAsked() async throws {
        app.recorder.makeSource = { (try? SyntheticScreenSource.make(pixels: CGSize(width: 640, height: 480))) ?? SyntheticScreenSource(frames: []) }
        for keeps in [true, false] {
            app.settings.value.recording = RecordingSettings()
            app.settings.value.recording.countdown = 0
            app.settings.value.recording.systemAudio = false
            app.settings.value.recording.keepEditable = keeps
            let display = try XCTUnwrap(DisplayLayout.current.displays.first)
            app.recorder.start(.area(display, CGRect(x: 100, y: 100, width: 640 / display.scale, height: 480 / display.scale), image: nil))
            await TestApp.wait(10, "recording") { self.app.recorder.phase == .recording }
            try await Task.sleep(for: .seconds(1))
            app.recorder.stop()
            await TestApp.wait(20, "the card") { !self.app.recorder.isActive && !self.app.cards.cards.isEmpty }
            let made = try XCTUnwrap(app.cards.cards.first).item
            XCTAssertEqual(app.library.package(for: made) != nil, keeps)
            XCTAssertTrue(made.isEditableVideo)
            await app.library.delete(made)
            app.cards.closeAll()
        }
        let left = (try? FileManager.default.contentsOfDirectory(atPath: Brand.workFolder.path)) ?? []
        XCTAssertFalse(left.contains { $0.hasSuffix(RecordingPackage.fileExtension) }, "\(left)")
    }

    // MARK: Smoothness

    func testScrubbingAndTimelineStaySmooth() async throws {
        // As large as a recording of a whole Retina screen gets.
        let folder = Brand.supportFolder.appending(path: "Large")
        defer { try? FileManager.default.removeItem(at: folder) }
        let made = try await SyntheticRecording.make(in: folder, size: CGSize(width: 1512, height: 982), scale: 2, seconds: 6)
        let item = try await app.library.addRecording(made.movie, kind: .recording, scale: 2, layers: made.layers)
        self.item = item
        app.editVideo(item)
        await TestApp.wait(15, "the editor") { self.app.windows.videoEditors.first?.model.isReady == true }
        let editor = try XCTUnwrap(app.windows.videoEditors.first), model = editor.model, line = try timeline(editor)
        for time in stride(from: 0.6, to: 5.6, by: 0.6) {
            model.seek(to: time, exact: true)
            model.split()
        }
        await settle(model)
        line.refreshTimes = []
        for step in 0..<240 {
            model.timelineZoom = Double(step % 120) / 120
            if step % 8 == 0 { try await Task.sleep(for: .milliseconds(4)) }
        }
        let draws = line.refreshTimes.sorted()
        model.timelineZoom = 0
        let already = model.player.seekTimes.count
        for step in 0..<180 {
            model.seek(to: Double(step) / 180 * model.duration, exact: false)
            try await Task.sleep(for: .milliseconds(16))
        }
        await settle(model)
        let seeks = model.player.seekTimes.dropFirst(already).sorted()
        func ms(_ values: [Double], _ p: Double) -> String { String(format: "%.2f", (values.isEmpty ? 0 : values[min(values.count - 1, Int(Double(values.count) * p))]) * 1000) }
        print("timeline redraw ms: median \(ms(draws, 0.5)) p95 \(ms(draws, 0.95)) worst \(ms(draws, 1)) (\(draws.count))")
        print("scrub seek ms: median \(ms(Array(seeks), 0.5)) p95 \(ms(Array(seeks), 0.95)) worst \(ms(Array(seeks), 1)) (\(seeks.count) of 180 moves)")
        // Shared build machines are too uneven to judge speed.
        if ProcessInfo.processInfo.environment["CI"] == nil { XCTAssertLessThan(draws[draws.count / 2], 0.008) }
        XCTAssertGreaterThan(seeks.count, 60)
    }
}
