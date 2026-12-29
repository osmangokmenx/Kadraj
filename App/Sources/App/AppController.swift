import AppKit
import KadrajCore
import SwiftUI
import UniformTypeIdentifiers

/// Owns the long-lived parts of the app and connects them.
final class AppController {
    static let shared = AppController()

    let settings: SettingsStore
    let permissions = Permissions()
    let library: Library
    let pins = PinBoard()
    private(set) var capturer: any ScreenCapturing
    private(set) lazy var overlay = SelectionOverlay(capturer: capturer, settings: settings)
    private(set) lazy var capture = CaptureCoordinator(app: self)
    private(set) lazy var measure = MeasureOverlay(app: self)
    private(set) lazy var cards = CardStack(app: self)
    private(set) lazy var recorder = RecorderController(app: self)
    private(set) lazy var menuBar = MenuBarController(app: self)
    private(set) lazy var updater = Updater(app: self)
    private(set) lazy var windows = WindowRouter(app: self)
    /// Shortcuts that another app already holds.
    private(set) var unavailableShortcuts: Set<ShortcutAction> = []

    private init() {
        // The demo mode and tests keep their settings apart from the real ones.
        settings = SettingsStore(defaults: Brand.settingsSuite.flatMap(UserDefaults.init) ?? .standard)
        capturer = SystemCapturer()
        library = Library(settings: settings)
        library.openVideos = { [unowned self] in windows.openVideos }
        library.onDelete = { [unowned self] in windows.closeVideoEditors($0) }
    }

    /// Swaps the real screen for a synthetic one. Only the tests and the demo mode do this, before `start`.
    func useCapturer(_ other: any ScreenCapturing) { capturer = other }
    /// Answers from a script instead of GitHub, for the same callers.
    func useUpdater(_ other: Updater) { updater = other }
    var usesRealScreen: Bool { capturer is SystemCapturer }

    // MARK: Start

    func start() {
        overlay.recordAccessory = { [unowned self] overlay in AnyView(RecordSetupView(app: self, store: settings, overlay: overlay)) }
        overlay.onMeasure = { [unowned self] in measure.begin() }
        overlay.onRecordLayout = { [unowned self] rect, display in recorder.layoutSetup(rect, display) }
        pins.onEdit = { [unowned self] in openEditor($0) }
        pins.onSave = { [unowned self] item in
            Task {
                do {
                    let url = try await library.save(item)
                    Feedback.show(String(localized: "Saved to \(url.deletingLastPathComponent().lastPathComponent)"))
                } catch { Feedback.showError(error) }
            }
        }
        pins.onCopy = { [unowned self] item in
            Task {
                do {
                    try await self.library.copy(item)
                    Feedback.show(String(localized: "Copied"), symbol: "doc.on.doc.fill")
                } catch { Feedback.showError(error) }
            }
        }
        settings.observe { [unowned self] old, new in settingsChanged(old, new) }
        applyShortcuts()
        applyVisibility()
        NotificationCenter.default.addObserver(forName: NSApplication.didChangeScreenParametersNotification, object: nil, queue: .main) { [unowned self] _ in
            MainActor.assumeIsolated {
                overlay.cancel()
                measure.end()
                overlay.prepare()
                cards.rearrange()
                pins.rescue()
            }
        }
        // After launch has settled, so starting stays quick.
        Task {
            try? await Task.sleep(for: .milliseconds(400))
            overlay.prepare()
            library.pruneSoon()
            let projects = Brand.videoProjectsFolder
            Task.detached(priority: .background) { VideoProjectStore.removeUnused(in: projects, olderThan: 90) }
            library.indexSoon()
            await recorder.recoverLeftovers()
            // Tests and the demo mode never use the network.
            if usesRealScreen { updater.start() }
        }
    }

    private func settingsChanged(_ old: AppSettings, _ new: AppSettings) {
        if old.shortcuts != new.shortcuts {
            applyShortcuts()
            menuBar.rebuild()
        }
        if old.general.showDockIcon != new.general.showDockIcon || old.general.showMenuBarIcon != new.general.showMenuBarIcon { applyVisibility() }
        if old.afterCapture != new.afterCapture { cards.settingsChanged() }
    }

    func applyShortcuts() { unavailableShortcuts = HotKeyCenter.shared.apply(settings.value.shortcuts) { [unowned self] in run($0) } }

    func applyVisibility() {
        menuBar.setVisible(settings.value.general.showMenuBarIcon)
        windows.updateActivationPolicy()
    }

    func recordingChanged() { menuBar.recordingChanged() }

    // MARK: Commands

    func run(_ action: ShortcutAction) {
        switch action {
        case .allInOne: capture.begin(.area, adjustable: true)
        case .captureArea: capture.begin(.area)
        case .captureWindow: capture.begin(.window)
        case .captureScreen: capture.captureScreens(all: false)
        case .captureAllScreens: capture.captureScreens(all: true)
        case .repeatArea: capture.repeatArea()
        case .captureTimed: capture.begin(.area, delay: settings.value.capture.timerSeconds)
        case .captureScrolling: capture.begin(.scrolling)
        case .recognizeText: capture.begin(.text)
        case .pickColor: capture.begin(.color)
        case .measure: measure.toggle()
        case .startRecording: recorder.begin()
        case .stopRecording: recorder.stop()
        case .pauseRecording: recorder.togglePause()
        case .restartRecording: recorder.restart()
        case .discardRecording: recorder.requestDiscard()
        case .openHistory: windows.showHistory()
        case .openClipboard: openClipboard()
        case .focusCards: cards.focusFirst()
        case .reopenLast: cards.reopenLast()
        case .pinLast: pinLast()
        case .togglePins: pins.toggleHidden()
        }
    }

    private func pinLast() {
        guard let item = cards.latest, item.isPicture else {
            Feedback.show(String(localized: "There is no recent screenshot to pin"), symbol: "pin.slash")
            return
        }
        Task { do { try await pins.pin(item) } catch { Feedback.showError(error) } }
    }

    /// After-capture actions, for screenshots and recordings alike.
    func perform(_ actions: Set<AfterCaptureAction>, on item: CaptureItem, displayID: UInt32?, flight: CaptureFlight? = nil) {
        if actions.contains(.showCard) || actions.isEmpty { cards.show(item, displayID: displayID, flight: flight) } else { flight?.dissolve() }
        if actions.contains(.annotate), item.isPicture { openEditor(item) }
        Task {
            do {
                if actions.contains(.pin), item.isPicture { try await pins.pin(item) }
                if actions.contains(.copy) { try await library.copy(item) }
                if actions.contains(.save) { try await library.save(item) }
                guard !actions.contains(.showCard), !actions.contains(.annotate) else { return }
                if actions.contains(.save) {
                    Feedback.show(String(localized: "Saved to \(settings.saveFolder.lastPathComponent)"), symbol: "square.and.arrow.down.fill")
                } else if actions.contains(.copy) { Feedback.show(String(localized: "Copied"), symbol: "doc.on.doc.fill") }
            } catch {
                Feedback.showError(error)
                // Never lose a capture because a later step failed.
                cards.show(item, displayID: displayID)
            }
        }
    }

    // MARK: Opening

    func canCapture() -> Bool {
        guard usesRealScreen else { return true }
        permissions.refresh()
        guard permissions[.screen] == .granted else {
            windows.showOnboarding(focusPermissions: true)
            return false
        }
        return true
    }

    func report(_ error: any Error) {
        switch error {
        case CaptureError.permissionMissing: windows.showOnboarding(focusPermissions: true)
        case CaptureError.sourceGone: Feedback.show(String(localized: "That window or display is no longer there."), symbol: "rectangle.slash", isError: true)
        default: Feedback.showError(error)
        }
    }

    /// Shows the answer in the About section.
    func checkForUpdates() {
        openSettings(.about)
        Task { await updater.check() }
    }

    func openSettings(_ tab: SettingsTab = .general) { windows.showSettings(tab) }

    func openEditor(_ item: CaptureItem) {
        Task { do { windows.showEditor(image: try await item.image(), scale: item.scale, name: item.name) } catch { Feedback.showError(error) } }
    }

    /// Opens a recording for editing, with its separate layers when it has them.
    func editVideo(_ item: CaptureItem) {
        Task {
            do {
                let file = try await item.ready().file
                guard !windows.focusVideoEditor(file) else { return }
                let folder = library.editingFolder(for: item, file: file), package = library.package(for: item)
                let source = if let package { try await VideoSource(package: package, url: file) } else { try await VideoSource(movie: file, scale: item.scale) }
                try showVideo(source, name: item.name, itemID: package != nil || library.owns(file) ? item.id : nil, folder: folder)
            } catch { Feedback.showError(error) }
        }
    }

    private func editVideoFile(_ url: URL) async throws {
        guard !windows.focusVideoEditor(url) else { return }
        let source = try await VideoSource(movie: url)
        try showVideo(source, name: url.deletingPathExtension().lastPathComponent, itemID: nil, folder: Brand.videoProjectsFolder.appending(path: VideoSource.projectKey(for: url)))
    }

    private func showVideo(_ source: VideoSource, name: String, itemID: UUID?, folder: URL) throws {
        // Opening takes a moment; a second click may have been faster.
        guard !windows.focusVideoEditor(source.url) else { return }
        windows.showVideoEditor(try VideoEditorModel(source: source, name: name, itemID: itemID, store: VideoProjectStore(folder: folder), app: self))
    }

    func preview(_ item: CaptureItem) { Task { do { try await PreviewWindow.show(item) } catch { Feedback.showError(error) } } }

    func openClipboard() {
        guard let (image, scale) = Self.clipboardImage() else {
            Feedback.show(String(localized: "There is no image on the clipboard"), symbol: "doc.on.clipboard")
            return
        }
        windows.showEditor(image: SendableImage(image), scale: scale, name: String(localized: "Clipboard"))
    }

    static func clipboardImage(_ pasteboard: NSPasteboard = Brand.pasteboard) -> (CGImage, CGFloat)? {
        if let url = (pasteboard.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL])?.first, let loaded = try? ImageLoader.load(url) { return loaded }
        for type in [NSPasteboard.PasteboardType.png, .tiff] { if let data = pasteboard.data(forType: type), let loaded = try? ImageLoader.load(data) { return loaded } }
        return nil
    }

    /// Files from Finder, the Dock or "Open With".
    func open(_ urls: [URL]) {
        for url in urls {
            if url.isFileURL {
                Task {
                    do {
                        if url.pathExtension == ProjectFile.fileExtension {
                            windows.showProject(try await Task.detached(priority: .userInitiated) { try ProjectFile.read(url) }.value, url: url)
                        } else if UTType(filenameExtension: url.pathExtension)?.conforms(to: .movie) == true {
                            try await editVideoFile(url)
                        } else {
                            let loaded = try await Task.detached(priority: .userInitiated) { () -> (SendableImage, CGFloat) in
                                let result = try ImageLoader.load(url)
                                return (SendableImage(result.image), result.scale)
                            }.value
                            windows.showEditor(image: loaded.0, scale: loaded.1, name: url.deletingPathExtension().lastPathComponent)
                        }
                    } catch { Feedback.showError(error) }
                }
            } else { handle(url) }
        }
    }

    // MARK: URL commands

    /// URLs can come from any web page or app, so they only start things the person sees and can cancel. They never name
    /// a file path and never delete anything.
    func handle(_ url: URL) {
        guard let command = URLCommand(url) else {
            Feedback.show(String(localized: "This link is not a valid \(Brand.name) command."), symbol: "link.badge.plus", isError: true)
            return
        }
        switch command {
        case .capture(let mode, let delay, let action):
            switch mode {
            case .area: capture.begin(.area, delay: delay, action: action)
            case .window: capture.begin(.window, delay: delay, action: action)
            // Whole-screen captures would be silent, so a link always gets a visible countdown.
            case .screen: capture.captureScreens(all: false, delay: max(delay, 3), action: action)
            case .allScreens: capture.captureScreens(all: true, delay: max(delay, 3), action: action)
            case .last: capture.repeatArea(delay: max(delay, 3), action: action)
            case .allInOne: capture.begin(.area, adjustable: true)
            case .scrolling: capture.begin(.scrolling)
            case .text: capture.begin(.text)
            case .color: capture.begin(.color)
            case .measure: measure.begin()
            }
        case .record(let action):
            switch action {
            case .start: if !recorder.isActive { recorder.begin() }
            case .stop: recorder.stop()
            case .pause: if recorder.phase == .recording { recorder.togglePause() }
            case .resume: if recorder.phase == .paused { recorder.togglePause() }
            }
        case .open(let destination):
            switch destination {
            case .history: windows.showHistory()
            case .settings: windows.showSettings(.general)
            case .clipboard: openClipboard()
            }
        }
    }
}
