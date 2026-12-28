import AppKit
import KadrajCore
import SwiftUI

/// What the toolbar shows.
@Observable
final class MeasureModel {
    var value: String?
    var count = 0
    var isBusy = false
}

/// Runs the measuring tool across all displays, on a frozen picture of each. Escape always closes it.
final class MeasureOverlay {
    private struct Surface {
        let panel: OverlayPanel
        let view: MeasureView
    }

    let model = MeasureModel()
    private unowned let app: AppController
    private var surfaces: [Surface] = []
    private var toolbar: FloatingPanel?
    private var moves: (any NSObjectProtocol)?
    private var escapeKey: UInt32?
    private var loading: Task<Void, Never>?
    private var active: MeasureView?
    /// Where the toolbar was put last, to notice when the person moves it.
    private var placed: CGRect?

    init(app: AppController) { self.app = app }

    var isOpen: Bool { !surfaces.isEmpty }
    var store: SettingsStore { app.settings }
    var settings: MeasureSettings { app.settings.value.measure }
    var showLoupe: Bool { app.settings.value.capture.showLoupe }
    var colorFormat: ColorFormat { app.settings.value.capture.colorFormat }

    // MARK: Opening and closing

    /// The same shortcut closes the tool again.
    func toggle() { if isOpen { end() } else { begin() } }

    func begin() {
        guard !isOpen, app.canCapture() else { return }
        app.overlay.cancel()
        surfaces = DisplayLayout.current.displays.map { display in
            let panel = OverlayPanel(screenFrame: display.frame), view = MeasureView(display: display, session: self)
            panel.contentView = view
            panel.onCancel = { [weak self] in self?.end() }
            return Surface(panel: panel, view: view)
        }
        guard !surfaces.isEmpty else { return }
        model.value = nil
        model.count = 0
        model.isBusy = false
        escapeKey = HotKeyCenter.shared.register(KeyCombo(keyCode: 53, modifiers: [])) { [weak self] in self?.end() }
        active = surfaces.first { NSMouseInRect(NSEvent.mouseLocation, $0.view.display.frame, false) }?.view ?? surfaces[0].view
        // The pictures are taken first, so neither the panels nor the toolbar can be in them.
        load()
    }

    private func load() {
        var options = CaptureOptions(app.settings.value.capture)
        options.excludedWindows = FloatingPanel.hiddenFromCapture
        // Always without the pointer: it would hide what is being measured.
        options.includeCursor = false
        let ids = surfaces.map(\.view.display.id), capturer = app.capturer
        loading = Task { [weak self, options] in
            do {
                let snapshots = try await capturer.snapshots(ids, options: options)
                let detectors = try await Task.detached(priority: .userInitiated) { try snapshots.map { try EdgeDetector($0.image.cgImage) } }.value
                guard !Task.isCancelled, let self, isOpen else { return }
                for (snapshot, detector) in zip(snapshots, detectors) { surfaces.first { $0.view.display.id == snapshot.displayID }?.view.show(snapshot, detector: detector) }
                present()
            } catch is CancellationError {
            } catch {
                guard let self, !Task.isCancelled else { return }
                end()
                app.report(error)
            }
        }
    }

    private func present() {
        for surface in surfaces { surface.panel.orderFrontRegardless() }
        guard let active, let panel = active.window else { return }
        panel.makeKey()
        panel.makeFirstResponder(active)
        let point = active.convert(panel.mouseLocationOutsideOfEventStream, from: nil)
        if active.bounds.contains(point) { active.pointerMoved(to: point) }
        showToolbar()
    }

    func end() {
        guard isOpen else { return }
        loading?.cancel()
        loading = nil
        if let escapeKey { HotKeyCenter.shared.unregister(escapeKey) }
        escapeKey = nil
        moves.map(NotificationCenter.default.removeObserver)
        moves = nil
        toolbar?.close()
        toolbar = nil
        placed = nil
        for surface in surfaces {
            surface.panel.orderOut(nil)
            surface.view.releaseImages()
            surface.panel.contentView = nil
            surface.panel.close()
        }
        surfaces = []
        active = nil
        NSCursor.arrow.set()
    }

    // MARK: Toolbar

    private func showToolbar() {
        guard let active else { return }
        let panel = FloatingPanel(level: .captureToolbar)
        panel.onCancel = { [weak self] in self?.end() }
        panel.isMovableByWindowBackground = true
        panel.becomesKeyOnlyIfNeeded = true
        panel.setSwiftUI(MeasureToolbar(session: self, store: app.settings, model: model))
        toolbar = panel
        placeToolbar()
        moves = NotificationCenter.default.addObserver(forName: NSWindow.didMoveNotification, object: panel, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.surfaces.forEach { $0.view.refresh() } }
        }
        panel.present()
        active.window?.makeKey()
    }

    /// Where the toolbar is on a display, for the readouts to keep clear of.
    func toolbarFrame(in view: MeasureView) -> CGRect? {
        guard let toolbar, let window = view.window else { return nil }
        let frame = view.convert(window.convertFromScreen(toolbar.frame), from: nil)
        return frame.intersects(view.bounds) ? frame : nil
    }

    /// Readouts avoid the toolbar on their own. Only when one has nowhere else to go does the toolbar move, unless the person
    /// has put it somewhere.
    private func placeToolbar() {
        guard let toolbar, let active, let size = toolbar.contentView?.fittingSize, placed == nil || toolbar.frame == placed else { return }
        let bounds = active.bounds, taken = active.readouts.map { $0.insetBy(dx: -8, dy: -8) }, middle = bounds.midX - size.width / 2, low = bounds.maxY - size.height - 96
        let places = [CGPoint(x: middle, y: low), CGPoint(x: middle, y: 48), CGPoint(x: 24, y: low), CGPoint(x: bounds.maxX - size.width - 24, y: low), CGPoint(x: 24, y: 48), CGPoint(x: bounds.maxX - size.width - 24, y: 48)]
        func isFree(_ frame: CGRect) -> Bool { !taken.contains { $0.intersects(frame) } }
        if placed != nil, let now = toolbarFrame(in: active), isFree(now) { return }
        let origin = places.first { isFree(CGRect(origin: $0, size: size)) } ?? places[0]
        let frame = DisplayLayout.current.global(CGRect(origin: origin, size: size), from: active.display)
        toolbar.setFrame(frame, display: true, animate: false)
        placed = toolbar.frame
        surfaces.forEach { $0.view.refresh() }
    }

    /// The toolbar gets out of the way while an area is dragged.
    func isDragging(_ value: Bool) {
        toolbar?.alphaValue = value ? 0 : 1
        toolbar?.ignoresMouseEvents = value
    }

    // MARK: Called by the views

    func pointerIsOver(_ view: MeasureView) {
        guard active !== view else { return }
        active = view
        view.window?.makeKey()
        view.window?.makeFirstResponder(view)
        changed()
    }

    func changed() {
        model.count = surfaces.reduce(0) { $0 + $1.view.kept.count }
        model.value = active.flatMap { view in view.kept.first { $0.id == view.selected }.map(view.text) }
        placeToolbar()
    }

    // MARK: Commands

    func toggleUnit() { setUnit(settings.displayUnit == .points ? .pixels : .points) }

    func setUnit(_ unit: MeasureUnit) {
        app.settings.value.measure.displayUnit = unit
        settingsChanged()
    }

    func setAxis(_ axis: MeasureAxis) {
        app.settings.value.measure.axis = axis
        settingsChanged()
    }

    func toggleAxis() {
        active?.toggleAxis()
        // The chosen measurement and the next one point the same way.
        let chosen = active.flatMap { view in view.kept.first { $0.id == view.selected }?.axis }
        setAxis(chosen ?? settings.axis.other)
    }

    func toggleSnapping() { app.settings.value.measure.snapsToEdges.toggle() }

    func changeTolerance(by step: Int) { setTolerance(settings.tolerance + step) }

    func setTolerance(_ value: Int) {
        app.settings.value.measure.tolerance = value.clamped(to: EdgeDetector.tolerances)
        settingsChanged()
    }

    private func settingsChanged() {
        surfaces.forEach { $0.view.settingsChanged() }
        changed()
    }

    func clear() { surfaces.forEach { $0.view.clear() } }

    func copy() {
        guard let active, let measurement = active.current else {
            NSSound.beep()
            return
        }
        let text = active.text(measurement)
        Brand.pasteboard.clearContents()
        Brand.pasteboard.setString(text, forType: .string)
        Feedback.play(.done)
        Feedback.show(String(localized: "Copied \(text)"), symbol: "ruler")
    }

    /// Takes the frozen screen with everything that was measured on it.
    func capture() {
        guard let active, let snapshot = active.snapshot, !model.isBusy else { return }
        let shapes = active.kept.isEmpty ? active.live.map { [$0] } ?? [] : active.kept, unit = settings.displayUnit
        model.isBusy = true
        Task {
            do {
                let image = try await Task.detached(priority: .userInitiated) { SendableImage(try MeasureRenderer.render(shapes, on: snapshot.image.cgImage, scale: snapshot.scale, unit: unit)) }.value
                end()
                await app.capture.finish(image, scale: snapshot.scale, displayID: snapshot.displayID)
            } catch {
                model.isBusy = false
                app.report(error)
            }
        }
    }

    /// Entry points for tests and the snapshot mode.
    var views: [MeasureView] { surfaces.map(\.view) }
    var panels: [NSWindow] { surfaces.map(\.panel) + (toolbar.map { [$0] } ?? []) }
}
