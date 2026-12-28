import AppKit
import KadrajCore

/// One display's part of the measuring tool: the frozen picture, the kept measurements and the live one.
final class MeasureView: NSView {
    private enum Query: Sendable {
        case reach(EdgeDetector, x: Int, y: Int, tolerance: Int)
        case snap(EdgeDetector, CGRect, radius: Int, tolerance: Int)
    }

    let display: DisplayInfo
    unowned let session: MeasureOverlay
    private(set) var snapshot: DisplaySnapshot?
    private(set) var detector: EdgeDetector?
    private(set) var pointer: CGPoint?
    /// Follows the pointer: the free space around it, or the area being dragged.
    private(set) var live: ScreenMeasure?
    private(set) var kept: [ScreenMeasure] = []
    private(set) var selected: UUID?
    private var press: CGPoint?
    private var isDragging = false
    private let worker = LatestWorker<Query, CGRect?>("io.github.kadraj.measure") { query in
        switch query {
        case .reach(let detector, let x, let y, let tolerance): detector.reach(x: x, y: y, tolerance: tolerance)
        case .snap(let detector, let rect, let radius, let tolerance): detector.snapped(rect, radius: radius, tolerance: tolerance)
        }
    }

    private let frozen = CALayer()
    private let keptLayers = CALayer()
    /// Above all lines, so none runs through a number.
    private let keptLabels = CALayer()
    private let liveLayer = MeasurementLayer()
    private let magnifier = MagnifierLayer()

    init(display: DisplayInfo, session: MeasureOverlay) {
        self.display = display
        self.session = session
        super.init(frame: display.localBounds)
        wantsLayer = true
        frozen.contentsGravity = .resize
        for item in [frozen, keptLayers, keptLabels, liveLayer, magnifier] {
            item.contentsScale = display.scale
            layer?.addSublayer(item)
        }
        frozen.frame = bounds
        keptLayers.frame = bounds
        keptLabels.frame = bounds
        liveLayer.isHidden = true
        magnifier.isHidden = true
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.activeAlways, .mouseMoved, .mouseEnteredAndExited, .inVisibleRect, .cursorUpdate], owner: self))
        setAccessibilityElement(true)
        setAccessibilityRole(.group)
        setAccessibilityLabel(String(localized: "Measuring. Point at something to measure the space around it, or drag over an area. Escape closes."))
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("not used") }

    override var isFlipped: Bool { true }
    override var acceptsFirstResponder: Bool { true }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    private var settings: MeasureSettings { session.settings }
    private var pixelBounds: CGRect { CGRect(origin: .zero, size: display.pixelSize) }

    func show(_ snapshot: DisplaySnapshot, detector: EdgeDetector) {
        self.snapshot = snapshot
        self.detector = detector
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        frozen.contents = snapshot.image.cgImage
        magnifier.setImage(snapshot.image.cgImage)
        CATransaction.commit()
        if let pointer { pointerMoved(to: pointer) }
    }

    func releaseImages() {
        worker.cancel()
        frozen.contents = nil
        magnifier.setImage(nil)
        snapshot = nil
        detector = nil
        kept = []
        live = nil
        selected = nil
        pointer = nil
        press = nil
        isDragging = false
        keptLayers.sublayers = nil
        keptLabels.sublayers = nil
        readouts = []
        layoutKey = nil
    }

    // MARK: Measuring

    /// What Copy and VoiceOver mean: the chosen measurement, otherwise the one at the pointer.
    var current: ScreenMeasure? { kept.first { $0.id == selected } ?? live }
    func text(_ measurement: ScreenMeasure) -> String { measurement.text(scale: display.scale, unit: settings.displayUnit) }

    private func pixel(_ point: CGPoint) -> CGPoint {
        CGPoint(x: (point.x * display.scale).rounded(.down).clamped(to: 0...(pixelBounds.width - 1)), y: (point.y * display.scale).rounded(.down).clamped(to: 0...(pixelBounds.height - 1)))
    }

    private func requestReach(at point: CGPoint) {
        guard let detector else { return }
        // On a kept measurement a click turns it, so nothing new is offered there.
        guard keptGap(at: point) == nil else {
            worker.cancel()
            setLive(nil)
            return
        }
        let p = pixel(point), axis = settings.axis
        worker.submit(.reach(detector, x: Int(p.x), y: Int(p.y), tolerance: settings.tolerance)) { [weak self] rect in
            guard let self, !isDragging, pointer != nil, let rect else { return }
            setLive(ScreenMeasure(.gaps(p, rect), axis: axis))
        }
    }

    /// Area between two points, on whole pixels. With Shift it becomes a straight distance along the longer side.
    private func dragged(from start: CGPoint, to end: CGPoint, straight: Bool) -> CGRect {
        func boundary(_ point: CGPoint) -> CGPoint {
            CGPoint(x: (point.x * display.scale).rounded().clamped(to: 0...pixelBounds.width), y: (point.y * display.scale).rounded().clamped(to: 0...pixelBounds.height))
        }
        let a = boundary(start), b = boundary(end)
        var rect = CGRect(x: min(a.x, b.x), y: min(a.y, b.y), width: abs(a.x - b.x), height: abs(a.y - b.y))
        if straight { if rect.width >= rect.height { (rect.origin.y, rect.size.height) = (a.y, 0) } else { (rect.origin.x, rect.size.width) = (a.x, 0) } }
        return rect
    }

    private var snapRadius: Int { Int((6 * display.scale).rounded()) }
    private func canSnap(_ rect: CGRect, _ flags: NSEvent.ModifierFlags) -> Bool { settings.snapsToEdges && !flags.contains(.command) && rect.width >= 4 && rect.height >= 4 }

    private func setLive(_ measurement: ScreenMeasure?) {
        guard live?.shape != measurement?.shape || live?.axis != measurement?.axis else { return }
        live = measurement
        refresh()
    }

    private func keep(_ measurement: ScreenMeasure) {
        kept.append(measurement)
        selected = measurement.id
        refresh()
        session.changed()
        NSAccessibility.post(element: self, notification: .announcementRequested, userInfo: [.announcement: text(measurement), .priority: NSAccessibilityPriorityLevel.high.rawValue])
    }

    /// The kept free-space measurement whose line or number is at a point.
    private func keptGap(at point: CGPoint) -> Int? {
        kept.indices.last { index in
            guard case .gaps = kept[index].shape else { return false }
            return kept[index].rect.scaled(by: 1 / display.scale).insetBy(dx: -6, dy: -6).contains(point) || (readouts.indices.contains(index) && readouts[index].contains(point))
        }
    }

    /// Switches between across and down, measured where it was clicked. A click on the number keeps the place.
    private func turn(_ index: Int, at point: CGPoint) {
        guard let detector, case .gaps(let old, _) = kept[index].shape else { return }
        let onNumber = readouts.indices.contains(index) && readouts[index].contains(point), p = onNumber ? old : pixel(point)
        guard let rect = detector.reach(x: Int(p.x), y: Int(p.y), tolerance: settings.tolerance) else { return }
        let axis = (kept[index].axis ?? .vertical).other
        kept[index].shape = .gaps(p, rect)
        kept[index].axis = axis
        selected = kept[index].id
        live = nil
        // What comes next is usually measured in the same direction.
        session.setAxis(axis)
        NSAccessibility.post(element: self, notification: .announcementRequested, userInfo: [.announcement: text(kept[index]), .priority: NSAccessibilityPriorityLevel.high.rawValue])
    }

    /// With the key or the button: the chosen measurement, otherwise the live one.
    func toggleAxis() {
        if let index = kept.firstIndex(where: { $0.id == selected }), case .gaps = kept[index].shape { kept[index].axis = (kept[index].axis ?? .vertical).other }
        refresh()
    }

    func clear() {
        kept = []
        selected = nil
        refresh()
        session.changed()
    }

    func removeSelected() {
        guard let index = kept.firstIndex(where: { $0.id == selected }) else { return }
        kept.remove(at: index)
        selected = kept.last?.id
        refresh()
        session.changed()
    }

    /// Unit, tolerance or edge snapping changed.
    func settingsChanged() {
        if let detector {
            for index in kept.indices {
                if case .gaps(let point, _) = kept[index].shape, let rect = detector.reach(x: Int(point.x), y: Int(point.y), tolerance: settings.tolerance), kept[index].id == selected { kept[index].shape = .gaps(point, rect) }
            }
        }
        refresh()
        if let pointer, !isDragging { requestReach(at: pointer) }
    }

    /// Places of all readouts, so the toolbar can stay clear of them.
    private(set) var readouts: [CGRect] = []
    /// What the places were chosen for. Moving the pointer changes none of it.
    private var layoutKey: LayoutKey?
    private struct LayoutKey: Equatable {
        var kept: [ScreenMeasure]
        var texts: [String]
        var toolbar: CGRect?
    }

    private func layoutReadouts(_ texts: [String]) {
        let key = LayoutKey(kept: kept, texts: texts, toolbar: session.toolbarFrame(in: self))
        guard key != layoutKey else { return }
        layoutKey = key
        readouts = MeasureLabels.layout(kept, sizes: texts.map(LabelLayer.size), scale: display.scale, in: bounds, avoiding: key.toolbar.map { [$0.insetBy(dx: -6, dy: -6)] } ?? []) { [detector, scale = display.scale] in
            detector?.detail(in: $0.scaled(by: scale)) ?? 0
        }
    }

    // MARK: Drawing

    func refresh() {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        defer { CATransaction.commit() }
        while (keptLayers.sublayers?.count ?? 0) > kept.count {
            keptLayers.sublayers?.last?.removeFromSuperlayer()
            keptLabels.sublayers?.last?.removeFromSuperlayer()
        }
        while (keptLayers.sublayers?.count ?? 0) < kept.count {
            let item = MeasurementLayer()
            item.contentsScale = display.scale
            keptLayers.addSublayer(item)
            keptLabels.addSublayer(item.label)
        }
        let texts = kept.map(text)
        layoutReadouts(texts)
        for (index, item) in (keptLayers.sublayers ?? []).enumerated() {
            (item as? MeasurementLayer)?.show(kept[index], text: texts[index], frame: readouts[index], scale: display.scale, isSelected: kept[index].id == selected)
        }
        if let live, pointer != nil || isDragging {
            liveLayer.isHidden = false
            let words = text(live), taken = readouts + (layoutKey?.toolbar.map { [$0] } ?? [])
            liveLayer.show(live, text: words, frame: MeasureLabels.place(live, size: LabelLayer.size(words), scale: display.scale, in: bounds, avoiding: taken), scale: display.scale, isSelected: false)
        } else { liveLayer.isHidden = true }
        if let pointer, let snapshot, session.showLoupe {
            magnifier.update(point: pointer, bounds: bounds, scale: snapshot.scale, color: nil, format: session.colorFormat)
            magnifier.isHidden = false
        } else { magnifier.isHidden = true }
        setAccessibilityValue(current.map(text))
    }

    // MARK: Pointer

    private func location(_ event: NSEvent) -> CGPoint { convert(event.locationInWindow, from: nil) }
    override func cursorUpdate(with event: NSEvent) { NSCursor.crosshair.set() }
    override func mouseMoved(with event: NSEvent) { pointerMoved(to: location(event)) }

    func pointerMoved(to point: CGPoint) {
        pointer = point
        session.pointerIsOver(self)
        (keptGap(at: point) == nil ? NSCursor.crosshair : .pointingHand).set()
        requestReach(at: point)
        refresh()
    }

    override func mouseExited(with event: NSEvent) {
        guard !isDragging else { return }
        pointer = nil
        live = nil
        refresh()
    }

    override func mouseDown(with event: NSEvent) { press(at: location(event)) }

    func press(at point: CGPoint) {
        press = point
        pointer = point
        session.pointerIsOver(self)
    }

    override func mouseDragged(with event: NSEvent) { drag(to: location(event), flags: event.modifierFlags) }

    func drag(to point: CGPoint, flags: NSEvent.ModifierFlags = []) {
        guard let press else { return }
        pointer = CGPoint(x: point.x.clamped(to: 0...bounds.width), y: point.y.clamped(to: 0...bounds.height))
        if !isDragging {
            guard press.distance(to: point) >= 3 else { return }
            isDragging = true
            session.isDragging(true)
        }
        let rect = dragged(from: press, to: point, straight: flags.contains(.shift))
        if let detector, canSnap(rect, flags) {
            worker.submit(.snap(detector, rect, radius: snapRadius, tolerance: settings.tolerance)) { [weak self] snapped in
                guard let self, isDragging, let snapped else { return }
                setLive(ScreenMeasure(.area(snapped)))
            }
            // The first moment of a drag has nothing to show yet.
            if case .area = live?.shape {} else { live = ScreenMeasure(.area(rect)) }
        } else {
            worker.cancel()
            live = ScreenMeasure(.area(rect))
        }
        refresh()
    }

    override func mouseUp(with event: NSEvent) { release(at: location(event), flags: event.modifierFlags) }

    func release(at point: CGPoint, flags: NSEvent.ModifierFlags = []) {
        guard let start = press else { return }
        press = nil
        worker.cancel()
        if isDragging {
            isDragging = false
            session.isDragging(false)
            var rect = dragged(from: start, to: point, straight: flags.contains(.shift))
            if let detector, canSnap(rect, flags) { rect = detector.snapped(rect, radius: snapRadius, tolerance: settings.tolerance) }
            live = nil
            if rect.width > 0 || rect.height > 0 { keep(ScreenMeasure(.area(rect))) }
        } else if let index = keptGap(at: point) {
            turn(index, at: point)
        } else if let detector {
            let p = pixel(point)
            if let rect = detector.reach(x: Int(p.x), y: Int(p.y), tolerance: settings.tolerance) { keep(ScreenMeasure(.gaps(p, rect), axis: settings.axis)) }
        }
        if bounds.contains(point) { pointerMoved(to: point) }
    }

    override func rightMouseDown(with event: NSEvent) { session.end() }

    override func scrollWheel(with event: NSEvent) {
        guard event.momentumPhase.isEmpty, abs(event.scrollingDeltaY) > 0.5 else { return }
        session.changeTolerance(by: event.scrollingDeltaY > 0 ? 1 : -1)
    }

    // MARK: Keyboard

    override func keyDown(with event: NSEvent) {
        let flags = event.modifierFlags, step = flags.contains(.shift) ? 10 : 1
        switch Int(event.keyCode) {
        case 53: session.end()
        case 123: nudge(-step, 0, flags)
        case 124: nudge(step, 0, flags)
        case 125: nudge(0, step, flags)
        case 126: nudge(0, -step, flags)
        case 36, 76, 49: if let pointer, press == nil { keepAtPointer(pointer) }
        case 51, 117: removeSelected()
        case 48: selectNext()
        default:
            switch event.charactersIgnoringModifiers?.lowercased() {
            case "c": session.copy()
            case "u": session.toggleUnit()
            case "x": session.toggleAxis()
            case "e": session.toggleSnapping()
            case "s": session.capture()
            case "+", "=": session.changeTolerance(by: 2)
            case "-": session.changeTolerance(by: -2)
            default: break
            }
        }
    }

    private func keepAtPointer(_ point: CGPoint) {
        press(at: point)
        release(at: point)
    }

    /// Goes through the kept measurements and ends with none, so the arrow keys move the pointer again.
    func selectNext() {
        let next = kept.firstIndex { $0.id == selected }.map { $0 + 1 } ?? 0
        selected = kept.indices.contains(next) ? kept[next].id : nil
        refresh()
        session.changed()
    }

    /// Arrow keys move the chosen measurement by whole pixels and with Option resize it. Without one they move the pointer.
    func nudge(_ dx: Int, _ dy: Int, _ flags: NSEvent.ModifierFlags = []) {
        guard let index = kept.firstIndex(where: { $0.id == selected }) else {
            if let pointer { pointerMoved(to: display.movePointer(from: pointer, dx: dx, dy: dy)) }
            return
        }
        switch kept[index].shape {
        case .area(var rect):
            if flags.contains(.option) {
                // A straight distance stays straight.
                if rect.width > 0 { rect.size.width = (rect.width + CGFloat(dx)).clamped(to: 1...(pixelBounds.width - rect.minX)) }
                if rect.height > 0 { rect.size.height = (rect.height + CGFloat(dy)).clamped(to: 1...(pixelBounds.height - rect.minY)) }
            } else {
                rect.origin.x = (rect.minX + CGFloat(dx)).clamped(to: 0...(pixelBounds.width - rect.width))
                rect.origin.y = (rect.minY + CGFloat(dy)).clamped(to: 0...(pixelBounds.height - rect.height))
            }
            kept[index].shape = .area(rect)
        case .gaps(let point, _):
            let p = CGPoint(x: (point.x + CGFloat(dx)).clamped(to: 0...(pixelBounds.width - 1)), y: (point.y + CGFloat(dy)).clamped(to: 0...(pixelBounds.height - 1)))
            if let rect = detector?.reach(x: Int(p.x), y: Int(p.y), tolerance: settings.tolerance) { kept[index].shape = .gaps(p, rect) }
        }
        refresh()
        session.changed()
    }
}

/// One measurement on screen. Matches `MeasureRenderer`, which draws the same into a captured picture.
nonisolated final class MeasurementLayer: CALayer {
    private let fill = CALayer()
    private let casing = CAShapeLayer()
    private let line = CAShapeLayer()
    let label = LabelLayer()

    override init() {
        super.init()
        fill.backgroundColor = DS.Palette.bright.withAlphaComponent(0.14).cgColor
        for shape in [casing, line] {
            shape.fillColor = nil
            shape.lineCap = .square
        }
        casing.strokeColor = NSColor.white.withAlphaComponent(0.85).cgColor
        line.strokeColor = DS.Palette.bright.cgColor
        [fill, casing, line, label].forEach(addSublayer)
    }

    override init(layer: Any) { super.init(layer: layer) }
    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("not used") }

    override var contentsScale: CGFloat { didSet { [fill, casing, line, label].forEach { $0.contentsScale = contentsScale } } }

    func show(_ measurement: ScreenMeasure, text: String, frame: CGRect, scale: CGFloat, isSelected: Bool) {
        let path = CGMutablePath()
        for segment in measurement.lines(scale: scale) {
            path.move(to: CGPoint(x: segment.start.x / scale, y: segment.start.y / scale))
            path.addLine(to: CGPoint(x: segment.end.x / scale, y: segment.end.y / scale))
        }
        casing.path = path
        line.path = path
        line.lineWidth = isSelected ? 2 : 1.5
        casing.lineWidth = isSelected ? 4 : 3
        if case .area(let rect) = measurement.shape { fill.frame = rect.scaled(by: 1 / scale) } else { fill.frame = .zero }
        label.set(text)
        label.borderWidth = isSelected ? 1.5 : 0.5
        label.borderColor = isSelected ? DS.Palette.bright.cgColor : NSColor.white.withAlphaComponent(0.3).cgColor
        label.frame = frame
    }
}
