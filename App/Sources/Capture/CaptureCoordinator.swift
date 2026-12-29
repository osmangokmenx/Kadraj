import AppKit
import KadrajCore

/// Every way to take a picture ends up here.
final class CaptureCoordinator {
    private unowned let app: AppController
    private let countdown = Countdown()
    private(set) var scrolling: ScrollCaptureSession?
    /// Replaces the configured actions for one capture, for example from a URL.
    private var overrideAction: AfterCaptureAction?
    /// Started with the capture that is being finished.
    private var flight: CaptureFlight?

    init(app: AppController) { self.app = app }

    private var settings: CaptureSettings { app.settings.value.capture }
    private var options: CaptureOptions {
        var options = CaptureOptions(settings)
        options.excludedWindows = FloatingPanel.hiddenFromCapture
        return options
    }

    // MARK: Entry points

    func begin(_ mode: OverlayMode, adjustable: Bool = false, delay: Int = 0, action: AfterCaptureAction? = nil) {
        guard app.canCapture() else { return }
        app.measure.end()
        if let scrolling {
            scrolling.finish()
            return
        }
        overrideAction = action
        let request = OverlayRequest(mode: mode, adjustable: adjustable, freeze: settings.freezeScreen && delay == 0)
        app.overlay.begin(request) { [weak self] result in
            guard let self, var result else { return }
            if delay > 0 { result.delay = delay }
            // Begins in the same moment the overlay goes away, so the screen never shows a frame in between.
            if result.delay == 0, result.mode == .area, case .area(let display, let rect, let image?) = result.target {
                flight = CaptureFlight(image, from: DisplayLayout.current.global(rect, from: display), fromOverlay: true)
            }
            Task { await self.handle(result) }
        }
    }

    /// The display under the pointer, or all of them.
    func captureScreens(all: Bool, delay: Int = 0, action: AfterCaptureAction? = nil) {
        guard app.canCapture() else { return }
        overrideAction = action
        let ids = all ? NSScreen.screens.map(\.displayID) : [NSScreen.underPointer?.displayID ?? CGMainDisplayID()]
        run { [self] in
            guard await wait(delay, over: NSScreen.underPointer?.frame) else { return }
            let shots = try await app.capturer.snapshots(ids, options: options)
            for shot in shots { await finish(shot.image, scale: shot.scale, displayID: shot.displayID, from: NSScreen.withID(shot.displayID)?.frame) }
        }
    }

    func repeatArea(delay: Int = 0, action: AfterCaptureAction? = nil) {
        guard app.canCapture() else { return }
        guard let area = settings.lastArea, let display = DisplayLayout.current.display(id: area.displayID), display.localBounds.contains(area.rect) else {
            begin(.area, delay: delay, action: action)
            return
        }
        overrideAction = action
        run { [self] in try await captureArea(display, area.rect, delay: delay) }
    }

    private func run(_ work: @escaping () async throws -> Void) {
        Task {
            do { try await work() } catch { app.report(error) }
        }
    }

    // MARK: Flow

    private func wait(_ seconds: Int, over rect: CGRect?) async -> Bool {
        guard seconds > 0 else { return true }
        let done = await countdown.run(seconds: seconds, over: rect ?? NSScreen.main?.frame ?? .zero, title: String(localized: "Capturing soon"))
        // One screen refresh, so the countdown is really gone.
        if done { try? await Task.sleep(for: .milliseconds(40)) }
        return done
    }

    /// The recording panel can switch to any other mode.
    func handleFromSetup(_ result: OverlayResult) { Task { await handle(result) } }

    private func handle(_ result: OverlayResult) async {
        do {
            switch (result.mode, result.target) {
            case (.record, _): app.recorder.start(result.target)
            case (.scrolling, .area(let display, let rect, _)): startScrolling(display, rect)
            case (.text, .area(let display, let rect, let image)):
                guard await wait(result.delay, over: DisplayLayout.current.global(rect, from: display)) else { return }
                let picture = if let image { image } else { try await app.capturer.region(rect, display: display.id, options: options) }
                try await recognize(picture)
            case (_, .area(let display, let rect, let image)):
                if let image { await finish(image, scale: display.scale, displayID: display.id, from: DisplayLayout.current.global(rect, from: display)) } else { try await captureArea(display, rect, delay: result.delay) }
            case (_, .window(let window)): try await captureWindow(window, delay: result.delay)
            case (_, .screen(let display, let image)):
                if let image {
                    await finish(image, scale: display.scale, displayID: display.id, from: display.frame)
                } else {
                    guard await wait(result.delay, over: display.frame) else { return }
                    for shot in try await app.capturer.snapshots([display.id], options: options) { await finish(shot.image, scale: shot.scale, displayID: shot.displayID, from: display.frame) }
                }
            case (_, .color(let color)): copyColor(color)
            }
        } catch { app.report(error) }
    }

    private func captureArea(_ display: DisplayInfo, _ rect: CGRect, delay: Int) async throws {
        guard await wait(delay, over: DisplayLayout.current.global(rect, from: display)) else { return }
        await finish(try await app.capturer.region(rect, display: display.id, options: options), scale: display.scale, displayID: display.id, from: DisplayLayout.current.global(rect, from: display))
    }

    private func captureWindow(_ window: WindowInfo, delay: Int) async throws {
        let layout = DisplayLayout.current, frame = layout.flipped(window.frame), display = layout.display(showing: frame)
        guard await wait(delay, over: frame) else { return }
        let shot = try await app.capturer.window(window.id), settings = settings
        let backdrop: WindowComposer.Backdrop = switch settings.windowBackdrop {
        case .transparent: .transparent
        case .color: .color(settings.windowBackdropColor)
        case .gradient: .gradient(settings.windowBackdropGradient)
        case .wallpaper: await Wallpaper.image(display: display?.id).map { .image($0) } ?? .gradient(settings.windowBackdropGradient)
        }
        let image = try await Task.detached(priority: .userInitiated) {
            SendableImage(try WindowComposer.compose(shot.image.cgImage, scale: shot.scale, backdrop: backdrop, padding: settings.windowPadding, shadow: settings.windowShadow))
        }.value
        await finish(image, scale: shot.scale, displayID: display?.id, app: window.appName, title: window.title, from: CGRect(center: frame.center, size: CGSize(width: image.size.width / shot.scale, height: image.size.height / shot.scale)))
    }

    /// Adds the capture and runs the after-capture actions. With `from`, the picture visibly leaves that place.
    func finish(_ image: SendableImage, kind: CaptureKind = .screenshot, scale: CGFloat, displayID: UInt32?, app name: String? = nil, title: String? = nil, from: CGRect? = nil) async {
        let flight = self.flight ?? from.flatMap { CaptureFlight(image, from: $0, fromOverlay: false) }
        self.flight = nil
        Feedback.play(.capture)
        let item = await app.library.add(image, kind: kind, scale: scale, app: name, title: title)
        let actions = overrideAction.map { [$0] } ?? app.settings.value.afterCapture.actions
        overrideAction = nil
        app.perform(Set(actions), on: item, displayID: displayID, flight: flight)
    }

    private func copyColor(_ color: RGBAColor) {
        let text = settings.colorFormat.string(for: color)
        Brand.pasteboard.clearContents()
        Brand.pasteboard.setString(text, forType: .string)
        Feedback.play(.done)
        Feedback.show(String(localized: "Copied \(text)"), symbol: "eyedropper")
    }

    // MARK: Text

    func recognize(_ image: SendableImage) async throws {
        let text = app.settings.value.text
        let result = try await TextRecognizer.recognize(image, languages: text.languages, codes: text.detectCodes)
        let lines = result.text(keepLineBreaks: text.keepLineBreaks), codes = result.codes.map(\.payload).joined(separator: "\n")
        // A code with a caption is meant as a code; a page that happens to contain one is meant as text.
        let output = codes.isEmpty ? lines : result.lines.count > 3 ? "\(lines)\n\(codes)" : codes
        guard !output.isEmpty else {
            Feedback.show(String(localized: "No text found"), symbol: "text.magnifyingglass")
            return
        }
        Brand.pasteboard.clearContents()
        Brand.pasteboard.setString(output, forType: .string)
        Feedback.play(.done)
        let preview = output.count > 120 ? output.prefix(120) + "…" : output[...]
        Feedback.show(String(localized: "Copied: \(String(preview))"), symbol: codes.isEmpty ? "text.viewfinder" : "qrcode")
    }

    // MARK: Scrolling

    private func startScrolling(_ display: DisplayInfo, _ rect: CGRect) {
        let session = ScrollCaptureSession(app: app, display: display, rect: rect, options: options) { [weak self] image in
            guard let self else { return }
            scrolling = nil
            guard let image else { return }
            Task { await self.finish(image, kind: .scrolling, scale: display.scale, displayID: display.id) }
        }
        scrolling = session
        session.start()
    }
}

enum Wallpaper {
    /// Current desktop picture, when it is a readable image file.
    static func image(display: CGDirectDisplayID?) async -> SendableImage? {
        guard let screen = display.flatMap(NSScreen.withID) ?? NSScreen.main, let url = NSWorkspace.shared.desktopImageURL(for: screen) else { return nil }
        return await Task.detached(priority: .userInitiated) { ImageLoader.thumbnail(url, maxPixel: 4096).map(SendableImage.init) }.value
    }
}
