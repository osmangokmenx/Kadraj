import AppKit
import KadrajCore

/// Interactive drawing surface. Document coordinates are pixels with the origin at the top left.
final class EditorCanvas: NSView, NSTextViewDelegate {
    private enum Drag {
        case create(UUID, start: CGPoint)
        case freehand(UUID, points: [CGPoint])
        case move(last: CGPoint, start: CGPoint, frame: CGRect, applied: CGVector)
        case resize(UUID, ResizeHandle, original: Annotation)
        case rotate(UUID, grab: CGFloat)
        case endpoint(UUID, Endpoint)
        case marquee(start: CGPoint, keeping: Set<UUID>)
        case crop
        case pan(CGPoint)
    }
    private enum Endpoint { case start, end, bend }

    static let margin: CGFloat = 60
    let model: EditorModel
    private var document: AnnotationDocument { model.document }
    private var drag: Drag?
    private var crop: SelectionModel?
    private var guides: [SnapGuide] = []
    private var marquee: CGRect?
    private var spaceDown = false
    private var editing: (id: UUID, view: NSTextView, isNew: Bool)?
    private var effectState: [Annotation] = []
    private var balance: (document: AnnotationDocument, rect: CGRect)?
    private var balancing: Task<Void, Never>?
    private var backdropKey: (BackgroundFill, CGSize)?

    private let backdrop = CALayer()
    private let plateShadow = CALayer()
    private let clip = CALayer()
    private let checker = CALayer()
    private let pixels = CALayer()
    private let base = CALayer()
    private let spotlight = CAShapeLayer()
    private let chrome = CALayer()
    private let outline = CAShapeLayer()
    private let handleLayer = CAShapeLayer()
    private let guideLayer = CAShapeLayer()
    private let cropShade = CAShapeLayer()
    private var itemLayers: [UUID: ItemLayer] = [:]

    init(model: EditorModel) {
        self.model = model
        super.init(frame: .zero)
        wantsLayer = true
        layerUsesCoreImageFilters = true
        guard let root = layer else { return }
        let still: [String: any CAAction] = ["position": NSNull(), "bounds": NSNull(), "contents": NSNull(), "hidden": NSNull(), "path": NSNull(), "sublayers": NSNull(), "transform": NSNull(), "cornerRadius": NSNull(), "shadowPath": NSNull(), "shadowRadius": NSNull(), "shadowOpacity": NSNull(), "shadowOffset": NSNull(), "backgroundColor": NSNull(), "opacity": NSNull(), "lineWidth": NSNull()]
        for item in [backdrop, plateShadow, clip, checker, pixels, base, spotlight, chrome, outline, handleLayer, guideLayer, cropShade] { item.actions = still }
        clip.masksToBounds = true
        pixels.anchorPoint = .zero
        base.contentsGravity = .resize
        base.minificationFilter = .trilinear
        base.magnificationFilter = .nearest
        checker.backgroundColor = NSColor(patternImage: Self.checkerboard).cgColor
        spotlight.fillRule = .evenOdd
        cropShade.fillRule = .evenOdd
        cropShade.fillColor = NSColor.black.withAlphaComponent(0.5).cgColor
        outline.fillColor = nil
        outline.strokeColor = DS.Palette.bright.cgColor
        handleLayer.fillColor = NSColor.white.cgColor
        handleLayer.strokeColor = DS.Palette.bright.cgColor
        guideLayer.fillColor = nil
        guideLayer.strokeColor = NSColor.systemTeal.cgColor
        [backdrop, plateShadow, clip, chrome].forEach(root.addSublayer)
        [checker, pixels].forEach(clip.addSublayer)
        [base, spotlight].forEach(pixels.addSublayer)
        [cropShade, outline, handleLayer, guideLayer].forEach(chrome.addSublayer)
        base.contents = model.images[document.baseImage]
        registerForDraggedTypes([.fileURL, .png, .tiff])
        model.onChange = { [weak self] in self?.sync() }
        model.onCropAspect = { [weak self] in self?.cropAspectChanged() }
        model.applyCrop = { [weak self] in self?.commitCrop() }
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.activeInKeyWindow, .mouseMoved, .cursorUpdate, .inVisibleRect], owner: self))
        setAccessibilityElement(true)
        setAccessibilityRole(.layoutArea)
        setAccessibilityLabel(String(localized: "Drawing canvas"))
        sync()
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("not used") }

    override var isFlipped: Bool { true }
    override var acceptsFirstResponder: Bool { true }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

    private static let checkerboard = NSImage(size: NSSize(width: 16, height: 16), flipped: false) { rect in
        NSColor(white: 0.93, alpha: 1).setFill()
        rect.fill()
        NSColor(white: 0.82, alpha: 1).setFill()
        NSRect(x: 0, y: 0, width: 8, height: 8).fill()
        NSRect(x: 8, y: 8, width: 8, height: 8).fill()
        return true
    }

    // MARK: Coordinates

    /// Visible part of the document in pixels.
    private var viewport: CGRect {
        if model.tool == .crop {
            let all = document.items.reduce(document.canvas.union(document.baseRect)) { if case .image(let rect, _) = $1.shape { $0.union(rect) } else { $0 } }
            let room = max(all.width, all.height) * 0.12
            return all.insetBy(dx: -room, dy: -room).integral
        }
        if document.background?.autoBalance == true, let balance { return balance.rect }
        return document.canvas
    }

    private var background: KadrajCore.BackgroundStyle? { model.tool == .crop ? nil : document.background }

    private struct Layout {
        var size: CGSize
        var content: CGRect
    }

    /// Output size and picture rectangle in view points, including the margin.
    private var layoutInfo: Layout {
        let port = viewport, s = document.scale
        let info = background?.layout(content: port.size, scale: s) ?? .init(size: port.size, content: CGRect(origin: .zero, size: port.size))
        return Layout(size: CGSize(width: info.size.width / s, height: info.size.height / s), content: CGRect(x: info.content.minX / s + Self.margin, y: info.content.minY / s + Self.margin, width: info.content.width / s, height: info.content.height / s))
    }

    private func toDocument(_ p: CGPoint) -> CGPoint {
        let content = layoutInfo.content, port = viewport
        return CGPoint(x: (p.x - content.minX) * document.scale + port.minX, y: (p.y - content.minY) * document.scale + port.minY)
    }

    private func toView(_ p: CGPoint) -> CGPoint {
        let content = layoutInfo.content, port = viewport
        return CGPoint(x: (p.x - port.minX) / document.scale + content.minX, y: (p.y - port.minY) / document.scale + content.minY)
    }

    private func toView(_ r: CGRect) -> CGRect { CGRect(from: toView(r.origin), to: toView(CGPoint(x: r.maxX, y: r.maxY))) }

    private var zoom: CGFloat { enclosingScrollView?.magnification ?? 1 }
    /// Document pixels that look like one screen point.
    private var unit: CGFloat { document.scale / zoom }

    // MARK: Drawing

    func sync() {
        let interval = Signposts.editor.beginInterval("sync")
        defer { Signposts.editor.endInterval("sync", interval) }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        defer { CATransaction.commit() }
        updateCropModel()
        updateBalance()
        let info = layoutInfo, port = viewport, s = document.scale
        let size = CGSize(width: info.size.width + Self.margin * 2, height: info.size.height + Self.margin * 2)
        if frame.size != size { setFrameSize(size) }
        layoutBackground(info)
        clip.frame = info.content
        checker.frame = clip.bounds
        checker.isHidden = background != nil
        checker.backgroundColor = document.canvasColor?.cgColor ?? NSColor(patternImage: Self.checkerboard).cgColor
        pixels.transform = CATransform3DMakeScale(1 / s, 1 / s, 1)
        pixels.position = CGPoint(x: -port.minX / s, y: -port.minY / s)
        base.frame = document.baseRect
        layoutItems()
        layoutSpotlight()
        layoutChrome()
        if let editing, document[editing.id] == nil { endEditing(commit: false) }
    }

    private func layoutBackground(_ info: Layout) {
        guard let style = background else {
            backdrop.isHidden = true
            plateShadow.shadowOpacity = 0
            clip.cornerRadius = 0
            return
        }
        backdrop.isHidden = style.fill == .none
        backdrop.frame = CGRect(x: Self.margin, y: Self.margin, width: info.size.width, height: info.size.height)
        // Gradients have no detail, so a small picture is enough on screen.
        let factor = min(1, 1400 / max(info.size.width, info.size.height)), size = CGSize(width: max(1, (info.size.width * factor).rounded()), height: max(1, (info.size.height * factor).rounded()))
        if backdropKey?.0 != style.fill || backdropKey?.1 != size {
            backdropKey = (style.fill, size)
            let images = model.images
            backdrop.contents = try? BackgroundRenderer.image(style.fill, size: size, images: { images[$0] })
        }
        let radius = min(style.cornerRadius, min(info.content.width, info.content.height) / 2), spec = BackgroundRenderer.shadow(strength: style.shadow, scale: 1)
        clip.cornerRadius = radius
        plateShadow.frame = info.content
        plateShadow.shadowPath = CGPath(roundedRect: CGRect(origin: .zero, size: info.content.size), cornerWidth: radius, cornerHeight: radius, transform: nil)
        plateShadow.shadowOpacity = Float(spec.opacity)
        plateShadow.shadowRadius = spec.blur / 2
        plateShadow.shadowOffset = CGSize(width: 0, height: spec.offset)
    }

    /// During a drag large items are drawn a little coarser and sharpened afterwards.
    private var resolution: CGFloat {
        let sharp = max(1, (zoom * (window?.backingScaleFactor ?? 2) / document.scale).rounded(.up))
        return drag == nil ? min(sharp, 4) : 1
    }

    private func layoutItems() {
        let items = document.items, resolution = resolution
        // Pixelated and blurred areas show what lies below them, so any change there refreshes them.
        let effectsChanged = effectState != items
        effectState = items
        var seen: Set<UUID> = []
        for (index, item) in items.enumerated() {
            if case .spotlight = item.shape { continue }
            seen.insert(item.id)
            let layer = itemLayers[item.id] ?? {
                let layer = ItemLayer()
                pixels.addSublayer(layer)
                itemLayers[item.id] = layer
                return layer
            }()
            layer.zPosition = CGFloat(index + 1)
            layer.isHidden = editing?.id == item.id
            layer.show(item, document: document, renderer: model.renderer, resolution: resolution, effectsChanged: effectsChanged)
        }
        for (id, layer) in itemLayers where !seen.contains(id) {
            layer.removeFromSuperlayer()
            itemLayers[id] = nil
        }
        spotlight.zPosition = CGFloat(items.count + 2)
    }

    private func layoutSpotlight() {
        let spots = document.items.compactMap { item -> (CGRect, Bool, AnnotationStyle)? in if case .spotlight(let r, let e) = item.shape { (r, e, item.style) } else { nil } }
        spotlight.isHidden = spots.isEmpty
        guard let strongest = spots.map(\.2.intensity).max() else { return }
        // A union keeps overlapping spotlights open where even-odd filling would close them again.
        var holes = CGMutablePath() as CGPath
        for (rect, ellipse, style) in spots {
            let radius = min(max(style.cornerRadius, 6 * document.scale), min(rect.width, rect.height) / 2)
            holes = holes.union(ellipse ? CGPath(ellipseIn: rect, transform: nil) : CGPath(roundedRect: rect, cornerWidth: radius, cornerHeight: radius, transform: nil))
        }
        let path = CGMutablePath()
        path.addRect(viewport)
        path.addPath(holes)
        spotlight.path = path
        spotlight.fillColor = CGColor(gray: 0, alpha: 0.35 + 0.5 * strongest)
    }

    private func updateBalance() {
        guard document.background?.autoBalance == true, model.tool != .crop else {
            balance = nil
            return
        }
        guard balance?.document != document, drag == nil else { return }
        balancing?.cancel()
        let state = document, renderer = model.renderer
        balancing = Task { [weak self] in
            let rect = await Task.detached(priority: .userInitiated) { () -> CGRect? in
                guard let content = try? renderer.renderContent(state) else { return nil }
                return ContentBalance.balancedRect(content)
            }.value
            guard !Task.isCancelled, let self, model.document == state else { return }
            balance = (state, (rect ?? CGRect(origin: .zero, size: state.canvas.size)).offsetBy(dx: state.canvas.minX, dy: state.canvas.minY))
            sync()
        }
    }

    private static let handleSize: CGFloat = 8

    private func layoutChrome() {
        let z = zoom, line = 1.5 / z, size = Self.handleSize / z
        for layer in [outline, handleLayer, guideLayer] { layer.lineWidth = line }
        let frame = CGMutablePath(), dots = CGMutablePath(), lines = CGMutablePath()
        func dot(_ p: CGPoint) { dots.addEllipse(in: CGRect(center: toView(p), size: CGSize(width: size, height: size))) }
        cropShade.isHidden = crop == nil
        if let crop, let rect = crop.rect {
            let area = toView(rect), shade = CGMutablePath()
            shade.addRect(clip.frame)
            shade.addRect(area)
            cropShade.path = shade
            frame.addRect(area)
            for third in [1.0 / 3, 2.0 / 3] {
                lines.addLines(between: [CGPoint(x: area.minX + area.width * third, y: area.minY), CGPoint(x: area.minX + area.width * third, y: area.maxY)])
                lines.addLines(between: [CGPoint(x: area.minX, y: area.minY + area.height * third), CGPoint(x: area.maxX, y: area.minY + area.height * third)])
            }
            ResizeHandle.allCases.forEach { dot($0.position(in: rect)) }
        } else {
            for item in model.selectedItems where editing?.id != item.id {
                if item.isSegment { continue }
                let center = item.frame.center, corners = [ResizeHandle.topLeft, .topRight, .bottomRight, .bottomLeft].map { toView($0.position(in: item.frame).rotated(by: item.rotation, around: center)) }
                frame.addLines(between: corners)
                frame.closeSubpath()
            }
            if model.selection.count == 1, let item = model.selectedItems.first, editing == nil {
                if let points = segmentHandles(item) {
                    points.forEach { dot($0.1) }
                } else if item.canResize {
                    handles(for: item).forEach { dot($0.1) }
                }
                if let knob = rotationKnob(item) {
                    let top = ResizeHandle.top.position(in: item.frame).rotated(by: item.rotation, around: item.frame.center)
                    frame.addLines(between: [toView(top), toView(knob)])
                    dot(knob)
                }
            }
            for guide in guides {
                let a = guide.isVertical ? CGPoint(x: guide.position, y: guide.start) : CGPoint(x: guide.start, y: guide.position)
                let b = guide.isVertical ? CGPoint(x: guide.position, y: guide.end) : CGPoint(x: guide.end, y: guide.position)
                lines.addLines(between: [toView(a), toView(b)])
            }
            if let marquee { frame.addRect(toView(marquee)) }
        }
        guideLayer.strokeColor = crop == nil ? NSColor.systemTeal.cgColor : NSColor.white.withAlphaComponent(0.5).cgColor
        outline.path = frame
        handleLayer.path = dots
        guideLayer.path = lines
    }

    private func handles(for item: Annotation) -> [(ResizeHandle, CGPoint)] {
        // Text scales from its corners; its sides set the wrapping width.
        let all: [ResizeHandle] = switch item.shape {
        case .text: [.topLeft, .topRight, .bottomRight, .bottomLeft, .left, .right]
        case .counter, .image: ResizeHandle.allCases.filter(\.isCorner)
        default: ResizeHandle.allCases
        }
        return all.map { ($0, $0.position(in: item.frame).rotated(by: item.rotation, around: item.frame.center)) }
    }

    private func segmentHandles(_ item: Annotation) -> [(Endpoint, CGPoint)]? {
        switch item.shape {
        case .arrow(let s), .line(let s): [(.start, s.start), (.bend, s.middle), (.end, s.end)]
        default: nil
        }
    }

    private func rotationKnob(_ item: Annotation) -> CGPoint? {
        guard item.canRotate else { return nil }
        let frame = item.frame
        return CGPoint(x: frame.midX, y: frame.minY - 24 * unit).rotated(by: item.rotation, around: frame.center)
    }

    func zoomChanged() {
        model.zoom = zoom
        sync()
    }

    // MARK: Pointer

    private func location(_ event: NSEvent) -> CGPoint { toDocument(convert(event.locationInWindow, from: nil)) }

    override func mouseDown(with event: NSEvent) {
        window?.makeFirstResponder(self)
        press(at: location(event), window: event.locationInWindow, flags: event.modifierFlags, clicks: event.clickCount)
    }

    func press(at p: CGPoint, window point: CGPoint = .zero, flags: NSEvent.ModifierFlags = [], clicks: Int = 1) {
        if editing != nil { endEditing(commit: true) }
        if spaceDown {
            drag = .pan(point)
            NSCursor.closedHand.set()
            return
        }
        if crop != nil {
            crop?.beginAdjusting(at: p)
            drag = .crop
            return
        }
        // Handles of the selected item work with every tool, so a new shape can be adjusted right away.
        if model.selection.count == 1, let item = model.selectedItems.first {
            let reach = 9 * unit
            if let hit = segmentHandles(item)?.first(where: { $0.1.distance(to: p) <= reach }) {
                model.beginGesture()
                drag = .endpoint(item.id, hit.0)
                return
            }
            if let knob = rotationKnob(item), knob.distance(to: p) <= reach {
                model.beginGesture()
                let center = item.frame.center
                drag = .rotate(item.id, grab: atan2(p.y - center.y, p.x - center.x) - item.rotation)
                return
            }
            if item.canResize, let hit = handles(for: item).first(where: { $0.1.distance(to: p) <= reach }) {
                model.beginGesture()
                drag = .resize(item.id, hit.0, original: item)
                return
            }
        }
        let hit = document.topItem(at: p, tolerance: 5 * unit)
        if let hit, model.tool == .select || model.selection.contains(hit.id) || (model.tool == .text && EditorTool(hit) == .text) {
            if clicks == 2 || model.tool == .text, case .text = hit.shape {
                beginEditing(hit.id, isNew: false)
                return
            }
            if flags.contains(.shift) {
                if model.selection.contains(hit.id) { model.selection.remove(hit.id) } else { model.selection.insert(hit.id) }
                return
            }
            if !model.selection.contains(hit.id) { model.selection = [hit.id] }
            model.beginGesture()
            if flags.contains(.option) {
                var ids: [UUID] = []
                let items = model.selectedItems
                model.perform { ids = $0.insertCopies(of: items, offset: .zero) }
                model.selection = Set(ids)
            }
            let frame = model.selectedItems.reduce(CGRect.null) { $0.union($1.visibleFrame) }
            drag = .move(last: p, start: p, frame: frame, applied: .zero)
            return
        }
        if model.tool == .select {
            if !flags.contains(.shift) { model.selection = [] }
            drag = .marquee(start: p, keeping: model.selection)
            return
        }
        create(at: p)
    }

    private func create(at p: CGPoint) {
        let tool = model.tool, style = model.newStyle(tool), empty = CGRect(origin: p, size: .zero)
        let shape: Annotation.Shape? = switch tool {
        case .arrow: .arrow(Segment(start: p, end: p))
        case .line: .line(Segment(start: p, end: p))
        case .rectangle: .rectangle(empty, filled: false)
        case .filledRectangle: .rectangle(empty, filled: true)
        case .ellipse: .ellipse(empty)
        case .pencil: .pencil([p])
        case .highlighter: .highlightStroke([p])
        case .redact: .redaction(empty, .solid)
        case .pixelate: .redaction(empty, .pixelate)
        case .blur: .redaction(empty, .blur)
        case .spotlight: .spotlight(empty, ellipse: false)
        case .counter: .counter(center: p, radius: style.fontSize * 0.85, order: 0)
        case .text: .text(TextContent(rect: empty, string: ""))
        case .select, .crop: nil
        }
        guard let shape else { return }
        var item = Annotation(shape: shape, style: style)
        model.beginGesture()
        if tool == .text {
            TextLayout.fit(&item)
            item.translate(by: CGVector(dx: 0, dy: -item.frame.height / 2))
            model.perform { $0.append(item) }
            beginEditing(item.id, isNew: true)
            return
        }
        model.perform { $0.append(item) }
        model.selection = tool == .counter ? [item.id] : []
        switch tool {
        case .pencil, .highlighter: drag = .freehand(item.id, points: [p])
        case .counter: drag = .move(last: p, start: p, frame: .null, applied: .zero)
        default: drag = .create(item.id, start: p)
        }
    }

    override func mouseDragged(with event: NSEvent) { dragged(to: location(event), window: event.locationInWindow, flags: event.modifierFlags) }

    func dragged(to p: CGPoint, window point: CGPoint = .zero, flags: NSEvent.ModifierFlags = []) {
        switch drag {
        case nil: return
        case .create(let id, let start): resizeNew(id, from: start, to: p, flags: flags)
        case .freehand(let id, var points):
            guard let last = points.last, last.distance(to: p) >= 1.2 * unit else { return }
            points.append(p)
            // Shift draws a straight stroke.
            let shown = flags.contains(.shift) ? [points[0], p] : points
            drag = .freehand(id, points: points)
            model.perform { $0.update(id) { if case .pencil = $0.shape { $0.shape = .pencil(shown) } else { $0.shape = .highlightStroke(shown) } } }
        case .move(let last, let start, let frame, let applied): move(to: p, last: last, start: start, frame: frame, applied: applied, flags: flags)
        case .resize(let id, let handle, let original): resize(id, handle, original, to: p, flags: flags)
        case .rotate(let id, let grab):
            model.perform { document in
                document.update(id) { item in
                    let center = item.frame.center
                    var angle = atan2(p.y - center.y, p.x - center.x) - grab
                    let step = CGFloat.pi / 12, near = (angle / (.pi / 4)).rounded() * (.pi / 4)
                    if flags.contains(.shift) { angle = (angle / step).rounded() * step } else if abs(angle - near) < 0.035 { angle = near }
                    item.rotation = angle
                }
            }
        case .endpoint(let id, let end): moveEndpoint(id, end, to: p, flags: flags)
        case .marquee(let start, let keeping):
            let rect = CGRect(from: start, to: p)
            marquee = rect
            model.selection = keeping.union(document.items(intersecting: rect).map(\.id))
            sync()
        case .crop:
            var modifiers: SelectionModifiers = []
            if flags.contains(.shift) { modifiers.insert(.axisLock) }
            if flags.contains(.option) { modifiers.insert(.fromCenter) }
            crop?.drag(to: p, modifiers: modifiers)
            model.cropPixels = crop?.pixelSize ?? .zero
            sync()
        case .pan(let last):
            guard let clip = enclosingScrollView?.contentView else { return }
            clip.scroll(to: CGPoint(x: clip.bounds.minX - (point.x - last.x) / zoom, y: clip.bounds.minY + (point.y - last.y) / zoom))
            enclosingScrollView?.reflectScrolledClipView(clip)
            drag = .pan(point)
        }
    }

    private func resizeNew(_ id: UUID, from start: CGPoint, to p: CGPoint, flags: NSEvent.ModifierFlags) {
        var end = p
        let isSegment = document[id]?.isSegment == true
        if flags.contains(.shift) { end = isSegment ? Self.snapAngle(from: start, to: p) : Self.square(from: start, to: p) }
        let origin = flags.contains(.option) && !isSegment ? CGPoint(x: 2 * start.x - end.x, y: 2 * start.y - end.y) : start, rect = CGRect(from: origin, to: end)
        model.perform { document in
            document.update(id) { item in
                switch item.shape {
                case .arrow: item.shape = .arrow(Segment(start: start, end: end))
                case .line: item.shape = .line(Segment(start: start, end: end))
                case .rectangle(_, let filled): item.shape = .rectangle(rect, filled: filled)
                case .ellipse: item.shape = .ellipse(rect)
                case .redaction(_, let method): item.shape = .redaction(rect, method)
                case .spotlight(_, let ellipse): item.shape = .spotlight(rect, ellipse: ellipse)
                default: break
                }
            }
        }
    }

    private nonisolated static func snapAngle(from a: CGPoint, to b: CGPoint) -> CGPoint {
        let step = CGFloat.pi / 4, angle = (atan2(b.y - a.y, b.x - a.x) / step).rounded() * step, length = a.distance(to: b)
        return CGPoint(x: a.x + cos(angle) * length, y: a.y + sin(angle) * length)
    }

    private nonisolated static func square(from a: CGPoint, to b: CGPoint) -> CGPoint {
        let side = max(abs(b.x - a.x), abs(b.y - a.y))
        return CGPoint(x: a.x + (b.x < a.x ? -side : side), y: a.y + (b.y < a.y ? -side : side))
    }

    private func move(to p: CGPoint, last: CGPoint, start: CGPoint, frame: CGRect, applied: CGVector, flags: NSEvent.ModifierFlags) {
        var total = p - start
        // A tiny movement during a click is not a drag.
        if applied == .zero, hypot(total.dx, total.dy) < 2 * unit { return }
        if flags.contains(.shift) { if abs(total.dx) > abs(total.dy) { total.dy = 0 } else { total.dx = 0 } }
        guides = []
        if model.app.settings.value.editor.showGuides, !flags.contains(.command), !frame.isNull {
            let others = document.items.filter { !model.selection.contains($0.id) }.map(\.visibleFrame)
            let snap = SnapEngine.snap(frame.offsetBy(dx: total.dx, dy: total.dy), to: others, canvas: document.canvas, tolerance: 5 * unit)
            total = CGVector(dx: total.dx + snap.delta.dx, dy: total.dy + snap.delta.dy)
            guides = snap.guides
        }
        let step = CGVector(dx: total.dx - applied.dx, dy: total.dy - applied.dy), ids = model.selection
        drag = .move(last: p, start: start, frame: frame, applied: total)
        model.perform { document in for id in ids { document.update(id) { $0.translate(by: step) } } }
    }

    private func resize(_ id: UUID, _ handle: ResizeHandle, _ original: Annotation, to p: CGPoint, flags: NSEvent.ModifierFlags) {
        model.perform { document in
            document.update(id) { item in
                item = original
                if case .text(var content) = original.shape, !handle.isCorner {
                    // Side handles turn wrapping on and set its width.
                    let target = original.frame(dragging: handle, to: p, keepAspect: false)
                    content.rect = CGRect(x: target.minX, y: content.rect.minY, width: max(target.width, original.style.fontSize * 2), height: content.rect.height)
                    content.wraps = true
                    item.shape = .text(content)
                } else {
                    item.setFrame(original.frame(dragging: handle, to: p, keepAspect: original.keepsAspect != flags.contains(.shift), fromCenter: flags.contains(.option)))
                }
                TextLayout.fit(&item)
            }
        }
    }

    private func moveEndpoint(_ id: UUID, _ end: Endpoint, to p: CGPoint, flags: NSEvent.ModifierFlags) {
        let reach = 6 * unit
        model.perform { document in
            document.update(id) { item in
                func change(_ s: Segment) -> Segment {
                    var s = s
                    switch end {
                    case .start: s.start = flags.contains(.shift) ? Self.snapAngle(from: s.end, to: p) : p
                    case .end: s.end = flags.contains(.shift) ? Self.snapAngle(from: s.start, to: p) : p
                    // Close to the straight line the bend disappears.
                    case .bend: s.bend = s.start.midpoint(to: s.end).distance(to: p) < reach ? nil : p
                    }
                    return s
                }
                switch item.shape {
                case .arrow(let s): item.shape = .arrow(change(s))
                case .line(let s): item.shape = .line(change(s))
                default: break
                }
            }
        }
    }

    override func mouseUp(with event: NSEvent) { release() }

    func release() {
        guard let finished = drag else { return }
        drag = nil
        guides = []
        marquee = nil
        switch finished {
        case .create(let id, _):
            guard let item = document[id] else { break }
            let size = item.frame.size, minimum = 3 * unit
            if item.isSegment ? hypot(size.width, size.height) < minimum : (size.width < minimum || size.height < minimum) {
                model.cancelGesture()
                // A click with a shape tool selects what is under it.
                if let hit = document.topItem(at: item.frame.center, tolerance: 5 * unit) {
                    model.tool = .select
                    model.selection = [hit.id]
                }
            } else {
                model.endGesture()
                model.selection = [id]
            }
        case .freehand(let id, let points): finishStroke(id, points)
        case .crop:
            crop?.end()
            sync()
        case .move, .resize, .rotate, .endpoint: model.endGesture()
        case .marquee: sync()
        case .pan: NSCursor.openHand.set()
        }
        sync()
    }

    private func finishStroke(_ id: UUID, _ points: [CGPoint]) {
        guard points.count > 1 else {
            model.cancelGesture()
            return
        }
        let lines = model.textLines, tolerance = 1.4 * unit, snaps = model.app.settings.value.editor.snapHighlighter
        model.perform { document in
            document.update(id) { item in
                switch item.shape {
                case .pencil(let p): item.shape = .pencil(p.count > 2 ? StrokeSmoothing.smooth(p, tolerance: tolerance) : p)
                case .highlightStroke(let p):
                    let snapped = snaps ? StrokeSmoothing.snapToLines(p, lines: lines, width: item.highlighterWidth) : []
                    item.shape = snapped.isEmpty ? .highlightStroke(p.count > 2 ? StrokeSmoothing.smooth(p, tolerance: tolerance) : p) : .highlightText(snapped)
                default: break
                }
            }
        }
        model.endGesture()
        model.selection = []
    }

    override func rightMouseDown(with event: NSEvent) {
        let p = location(event)
        if let hit = document.topItem(at: p, tolerance: 5 * unit), !model.selection.contains(hit.id) {
            model.tool = .select
            model.selection = [hit.id]
        }
        guard !model.selection.isEmpty else { return }
        let menu = NSMenu()
        for (title, action) in [
            (String(localized: "Copy"), #selector(EditorWindowController.copy(_:))), (String(localized: "Duplicate"), #selector(EditorActions.duplicateItems(_:))), ("", nil),
            (String(localized: "Bring to Front"), #selector(EditorActions.bringToFront(_:))), (String(localized: "Bring Forward"), #selector(EditorActions.bringForward(_:))),
            (String(localized: "Send Backward"), #selector(EditorActions.sendBackward(_:))), (String(localized: "Send to Back"), #selector(EditorActions.sendToBack(_:))), ("", nil),
            (String(localized: "Delete"), #selector(EditorWindowController.delete(_:)))
        ] as [(String, Selector?)] { if let action { menu.addItem(withTitle: title, action: action, keyEquivalent: "") } else { menu.addItem(.separator()) } }
        NSMenu.popUpContextMenu(menu, with: event, for: self)
    }

    override func mouseMoved(with event: NSEvent) { updateCursor(location(event)) }
    override func cursorUpdate(with event: NSEvent) { updateCursor(location(event)) }

    private func updateCursor(_ p: CGPoint) {
        guard editing == nil else { return }
        if spaceDown {
            NSCursor.openHand.set()
        } else if let crop {
            if let handle = crop.handle(at: p, tolerance: 9 * unit) { Self.cursor(for: handle).set() } else { (crop.rect?.contains(p) == true ? NSCursor.openHand : .crosshair).set() }
        } else if model.selection.count == 1, let item = model.selectedItems.first, item.canResize, let hit = handles(for: item).first(where: { $0.1.distance(to: p) <= 9 * unit }) {
            Self.cursor(for: hit.0).set()
        } else if model.tool == .select {
            (document.topItem(at: p, tolerance: 5 * unit) == nil ? NSCursor.arrow : .openHand).set()
        } else {
            (model.tool == .text ? NSCursor.iBeam : .crosshair).set()
        }
    }

    static func cursor(for handle: ResizeHandle) -> NSCursor {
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
        return .frameResize(position: position, directions: .all)
    }

    // MARK: Crop

    private func updateCropModel() {
        if model.tool == .crop, crop == nil {
            let port = viewport
            crop = SelectionModel(bounds: port, scale: 1, rect: document.canvas)
            model.cropPixels = document.canvas.size
            DispatchQueue.main.async { self.model.zoomCommand(.fit) }
        } else if model.tool != .crop, crop != nil {
            crop = nil
            DispatchQueue.main.async {
                self.model.cropAspect = nil
                self.model.zoomCommand(.fit)
            }
        }
    }

    private func cropAspectChanged() {
        crop?.setAspect(model.cropAspect?.value)
        model.cropPixels = crop?.pixelSize ?? model.cropPixels
        sync()
    }

    private func commitCrop() {
        guard let rect = crop?.rect else { return }
        model.perform { $0.crop(to: rect) }
        model.tool = .select
    }

    // MARK: Text

    private func beginEditing(_ id: UUID, isNew: Bool) {
        guard let item = document[id], case .text(let content) = item.shape else { return }
        if !isNew { model.beginGesture() }
        let view = NSTextView(frame: .zero)
        view.isRichText = false
        view.allowsUndo = true
        view.isVerticallyResizable = false
        view.isHorizontallyResizable = false
        view.textContainer?.lineFragmentPadding = 0
        view.textContainer?.widthTracksTextView = true
        view.isAutomaticQuoteSubstitutionEnabled = false
        view.isAutomaticDashSubstitutionEnabled = false
        view.isAutomaticSpellingCorrectionEnabled = false
        view.focusRingType = .none
        view.string = content.string
        view.delegate = self
        view.wantsLayer = true
        editing = (id, view, isNew)
        addSubview(view)
        layoutEditor()
        model.selection = [id]
        window?.makeFirstResponder(view)
        if isNew { view.setSelectedRange(NSRange(location: 0, length: 0)) } else { view.selectAll(nil) }
        sync()
    }

    private func layoutEditor() {
        guard let editing, let item = document[editing.id] else { return }
        let style = item.style.scaled(by: 1 / document.scale), pad = TextLayout.padding(style), attributes = TextLayout.attributes(style)
        editing.view.textContainerInset = pad
        editing.view.typingAttributes = attributes
        editing.view.defaultParagraphStyle = attributes[.paragraphStyle] as? NSParagraphStyle
        editing.view.textStorage?.setAttributes(attributes, range: NSRange(location: 0, length: editing.view.string.utf16.count))
        let color = NSColor(TextLayout.textColor(style)), hasPlate = style.text == .label || style.text == .mono
        editing.view.insertionPointColor = color
        editing.view.drawsBackground = hasPlate
        editing.view.backgroundColor = hasPlate ? NSColor(style.color) : .clear
        editing.view.layer?.cornerRadius = hasPlate ? style.fontSize * 0.25 : 0
        // A little extra width, so a new character never wraps before the box has grown.
        var frame = toView(item.frame)
        if case .text(let content) = item.shape, !content.wraps { frame.size.width += style.fontSize * 0.6 }
        editing.view.frame = frame
    }

    func textDidChange(_ notification: Notification) {
        guard let editing else { return }
        let text = editing.view.string
        model.perform { $0.update(editing.id) { item in
            if case .text(var content) = item.shape {
                content.string = text
                item.shape = .text(content)
                TextLayout.fit(&item)
            }
        } }
        layoutEditor()
    }

    func textView(_ textView: NSTextView, doCommandBy selector: Selector) -> Bool {
        if selector == #selector(NSResponder.cancelOperation(_:)) {
            endEditing(commit: true)
            return true
        }
        return false
    }

    func endEditing(commit: Bool) {
        guard let current = editing else { return }
        // Finishes a pending input-method composition first.
        current.view.inputContext?.discardMarkedText()
        editing = nil
        current.view.removeFromSuperview()
        if commit, current.view.string.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            if current.isNew { model.cancelGesture() } else {
                model.perform { $0.remove([current.id]) }
                model.endGesture()
            }
            model.selection = []
        } else { model.endGesture() }
        // The typing steps belong to a view that is gone now.
        window?.undoManager?.removeAllActions()
        window?.makeFirstResponder(self)
        sync()
    }

    // MARK: Keyboard

    override func keyDown(with event: NSEvent) {
        let flags = event.modifierFlags.intersection([.command, .control, .option, .shift]), step = (flags.contains(.shift) ? 10 : 1) * document.scale
        switch event.keyCode {
        case 49:
            if !spaceDown {
                spaceDown = true
                NSCursor.openHand.set()
            }
        case 53:
            if drag != nil {
                drag = nil
                guides = []
                marquee = nil
                model.cancelGesture()
            } else if model.tool == .crop { model.tool = .select } else if !model.selection.isEmpty { model.selection = [] } else { model.tool = .select }
        case 36, 76:
            if crop != nil { commitCrop() } else if model.selection.count == 1, let item = model.selectedItems.first, case .text = item.shape { beginEditing(item.id, isNew: false) }
        case 51, 117: model.deleteSelection()
        case 123: arrow(-1, 0, step, flags)
        case 124: arrow(1, 0, step, flags)
        case 125: arrow(0, 1, step, flags)
        case 126: arrow(0, -1, step, flags)
        case 48: selectNext(backwards: flags.contains(.shift))
        default:
            let key = event.charactersIgnoringModifiers?.uppercased()
            if flags.isSubset(of: .shift), let tool = EditorTool.allCases.first(where: { $0.key == key }) { model.tool = tool } else { super.keyDown(with: event) }
        }
    }

    private func arrow(_ dx: Int, _ dy: Int, _ step: CGFloat, _ flags: NSEvent.ModifierFlags) {
        if crop != nil {
            let pixels = flags.contains(.shift) ? 10 : 1
            crop?.nudge(dx: dx * pixels, dy: dy * pixels, resizing: flags.contains(.option))
            model.cropPixels = crop?.pixelSize ?? .zero
            sync()
        } else if !model.selection.isEmpty { model.nudge(CGFloat(dx) * step, CGFloat(dy) * step) }
    }

    private func selectNext(backwards: Bool) {
        let ids = document.items.map(\.id)
        guard !ids.isEmpty else { return }
        let current = model.selection.first.flatMap { ids.firstIndex(of: $0) } ?? (backwards ? 0 : -1)
        model.tool = .select
        model.selection = [ids[(current + (backwards ? -1 : 1) + ids.count) % ids.count]]
    }

    override func keyUp(with event: NSEvent) {
        if event.keyCode == 49 {
            spaceDown = false
            NSCursor.arrow.set()
        }
    }

    // MARK: Dropping pictures

    override func draggingEntered(_ sender: any NSDraggingInfo) -> NSDragOperation { .copy }

    override func performDragOperation(_ sender: any NSDraggingInfo) -> Bool {
        let point = toDocument(convert(sender.draggingLocation, from: nil)), board = sender.draggingPasteboard
        let urls = board.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true]) as? [URL] ?? []
        var pictures = urls.compactMap { try? ImageLoader.load($0).image }
        if pictures.isEmpty, let (image, _) = AppController.clipboardImage(board) { pictures = [image] }
        guard !pictures.isEmpty else { return false }
        for picture in pictures {
            // On the picture it is placed there; beside it the canvas grows.
            model.addImage(picture, at: document.canvas.contains(point) && pictures.count == 1 ? point : nil)
        }
        return true
    }
}

/// Scroll view with zooming around the canvas.
final class CanvasScrollView: NSScrollView {
    let canvas: EditorCanvas
    private var fitsWindow = true

    init(model: EditorModel) {
        canvas = EditorCanvas(model: model)
        super.init(frame: .zero)
        let clip = CenteringClipView()
        clip.drawsBackground = false
        contentView = clip
        drawsBackground = true
        backgroundColor = NSColor(name: nil) { $0.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua ? NSColor(white: 0.11, alpha: 1) : NSColor(white: 0.9, alpha: 1) }
        documentView = canvas
        hasVerticalScroller = true
        hasHorizontalScroller = true
        autohidesScrollers = true
        allowsMagnification = true
        minMagnification = 0.05
        maxMagnification = 16
        automaticallyAdjustsContentInsets = false
        model.zoomCommand = { [weak self] in self?.perform($0) }
        for name in [NSScrollView.didEndLiveMagnifyNotification, NSScrollView.willStartLiveMagnifyNotification] {
            NotificationCenter.default.addObserver(self, selector: #selector(magnified), name: name, object: self)
        }
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("not used") }

    @objc private func magnified() {
        fitsWindow = false
        canvas.zoomChanged()
    }

    override func layout() {
        super.layout()
        if fitsWindow { fit() }
    }

    /// ⌘ and the scroll wheel zoom for people without a trackpad.
    override func scrollWheel(with event: NSEvent) {
        guard event.modifierFlags.contains(.command) else {
            super.scrollWheel(with: event)
            return
        }
        fitsWindow = false
        let delta = event.hasPreciseScrollingDeltas ? event.scrollingDeltaY / 200 : event.scrollingDeltaY / 10
        setMagnification(magnification * (1 + delta), centeredAt: canvas.convert(event.locationInWindow, from: nil))
        canvas.zoomChanged()
    }

    private func perform(_ command: EditorModel.ZoomCommand) {
        fitsWindow = command == .fit
        let center = CGPoint(x: documentVisibleRect.midX, y: documentVisibleRect.midY)
        switch command {
        case .fit: fit()
        case .actual: setMagnification(1, centeredAt: center)
        case .zoomIn: setMagnification(min(maxMagnification, magnification * 1.25), centeredAt: center)
        case .zoomOut: setMagnification(max(minMagnification, magnification / 1.25), centeredAt: center)
        }
        canvas.zoomChanged()
    }

    private func fit() {
        let size = canvas.frame.size, area = bounds.size
        guard size.width > 0, area.width > 60, area.height > 60 else { return }
        let factor = min(1, area.width / size.width, area.height / size.height).clamped(to: minMagnification...maxMagnification)
        guard abs(magnification - factor) > 0.001 else { return }
        magnification = factor
        canvas.zoomChanged()
    }
}
