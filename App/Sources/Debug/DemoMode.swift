import AppKit
import KadrajCore
@preconcurrency import ScreenCaptureKit
import SwiftUI

/// Debug builds can render every important screen on an invented desktop:
/// `Kadraj --demo <folder> [--only name] [-AppleLanguages "(tr)"]`. See `scripts/screenshots.sh`.
enum DemoMode {
    static func runIfRequested() -> Bool {
        #if DEBUG
        let arguments = CommandLine.arguments
        guard let index = arguments.firstIndex(of: "--demo"), arguments.indices.contains(index + 1) else { return false }
        let only = arguments.firstIndex(of: "--only").flatMap { arguments.indices.contains($0 + 1) ? arguments[$0 + 1] : nil }
        let demo = DemoRunner(folder: URL(fileURLWithPath: arguments[index + 1]), only: only)
        Task {
            do { try await demo.run() } catch { print("demo failed: \(error)") }
            exit(0)
        }
        return true
        #else
        return false
        #endif
    }
}

#if DEBUG
final class DemoRunner {
    private let folder: URL
    private let only: String?
    private let app = AppController.shared
    private var backdrop: NSWindow?
    private var theme = "light"

    init(folder: URL, only: String?) {
        self.folder = folder
        self.only = only
    }

    func run() async throws {
        setvbuf(stdout, nil, _IONBF, 0)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        app.useCapturer(SyntheticDesktop())
        let repository = URL(string: "https://github.com/kadraj/Kadraj")!
        app.useUpdater(Updater(app: app, repository: repository) { _ in
            Data(#"{"tag_name": "v1.1.0", "html_url": "https://github.com/kadraj/Kadraj/releases/tag/v1.1.0", "assets": []}"#.utf8)
        })
        app.settings.value.general.playSounds = false
        app.settings.value.recording.countdown = 0
        app.settings.value.shortcuts = ShortcutMap([:])
        app.start()
        app.settings.value.shortcuts = .defaults
        HotKeyCenter.shared.suspend()
        NSApp.setActivationPolicy(.accessory)
        guard let screen = NSScreen.screens.first else { return }
        let window = NSWindow(contentRect: screen.frame, styleMask: .borderless, backing: .buffered, defer: false)
        window.contentView = NSView()
        window.contentView?.wantsLayer = true
        window.contentView?.layer?.contents = try SyntheticDesktop.desktop(screen.frame.size, scale: screen.backingScaleFactor)
        window.isReleasedWhenClosed = false
        // Behind everything else, so somebody can go on working meanwhile. Captures of single windows do not mind.
        window.level = NSWindow.Level(Int(CGWindowLevelForKey(.desktopIconWindow)) + 1)
        window.ignoresMouseEvents = true
        window.orderFrontRegardless()
        backdrop = window
        try await fillHistory()
        for (name, appearance) in [("light", NSAppearance.Name.aqua), ("dark", .darkAqua)] {
            theme = name
            NSApp.appearance = NSAppearance(named: appearance)
            try await scenes(screen)
        }
    }

    private func wants(_ name: String) -> Bool { only.map { name.hasPrefix($0) } ?? true }
    private func pause(_ seconds: Double = 0.5) async { try? await Task.sleep(for: .seconds(seconds)) }

    /// Captures only this app's windows, which macOS allows without the Screen Recording permission.
    private func shoot(_ name: String, _ windows: [NSWindow?], area: CGRect? = nil) async throws {
        await pause(0.35)
        let content = try await SCShareableContent.currentProcess, ids = Set(windows.compactMap { $0?.captureID })
        // Windows open on the display somebody is using, which need not be the first one.
        let home = area.flatMap { area in NSScreen.screens.first { $0.frame.contains(area.center) } } ?? NSScreen.screens.first
        guard let screen = home, let display = content.displays.first(where: { $0.displayID == screen.displayID }) else { return }
        let filter = SCContentFilter(display: display, including: content.windows.filter { ids.contains($0.windowID) }), configuration = SCStreamConfiguration()
        let rect = area.map { DisplayLayout.current.local($0.intersection(screen.frame), in: DisplayInfo(id: screen.displayID, frame: screen.frame, scale: screen.backingScaleFactor)) } ?? CGRect(origin: .zero, size: screen.frame.size)
        configuration.sourceRect = rect
        configuration.width = Int(rect.width * screen.backingScaleFactor)
        configuration.height = Int(rect.height * screen.backingScaleFactor)
        configuration.showsCursor = false
        configuration.captureResolution = .best
        let image = try await SCScreenshotManager.captureImage(contentFilter: filter, configuration: configuration)
        try ImageExporter.write(image, options: .init(format: .png, scale: screen.backingScaleFactor), to: folder.appending(path: "\(name)-\(theme).png"))
        print("shot \(name)-\(theme)")
    }

    private func panels() -> [NSWindow] { NSApp.windows.filter { $0.isVisible && $0 is FloatingPanel } }

    private func fillHistory() async throws {
        guard let store = app.library.store, try await store.usage().count == 0, let display = DisplayLayout.current.displays.first else { return }
        let desktop = SyntheticDesktop(), kinds: [(CaptureKind, SendableImage, String)] = [
            (.screenshot, try await desktop.window(9001).image, "Notes"), (.screenshot, try await desktop.window(9002).image, "Charts"),
            (.screenshot, SendableImage(try SyntheticDesktop.desktop(display.frame.size, scale: 2)), "Finder"),
            (.scrolling, SendableImage(try SyntheticDesktop.article(width: 500, height: 2400, scale: 2)), "Reader"),
            (.screenshot, try await desktop.region(CGRect(x: 230, y: 220, width: 520, height: 260), display: display.id, options: .init()), "Notes"),
            (.screenshot, try await desktop.region(CGRect(x: 760, y: 380, width: 480, height: 400), display: display.id, options: .init()), "Charts")
        ]
        for (kind, image, name) in kinds { _ = try await app.library.add(image, kind: kind, scale: 2, app: name).ready() }
    }

    private func scenes(_ screen: NSScreen) async throws {
        let size = screen.frame.size, frames = SyntheticDesktop.windowFrames(in: size)
        app.settings.value.capture.lastArea = RememberedArea(displayID: screen.displayID, rect: frames[1].insetBy(dx: -24, dy: -24))
        if wants("overlay-area") {
            app.overlay.begin(OverlayRequest(mode: .area)) { _ in }
            await pause()
            let view = app.overlay.views[0]
            view.press(at: CGPoint(x: frames[0].minX - 18, y: frames[0].minY - 18))
            view.drag(to: CGPoint(x: frames[0].maxX - 60, y: frames[0].maxY - 120))
            try await shoot("overlay-area", app.overlay.panels)
            app.overlay.cancel()
        }
        if wants("overlay-window") {
            app.overlay.begin(OverlayRequest(mode: .window)) { _ in }
            await pause()
            app.overlay.views[0].pointerMoved(to: frames[1].center)
            try await shoot("overlay-window", app.overlay.panels)
            app.overlay.cancel()
        }
        if wants("overlay-color") {
            app.overlay.begin(OverlayRequest(mode: .color)) { _ in }
            await pause()
            app.overlay.views[0].pointerMoved(to: CGPoint(x: frames[1].minX + frames[1].width * 0.77, y: frames[1].midY + 40))
            try await shoot("overlay-color", app.overlay.panels)
            app.overlay.cancel()
        }
        if wants("measure") {
            app.settings.value.measure = MeasureSettings()
            app.measure.begin()
            await pause(0.8)
            if let view = app.measure.views.first {
                let heading = CGPoint(x: frames[0].minX + 300, y: frames[0].minY + 330)
                view.pointerMoved(to: heading)
                try await shoot("measure", app.measure.panels)
                view.press(at: CGPoint(x: frames[1].minX - 3, y: frames[1].minY + 3))
                view.drag(to: CGPoint(x: frames[1].maxX + 3, y: frames[1].maxY - 2))
                view.release(at: CGPoint(x: frames[1].maxX + 3, y: frames[1].maxY - 2))
                view.press(at: CGPoint(x: frames[0].minX + 34, y: frames[0].minY + 120))
                view.drag(to: CGPoint(x: frames[0].minX + 304, y: frames[0].minY + 122), flags: .shift)
                view.release(at: CGPoint(x: frames[0].minX + 304, y: frames[0].minY + 122), flags: .shift)
                view.pointerMoved(to: CGPoint(x: frames[1].minX + frames[1].width * 0.77, y: frames[1].midY + 60))
                try await shoot("measure-kept", app.measure.panels)
                // Along the edges, around the toolbar and on top of each other.
                view.clear()
                let w = view.bounds.width, h = view.bounds.height
                for area in [CGRect(x: 0, y: 0, width: 210, height: 90), CGRect(x: w - 160, y: h - 130, width: 160, height: 130), CGRect(x: w / 2 - 200, y: h - 190, width: 400, height: 120), CGRect(x: w / 2 - 150, y: h - 260, width: 300, height: 100), CGRect(x: 0, y: h - 40, width: 300, height: 40)] {
                    view.press(at: area.origin)
                    view.drag(to: CGPoint(x: area.maxX, y: area.maxY), flags: .command)
                    view.release(at: CGPoint(x: area.maxX, y: area.maxY), flags: .command)
                }
                view.pointerMoved(to: CGPoint(x: w * 0.72, y: 60))
                await pause(0.4)
                try await shoot("measure-edges", app.measure.panels)
            }
            app.measure.end()
        }
        if wants("overlay-all") {
            app.capture.begin(.area, adjustable: true)
            await pause()
            let view = app.overlay.views[0], area = frames[1].insetBy(dx: -24, dy: -24)
            view.press(at: area.origin)
            view.drag(to: CGPoint(x: area.maxX, y: area.maxY))
            view.release()
            try await shoot("overlay-all", app.overlay.panels + panels())
            app.overlay.cancel()
        }
        if wants("overlay-record") {
            app.settings.value.recording.keystrokes = .shortcuts
            app.recorder.begin()
            await pause()
            let view = app.overlay.views[0], area = frames[1].insetBy(dx: -24, dy: -24)
            view.press(at: area.origin)
            view.drag(to: CGPoint(x: area.maxX, y: area.maxY))
            view.release()
            await pause()
            try await shoot("overlay-record", [backdrop] + app.overlay.panels + panels())
            app.overlay.cancel()
        }
        if wants("flight") {
            let rect = CGRect(x: 380, y: 420, width: 760, height: 480), picture = try await SyntheticDesktop().window(9002).image
            // Slow enough to photograph; a picture takes about half a second.
            CaptureFlight.pace = 12
            let flight = CaptureFlight(picture, from: rect, fromOverlay: true), item = await app.library.add(picture, scale: 2, app: "Charts")
            app.cards.show(item, displayID: screen.displayID, flight: flight)
            for index in 1...9 { try await shoot("flight-\(index)", [backdrop] + panels()) }
            await pause(4)
            CaptureFlight.pace = 1
            app.cards.closeAll()
            await pause(0.4)
        }
        if wants("cards") { try await cards(screen) }
        if wants("recording") { try await recording(screen, frames[1]) }
        if wants("countdown") {
            let countdown = Countdown(), area = screen.frame
            async let done = countdown.run(seconds: 3, over: area, title: String(localized: "Capturing soon"))
            await pause(0.4)
            try await shoot("countdown", [backdrop] + panels(), area: CGRect(center: screen.frame.center, size: CGSize(width: 420, height: 380)))
            countdown.cancel()
            _ = await done
        }
        if wants("scrolling") {
            app.capture.begin(.scrolling)
            await pause()
            let view = app.overlay.views[0]
            view.press(at: CGPoint(x: 200, y: 160))
            view.drag(to: CGPoint(x: 720, y: 680))
            view.release()
            await pause(1.3)
            try await shoot("scrolling", [backdrop] + panels())
            app.capture.scrolling?.cancel()
        }
        if wants("editor") { try await editor() }
        if wants("video") { try await videoEditor() }
        if wants("history") {
            app.windows.showHistory()
            await pause(1)
            // It opens where the pointer is, the invented desktop is on the first display.
            if let panel = app.windows.historyPanel, let from = panel.screen, from != screen {
                panel.setFrame(CGRect(x: screen.visibleFrame.midX - panel.frame.width / 2, y: screen.visibleFrame.minY + panel.frame.minY - from.visibleFrame.minY, width: panel.frame.width, height: panel.frame.height), display: true)
                await pause()
            }
            try await shoot("history", [backdrop] + panels())
            app.windows.historyPanel?.close()
            await pause(0.4)
        }
        if wants("settings") {
            await app.updater.check()
            print("menu bar icon", app.menuBar.isCrowdedOut ? "hidden" : "visible")
            for tab in SettingsTab.allCases {
                app.windows.showSettings(tab)
                await pause(0.4)
                try await shootWindow("settings-\(tab.rawValue)", nil)
                guard let content = NSApp.windows.last(where: { $0.isVisible && $0.styleMask.contains(.titled) })?.contentView else { continue }
                func scrolls(_ view: NSView) -> [NSScrollView] { (view as? NSScrollView).map { [$0] } ?? view.subviews.flatMap(scrolls) }
                guard let form = scrolls(content).max(by: { $0.frame.width < $1.frame.width }), let page = form.documentView, page.frame.height > form.contentSize.height + 1 else { continue }
                let clip = form.contentView, top = clip.bounds.origin.y
                // A little way down, where rows pass the title, and at the end.
                clip.scroll(to: CGPoint(x: 0, y: top + (page.isFlipped ? 70 : -70)))
                form.reflectScrolledClipView(clip)
                await pause(0.4)
                try await shootWindow("settings-\(tab.rawValue)-scrolled", nil)
                if tab == .recording {
                    page.scroll(CGPoint(x: 0, y: page.isFlipped ? page.bounds.height : 0))
                    await pause(0.4)
                    try await shootWindow("settings-recording-end", nil)
                }
            }
            closeOrdinary()
        }
        if wants("onboarding") {
            for page in OnboardingView.Page.allCases {
                let window = NSWindow(contentRect: CGRect(x: 300, y: 300, width: 600, height: 540), styleMask: [.titled, .closable, .fullSizeContentView], backing: .buffered, defer: false)
                window.titlebarAppearsTransparent = true
                window.titleVisibility = .hidden
                window.isReleasedWhenClosed = false
                window.contentView = NSHostingView(rootView: OnboardingView(app: app, start: page) {})
                window.orderFrontRegardless()
                await pause(0.4)
                try await shoot("onboarding-\(page.rawValue + 1)", [window], area: window.frame)
                window.close()
            }
        }
    }

    private func closeOrdinary() { NSApp.windows.filter { !($0 is FloatingPanel) && $0 !== backdrop && $0.styleMask.contains(.titled) }.forEach { $0.close() } }

    private func shootWindow(_ name: String, _ title: String?) async throws {
        guard let window = NSApp.windows.last(where: { $0.isVisible && $0.styleMask.contains(.titled) && (title == nil || $0.title == title) }) else { return }
        window.makeFirstResponder(nil)
        try await shoot(name, [window], area: window.frame)
        if title != nil { window.close() }
    }

    private func cards(_ screen: NSScreen) async throws {
        let desktop = SyntheticDesktop()
        let first = await app.library.add(try await desktop.window(9001).image, scale: 2, app: "Notes"), second = await app.library.add(try await desktop.window(9002).image, scale: 2, app: "Charts")
        app.cards.show(first, displayID: screen.displayID)
        app.cards.show(second, displayID: screen.displayID).isHovering = true
        app.pins.add(try await desktop.window(9002).image, item: second)
        Feedback.show(String(localized: "Copied"), symbol: "doc.on.doc.fill")
        await pause(0.8)
        try await shoot("cards", [backdrop] + panels())
        app.cards.cards.first?.confirmsDelete = true
        try await shoot("cards-delete", [backdrop] + panels(), area: CGRect(x: 0, y: 0, width: 420, height: 520))
        app.cards.cards.first?.confirmsDelete = false
        app.cards.cards.first?.isHovering = false
        NSApp.windows.compactMap { $0.contentView as? PinView }.forEach { $0.showsControls = true }
        app.cards.show(await app.library.add(try await desktop.window(9002).image, scale: 2, app: "Charts"), displayID: screen.displayID)
        app.cards.pileDelay = 0.3
        await pause(1.6)
        try await shoot("cards-pile", [backdrop] + panels())
        app.cards.closeAll()
        app.pins.removeAll()
        await pause(0.4)
    }

    private func recording(_ screen: NSScreen, _ frame: CGRect) async throws {
        app.recorder.makeSource = { (try? SyntheticScreenSource.make(pixels: CGSize(width: frame.width.rounded() * 2, height: frame.height.rounded() * 2))) ?? SyntheticScreenSource(frames: []) }
        app.settings.value.recording.keystrokes = .off
        app.settings.value.recording.webcam.enabled = false
        app.settings.value.recording.systemAudio = false
        app.settings.value.afterCapture.recordingActions = [.showCard]
        let rect = CGRect(x: frame.minX.rounded(), y: frame.minY.rounded(), width: frame.width.rounded(), height: frame.height.rounded())
        app.recorder.start(.area(DisplayInfo(id: screen.displayID, frame: screen.frame, scale: screen.backingScaleFactor), rect, image: nil))
        await pause(2.4)
        try await shoot("recording", [backdrop] + panels())
        app.recorder.requestDiscard()
        try await shoot("recording-discard", [backdrop] + panels(), area: CGRect(x: rect.minX, y: 40, width: rect.width, height: 200))
        app.recorder.confirmsDiscard = false
        app.recorder.stop()
        for _ in 0..<100 where app.recorder.isActive { await pause(0.05) }
        await pause(0.6)
        if let statistics = app.recorder.lastStatistics { print("recording: received \(statistics.received), encoded \(statistics.encoded), dropped \(statistics.dropped)") }
        try await shoot("recording-card", [backdrop] + panels(), area: CGRect(x: 0, y: 0, width: 420, height: 420))
        app.cards.closeAll()
        await pause(0.3)
    }

    private func editor() async throws {
        let picture = try await SyntheticDesktop().window(9001).image, images = ImageStore(), id = images.add(picture.cgImage)
        var document = AnnotationDocument(baseImage: id, baseSize: picture.size, scale: 2)
        func style(_ tool: EditorTool, _ change: (inout AnnotationStyle) -> Void = { _ in }) -> AnnotationStyle {
            var style = tool.defaultStyle
            change(&style)
            return style.scaled(by: 2)
        }
        document.append(Annotation(shape: .highlightText([CGRect(x: 104, y: 354, width: 650, height: 42)]), style: style(.highlighter)))
        document.append(Annotation(shape: .redaction(CGRect(x: 314, y: 506, width: 152, height: 40), .solid), style: style(.redact)))
        document.append(Annotation(shape: .arrow(Segment(start: CGPoint(x: 1090, y: 700), end: CGPoint(x: 850, y: 466), bend: CGPoint(x: 1010, y: 520))), style: style(.arrow) { $0.lineWidth = 6 }))
        var label = Annotation(shape: .text(TextContent(rect: CGRect(x: 960, y: 716, width: 10, height: 10), string: "Book this one!")), style: style(.text) { $0.text = .label })
        TextLayout.fit(&label)
        document.append(label)
        for y in [294.0, 370, 446] { document.append(Annotation(shape: .counter(center: CGPoint(x: picture.size.width - 90, y: y), radius: 26, order: 0), style: style(.counter) { $0.fontSize = 16; $0.color = RGBAColor(hex: 0x2B6CB0) })) }
        app.windows.showProject((document, images), url: folder.appending(path: "Trip Plan.kadraj"))
        await pause(0.8)
        guard let window = NSApp.windows.last(where: { $0.isVisible && $0.windowController is EditorWindowController }), let model = (window.windowController as? EditorWindowController)?.model else { return }
        model.tool = .select
        model.selection = [document.items[2].id]
        try await shoot("editor", [window], area: window.frame)
        model.selection = []
        model.setBackground { $0.fill = .gradient("ember") }
        model.showsBackground = true
        await pause(0.4)
        model.zoomCommand(.fit)
        try await shoot("editor-background", [window], area: window.frame)
        // The exported picture has to match the canvas.
        try ImageExporter.write(try model.renderer.render(model.document), options: .init(format: .png, scale: 2), to: folder.appending(path: "editor-export.png"))
        model.tool = .crop
        try await shoot("editor-crop", [window], area: window.frame)
        model.tool = .pixelate
        try await shoot("editor-pixelate", [window], area: window.frame)
        window.windowController?.close()
        await pause(0.3)
    }

    private var recording: (layered: CaptureItem, flat: CaptureItem)?

    private func videoEditor() async throws {
        if recording == nil {
            let made = try await SyntheticRecording.make(in: Brand.supportFolder.appending(path: "Demo")), copy = made.movie.deletingLastPathComponent().appending(path: "flat.mp4")
            try? FileManager.default.removeItem(at: copy)
            try FileManager.default.copyItem(at: made.movie, to: copy)
            let layered = try await app.library.addRecording(made.movie, kind: .recording, scale: made.scale, layers: made.layers), flat = try await app.library.addRecording(copy, kind: .recording, scale: made.scale)
            layered.name = "Trip Plan"
            flat.name = "Trip Plan"
            recording = (layered, flat)
        }
        guard let recording else { return }
        app.settings.value.videoExport = VideoExportOptions()
        func open(_ item: CaptureItem) async -> VideoEditorWindowController? {
            app.editVideo(item)
            for _ in 0..<200 where app.windows.videoEditors.first?.model.isReady != true { await pause(0.05) }
            await pause(1.2)
            return app.windows.videoEditors.first
        }
        guard let editor = await open(recording.layered), let window = editor.window else { return print("video editor did not open") }
        let model = editor.model
        if model.hasChanges { model.startOver() }
        model.seek(to: 2.4, exact: true)
        await pause()
        try await shoot("video", [window], area: window.frame)
        model.seek(to: 3, exact: true)
        model.split()
        model.seek(to: 5.4, exact: true)
        model.split()
        model.selection = .section(model.edits.segments[1].id)
        model.updateSection { $0.speed = 2 }
        model.selection = .section(model.edits.segments[2].id)
        model.updateSection { $0.volume = 0.6 }
        model.selection = .section(model.edits.segments[1].id)
        await pause(1)
        try await shoot("video-section", [window], area: window.frame)
        model.seek(to: 5.2, exact: true)
        model.addZoom()
        await pause(1)
        try await shoot("video-zoom", [window], area: window.frame)
        model.selection = nil
        model.setBackground { $0.fill = .gradient("strait") }
        await pause(1)
        try await shoot("video-background", [window], area: window.frame)
        model.seek(to: 2.72, exact: true)
        await pause(0.6)
        try await shoot("video-overview", [window], area: window.frame)
        model.seek(to: 5.8, exact: true)
        model.timelineZoom = 0.6
        model.beginCrop()
        await pause(0.8)
        model.cropAspect = .square
        await pause()
        try await shoot("video-crop", [window], area: window.frame)
        model.endCrop(keep: false)
        await pause(0.8)
        try await shoot("video-close", [window], area: window.frame)
        editor.exportVideo(nil)
        for _ in 0..<100 where model.export?.estimate == nil { await pause(0.05) }
        await pause()
        try await shoot("video-export", [window, window.attachedSheet], area: window.frame)
        if let export = model.export {
            export.folder = Brand.supportFolder.appending(path: "Demo/Exports")
            export.start()
            for _ in 0..<200 { if case .exporting(let value) = export.phase, value < 0.3 { await pause(0.02) } else { break } }
            try await shoot("video-exporting", [window, window.attachedSheet], area: window.frame)
            for _ in 0..<600 where export.isRunning { await pause(0.05) }
            await pause()
            try await shoot("video-exported", [window, window.attachedSheet], area: window.frame)
        }
        model.export = nil
        await pause(0.6)
        model.startOver()
        await model.save()
        editor.close()
        await pause(0.4)
        if let flat = await open(recording.flat), let window = flat.window {
            try await shoot("video-flat", [window], area: window.frame)
            flat.close()
        }
        await pause(0.3)
    }
}
#endif
