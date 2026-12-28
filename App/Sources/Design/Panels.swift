import AppKit
import SwiftUI

/// Base for every floating Kadraj window. These never activate the app and never appear in captures.
class FloatingPanel: NSPanel {
    var allowsKey = true
    /// Called for Escape when nothing inside handled it.
    var onCancel: (() -> Void)?

    init(contentRect: NSRect = .zero, level: NSWindow.Level = .floating, resizable: Bool = false) {
        var style: NSWindow.StyleMask = [.borderless, .nonactivatingPanel]
        if resizable { style.insert(.resizable) }
        super.init(contentRect: contentRect, styleMask: style, backing: .buffered, defer: false)
        self.level = level
        isOpaque = false
        backgroundColor = .clear
        hasShadow = true
        hidesOnDeactivate = false
        isReleasedWhenClosed = false
        animationBehavior = .none
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
        isMovableByWindowBackground = false
        // Floating surfaces are dark in both appearances, and so are their menus and controls.
        appearance = NSAppearance(named: .darkAqua)
    }

    override var canBecomeKey: Bool { allowsKey }
    override var canBecomeMain: Bool { false }
    override func cancelOperation(_ sender: Any?) { onCancel?() }
}

/// Hosting view that reacts to the first click even when its panel is not key.
/// Not generic on purpose: Swift 6.3 crashes while optimising the deinitialiser of a generic subclass.
final class PanelHostingView: NSHostingView<AnyView> {
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override var isOpaque: Bool { false }
}

extension NSWindow {
    func setSwiftUI<Content: View>(_ view: Content) {
        let host = PanelHostingView(rootView: AnyView(view))
        host.sizingOptions = [.intrinsicContentSize]
        contentView = host
        // SwiftUI reports no size until it has been laid out once in a window with room.
        if frame.isEmpty { setContentSize(CGSize(width: 800, height: 600)) }
        host.layoutSubtreeIfNeeded()
        setContentSize(host.fittingSize)
    }

    /// Fades a panel in without taking focus.
    func present(duration: Double = DS.Motion.quick) {
        alphaValue = 0
        orderFrontRegardless()
        NSAnimationContext.runAnimationGroup { context in
            context.duration = DS.Motion.duration(duration)
            animator().alphaValue = 1
        }
    }

    func dismiss(duration: Double = DS.Motion.quick, then: @escaping @MainActor () -> Void = {}) {
        NSAnimationContext.runAnimationGroup { context in
            context.duration = DS.Motion.duration(duration)
            animator().alphaValue = 0
        } completionHandler: {
            MainActor.assumeIsolated {
                self.orderOut(nil)
                self.alphaValue = 1
                then()
            }
        }
    }
}

extension NSScreen {
    var displayID: CGDirectDisplayID { deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? CGDirectDisplayID ?? 0 }
    static func withID(_ id: CGDirectDisplayID) -> NSScreen? { screens.first { $0.displayID == id } }
    static var underPointer: NSScreen? { screens.first { NSMouseInRect(NSEvent.mouseLocation, $0.frame, false) } ?? main }
}

extension NSWindow {
    /// Nil for windows without a server window. Status item windows report numbers that do not fit.
    var captureID: CGWindowID? { windowNumber > 0 ? CGWindowID(exactly: windowNumber) : nil }
}
