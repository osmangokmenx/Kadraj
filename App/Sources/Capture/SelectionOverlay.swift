import AppKit
import KadrajCore
import SwiftUI

extension NSWindow.Level {
    /// Above the menu bar and the Dock but below open menus, so the toolbar's own menus stay visible.
    static let captureOverlay = NSWindow.Level(NSWindow.Level.popUpMenu.rawValue - 5)
    static let capturePlacement = NSWindow.Level(NSWindow.Level.popUpMenu.rawValue - 4)
    static let captureToolbar = NSWindow.Level(NSWindow.Level.popUpMenu.rawValue - 3)
}

final class OverlayPanel: FloatingPanel {
    init(screenFrame: NSRect) {
        super.init(contentRect: screenFrame, level: .captureOverlay)
        hasShadow = false
        acceptsMouseMovedEvents = true
        // Covers the menu bar and Dock without AppKit moving it out of the way.
        setFrame(screenFrame, display: false)
    }

    override func constrainFrameRect(_ frameRect: NSRect, to screen: NSScreen?) -> NSRect { frameRect }
}

/// Runs one selection at a time across all displays.
///
/// The windows are created ahead of time, so showing them only takes one screen refresh. Pictures of the displays arrive
/// a moment later and freeze the screen underneath. Escape always works: it is registered as a global shortcut while the
/// overlay is open, so it does not depend on keyboard focus.
final class SelectionOverlay {
    private struct Surface {
        let panel: OverlayPanel
        let view: OverlayView
    }

    private(set) var model = OverlayModel(OverlayRequest(mode: .area))
    private var surfaces: [Surface] = []
    private var toolbar: FloatingPanel?
    private var completion: ((OverlayResult?) -> Void)?
    private var escapeKey: UInt32?
    private var loading: Task<Void, Never>?
    private var active: OverlayView?
    private var prepared: DisplayLayout?
    private let capturer: any ScreenCapturing
    private let settings: SettingsStore
    /// Extra content under the toolbar in record mode, and placement previews inside the selection.
    var recordAccessory: ((SelectionOverlay) -> AnyView)?
    /// Without a display there is no recording to prepare; without a rectangle its area is not chosen yet.
    var onRecordLayout: ((CGRect?, DisplayInfo?) -> Void)?
    /// Measuring is a tool of its own, so choosing it closes this overlay.
    var onMeasure: (() -> Void)?
    private(set) var lastLatency: Double = 0

    var isOpen: Bool { completion != nil }
    var showCrosshair: Bool { settings.value.capture.showCrosshair }
    var showLoupe: Bool { settings.value.capture.showLoupe }
    var colorFormat: ColorFormat { settings.value.capture.colorFormat }

    init(capturer: any ScreenCapturing, settings: SettingsStore) {
        self.capturer = capturer
        self.settings = settings
    }

    /// Builds the windows for the current displays while nothing is happening.
    func prepare() {
        let layout = DisplayLayout.current
        guard !isOpen, prepared != layout else { return }
        surfaces.forEach { $0.panel.close() }
        surfaces = layout.displays.map { display in
            let panel = OverlayPanel(screenFrame: display.frame), view = OverlayView(display: display, session: self)
            panel.contentView = view
            panel.onCancel = { [weak self] in self?.cancel() }
            return Surface(panel: panel, view: view)
        }
        prepared = layout
    }

    func begin(_ request: OverlayRequest, completion: @escaping (OverlayResult?) -> Void) {
        let interval = Signposts.capture.beginInterval("overlay"), start = ProcessInfo.processInfo.systemUptime
        if isOpen { cancel() }
        prepare()
        guard !surfaces.isEmpty else {
            completion(nil)
            return
        }
        model = OverlayModel(request)
        self.completion = completion
        let mouse = NSEvent.mouseLocation
        active = surfaces.first { NSMouseInRect(mouse, $0.view.display.frame, false) }?.view ?? surfaces[0].view
        for surface in surfaces {
            surface.view.selection = SelectionModel(bounds: surface.view.display.localBounds, scale: surface.view.display.scale)
        }
        escapeKey = HotKeyCenter.shared.register(KeyCombo(keyCode: 53, modifiers: [])) { [weak self] in self?.cancel() }
        for surface in surfaces {
            surface.view.refresh()
            surface.panel.alphaValue = 1
            surface.panel.orderFrontRegardless()
        }
        if let active, let panel = active.window {
            panel.makeKey()
            panel.makeFirstResponder(active)
            let point = active.convert(panel.mouseLocationOutsideOfEventStream, from: nil)
            if active.bounds.contains(point) { active.pointerMoved(to: point) }
        }
        CATransaction.flush()
        lastLatency = ProcessInfo.processInfo.systemUptime - start
        Signposts.capture.endInterval("overlay", interval)
        if request.adjustable { showToolbar() }
        load(freeze: request.freeze)
    }

    private func load(freeze: Bool) {
        var options = CaptureOptions(settings.value.capture)
        options.excludedWindows = FloatingPanel.hiddenFromCapture
        let ids = surfaces.map(\.view.display.id), capturer = capturer
        loading = Task { [weak self, options] in
            do {
                async let windows = capturer.windows()
                for snapshot in try await capturer.snapshots(ids, options: options) {
                    guard !Task.isCancelled, let self else { return }
                    surfaces.first { $0.view.display.id == snapshot.displayID }?.view.show(snapshot, frozen: freeze)
                }
                let list = try await windows
                guard !Task.isCancelled else { return }
                self?.setWindows(list)
            } catch is CancellationError {
            } catch {
                // Without a picture there is nothing to select from, so never leave a dead overlay behind.
                guard let self, !Task.isCancelled else { return }
                cancel()
                AppController.shared.report(error)
            }
        }
    }

    private func setWindows(_ windows: [WindowInfo]) {
        let layout = DisplayLayout.current
        for surface in surfaces {
            let display = surface.view.display
            surface.view.windows = windows.map { ($0, layout.local(layout.flipped($0.frame), in: display)) }.filter { $0.1.intersects(display.localBounds) }
            if let pointer = surface.view.pointer { surface.view.pointerMoved(to: pointer) }
        }
    }

    // MARK: Called by the views

    func isActive(_ view: OverlayView) -> Bool { active === view }

    func pointerIsOver(_ view: OverlayView) {
        // An adjustable selection stays where it is until another display is clicked.
        guard active !== view, !(model.adjustable && model.picking == .area && model.hasSelection) else { return }
        let previous = active
        active = view
        view.window?.makeKey()
        view.window?.makeFirstResponder(view)
        previous?.refresh()
        view.refresh()
        placeToolbar()
    }

    func clearOtherSelections(than view: OverlayView) {
        active = view
        for surface in surfaces where surface.view !== view && surface.view.selection.rect != nil {
            surface.view.selection.select(nil)
            surface.view.refresh()
        }
        if let aspect = model.aspect, view.selection.aspect != aspect.value { view.selection.setAspect(aspect.value) }
    }

    func selectionChanged(_ view: OverlayView) {
        let size = view.selection.pixelSize, has = view.selection.hasUsableSelection
        if model.pixelSize != size { model.pixelSize = size }
        if model.hasSelection != has { model.hasSelection = has }
        toolbar?.isHiddenWhileDragging = view.selection.isInteracting
        placeToolbar()
        notifyRecordLayout()
    }

    // MARK: Called by the toolbar

    /// A mode picked in the bar or with its key. What is already selected is captured right away, and so is a whole screen.
    func choose(_ mode: OverlayMode) {
        switchMode(mode)
        guard isOpen else { return }
        switch mode {
        case .screen: confirm()
        case .area, .text, .scrolling: if model.hasSelection { confirm() }
        default: break
        }
    }

    /// From the recording options back to the bar with all modes.
    func leaveRecording() {
        switchMode(.area)
        model.hasChosen = false
    }

    func windowChosen(_ value: Bool) { if model.hasWindow != value { model.hasWindow = value } }

    func switchMode(_ mode: OverlayMode) {
        if mode == .measure {
            cancel()
            onMeasure?()
            return
        }
        model.mode = mode
        model.hasChosen = true
        model.hasWindow = false
        surfaces.forEach { surface in
            if let pointer = surface.view.pointer { surface.view.pointerMoved(to: pointer) } else { surface.view.refresh() }
        }
        placeToolbar()
        notifyRecordLayout()
    }

    func setRecordSource(_ source: RecordSource) {
        model.recordSource = source
        switchMode(.record)
    }

    func setPixelSize(width: Int?, height: Int?) {
        guard let active else { return }
        active.selection.setPixelSize(width: width, height: height)
        active.refresh()
        selectionChanged(active)
    }

    func setAspect(_ aspect: AspectRatio?) {
        model.aspect = aspect
        guard let active else { return }
        active.selection.setAspect(aspect?.value)
        active.refresh()
        selectionChanged(active)
    }

    // MARK: Toolbar

    private func showToolbar() {
        let panel = FloatingPanel(level: .captureToolbar)
        panel.onCancel = { [weak self] in self?.cancel() }
        panel.setSwiftUI(OverlayToolbar(session: self, model: model, accessory: recordAccessory?(self)))
        toolbar = panel
        placeToolbar()
        panel.orderFrontRegardless()
        // The size fields wait for a click; arrow keys belong to the selection.
        panel.makeFirstResponder(nil)
        active?.window?.makeKey()
        notifyRecordLayout()
    }

    /// Recalculates the position after its content changed size.
    func toolbarSizeChanged() { DispatchQueue.main.async { [weak self] in self?.placeToolbar() } }

    private func placeToolbar() {
        guard let toolbar, let active, let content = toolbar.contentView else { return }
        // Always in the same place at the bottom of the screen, whatever is selected.
        let size = content.fittingSize, bounds = active.bounds
        let origin = CGPoint(x: max(8, bounds.midX - size.width / 2), y: max(34, bounds.maxY - size.height - 28))
        let frame = DisplayLayout.current.global(CGRect(origin: origin, size: size), from: active.display)
        if toolbar.frame != frame { toolbar.setFrame(frame, display: true) }
    }

    /// Placement previews follow changed recording options.
    func refreshRecordLayout() { notifyRecordLayout() }

    private func notifyRecordLayout() {
        guard let onRecordLayout else { return }
        guard isOpen, model.isRecordSetup, let active else {
            onRecordLayout(nil, nil)
            return
        }
        switch model.picking {
        case .area: onRecordLayout(active.selection.hasUsableSelection ? active.selection.rect : nil, active.display)
        case .screen: onRecordLayout(active.bounds, active.display)
        default: onRecordLayout(active.windows.first { $0.info.id == active.hovered?.id }?.rect, active.display)
        }
    }

    // MARK: Ending

    func confirm() {
        guard isOpen, let active else { return }
        let display = active.display, snapshot = active.snapshot
        let frozenAllowed = settings.value.capture.freezeScreen && model.delay == 0
        let target: OverlayTarget
        switch model.picking {
        case .area:
            guard active.selection.hasUsableSelection, let rect = active.selection.rect else {
                NSSound.beep()
                return
            }
            let pixels = DisplayLayout.current.pixels(rect, in: display)
            let image = frozenAllowed ? snapshot.flatMap { $0.image.cgImage.croppedClamped(to: pixels) }.map(SendableImage.init) : nil
            settings.value.capture.lastArea = RememberedArea(displayID: display.id, rect: rect)
            target = .area(display, rect, image: image)
        case .window:
            guard let window = active.hovered else {
                NSSound.beep()
                return
            }
            target = .window(window)
        case .screen: target = .screen(display, image: frozenAllowed ? snapshot?.image : nil)
        case .color:
            guard let pointer = active.pointer, let snapshot,
                  let color = PixelSampler().color(snapshot.image.cgImage, x: Int(pointer.x * snapshot.scale), y: Int(pointer.y * snapshot.scale)) else { return }
            target = .color(color)
        default: return
        }
        finish(OverlayResult(mode: model.mode, target: target, delay: model.delay))
    }

    /// Both kinds of recording have a button of their own. The choice is remembered for the shortcut.
    func record(_ format: RecordingFormat) {
        if settings.value.recording.format != format { settings.value.recording.format = format }
        confirm()
    }

    func cancel() { finish(nil) }

    private func finish(_ result: OverlayResult?) {
        guard let completion else { return }
        self.completion = nil
        loading?.cancel()
        loading = nil
        if let escapeKey { HotKeyCenter.shared.unregister(escapeKey) }
        escapeKey = nil
        onRecordLayout?(nil, nil)
        toolbar?.close()
        toolbar = nil
        for surface in surfaces {
            surface.panel.orderOut(nil)
            surface.view.releaseImages()
        }
        active = nil
        NSCursor.arrow.set()
        completion(result)
    }

    /// Entry points for tests and the snapshot mode.
    var views: [OverlayView] { surfaces.map(\.view) }
    var panels: [NSWindow] { surfaces.map(\.panel) + (toolbar.map { [$0] } ?? []) }
}

private extension FloatingPanel {
    /// The toolbar steps aside while the selection is being dragged.
    var isHiddenWhileDragging: Bool {
        get { alphaValue < 1 }
        set {
            let target: CGFloat = newValue ? 0 : 1
            if alphaValue != target { alphaValue = target }
            ignoresMouseEvents = newValue
        }
    }
}

extension CaptureOptions {
    init(_ settings: CaptureSettings) { self.init(includeCursor: settings.includeCursor, hideDesktopIcons: settings.hideDesktopIcons, hideWidgets: settings.hideWidgets) }
}
