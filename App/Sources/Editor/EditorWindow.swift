import AppKit
import KadrajCore
import SwiftUI
import UniformTypeIdentifiers

/// Menu commands of the editor. The front window's controller answers them.
@objc protocol EditorActions {
    func saveDocument(_ sender: Any?)
    func exportAs(_ sender: Any?)
    func saveProject(_ sender: Any?)
    func copyImage(_ sender: Any?)
    func duplicateItems(_ sender: Any?)
    func bringToFront(_ sender: Any?)
    func bringForward(_ sender: Any?)
    func sendBackward(_ sender: Any?)
    func sendToBack(_ sender: Any?)
    func zoomIn(_ sender: Any?)
    func zoomOut(_ sender: Any?)
    func zoomToFit(_ sender: Any?)
    func actualSize(_ sender: Any?)
    func toggleBackground(_ sender: Any?)
}

final class EditorWindowController: NSWindowController, NSWindowDelegate, NSMenuItemValidation, EditorActions {
    static let openTypes: [UTType] = [.png, .jpeg, .heic, .tiff, .webP, .bmp, .gif, .mpeg4Movie, .quickTimeMovie] + [UTType("io.github.kadraj.project")].compactMap { $0 }

    let model: EditorModel
    private let onClose: (EditorWindowController) -> Void

    init(model: EditorModel, onClose: @escaping (EditorWindowController) -> Void) {
        self.model = model
        self.onClose = onClose
        let points = CGSize(width: model.document.canvas.width / model.document.scale, height: model.document.canvas.height / model.document.scale)
        let area = (NSScreen.underPointer ?? NSScreen.main)?.visibleFrame.insetBy(dx: 40, dy: 40) ?? CGRect(x: 0, y: 0, width: 1200, height: 800)
        let size = CGSize(width: (points.width + 120).clamped(to: 980...max(980, area.width)), height: (points.height + 200).clamped(to: 600...max(600, area.height)))
        let window = ContentWindow(contentRect: CGRect(center: area.center, size: size), styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView], backing: .buffered, defer: true)
        window.titlebarAppearsTransparent = true
        window.titleVisibility = .hidden
        window.title = model.name
        window.isReleasedWhenClosed = false
        window.contentMinSize = CGSize(width: 900, height: 520)
        window.collectionBehavior = [.fullScreenPrimary]
        window.tabbingMode = .disallowed
        super.init(window: window)
        window.delegate = self
        window.history = .init(canUndo: { model.history.canUndo }, canRedo: { model.history.canRedo }, undo: { model.undo() }, redo: { model.redo() })
        window.setContent(EditorView(model: model))
        model.onCopied = { [weak self] in self?.close() }
        window.setContentSize(size)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("not used") }

    // MARK: Closing

    func windowShouldClose(_ sender: NSWindow) -> Bool {
        guard model.hasUnsavedChanges else { return true }
        Task { if await confirmClose() { close() } }
        return false
    }

    func confirmClose() async -> Bool {
        guard let window, model.hasUnsavedChanges else { return true }
        window.makeKeyAndOrderFront(nil)
        let alert = NSAlert()
        alert.messageText = String(localized: "Keep your changes to “\(model.name)”?")
        alert.informativeText = String(localized: "A project keeps every arrow and text editable.")
        alert.addButton(withTitle: String(localized: "Save Project…"))
        alert.addButton(withTitle: String(localized: "Cancel"))
        let discard = alert.addButton(withTitle: String(localized: "Don’t Save"))
        discard.hasDestructiveAction = true
        discard.keyEquivalent = "d"
        discard.keyEquivalentModifierMask = .command
        switch await alert.beginSheetModal(for: window) {
        case .alertFirstButtonReturn:
            if let url = model.projectURL { return await model.writeProject(to: url) }
            let panel = NSSavePanel()
            panel.allowedContentTypes = [UTType("io.github.kadraj.project") ?? .package]
            panel.nameFieldStringValue = model.name
            guard await panel.beginSheetModal(for: window) == .OK, let url = panel.url else { return false }
            return await model.writeProject(to: url)
        case .alertThirdButtonReturn: return true
        default: return false
        }
    }

    func windowWillEnterFullScreen(_ notification: Notification) { (window as? ContentWindow)?.setToolbar(visible: false) }
    func windowWillExitFullScreen(_ notification: Notification) { (window as? ContentWindow)?.setToolbar(visible: true) }

    func windowWillClose(_ notification: Notification) {
        window?.contentView = nil
        onClose(self)
    }

    // MARK: Commands

    @objc func copy(_ sender: Any?) { if model.selection.isEmpty { model.copyImage() } else { model.copySelection() } }
    @objc func cut(_ sender: Any?) {
        model.copySelection()
        model.deleteSelection()
    }
    @objc func paste(_ sender: Any?) { model.paste() }
    @objc func delete(_ sender: Any?) { model.deleteSelection() }
    override func selectAll(_ sender: Any?) {
        model.tool = .select
        model.selection = Set(model.document.items.map(\.id))
    }
    func saveDocument(_ sender: Any?) { model.save() }
    func exportAs(_ sender: Any?) { model.exportAs(from: window) }
    func saveProject(_ sender: Any?) { model.saveProject() }
    func copyImage(_ sender: Any?) { model.copyImage() }
    func duplicateItems(_ sender: Any?) { model.duplicateSelection() }
    func bringToFront(_ sender: Any?) { model.reorder(.front) }
    func bringForward(_ sender: Any?) { model.reorder(.forward) }
    func sendBackward(_ sender: Any?) { model.reorder(.backward) }
    func sendToBack(_ sender: Any?) { model.reorder(.back) }
    func zoomIn(_ sender: Any?) { model.zoomCommand(.zoomIn) }
    func zoomOut(_ sender: Any?) { model.zoomCommand(.zoomOut) }
    func zoomToFit(_ sender: Any?) { model.zoomCommand(.fit) }
    func actualSize(_ sender: Any?) { model.zoomCommand(.actual) }
    func toggleBackground(_ sender: Any?) { model.toggleBackgroundPanel() }

    func validateMenuItem(_ item: NSMenuItem) -> Bool {
        switch item.action {
        case #selector(cut(_:)), #selector(delete(_:)), #selector(duplicateItems(_:)), #selector(bringToFront(_:)), #selector(bringForward(_:)), #selector(sendBackward(_:)), #selector(sendToBack(_:)):
            !model.selection.isEmpty
        default: true
        }
    }
}
