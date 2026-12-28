import AppKit
import SwiftUI

/// Holds the history strip above the Dock. It goes away like a menu: with Escape, with a click anywhere else, or once a
/// capture was opened or copied.
final class HistoryPanel: FloatingPanel {
    private var monitor: Any?
    private var onClose: (() -> Void)?

    init(app: AppController, screen: NSScreen, onClose: @escaping () -> Void) {
        self.onClose = onClose
        super.init(level: .floating)
        title = String(localized: "History")
        let model = HistoryModel(app: app)
        model.onDone = { [weak self] in self?.close() }
        let area = screen.visibleFrame.insetBy(dx: 12, dy: 12)
        let host = PanelHostingView(rootView: AnyView(HistoryView(app: app, model: model)))
        host.sizingOptions = []
        contentView = host
        setFrame(CGRect(x: area.minX, y: area.minY, width: area.width, height: HistoryView.height), display: false)
        onCancel = { [weak self] in self?.close() }
    }

    func show() {
        let target = frame
        alphaValue = 0
        if !DS.Motion.reduced { setFrameOrigin(CGPoint(x: target.minX, y: target.minY - 28)) }
        makeKeyAndOrderFront(nil)
        NSAnimationContext.runAnimationGroup { context in
            context.duration = DS.Motion.duration(DS.Motion.standard)
            context.timingFunction = CAMediaTimingFunction(controlPoints: 0.2, 0.9, 0.3, 1)
            animator().alphaValue = 1
            animator().setFrame(target, display: true)
        }
        // Clicks in other apps are not sent here.
        monitor = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .rightMouseDown]) { [weak self] _ in self?.close() }
    }

    override func resignKey() {
        super.resignKey()
        DispatchQueue.main.async { [weak self] in
            // A preview belongs to the strip, and a file on its way to another app still needs it.
            guard let self, isVisible, !isKeyWindow, !(NSApp.keyWindow is PreviewWindow), NSEvent.pressedMouseButtons == 0 else { return }
            close()
        }
    }

    override func close() {
        guard let onClose else { return }
        self.onClose = nil
        if let monitor { NSEvent.removeMonitor(monitor) }
        monitor = nil
        onClose()
        dismiss {
            // Breaks the hosting view's references, so the memory is returned.
            self.contentView = nil
        }
    }

    /// A mouse wheel only turns up and down, but the strip runs sideways.
    override func sendEvent(_ event: NSEvent) {
        if event.type == .scrollWheel, abs(event.scrollingDeltaY) > abs(event.scrollingDeltaX), let scroll = contentView.flatMap(Self.scrollView) {
            let clip = scroll.contentView, step = event.scrollingDeltaY * (event.hasPreciseScrollingDeltas ? 1 : 40)
            let end = max(0, (scroll.documentView?.frame.width ?? 0) - clip.bounds.width)
            clip.scroll(to: CGPoint(x: (clip.bounds.minX - step).clamped(to: 0...end), y: clip.bounds.minY))
            scroll.reflectScrolledClipView(clip)
        } else { super.sendEvent(event) }
    }

    private static func scrollView(_ view: NSView) -> NSScrollView? { (view as? NSScrollView) ?? view.subviews.lazy.compactMap(scrollView).first }
}
