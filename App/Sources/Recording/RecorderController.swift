import AppKit
import AVFoundation
import KadrajCore
import Observation

/// Runs one recording from the setup panel to the finished file.
@Observable
final class RecorderController {
    enum Phase: Equatable { case idle, preparing, recording, paused, finishing, converting(Double) }

    /// Everything that stays the same across a restart.
    private struct Session {
        var target: OverlayTarget
        /// AppKit global points.
        var rect: CGRect
        var sourceSize: CGSize
        var displayID: UInt32
        var appName: String?
        var windowID: CGWindowID?
        var configuration: RecordingConfiguration
        var request: ScreenSourceRequest
        var settings: RecordingSettings
        var images: [UUID: SendableImage]
    }

    private(set) var phase = Phase.idle
    private(set) var elapsed = 0.0
    private(set) var microphoneLevel: Float = 0
    private(set) var hasMicrophone = false
    var confirmsDiscard = false

    @ObservationIgnored private unowned let app: AppController
    @ObservationIgnored let hub = RecordingHub()
    @ObservationIgnored private let countdown = Countdown()
    @ObservationIgnored private(set) lazy var placement = PlacementController(settings: app.settings)
    @ObservationIgnored private var session: Session?
    @ObservationIgnored private var engine: RecordingEngine?
    @ObservationIgnored private var source: (any ScreenSource)?
    @ObservationIgnored private var tracker: InputTracker?
    @ObservationIgnored private var microphone: MicrophoneSource?
    @ObservationIgnored private var webcam: WebcamSource?
    @ObservationIgnored private var shade: RegionShade?
    @ObservationIgnored private var bar: FloatingPanel?
    @ObservationIgnored private var ticker: Timer?
    @ObservationIgnored private var conversion: Task<Void, any Error>?
    @ObservationIgnored private var windowFrame: CGRect?
    @ObservationIgnored private var isSetup = false
    @ObservationIgnored private var deviceRelease: Task<Void, Never>?
    @ObservationIgnored private(set) var lastStatistics: RecordingStatistics?
    /// The synthetic source of tests and the demo mode replaces this.
    @ObservationIgnored var makeSource: () -> any ScreenSource = { SystemScreenSource() }

    private static let launch = Date()

    init(app: AppController) {
        self.app = app
        // Fixed now, before anything can be recorded.
        _ = Self.launch
    }

    var isActive: Bool { phase != .idle }
    private var recovery: RecordingRecovery { RecordingRecovery(folder: Brand.workFolder) }

    // MARK: Setup

    /// Opens the selection with the recording options.
    func begin() {
        guard !isActive else {
            if phase == .recording || phase == .paused { stop() }
            return
        }
        guard app.canCapture() else { return }
        app.measure.end()
        app.overlay.begin(OverlayRequest(mode: .record, adjustable: true, freeze: false)) { [weak self] result in
            guard let self else { return }
            guard let result else { return }
            if result.mode == .record { start(result.target) } else { app.capture.handleFromSetup(result) }
        }
    }

    /// The overlay reports where the recording would be, so the camera and key badge can be placed.
    func layoutSetup(_ rect: CGRect?, _ display: DisplayInfo?) {
        guard let display else {
            placement.hide()
            // Another mode was chosen or the overlay closed. Waits a moment, because starting a recording follows directly.
            deviceRelease?.cancel()
            deviceRelease = Task { [weak self] in
                try? await Task.sleep(for: .milliseconds(300))
                guard let self, !Task.isCancelled, !isActive else { return }
                isSetup = false
                stopDevices()
            }
            return
        }
        deviceRelease?.cancel()
        isSetup = true
        refreshDevices()
        guard let rect else {
            placement.hide()
            return
        }
        placement.show(global: DisplayLayout.current.global(rect, from: display), scale: display.scale, session: webcam?.session, level: .capturePlacement, draggable: true, framing: app.overlay.model.picking != .screen)
    }

    /// Starts or stops the microphone and camera to match the settings. Asks for access the first time.
    func refreshDevices() {
        guard isSetup || isActive else { return }
        let settings = app.settings.value.recording
        app.permissions.refresh()
        if settings.microphone, microphone == nil {
            switch app.permissions[.microphone] {
            case .granted: startMicrophone(settings.microphoneID)
            case .notAsked: askThenRefresh(.microphone)
            case .denied: break
            }
        } else if !settings.microphone { stopMicrophone() }
        if settings.webcam.enabled, webcam == nil {
            switch app.permissions[.camera] {
            case .granted: startWebcam(settings.webcam.deviceID)
            case .notAsked: askThenRefresh(.camera)
            case .denied: break
            }
        } else if !settings.webcam.enabled { stopWebcam() }
        if microphone != nil { startTicker() }
    }

    func restartDevices() {
        stopDevices()
        refreshDevices()
    }

    private func askThenRefresh(_ kind: Permissions.Kind) {
        Task {
            await app.permissions.request(kind)
            if app.permissions[kind] == .granted { refreshDevices() }
        }
    }

    private func startMicrophone(_ id: String) {
        let microphone = MicrophoneSource(hub: hub) { name in
            Task { @MainActor in
                Feedback.show(name.map { String(localized: "Microphone disconnected. Now using \($0).") } ?? String(localized: "The microphone was disconnected."), symbol: "mic.badge.xmark")
            }
        }
        do {
            try microphone.start(deviceID: id)
            self.microphone = microphone
            hasMicrophone = true
        } catch { Feedback.showError(error) }
    }

    private func startWebcam(_ id: String) {
        let webcam = WebcamSource(hub: hub)
        do {
            try webcam.start(deviceID: id)
            self.webcam = webcam
            placement.setSession(webcam.session)
        } catch { Feedback.showError(error) }
    }

    private func stopMicrophone() {
        microphone?.stop()
        microphone = nil
        hasMicrophone = false
        microphoneLevel = 0
    }

    private func stopWebcam() {
        webcam?.stop()
        webcam = nil
        placement.setSession(nil)
    }

    private func stopDevices() {
        stopMicrophone()
        stopWebcam()
        if !isActive { stopTicker() }
    }

    // MARK: Start

    func start(_ target: OverlayTarget) {
        guard phase == .idle else { return }
        isSetup = false
        phase = .preparing
        app.recordingChanged()
        Task {
            do {
                let session = try makeSession(target)
                self.session = session
                refreshDevices()
                try await launch(session)
            } catch is CancellationError {
                teardown()
            } catch {
                teardown()
                app.report(error)
            }
        }
    }

    private func makeSession(_ target: OverlayTarget) throws -> Session {
        var settings = app.settings.value.recording
        // Turned on but not allowed: record without it instead of failing.
        if settings.microphone, app.permissions[.microphone] == .denied {
            settings.microphone = false
            Feedback.show(String(localized: "No microphone access. Recording without your voice."), symbol: "mic.slash")
        }
        if settings.webcam.enabled, app.permissions[.camera] == .denied { settings.webcam.enabled = false }
        if settings.keystrokes != .off, !CGPreflightListenEventAccess() { settings.keystrokes = .off }

        let layout = DisplayLayout.current, rect: CGRect, display: DisplayInfo, streamTarget: ScreenSourceRequest.Target
        var name: String?, windowID: CGWindowID?, allowsFraming = true
        switch target {
        case .area(let info, let local, _):
            display = info
            let aligned = local.pixelAligned(scale: info.scale)
            rect = layout.global(aligned, from: info)
            streamTarget = .region(display: info.id, aligned)
        case .screen(let info, _):
            display = info
            rect = info.frame
            streamTarget = .region(display: info.id, info.localBounds)
            allowsFraming = false
        case .window(let window):
            rect = layout.flipped(window.frame)
            guard let info = layout.display(showing: rect) else { throw CaptureError.sourceGone }
            display = info
            streamTarget = .window(window.id)
            name = window.appName
            windowID = window.id
        case .color: throw CaptureError.sourceGone
        }

        var style = RecordingStyle(settings, allowsFraming: allowsFraming)
        // Without access to the pointer picture the system draws the pointer itself.
        let systemPointer = settings.pointer == .system && !InputTracker.canReadCursor
        if systemPointer { style.pointer = .hidden }
        var images: [UUID: SendableImage] = [:]
        if case .image(let id)? = style.framing?.fill {
            if let picture = ImageLoader.thumbnail(URL(fileURLWithPath: settings.framingImagePath), maxPixel: 4096) { images[id] = SendableImage(picture) } else { style.framing?.fill = .gradient("strait") }
        }
        let geometry = RecordingGeometry(sourceSize: rect.size, displayScale: display.scale, resolution: settings.resolution, codec: settings.codec, framing: style.framing)
        var audio: Set<AudioSource> = []
        // A GIF has no sound.
        if settings.format == .mp4 {
            if settings.systemAudio { audio.insert(.system) }
            if settings.microphone { audio.insert(.microphone) }
        }
        let configuration = RecordingConfiguration(
            geometry: geometry, style: style, framesPerSecond: Double(settings.framesPerSecond), codec: settings.codec, quality: settings.quality,
            audioSources: audio, separateTracks: settings.separateTracks
        )
        let own = Set(NSApp.windows.filter { $0.isVisible && (!($0 is FloatingPanel) || $0 is PinPanel) }.compactMap(\.captureID))
        let request = ScreenSourceRequest(
            target: streamTarget, pixels: geometry.contentPixels, framesPerSecond: settings.framesPerSecond, showsCursor: systemPointer,
            systemAudio: audio.contains(.system), options: CaptureOptions(app.settings.value.capture), ownWindows: own
        )
        return Session(target: target, rect: rect, sourceSize: rect.size, displayID: display.id, appName: name, windowID: windowID, configuration: configuration, request: request, settings: settings, images: images)
    }

    private func launch(_ session: Session) async throws {
        let isScreen = if case .screen = session.target { true } else { false }
        if !isScreen {
            shade = RegionShade(around: session.rect)
            shade?.show()
        }
        placement.show(global: session.rect, scale: session.configuration.geometry.scale, geometry: session.configuration.geometry, session: webcam?.session, level: .statusBar, draggable: false, badge: false)
        showBar(session)
        hub.onStop { [weak self] error in Task { @MainActor in self?.streamStopped(error) } }

        // Everything warms up during the countdown, so the recording starts on the very moment it ends.
        async let engine = makeEngine(session)
        let source = makeSource()
        self.source = source
        async let started: Void = source.start(session.request, into: hub)
        let go = await countdown.run(seconds: session.settings.countdown, over: session.rect, title: String(localized: "Recording starts soon"))
        guard go else {
            _ = try? await started
            (try? await engine)?.cancel()
            throw CancellationError()
        }
        try await started
        startTracking(session)
        begin(try await engine)
    }

    private func makeEngine(_ session: Session) async throws -> RecordingEngine {
        let file = try recovery.newWorkingFile(), configuration = session.configuration, images = session.images
        // Layers live next to the finished video in the history, so without a history there is nowhere to keep them.
        let keepsLayers = session.settings.keepEditable && app.settings.value.history.enabled && app.library.store != nil
        return try await Task.detached(priority: .userInitiated) {
            if let free = DiskSpace.available(at: file), free < 1 << 30 { throw KadrajError.diskFull }
            let sinks = keepsLayers ? [try RecordingPackageWriter(url: Self.layers(of: file), framesPerSecond: configuration.framesPerSecond)] : []
            return try RecordingEngine(configuration: configuration, workingFile: file, sinks: sinks) { images[$0]?.cgImage }
        }.value
    }

    /// Working folder for the separate layers of a recording.
    nonisolated private static func layers(of movie: URL) -> URL { movie.deletingPathExtension().appendingPathExtension(RecordingPackage.fileExtension) }

    private func startTracking(_ session: Session) {
        let tracker = InputTracker(hub: hub), style = session.configuration.style
        tracker.mapping.set(DisplayLayout.current.flipped(session.rect), size: session.sourceSize)
        tracker.start(tracksPointer: style.pointer != .hidden, tracksClicks: style.pointer != .hidden || style.clickRipple, keys: style.keystrokes)
        self.tracker = tracker
    }

    private func begin(_ engine: RecordingEngine) {
        self.engine = engine
        engine.onIssue { [weak self] issue in Task { @MainActor in self?.handle(issue) } }
        tracker?.attach(engine)
        hub.use(engine)
        engine.start(clock: { RecordingHub.now() })
        hub.open(at: RecordingHub.now())
        phase = .recording
        elapsed = 0
        startTicker()
        app.recordingChanged()
    }

    // MARK: Control

    func togglePause() {
        guard let engine else { return }
        switch phase {
        case .recording:
            engine.pause(at: RecordingHub.now())
            phase = .paused
        case .paused:
            engine.resume(at: RecordingHub.now())
            phase = .recording
        default: return
        }
        shade?.setPaused(phase == .paused)
        app.recordingChanged()
    }

    /// Throws the current take away and starts a new one with the same settings.
    func restart() {
        guard let session, let old = engine, phase == .recording || phase == .paused else { return }
        confirmsDiscard = false
        phase = .preparing
        engine = nil
        hub.use(nil)
        shade?.setPaused(false)
        Task {
            await Task.detached { old.cancel() }.value
            do {
                async let next = makeEngine(session)
                guard await countdown.run(seconds: session.settings.countdown, over: session.rect, title: String(localized: "Recording starts soon")) else {
                    (try? await next)?.cancel()
                    throw CancellationError()
                }
                begin(try await next)
            } catch {
                teardown()
                app.report(error)
            }
        }
    }

    func requestDiscard() {
        guard phase == .recording || phase == .paused else {
            if phase == .preparing { countdown.cancel() }
            return
        }
        confirmsDiscard = true
        bar?.orderFrontRegardless()
    }

    func discard() {
        guard let engine, phase == .recording || phase == .paused else { return }
        self.engine = nil
        hub.use(nil)
        Task.detached { engine.cancel() }
        teardown()
    }

    func stop() {
        if phase == .preparing { countdown.cancel() }
        guard phase == .recording || phase == .paused, let engine, let session else { return }
        let end = RecordingHub.now()
        phase = .finishing
        confirmsDiscard = false
        app.recordingChanged()
        Task {
            do { try await finish(engine, session, at: end) } catch {
                teardown()
                app.report(error)
            }
        }
    }

    /// Used when the app quits.
    func finishBeforeQuitting() async {
        stop()
        while isActive { try? await Task.sleep(for: .milliseconds(50)) }
    }

    private func finish(_ engine: RecordingEngine, _ session: Session, at end: Double) async throws {
        tracker?.stop()
        tracker = nil
        shade?.close()
        shade = nil
        placement.hide()
        await source?.stop()
        source = nil
        try await engine.finish(at: end)
        lastStatistics = engine.currentStatistics
        self.engine = nil
        hub.reset()
        let working = engine.workingFile, scale = session.configuration.geometry.scale
        var kind = CaptureKind.recording, output = working.deletingPathExtension().appendingPathExtension("mp4")
        if session.settings.format == .gif {
            do {
                output = try await convert(working, settings: session.settings)
                kind = .gif
            } catch let error where error is CancellationError || error as? KadrajError == .cancelled {
                // Cancelling the conversion keeps the movie.
                try await MovieFinalizer.remux(working, to: output)
            }
        } else {
            try await MovieFinalizer.remux(working, to: output)
        }
        let layers = Self.layers(of: working), hasLayers = FileManager.default.fileExists(atPath: layers.path)
        let item = try await app.library.addRecording(output, kind: kind, scale: scale, app: session.appName, layers: hasLayers ? layers : nil)
        // The editor needs the person's own background picture as well.
        if app.library.package(for: item) != nil, let folder = app.library.store?.editingFolder(item.id) {
            for (id, image) in session.images { try? VideoProjectStore(folder: folder).saveImage(image.cgImage, id: id) }
        }
        try? FileManager.default.removeItem(at: working)
        teardown()
        Feedback.play(.stop)
        app.perform(app.settings.value.afterCapture.recordingActions, on: item, displayID: session.displayID)
    }

    private func convert(_ movie: URL, settings: RecordingSettings) async throws -> URL {
        phase = .converting(0)
        let target = movie.deletingPathExtension().appendingPathExtension("gif")
        let work = Task.detached(priority: .userInitiated) { [weak self] in
            try await GIFConverter.convert(movie, to: target, framesPerSecond: Double(settings.gifFramesPerSecond), maxWidth: settings.gifMaxWidth) { value in
                Task { @MainActor in if case .converting(let old)? = self?.phase, value > old { self?.phase = .converting(value) } }
            }
        }
        conversion = work
        defer { conversion = nil }
        try await work.value
        return target
    }

    func cancelConversion() { conversion?.cancel() }

    private func handle(_ issue: RecordingIssue) {
        guard phase == .recording || phase == .paused else { return }
        switch issue {
        case .lowDiskSpace: Feedback.show(String(localized: "The disk is almost full, so the recording was stopped and saved."), symbol: "externaldrive.badge.exclamationmark", isError: true)
        case .failed(let error): Feedback.showError(error)
        }
        stop()
    }

    /// The display was unplugged, the window closed or sharing was stopped from the menu bar.
    private func streamStopped(_ error: (any Error)?) {
        guard phase == .recording || phase == .paused else { return }
        Feedback.show(String(localized: "The recorded screen or window went away. What was recorded is saved."), symbol: "rectangle.slash", isError: true)
        stop()
    }

    private func teardown() {
        tracker?.stop()
        tracker = nil
        shade?.close()
        shade = nil
        bar?.close()
        bar = nil
        placement.hide()
        let source = source
        self.source = nil
        Task { await source?.stop() }
        hub.reset()
        engine = nil
        session = nil
        windowFrame = nil
        confirmsDiscard = false
        phase = .idle
        elapsed = 0
        stopDevices()
        stopTicker()
        app.recordingChanged()
    }

    // MARK: Regular updates

    private func startTicker() {
        guard ticker == nil else { return }
        let timer = Timer(timeInterval: 0.1, repeats: true) { [weak self] _ in MainActor.assumeIsolated { self?.tick() } }
        timer.tolerance = 0.02
        RunLoop.main.add(timer, forMode: .common)
        ticker = timer
    }

    private func stopTicker() {
        ticker?.invalidate()
        ticker = nil
    }

    private func tick() {
        if hasMicrophone {
            let level = hub.takeLevel()
            if abs(level - microphoneLevel) > 0.01 { microphoneLevel = level }
        }
        guard let engine, phase == .recording else { return }
        let time = engine.elapsed(at: RecordingHub.now())
        if Int(time) != Int(elapsed) {
            elapsed = time
            app.recordingChanged()
        }
        followWindow()
    }

    private func followWindow() {
        guard let session, let id = session.windowID, let info = (CGWindowListCopyWindowInfo(.optionIncludingWindow, id) as? [[String: Any]])?.first,
              let dictionary = info[kCGWindowBounds as String] as? NSDictionary, let frame = CGRect(dictionaryRepresentation: dictionary), frame != windowFrame else { return }
        windowFrame = frame
        tracker?.mapping.set(frame, size: session.sourceSize)
        shade?.move(to: DisplayLayout.current.flipped(frame))
    }

    // MARK: Control bar

    private func showBar(_ session: Session) {
        let panel = FloatingPanel(level: .statusBar)
        panel.isMovableByWindowBackground = true
        panel.becomesKeyOnlyIfNeeded = true
        panel.setSwiftUI(RecordingBar(recorder: self, width: RecordingBar.width(hasMicrophone: hasMicrophone)))
        let size = panel.contentView?.fittingSize ?? .zero, area = NSScreen.withID(session.displayID)?.visibleFrame ?? session.rect
        var y = session.rect.minY - size.height - 16
        if y < area.minY { y = area.minY + 16 }
        let x = (session.rect.midX - size.width / 2).clamped(to: area.minX + 8...max(area.minX + 8, area.maxX - size.width - 8))
        panel.setFrame(CGRect(x: x, y: y, width: size.width, height: size.height), display: true)
        panel.present()
        bar = panel
    }

    // MARK: Recovery

    /// Finishes recordings that a crash or power loss interrupted.
    func recoverLeftovers() async {
        for file in await recovery.leftovers(before: Self.launch) {
            let output = file.deletingPathExtension().appendingPathExtension("mp4")
            do {
                try await MovieFinalizer.remux(file, to: output)
                let item = try await app.library.addRecording(output, kind: .recording, scale: 2)
                try? FileManager.default.removeItem(at: file)
                app.cards.show(item, displayID: nil)
                Feedback.show(String(localized: "An interrupted recording was recovered."), symbol: "arrow.counterclockwise.circle.fill")
            } catch { Feedback.showError(error) }
        }
    }
}
