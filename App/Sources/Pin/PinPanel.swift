import AppKit
import KadrajCore
import SwiftUI

/// Pictures that stay on top of everything.
final class PinBoard {
    private var pins: [PinPanel] = []
    private var isHidden = false
    /// Opens a picture in the editor.
    var onEdit: (CaptureItem) -> Void = { _ in }
    var onCopy: (CaptureItem) -> Void = { _ in }
    var onSave: (CaptureItem) -> Void = { _ in }
    var isEmpty: Bool { pins.isEmpty }
    var hasLocked: Bool { pins.contains(where: \.isLocked) }

    func pin(_ item: CaptureItem) async throws { add(try await item.image(), item: item) }

    @discardableResult
    func add(_ image: SendableImage, item: CaptureItem) -> PinPanel {
        let panel = PinPanel(image: image, item: item, board: self)
        let area = NSScreen.underPointer?.visibleFrame ?? .zero, offset = CGFloat(pins.count % 6) * 24
        panel.setFrameOrigin(CGPoint(x: area.midX - panel.frame.width / 2 + offset, y: area.midY - panel.frame.height / 2 - offset))
        pins.append(panel)
        isHidden = false
        pins.forEach { if !$0.isVisible { $0.orderFrontRegardless() } }
        panel.present()
        return panel
    }

    func remove(_ panel: PinPanel) {
        pins.removeAll { $0 === panel }
        panel.dismiss { panel.close() }
    }

    func removeAll() { pins.forEach(remove) }
    func unlockAll() { pins.forEach { $0.setLocked(false) } }

    func toggleHidden() {
        isHidden.toggle()
        pins.forEach { if isHidden { $0.orderOut(nil) } else { $0.orderFrontRegardless() } }
    }

    /// Pins that were moved off a disconnected display come back.
    func rescue() {
        for pin in pins where !NSScreen.screens.contains(where: { $0.frame.intersects(pin.frame.insetBy(dx: 20, dy: 20)) }) {
            if let area = NSScreen.main?.visibleFrame { pin.setFrame(pin.frame.pushed(inside: area), display: true) }
        }
    }
}

final class PinPanel: FloatingPanel {
    private unowned let board: PinBoard
    private let item: CaptureItem
    private let naturalSize: CGSize
    private(set) var isLocked = false

    init(image: SendableImage, item: CaptureItem, board: PinBoard) {
        self.item = item
        self.board = board
        naturalSize = item.pointSize
        let area = NSScreen.underPointer?.visibleFrame.size ?? CGSize(width: 1200, height: 800)
        let factor = min(1, area.width * 0.7 / max(naturalSize.width, 1), area.height * 0.7 / max(naturalSize.height, 1))
        let size = CGSize(width: max(24, naturalSize.width * factor), height: max(24, naturalSize.height * factor))
        super.init(contentRect: CGRect(origin: .zero, size: size), level: .floating, resizable: true)
        isMovableByWindowBackground = true
        contentAspectRatio = naturalSize
        minSize = CGSize(width: 24, height: 24)
        let view = PinView(frame: CGRect(origin: .zero, size: size))
        view.wantsLayer = true
        view.layer?.contents = image.cgImage
        view.layer?.contentsGravity = .resize
        view.layer?.minificationFilter = .trilinear
        view.setAccessibilityElement(true)
        view.setAccessibilityRole(.image)
        view.setAccessibilityLabel(String(localized: "Pinned picture \(item.name)"))
        contentView = view
        view.menu = makeMenu()
        view.addControls([
            (.topLeft, PinButton(title: String(localized: "Unpin"), symbol: "pin.slash.fill") { [weak self] in self?.unpin() }),
            (.topRight, PinButton(title: String(localized: "More"), symbol: "ellipsis") { [weak view] in view?.showMenu() }),
            (.bottomLeft, PinButton(title: String(localized: "Edit"), symbol: "pencil") { [weak self] in self?.edit() }),
            (.bottomRight, PinButton(title: String(localized: "Copy"), symbol: "doc.on.doc.fill") { [weak self] in self?.copyPicture() })
        ])
    }

    private func makeMenu() -> NSMenu {
        let menu = NSMenu()
        func add(_ title: String, _ action: Selector, key: String = "", modifiers: NSEvent.ModifierFlags = []) {
            let entry = menu.addItem(withTitle: title, action: action, keyEquivalent: key)
            entry.target = self
            entry.keyEquivalentModifierMask = modifiers
        }
        add(String(localized: "Edit"), #selector(edit), key: "e")
        add(String(localized: "Copy"), #selector(copyPicture), key: "c", modifiers: .command)
        add(String(localized: "Save"), #selector(savePicture), key: "s", modifiers: .command)
        menu.addItem(.separator())
        add(String(localized: "Actual Size"), #selector(actualSize), key: "0", modifiers: .command)
        let opacity = NSMenu()
        for value in [100, 75, 50, 25] {
            let entry = opacity.addItem(withTitle: "\(value) %", action: #selector(setOpacity(_:)), keyEquivalent: "")
            entry.target = self
            entry.tag = value
        }
        menu.addItem(withTitle: String(localized: "Opacity"), action: nil, keyEquivalent: "").submenu = opacity
        add(String(localized: "Click Through"), #selector(lock), key: "l")
        menu.addItem(.separator())
        add(String(localized: "Unpin"), #selector(unpin), key: "w", modifiers: .command)
        return menu
    }

    @objc private func edit() {
        board.onEdit(item)
        board.remove(self)
    }
    @objc private func copyPicture() { board.onCopy(item) }
    @objc private func savePicture() { board.onSave(item) }
    @objc private func actualSize() { resize(to: naturalSize) }
    @objc private func setOpacity(_ sender: NSMenuItem) { alphaValue = CGFloat(sender.tag) / 100 }
    @objc private func unpin() { board.remove(self) }
    @objc private func lock() {
        setLocked(true)
        Feedback.show(String(localized: "Clicks now go through this pin. Unlock it from the menu bar."), symbol: "cursorarrow.rays")
    }

    func setLocked(_ locked: Bool) {
        isLocked = locked
        ignoresMouseEvents = locked
        if locked { (contentView as? PinView)?.showsControls = false }
    }

    private func resize(to size: CGSize) {
        let limited = CGSize(width: size.width.clamped(to: 24...6000), height: size.height.clamped(to: 24...6000))
        setFrame(CGRect(center: frame.center, size: limited), display: true)
    }

    /// Scrolling resizes; with ⌥ it changes the opacity.
    override func scrollWheel(with event: NSEvent) {
        let delta = event.hasPreciseScrollingDeltas ? event.scrollingDeltaY / 300 : event.scrollingDeltaY / 20
        guard delta != 0 else { return }
        if event.modifierFlags.contains(.option) {
            alphaValue = (alphaValue + delta).clamped(to: 0.15...1)
        } else {
            scale(by: 1 + delta)
        }
    }

    override func magnify(with event: NSEvent) { scale(by: 1 + event.magnification) }

    private func scale(by factor: CGFloat) {
        let next = CGSize(width: frame.width * factor, height: frame.height * factor)
        guard min(next.width, next.height) >= 24, max(next.width, next.height) <= 6000 else { return }
        resize(to: next)
    }

    override func keyDown(with event: NSEvent) {
        let step: CGFloat = event.modifierFlags.contains(.shift) ? 10 : 1
        switch event.keyCode {
        case 123: setFrameOrigin(CGPoint(x: frame.minX - step, y: frame.minY))
        case 124: setFrameOrigin(CGPoint(x: frame.minX + step, y: frame.minY))
        case 125: setFrameOrigin(CGPoint(x: frame.minX, y: frame.minY - step))
        case 126: setFrameOrigin(CGPoint(x: frame.minX, y: frame.minY + step))
        case 53, 51: board.remove(self)
        case 24: scale(by: 1.1)
        case 27: scale(by: 1 / 1.1)
        default: if contentView?.menu?.performKeyEquivalent(with: event) != true { super.keyDown(with: event) }
        }
    }

    override func performKeyEquivalent(with event: NSEvent) -> Bool { contentView?.menu?.performKeyEquivalent(with: event) ?? false }
}

/// The round button of a card in dark, because the picture below it stays as it is.
struct PinButton: View {
    static let side: CGFloat = 35
    let title: String
    let symbol: String
    let action: () -> Void

    var body: some View {
        Button(action: action) { Image(systemName: symbol) }
            .buttonStyle(CardButtonStyle(isRound: true, isDark: true)).help(title).accessibilityLabel(title)
            .frame(width: Self.side, height: Self.side)
    }
}

final class PinView: NSView {
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override var acceptsFirstResponder: Bool { true }
    private var controls: [(corner: ScreenCorner, host: NSView)] = []

    /// The buttons come with the pointer and leave the picture alone otherwise.
    var showsControls = false {
        didSet {
            guard showsControls != oldValue else { return }
            NSAnimationContext.runAnimationGroup { context in
                context.duration = DS.Motion.duration(DS.Motion.quick)
                controls.forEach { $0.host.animator().alphaValue = showsControls ? 1 : 0 }
            }
        }
    }

    /// Each button has its own small view, so the picture between them can still be dragged.
    func addControls(_ buttons: [(ScreenCorner, PinButton)]) {
        for (corner, button) in buttons {
            let host = PanelHostingView(rootView: AnyView(button))
            host.alphaValue = 0
            addSubview(host)
            controls.append((corner, host))
        }
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.activeAlways, .mouseEnteredAndExited, .inVisibleRect], owner: self))
        needsLayout = true
    }

    override func layout() {
        super.layout()
        // A small pin has room for the most important one only, a tiny one keeps its menu.
        let side = PinButton.side, isSmall = bounds.width < side * 2 + 12 || bounds.height < side * 2 + 12, isTiny = min(bounds.width, bounds.height) < side
        let inset: CGFloat = isSmall ? 0 : min(6, (min(bounds.width, bounds.height) - side * 2) / 3)
        for (corner, host) in controls {
            let isLeft = corner == .topLeft || corner == .bottomLeft, isTop = corner == .topLeft || corner == .topRight
            host.frame = CGRect(x: isLeft ? inset : bounds.width - side - inset, y: isTop ? bounds.height - side - inset : inset, width: side, height: side)
            host.isHidden = isTiny || isSmall && corner != .topLeft
        }
    }

    override func mouseEntered(with event: NSEvent) { showsControls = true }
    override func mouseExited(with event: NSEvent) { showsControls = false }

    func showMenu() {
        guard let menu, let host = controls.first(where: { $0.corner == .topRight })?.host else { return }
        menu.popUp(positioning: nil, at: CGPoint(x: host.frame.minX, y: host.frame.minY), in: self)
    }

    override func mouseDown(with event: NSEvent) {
        window?.makeKey()
        super.mouseDown(with: event)
    }
}
