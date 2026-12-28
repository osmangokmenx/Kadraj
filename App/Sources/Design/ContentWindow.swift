import AppKit
import SwiftUI

/// Window whose own controls reach up into the title bar.
///
/// `NSWindow` answers `undo:` and `redo:` itself, before its controller is asked, so the commands are passed on from here.
/// While text is being edited they belong to the text.
class ContentWindow: NSWindow {
    struct History {
        var canUndo: () -> Bool
        var canRedo: () -> Bool
        var undo: () -> Void
        var redo: () -> Void
    }

    var history: History?
    private var textHistory: UndoManager? { (firstResponder as? NSTextView)?.undoManager }
    private var isEditingText: Bool { firstResponder is NSTextView }

    @objc(undo:) func undoCommand(_ sender: Any?) { if isEditingText { textHistory?.undo() } else { history?.undo() } }
    @objc(redo:) func redoCommand(_ sender: Any?) { if isEditingText { textHistory?.redo() } else { history?.redo() } }

    override func validateMenuItem(_ item: NSMenuItem) -> Bool {
        switch item.action {
        case #selector(undoCommand(_:)): isEditingText ? textHistory?.canUndo == true : history?.canUndo() == true
        case #selector(redoCommand(_:)): isEditingText ? textHistory?.canRedo == true : history?.canRedo() == true
        default: super.validateMenuItem(item)
        }
    }

    /// Fills the window with a view. An empty toolbar gives the window buttons the height of the view's own bar.
    func setContent(_ view: some View) {
        toolbar = NSToolbar()
        toolbarStyle = .unified
        let host = ContentHostingView(rootView: AnyView(view))
        // The view lays out its own bar, so nothing inside has to keep clear of the title bar.
        host.safeAreaRegions = []
        contentView = host
    }

    /// In full screen the toolbar becomes a window of its own that would lie on top of the bar and take its clicks.
    func setToolbar(visible: Bool) { toolbar?.isVisible = visible }
}

/// Views in the title bar normally count as a handle for the window, so a click that slips by a pixel would drag the window
/// instead of pressing the button. Only `WindowDragArea` moves it.
final class ContentHostingView: NSHostingView<AnyView> {
    override var mouseDownCanMoveWindow: Bool { false }
}

extension View {
    /// macOS 26 lays an invisible effect view over the title bar above every scroll view that starts near it. In a window
    /// with its own bar that view takes the clicks meant for the buttons.
    @ViewBuilder func withoutTopScrollEffect() -> some View {
        if #available(macOS 26, *) { scrollEdgeEffectHidden(true, for: .top) } else { self }
    }
}

/// Empty parts of a bar move the window, and a double-click zooms it.
struct WindowDragArea: NSViewRepresentable {
    final class Area: NSView {
        override var mouseDownCanMoveWindow: Bool { false }
        override func mouseDown(with event: NSEvent) { if event.clickCount == 2 { window?.performZoom(nil) } else { window?.performDrag(with: event) } }
    }
    func makeNSView(context: Context) -> Area { Area() }
    func updateNSView(_ view: Area, context: Context) {}
}
