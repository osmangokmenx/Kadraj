import AppKit
import KadrajCore

/// One display's part of the selection overlay. Everything is a plain Core Animation layer whose frame changes; nothing is
/// redrawn while the pointer moves.
final class OverlayView: NSView {
    let display: DisplayInfo
    unowned let session: SelectionOverlay
    var selection: SelectionModel
    var windows: [(info: WindowInfo, rect: CGRect)] = []
    private(set) var hovered: WindowInfo?
    private(set) var snapshot: DisplaySnapshot?
    private(set) var pointer: CGPoint?
    private var spaceDown = false
    private let sampler = PixelSampler()

    private let frozen = CALayer()
    private let shades = (0..<4).map { _ in CALayer() }
    private let highlight = CALayer()
    private let border = CALayer()
    private let corners = CAShapeLayer()
    private let secondCorner = CAShapeLayer()
    private let handles = ResizeHandle.allCases.map { _ in CALayer() }
    private let crossX = CALayer()
    private let crossY = CALayer()
    private let badge = LabelLayer()
    private let magnifier = MagnifierLayer()

    init(display: DisplayInfo, session: SelectionOverlay) {
        self.display = display
        self.session = session
        selection = SelectionModel(bounds: display.localBounds, scale: display.scale)
        super.init(frame: display.localBounds)
        wantsLayer = true
        layer?.backgroundColor = NSColor.clear.cgColor
        frozen.contentsGravity = .resize
        let shade = NSColor.black.withAlphaComponent(DS.highContrast ? 0.6 : 0.42).cgColor
        shades.forEach { $0.backgroundColor = shade }
        highlight.backgroundColor = DS.Palette.bright.withAlphaComponent(0.16).cgColor
        highlight.borderColor = DS.Palette.bright.cgColor
        highlight.borderWidth = 2
        highlight.cornerRadius = 10
        border.borderColor = NSColor.white.withAlphaComponent(0.9).cgColor
        border.borderWidth = 1
        for (shape, color) in [(corners, NSColor.white), (secondCorner, DS.Palette.bright)] {
            shape.fillColor = nil
            shape.strokeColor = color.cgColor
            shape.lineWidth = 4
            shape.lineJoin = .round
            shape.lineCap = .round
            shape.shadowOpacity = 0.4
            shape.shadowRadius = 2
            shape.shadowOffset = .zero
        }
        for handle in handles {
            handle.bounds = CGRect(x: 0, y: 0, width: 9, height: 9)
            handle.cornerRadius = 4.5
            handle.backgroundColor = NSColor.white.cgColor
            handle.shadowOpacity = 0.45
            handle.shadowRadius = 1.5
            handle.shadowOffset = .zero
        }
        for line in [crossX, crossY] { line.backgroundColor = NSColor.white.withAlphaComponent(0.55).cgColor }
        let all: [CALayer] = [frozen] + shades + [highlight, border, crossX, crossY, corners, secondCorner] + handles + [badge, magnifier]
        for item in all {
            item.contentsScale = display.scale
            layer?.addSublayer(item)
        }
        frozen.frame = bounds
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.activeAlways, .mouseMoved, .mouseEnteredAndExited, .inVisibleRect, .cursorUpdate], owner: self))
        setAccessibilityElement(true)
        setAccessibilityRole(.group)
        setAccessibilityLabel(String(localized: "Capture overlay. Drag to select, press Return to confirm or Escape to cancel."))
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("not used") }

    /// The dimming comes softly. The frozen picture below it is there at once, so nothing waits for it.
    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        guard window != nil, !DS.Motion.reduced else { return }
        let fade = CABasicAnimation(keyPath: "opacity")
        fade.fromValue = 0
        fade.duration = 0.12
        fade.timingFunction = CAMediaTimingFunction(name: .easeOut)
        shades.forEach { $0.add(fade, forKey: "appear") }
    }

    override var isFlipped: Bool { true }
    override var acceptsFirstResponder: Bool { true }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    private var model: OverlayModel { session.model }

    func show(_ snapshot: DisplaySnapshot, frozen isFrozen: Bool) {
        self.snapshot = snapshot
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        if isFrozen { frozen.contents = snapshot.image.cgImage }
        magnifier.setImage(snapshot.image.cgImage)
        CATransaction.commit()
        refresh()
    }

    /// Lets go of the pictures as soon as the overlay closes.
    func releaseImages() {
        frozen.contents = nil
        magnifier.setImage(nil)
        snapshot = nil
        windows = []
        hovered = nil
        pointer = nil
        spaceDown = false
    }

    // MARK: Layout

    func refresh() {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        defer { CATransaction.commit() }
        let picking = model.picking, isArea = picking == .area
        let rect = isArea ? selection.rect : nil
        let hole = rect ?? (picking == .screen && session.isActive(self) ? bounds : nil)

        // Four plain rectangles around the hole: no path to rasterise, so this stays at full refresh rate.
        let cut = hole ?? .zero
        if hole != nil {
            shades[0].frame = CGRect(x: 0, y: 0, width: bounds.width, height: cut.minY)
            shades[1].frame = CGRect(x: 0, y: cut.maxY, width: bounds.width, height: bounds.height - cut.maxY)
            shades[2].frame = CGRect(x: 0, y: cut.minY, width: cut.minX, height: cut.height)
            shades[3].frame = CGRect(x: cut.maxX, y: cut.minY, width: bounds.width - cut.maxX, height: cut.height)
        } else {
            shades[0].frame = bounds
            shades[1...].forEach { $0.frame = .zero }
        }
        let clear = picking == .color
        shades.forEach { $0.isHidden = clear }

        let hoverRect = picking == .window ? windows.first { $0.info.id == hovered?.id }?.rect : nil
        highlight.isHidden = hoverRect == nil
        if let hoverRect { highlight.frame = hoverRect.intersection(bounds) }

        border.isHidden = rect == nil
        corners.isHidden = hole == nil
        secondCorner.isHidden = hole == nil
        if let rect { border.frame = rect.insetBy(dx: -1, dy: -1) }
        if let hole {
            let frame = picking == .screen ? hole.insetBy(dx: 6, dy: 6) : hole.insetBy(dx: -2, dy: -2)
            let arm = min(22, frame.width / 2.5, frame.height / 2.5)
            corners.path = Self.corner(frame, arm: arm, bottomRight: false)
            secondCorner.path = Self.corner(frame, arm: arm, bottomRight: true)
        }
        let showHandles = rect != nil && model.adjustable && !selection.isInteracting
        for (handle, layer) in zip(ResizeHandle.allCases, handles) {
            // The two marked corners already show where to grab.
            layer.isHidden = !showHandles || handle == .topLeft || handle == .bottomRight
            if let rect { layer.position = handle.position(in: rect) }
        }

        let idle = !selection.isInteracting
        let showCross = isArea && rect == nil && pointer != nil && session.showCrosshair
        crossX.isHidden = !showCross
        crossY.isHidden = !showCross
        if let pointer, showCross {
            crossX.frame = CGRect(x: 0, y: pointer.y, width: bounds.width, height: 1 / display.scale)
            crossY.frame = CGRect(x: pointer.x, y: 0, width: 1 / display.scale, height: bounds.height)
        }

        layoutBadge(rect: rect, hoverRect: hoverRect, picking: picking)
        let wantsMagnifier = clear || (isArea && session.showLoupe && (!model.adjustable || !idle || rect == nil))
        if let pointer, let snapshot, wantsMagnifier {
            // The colour only matters while picking one.
            let color = clear ? sampler.color(snapshot.image.cgImage, x: Int(pointer.x * snapshot.scale), y: Int(pointer.y * snapshot.scale)) : nil
            magnifier.update(point: pointer, bounds: bounds, scale: snapshot.scale, color: color, format: session.colorFormat)
            magnifier.isHidden = false
        } else {
            magnifier.isHidden = true
        }
    }

    private func layoutBadge(rect: CGRect?, hoverRect: CGRect?, picking: OverlayMode) {
        var text: String?, anchor = CGPoint.zero
        if let rect {
            let size = selection.pixelSize
            text = "\(Int(size.width)) × \(Int(size.height))"
            anchor = CGPoint(x: rect.minX, y: rect.minY - 32)
            if anchor.y < 6 { anchor = CGPoint(x: rect.minX + 8, y: rect.minY + 8) }
        } else if let hoverRect, let hovered {
            let size = CGSize(width: hovered.frame.width * display.scale, height: hovered.frame.height * display.scale)
            text = "\(hovered.appName)  \(Int(size.width)) × \(Int(size.height))"
            anchor = CGPoint(x: max(8, hoverRect.minX + 10), y: max(8, hoverRect.minY + 10))
        } else if picking == .screen, session.isActive(self) {
            text = "\(Int(display.pixelSize.width)) × \(Int(display.pixelSize.height))"
            anchor = CGPoint(x: 24, y: 44)
        }
        badge.isHidden = text == nil
        if let text {
            badge.set(text)
            anchor.x = anchor.x.clamped(to: 6...max(6, bounds.width - badge.bounds.width - 6))
            badge.frame.origin = anchor
        }
    }

    static func corner(_ rect: CGRect, arm: CGFloat, bottomRight: Bool) -> CGPath {
        let path = CGMutablePath()
        if bottomRight {
            path.addLines(between: [CGPoint(x: rect.maxX, y: rect.maxY - arm), CGPoint(x: rect.maxX, y: rect.maxY), CGPoint(x: rect.maxX - arm, y: rect.maxY)])
        } else {
            path.addLines(between: [CGPoint(x: rect.minX, y: rect.minY + arm), CGPoint(x: rect.minX, y: rect.minY), CGPoint(x: rect.minX + arm, y: rect.minY)])
        }
        return path
    }

    // MARK: Pointer

    private func location(_ event: NSEvent) -> CGPoint { convert(event.locationInWindow, from: nil) }

    override func cursorUpdate(with event: NSEvent) { updateCursor(at: location(event)) }

    private func updateCursor(at point: CGPoint) {
        guard model.picking == .area else {
            (model.picking == .window || model.picking == .screen ? NSCursor.pointingHand : .crosshair).set()
            return
        }
        if model.adjustable, let handle = selection.handle(at: point) {
            let position: NSCursor.FrameResizePosition = switch handle {
            case .topLeft: .topLeft
            case .top: .top
            case .topRight: .topRight
            case .right: .right
            case .bottomRight: .bottomRight
            case .bottom: .bottom
            case .bottomLeft: .bottomLeft
            case .left: .left
            }
            NSCursor.frameResize(position: position, directions: .all).set()
        } else if model.adjustable, selection.rect?.contains(point) == true {
            NSCursor.openHand.set()
        } else {
            NSCursor.crosshair.set()
        }
    }

    override func mouseMoved(with event: NSEvent) { pointerMoved(to: location(event)) }

    func pointerMoved(to point: CGPoint) {
        pointer = point
        session.pointerIsOver(self)
        if model.picking == .window, !model.hasWindow { hovered = windows.first { $0.rect.contains(point) }?.info }
        updateCursor(at: point)
        refresh()
    }

    override func mouseExited(with event: NSEvent) {
        pointer = nil
        if !selection.isInteracting, !model.hasWindow { hovered = nil }
        refresh()
    }

    override func mouseDown(with event: NSEvent) { press(at: location(event), clicks: event.clickCount) }

    func press(at point: CGPoint, clicks: Int = 1) {
        pointer = point
        session.pointerIsOver(self)
        switch model.picking {
        case .area:
            session.clearOtherSelections(than: self)
            if model.adjustable {
                if clicks == 2, selection.rect?.contains(point) == true {
                    session.confirm()
                    return
                }
                selection.beginAdjusting(at: point)
                if case .moving = selection.phase { NSCursor.closedHand.set() }
            } else {
                selection.beginDrawing(at: point)
            }
            session.selectionChanged(self)
        case .window:
            hovered = windows.first { $0.rect.contains(point) }?.info
            session.windowChosen(model.isRecordSetup && hovered != nil)
            if hovered != nil, !model.isRecordSetup { session.confirm() } else { session.selectionChanged(self) }
        case .screen: if !model.isRecordSetup { session.confirm() } else { session.selectionChanged(self) }
        case .color: session.confirm()
        default: break
        }
        refresh()
    }

    override func mouseDragged(with event: NSEvent) { drag(to: location(event), flags: event.modifierFlags) }

    func drag(to point: CGPoint, flags: NSEvent.ModifierFlags = []) {
        guard selection.isInteracting else { return }
        pointer = point
        var modifiers: SelectionModifiers = []
        if spaceDown { modifiers.insert(.move) }
        if flags.contains(.shift) { modifiers.insert(.axisLock) }
        if flags.contains(.option) { modifiers.insert(.fromCenter) }
        selection.drag(to: point, modifiers: modifiers)
        session.selectionChanged(self)
        refresh()
    }

    override func mouseUp(with event: NSEvent) { release() }

    func release() {
        guard selection.isInteracting else { return }
        selection.end()
        // A plain click clears the selection instead of leaving an empty one.
        if model.adjustable, !selection.hasUsableSelection { selection.select(nil) }
        session.selectionChanged(self)
        refresh()
        if let pointer { updateCursor(at: pointer) }
        // Text is read at once; everything else waits for the main action, so the area can be corrected.
        if !model.adjustable || model.mode == .text, selection.hasUsableSelection { session.confirm() }
    }

    override func rightMouseDown(with event: NSEvent) { session.cancel() }

    // MARK: Keyboard

    override func keyDown(with event: NSEvent) {
        let flags = event.modifierFlags, step = flags.contains(.shift) ? 10 : 1
        switch Int(event.keyCode) {
        case 53: session.cancel()
        case 36, 76: session.confirm()
        case 49:
            if selection.isInteracting { spaceDown = true } else if !event.isARepeat, !model.adjustable, model.mode == .area || model.mode == .window {
                // Space switches between area and window until a drag starts.
                session.switchMode(model.mode == .area ? .window : .area)
            }
        case 123: nudge(-step, 0, flags)
        case 124: nudge(step, 0, flags)
        case 125: nudge(0, step, flags)
        case 126: nudge(0, -step, flags)
        case 48 where model.adjustable:
            let modes = OverlayMode.switchable, index = modes.firstIndex(of: model.mode) ?? 0
            session.switchMode(modes[(index + (flags.contains(.shift) ? modes.count - 1 : 1)) % modes.count])
        default:
            let key = event.charactersIgnoringModifiers?.uppercased()
            if model.adjustable, flags.isDisjoint(with: [.command, .control, .option]), let mode = OverlayMode.switchable.first(where: { $0.key == key }) {
                session.choose(mode)
            }
        }
    }

    override func keyUp(with event: NSEvent) { if event.keyCode == 49 { spaceDown = false } }
    override func flagsChanged(with event: NSEvent) { if selection.isInteracting, let pointer { drag(to: pointer, flags: event.modifierFlags) } }

    /// Arrow keys move the selection, ⌥ resizes it, and without a selection they move the pointer by single pixels.
    private func nudge(_ dx: Int, _ dy: Int, _ flags: NSEvent.ModifierFlags) {
        if model.picking == .area, selection.rect != nil {
            selection.nudge(dx: dx, dy: dy, resizing: flags.contains(.option))
            session.selectionChanged(self)
            refresh()
        } else if let pointer {
            pointerMoved(to: display.movePointer(from: pointer, dx: dx, dy: dy))
        }
    }
}

extension DisplayInfo {
    /// Moves the real pointer by whole pixels, starting from a point of this display, and returns where it is now.
    func movePointer(from point: CGPoint, dx: Int, dy: Int) -> CGPoint {
        let target = CGPoint(
            x: (point.x + CGFloat(dx) / scale).clamped(to: 0...(frame.width - 1 / scale)), y: (point.y + CGFloat(dy) / scale).clamped(to: 0...(frame.height - 1 / scale))
        )
        CGWarpMouseCursorPosition(DisplayLayout.current.flipped(CGPoint(x: frame.minX + target.x, y: frame.maxY - target.y)))
        return target
    }
}

/// Dark pill with monospaced digits.
nonisolated final class LabelLayer: CALayer {
    private let text = CATextLayer()
    private var current = ""
    private nonisolated(unsafe) static let font = NSFont.monospacedDigitSystemFont(ofSize: 12, weight: .medium)

    override init() {
        super.init()
        // Opaque, because whatever shines through costs legibility.
        backgroundColor = DS.Palette.ink.cgColor
        cornerRadius = 7
        text.font = Self.font
        text.fontSize = 12
        text.foregroundColor = NSColor.white.cgColor
        addSublayer(text)
    }

    override init(layer: Any) { super.init(layer: layer) }
    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("not used") }

    override var contentsScale: CGFloat { didSet { text.contentsScale = contentsScale } }

    func set(_ string: String) {
        guard string != current else { return }
        current = string
        text.string = string
        bounds.size = Self.size(string)
        text.frame = CGRect(x: 9, y: 4, width: bounds.width - 16, height: 17)
    }

    static func size(_ string: String) -> CGSize { CGSize(width: ceil((string as NSString).size(withAttributes: [.font: font]).width) + 18, height: 24) }
}

/// Enlarged pixels around the pointer. Moving it only changes `contentsRect`.
nonisolated final class MagnifierLayer: CALayer {
    static let side: CGFloat = 126
    private static let samples: CGFloat = 21
    private let picture = CALayer()
    private let clip = CALayer()
    private let cell = CALayer()
    private let label = LabelLayer()
    private let chip = CALayer()
    private var image: CGImage?

    override init() {
        super.init()
        clip.masksToBounds = true
        clip.cornerRadius = 14
        clip.borderWidth = 2
        clip.borderColor = NSColor.white.cgColor
        clip.backgroundColor = NSColor.black.cgColor
        picture.magnificationFilter = .nearest
        picture.contentsGravity = .resize
        cell.borderColor = DS.Palette.bright.cgColor
        cell.borderWidth = 2
        chip.cornerRadius = 5
        chip.borderWidth = 1
        chip.borderColor = NSColor(white: 0.45, alpha: 0.8).cgColor
        shadowOpacity = 0.4
        shadowRadius = 8
        shadowOffset = CGSize(width: 0, height: 3)
        clip.addSublayer(picture)
        clip.addSublayer(cell)
        [clip, label, chip].forEach(addSublayer)
        let side = Self.side
        clip.frame = CGRect(x: 0, y: 0, width: side, height: side)
        picture.frame = clip.bounds
        let size = side / Self.samples
        cell.frame = CGRect(x: (side - size) / 2 - 1, y: (side - size) / 2 - 1, width: size + 2, height: size + 2)
        bounds = CGRect(x: 0, y: 0, width: side, height: side + 32)
        anchorPoint = .zero
        shadowPath = CGPath(roundedRect: clip.frame, cornerWidth: 14, cornerHeight: 14, transform: nil)
    }

    override init(layer: Any) { super.init(layer: layer) }
    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("not used") }

    override var contentsScale: CGFloat { didSet { [picture, label, chip, clip].forEach { $0.contentsScale = contentsScale } } }

    func setImage(_ image: CGImage?) {
        self.image = image
        picture.contents = image
    }

    func update(point: CGPoint, bounds area: CGRect, scale: CGFloat, color: RGBAColor?, format: ColorFormat) {
        guard let image else { return }
        let width = CGFloat(image.width), height = CGFloat(image.height), n = Self.samples
        let x = (point.x * scale).rounded(.down) - (n - 1) / 2, y = (point.y * scale).rounded(.down) - (n - 1) / 2
        picture.contentsRect = CGRect(x: x / width, y: y / height, width: n / width, height: n / height)
        label.isHidden = color == nil
        chip.isHidden = color == nil
        if let color { label.set(format.string(for: color)) }
        chip.backgroundColor = color?.cgColor
        let total = label.bounds.width + 28
        label.frame.origin = CGPoint(x: (Self.side - total) / 2 + 28, y: Self.side + 8)
        chip.frame = CGRect(x: (Self.side - total) / 2, y: Self.side + 9, width: 22, height: 22)
        var origin = CGPoint(x: point.x + 24, y: point.y + 24)
        if origin.x + Self.side + 30 > area.width { origin.x = point.x - 24 - Self.side }
        if origin.y + Self.side + 44 > area.height { origin.y = point.y - 24 - Self.side - 36 }
        position = origin
    }
}
