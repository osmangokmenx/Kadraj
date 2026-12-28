import AppKit
import KadrajCore
import SwiftUI

/// Handles the single-key shortcuts before SwiftUI sees them, except while something with its own use for keys has the focus.
final class VideoEditorNSWindow: ContentWindow {
    var onKey: (NSEvent) -> Bool = { _ in false }

    override func sendEvent(_ event: NSEvent) {
        if event.type == .keyDown, attachedSheet == nil, !(firstResponder is NSText), onKey(event) { return }
        super.sendEvent(event)
    }
}

final class VideoEditorWindowController: NSWindowController, NSWindowDelegate, NSMenuItemValidation {
    let model: VideoEditorModel
    private let onClose: (VideoEditorWindowController) -> Void

    init(model: VideoEditorModel, onClose: @escaping (VideoEditorWindowController) -> Void) {
        self.model = model
        self.onClose = onClose
        let area = (NSScreen.underPointer ?? NSScreen.main)?.visibleFrame.insetBy(dx: 30, dy: 30) ?? CGRect(x: 0, y: 0, width: 1200, height: 800)
        let size = CGSize(width: min(1240, area.width), height: min(820, area.height))
        let window = VideoEditorNSWindow(contentRect: CGRect(center: area.center, size: size), styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView], backing: .buffered, defer: true)
        window.titlebarAppearsTransparent = true
        window.titleVisibility = .hidden
        window.title = model.name
        window.isReleasedWhenClosed = false
        window.contentMinSize = CGSize(width: 900, height: 560)
        window.collectionBehavior = [.fullScreenPrimary]
        window.tabbingMode = .disallowed
        super.init(window: window)
        window.delegate = self
        window.history = .init(
            canUndo: { model.cropping == nil && model.history.canUndo }, canRedo: { model.cropping == nil && model.history.canRedo },
            undo: { if model.cropping == nil { model.undo() } }, redo: { if model.cropping == nil { model.redo() } }
        )
        window.setContent(VideoEditorView(model: model))
        window.setContentSize(size)
        window.onKey = { [weak self] in self?.handle($0) ?? false }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("not used") }

    // MARK: Keys

    /// `true` when the key was used.
    func handle(_ event: NSEvent) -> Bool {
        let flags = event.modifierFlags.intersection([.command, .option, .control, .shift])
        guard flags.isDisjoint(with: [.command, .control]), model.isReady else { return false }
        // A focused control in the inspector keeps the keys it needs, for example when moving through it with Tab.
        let key = Int(event.keyCode), inControl = !(window?.firstResponder is TimelineContent || window?.firstResponder is StageView || window?.firstResponder is NSWindow)
        if inControl, [49, 123, 124, 125, 126, 36].contains(key), NSApp.isFullKeyboardAccessEnabled { return false }
        if model.cropping != nil { return cropKey(key, flags) }
        // Held down, only moving makes sense.
        if event.isARepeat, ![123, 124, 125, 126].contains(key) { return true }
        switch key {
        case 49: model.togglePlay()
        case 123: if flags.contains(.shift) { model.skip(-1) } else { model.stepFrames(-1) }
        case 124: if flags.contains(.shift) { model.skip(1) } else { model.stepFrames(1) }
        case 126: model.jumpToCut(-1)
        case 125: model.jumpToCut(1)
        case 115: model.seek(to: 0, exact: true)
        case 119: model.seek(to: model.duration, exact: true)
        case 51, 117: model.deleteSelection()
        case 53:
            guard model.selection != nil else { return false }
            model.selection = nil
        default:
            guard flags.isEmpty else { return false }
            switch event.charactersIgnoringModifiers?.lowercased() {
            case "s": model.split()
            case "z": model.addZoom()
            case "c": model.beginCrop()
            case "m": model.toggleMute()
            case "i": model.removeBeforePlayhead()
            case "o": model.removeAfterPlayhead()
            default: return false
            }
        }
        return true
    }

    private func cropKey(_ key: Int, _ flags: NSEvent.ModifierFlags) -> Bool {
        let step = flags.contains(.shift) ? 10 : 1, resizing = flags.contains(.option)
        switch key {
        case 53: model.endCrop(keep: false)
        case 36, 76: model.endCrop(keep: true)
        case 123: model.updateCrop { $0.nudge(dx: -step, dy: 0, resizing: resizing) }
        case 124: model.updateCrop { $0.nudge(dx: step, dy: 0, resizing: resizing) }
        case 126: model.updateCrop { $0.nudge(dx: 0, dy: -step, resizing: resizing) }
        case 125: model.updateCrop { $0.nudge(dx: 0, dy: step, resizing: resizing) }
        default: return false
        }
        return true
    }

    // MARK: Closing

    func windowShouldClose(_ sender: NSWindow) -> Bool {
        guard model.saveState != .saved || model.export?.isRunning == true else { return true }
        Task { if await confirmClose() { close() } }
        return false
    }

    /// Edits save themselves, so there is only something to ask when that failed or an export is still running.
    func confirmClose() async -> Bool {
        guard let window else { return true }
        if let export = model.export, export.isRunning {
            window.makeKeyAndOrderFront(nil)
            let alert = NSAlert()
            alert.messageText = String(localized: "“\(model.name)” is still being exported.")
            alert.informativeText = String(localized: "Closing now stops the export. Your edits are kept.")
            alert.addButton(withTitle: String(localized: "Keep Exporting"))
            alert.addButton(withTitle: String(localized: "Stop Export")).hasDestructiveAction = true
            guard alert.runModal() == .alertSecondButtonReturn else { return false }
            await export.cancelAndWait()
            model.export = nil
        }
        while await !model.save() {
            window.makeKeyAndOrderFront(nil)
            let alert = NSAlert()
            alert.alertStyle = .warning
            alert.messageText = String(localized: "The edits to “\(model.name)” could not be saved.")
            if case .failed(let reason) = model.saveState { alert.informativeText = reason }
            alert.addButton(withTitle: String(localized: "Try Again"))
            alert.addButton(withTitle: String(localized: "Cancel"))
            alert.addButton(withTitle: String(localized: "Close Without Saving")).hasDestructiveAction = true
            switch alert.runModal() {
            case .alertFirstButtonReturn: continue
            case .alertThirdButtonReturn: return true
            default: return false
            }
        }
        return true
    }

    func windowWillEnterFullScreen(_ notification: Notification) { (window as? ContentWindow)?.setToolbar(visible: false) }
    func windowWillExitFullScreen(_ notification: Notification) { (window as? ContentWindow)?.setToolbar(visible: true) }

    func windowWillClose(_ notification: Notification) {
        model.close()
        window?.contentView = nil
        onClose(self)
    }

    func windowDidMiniaturize(_ notification: Notification) { model.pause() }

    // MARK: Commands

    @objc func delete(_ sender: Any?) { model.deleteSelection() }
    @objc func exportVideo(_ sender: Any?) {
        guard model.isReady, model.export == nil else { return }
        model.pause()
        model.export = VideoExportModel(editor: model)
    }
    @objc func exportAs(_ sender: Any?) { exportVideo(sender) }
    @objc func saveDocument(_ sender: Any?) { Task { await model.save() } }
    @objc func zoomIn(_ sender: Any?) { model.timelineZoom = min(1, model.timelineZoom + 0.12) }
    @objc func zoomOut(_ sender: Any?) { model.timelineZoom = max(0, model.timelineZoom - 0.12) }
    @objc func zoomToFit(_ sender: Any?) { model.timelineZoom = 0 }

    func validateMenuItem(_ item: NSMenuItem) -> Bool {
        guard model.cropping == nil else { return false }
        return switch item.action {
        case #selector(delete(_:)): model.canDelete
        case #selector(exportVideo(_:)), #selector(exportAs(_:)): model.isReady
        default: true
        }
    }
}
