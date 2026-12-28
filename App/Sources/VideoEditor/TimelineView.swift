import AppKit
import KadrajCore
import SwiftUI

struct Timeline: NSViewRepresentable {
    let model: VideoEditorModel
    func makeNSView(context: Context) -> TimelineView { TimelineView(model: model) }
    func updateNSView(_ view: TimelineView, context: Context) {}
}

/// Scrolls the timeline and keeps it fitted to the window.
final class TimelineView: NSScrollView {
    let content: TimelineContent

    init(model: VideoEditorModel) {
        content = TimelineContent(model: model)
        super.init(frame: .zero)
        drawsBackground = false
        hasHorizontalScroller = true
        hasVerticalScroller = false
        autohidesScrollers = true
        scrollerStyle = .overlay
        horizontalScrollElasticity = .allowed
        verticalScrollElasticity = .none
        usesPredominantAxisScrolling = true
        documentView = content
        contentView.postsBoundsChangedNotifications = true
        NotificationCenter.default.addObserver(self, selector: #selector(scrolled), name: NSView.boundsDidChangeNotification, object: contentView)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("not used") }

    @objc private func scrolled() { content.refresh() }

    override func layout() {
        super.layout()
        content.refresh()
    }

    /// A plain mouse wheel scrolls sideways, because there is nothing above or below. With ⌘ it zooms.
    override func scrollWheel(with event: NSEvent) {
        if event.modifierFlags.contains(.command) {
            content.zoom(by: 1 + event.scrollingDeltaY * (event.hasPreciseScrollingDeltas ? 0.01 : 0.1), around: content.convert(event.locationInWindow, from: nil).x)
        } else if !event.hasPreciseScrollingDeltas, event.scrollingDeltaX == 0 {
            contentView.scroll(to: CGPoint(x: (contentView.bounds.minX - event.scrollingDeltaY * 12).clamped(to: 0...max(0, content.frame.width - contentView.bounds.width)), y: 0))
            reflectScrolledClipView(contentView)
        } else { super.scrollWheel(with: event) }
    }

    override func magnify(with event: NSEvent) { content.zoom(by: 1 + event.magnification, around: content.convert(event.locationInWindow, from: nil).x) }
}

/// Ruler, zooms and sections on one line of time. Everything is a layer: moving the playhead only moves one of them, and
/// only what is visible exists.
final class TimelineContent: NSView {
    enum Hit: Equatable { case ruler, section(UUID), sectionStart(UUID), sectionEnd(UUID), zoom(UUID), zoomStart(UUID), zoomEnd(UUID), zoomLane, empty }

    private enum Drag {
        case scrub
        case trimStart(EditSegment, x: CGFloat, output: Double)
        case trimEnd(EditSegment, x: CGFloat, output: Double)
        case zoomMove(UUID, grab: Double, length: Double, moved: Bool)
        case zoomStart(UUID)
        case zoomEnd(UUID)
    }

    static let pad: CGFloat = 20
    static let rulerHeight: CGFloat = 24
    static let zoomLane = CGRect(x: 0, y: 28, width: 0, height: 22)
    static let track = CGRect(x: 0, y: 56, width: 0, height: Filmstrip.height + waveHeight)
    static let waveHeight: CGFloat = 26
    static let height: CGFloat = track.maxY + 14
    private static let closest = 240.0

    private let model: VideoEditorModel
    private var drag: Drag?
    /// Output seconds everything after a section's start is moved by while that start is dragged, so the rest stays put.
    private var trimShift: (index: Int, seconds: Double)?
    private var frozenScale: Double?
    private var snapped: Double? { didSet { guides.isHidden = snapped == nil } }
    private var zoomAnchor: (time: Double, offset: CGFloat)?

    private let ruler = CALayer()
    private let lane = CALayer()
    private let wave = CALayer()
    private let hint = CALayer()
    private var hintKey: Bool?
    private let guides = CALayer()
    private let head = CALayer()
    private let grip = CAShapeLayer()
    private var sections: [UUID: SectionLayer] = [:]
    private var zooms: [UUID: ZoomLayer] = [:]
    private var rulerKey: StripKey?
    private var waveKey: StripKey?
    /// Time spent in `refresh`, for the performance test.
    var refreshTimes: [Double] = []

    /// What a drawn strip depends on.
    private struct StripKey: Equatable {
        var range: ClosedRange<CGFloat>
        var scale: Double
        var edits: EditList?
        var shift: Double
        var hasWave: Bool
        var selected: UUID?
        var isDark: Bool
        var contrast: Bool
        var backing: CGFloat
    }

    init(model: VideoEditorModel) {
        self.model = model
        super.init(frame: CGRect(x: 0, y: 0, width: 100, height: Self.height))
        wantsLayer = true
        guard let root = layer else { return }
        for item in [ruler, lane, hint, wave, guides, head, grip] {
            item.actions = Self.still
            root.addSublayer(item)
        }
        lane.cornerRadius = 6
        wave.zPosition = 1
        guides.zPosition = 9
        guides.isHidden = true
        head.zPosition = 10
        grip.zPosition = 11
        let shape = CGMutablePath()
        shape.addRoundedRect(in: CGRect(x: 0, y: 0, width: 11, height: 9), cornerWidth: 3, cornerHeight: 3)
        shape.addLines(between: [CGPoint(x: 1, y: 7.5), CGPoint(x: 5.5, y: 14), CGPoint(x: 10, y: 7.5)])
        grip.path = shape
        grip.bounds = CGRect(x: 0, y: 0, width: 11, height: 14)
        model.onChange = { [weak self] in self?.refresh() }
        model.onClock = { [weak self] in self?.placePlayhead(follow: true) }
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.activeInKeyWindow, .mouseMoved, .cursorUpdate, .inVisibleRect], owner: self))
        setAccessibilityElement(true)
        setAccessibilityRole(.group)
        setAccessibilityLabel(String(localized: "Timeline"))
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("not used") }

    nonisolated static var still: [String: any CAAction] { ["position": NSNull(), "bounds": NSNull(), "contents": NSNull(), "hidden": NSNull(), "path": NSNull(), "sublayers": NSNull(), "backgroundColor": NSNull(), "borderColor": NSNull(), "borderWidth": NSNull(), "opacity": NSNull(), "onOrderIn": NSNull(), "onOrderOut": NSNull()] }

    override var isFlipped: Bool { true }
    override var acceptsFirstResponder: Bool { true }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override func viewDidChangeEffectiveAppearance() { refresh() }
    override func viewDidChangeBackingProperties() { refresh() }

    // MARK: Scale

    private var room: CGFloat { max(100, enclosingScrollView?.contentView.bounds.width ?? 100) }
    private var visible: CGRect { enclosingScrollView?.contentView.bounds ?? bounds }
    /// Points per second at which everything fits.
    private var fitting: Double { (room - Self.pad * 2) / max(0.1, model.duration) }

    /// Points per second.
    var scale: Double {
        if let frozenScale { return frozenScale }
        let fit = fitting
        return fit * pow(max(1, Self.closest / fit), model.timelineZoom)
    }

    func x(_ output: Double) -> CGFloat { Self.pad + output * scale }
    func output(_ x: CGFloat) -> Double { (x - Self.pad) / scale }

    func zoom(by factor: Double, around x: CGFloat) {
        let range = max(1, Self.closest / fitting)
        guard range > 1, factor > 0 else { return }
        zoomAnchor = (output(x), x - visible.minX)
        model.timelineZoom = (model.timelineZoom + log(factor) / log(range)).clamped(to: 0...1)
        zoomAnchor = nil
    }

    // MARK: Drawing

    private var shownScale = 0.0

    func refresh() {
        guard window != nil || !bounds.isEmpty else { return }
        let began = CACurrentMediaTime()
        let old = shownScale, scale = scale
        let width = max(room, CGFloat(model.duration * scale) + Self.pad * 2)
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        if frame.width != width { setFrameSize(CGSize(width: width, height: Self.height)) }
        if old != scale, old > 0, drag == nil, let clip = enclosingScrollView?.contentView {
            // The time under the pointer, or else the playhead, keeps its place on screen.
            let anchor = zoomAnchor ?? {
                let place = Self.pad + model.time * old - clip.bounds.minX
                return (0...clip.bounds.width).contains(place) ? (model.time, place) : ((clip.bounds.midX - Self.pad) / old, clip.bounds.width / 2)
            }()
            shownScale = scale
            clip.setBoundsOrigin(CGPoint(x: (x(anchor.time) - anchor.offset).clamped(to: 0...max(0, width - room)), y: 0))
            enclosingScrollView?.reflectScrolledClipView(clip)
        }
        shownScale = scale
        effectiveAppearance.performAsCurrentDrawingAppearance {
            layoutLane()
            layoutSections()
            layoutZooms()
            drawStrips()
            placePlayhead(follow: false)
        }
        CATransaction.commit()
        refreshTimes.append(CACurrentMediaTime() - began)
        if refreshTimes.count > 4000 { refreshTimes.removeFirst(2000) }
    }

    /// Output start of a section as it is drawn right now.
    private func drawnStart(_ index: Int, _ starts: [Double]) -> Double {
        guard let trimShift else { return starts[index] }
        return starts[index] + (index >= trimShift.index ? trimShift.seconds : min(0, trimShift.seconds))
    }

    private func sectionFrame(_ index: Int, _ starts: [Double]) -> CGRect {
        let start = x(drawnStart(index, starts)), width = CGFloat(model.edits.segments[index].outputDuration * scale)
        return CGRect(x: start + 1, y: Self.track.minY, width: max(2, width - 2), height: Self.track.height)
    }

    private func layoutLane() {
        lane.frame = CGRect(x: Self.pad, y: Self.zoomLane.minY, width: max(2, CGFloat(model.duration * scale)), height: Self.zoomLane.height)
        lane.backgroundColor = NSColor.labelColor.withAlphaComponent(DS.highContrast ? 0.12 : 0.05).cgColor
        hint.isHidden = !model.edits.zooms.isEmpty
        guard !hint.isHidden else { return }
        let isDark = effectiveAppearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
        if hintKey != isDark {
            hintKey = isDark
            let words = NSAttributedString(string: String(localized: "Zooms appear here. Press Z to add one at the playhead."), attributes: [.font: NSFont.systemFont(ofSize: 11), .foregroundColor: NSColor.secondaryLabelColor])
            let size = CGSize(width: words.size().width.rounded(.up), height: words.size().height.rounded(.up))
            hint.contents = LayerPicture.make(size, backing) { words.draw(at: .zero) }
            hint.bounds.size = size
        }
        hint.position = CGPoint(x: max(Self.pad, visible.minX) + 10 + hint.bounds.width / 2, y: Self.zoomLane.midY)
    }

    private func layoutSections() {
        let edits = model.edits, starts = edits.starts, area = visible.insetBy(dx: -100, dy: 0), film = model.film
        var seen: Set<UUID> = [], wanted: [(distance: CGFloat, time: Double)] = []
        let tile = film.tileWidth
        for (index, segment) in edits.segments.enumerated() {
            let frame = sectionFrame(index, starts)
            guard frame.maxX >= area.minX, frame.minX <= area.maxX else { continue }
            seen.insert(segment.id)
            let section = sections[segment.id] ?? {
                let new = SectionLayer()
                layer?.addSublayer(new)
                sections[segment.id] = new
                return new
            }()
            section.frame = frame
            section.style(isSelected: model.selection == .section(segment.id), isMuted: segment.gain == 0, speed: segment.speed, volume: segment.gain, backing: backing)
            // Pictures belong to fixed moments of the source, so trimming uncovers them instead of moving them.
            let span = Double(tile) / scale * segment.speed
            let from = max(segment.sourceStart, segment.sourceStart + Double(area.minX - frame.minX) / scale * segment.speed)
            let to = min(segment.sourceEnd, segment.sourceStart + Double(area.maxX - frame.minX) / scale * segment.speed)
            var tiles: [Int] = []
            if to > from { tiles = Array(Int((from / span).rounded(.down))...Int((to / span).rounded(.down))) }
            section.setTiles(tiles) { number in
                let time = min(model.source.duration, (Double(number) + 0.5) * span), left = CGFloat((Double(number) * span - segment.sourceStart) / segment.speed * scale) - 1
                if film.images[Int((time * 1000).rounded())] == nil { wanted.append((abs(frame.minX + left - visible.midX), time)) }
                return (CGRect(x: left, y: 0, width: tile + 0.5, height: Filmstrip.height), film.image(at: time))
            }
        }
        for (id, section) in sections where !seen.contains(id) {
            section.removeFromSuperlayer()
            sections[id] = nil
        }
        if !wanted.isEmpty { film.want(wanted.sorted { $0.distance < $1.distance }.map(\.time), span: Double(tile) / scale) }
    }

    private func layoutZooms() {
        let spans = model.edits.zoomSpans
        var seen: Set<UUID> = []
        for (zoom, start, end) in spans {
            let shift = trimShift.map { shift in start >= model.edits.starts[shift.index] ? shift.seconds : min(0, shift.seconds) } ?? 0
            let frame = CGRect(x: x(start + shift) + 1, y: Self.zoomLane.minY, width: max(4, CGFloat((end - start) * scale) - 2), height: Self.zoomLane.height)
            guard frame.maxX >= visible.minX - 50, frame.minX <= visible.maxX + 50 else { continue }
            seen.insert(zoom.id)
            let item = zooms[zoom.id] ?? {
                let new = ZoomLayer()
                layer?.addSublayer(new)
                zooms[zoom.id] = new
                return new
            }()
            item.frame = frame
            item.style(isSelected: model.selection == .zoom(zoom.id), level: zoom.scale, backing: backing)
        }
        for (id, item) in zooms where !seen.contains(id) {
            item.removeFromSuperlayer()
            zooms[id] = nil
        }
    }

    private var backing: CGFloat { window?.backingScaleFactor ?? 2 }

    private func drawStrips() {
        // Drawn wider than visible, so most scrolling needs no new drawing.
        let isDark = effectiveAppearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua, full = 0...max(1, bounds.width)
        func needs(_ key: StripKey?, _ next: StripKey) -> Bool {
            guard var key else { return true }
            let covers = key.range.lowerBound <= max(0, visible.minX) && key.range.upperBound >= min(bounds.width, visible.maxX)
            key.range = next.range
            return !covers || key != next
        }
        let range = (visible.minX - 400).clamped(to: full)...(visible.maxX + 400).clamped(to: full)
        guard range.upperBound > range.lowerBound else { return }
        var key = StripKey(range: range, scale: scale, edits: nil, shift: 0, hasWave: false, isDark: isDark, contrast: DS.highContrast, backing: backing)
        key.shift = model.duration
        if needs(rulerKey, key) {
            rulerKey = key
            ruler.frame = CGRect(x: range.lowerBound, y: 0, width: range.upperBound - range.lowerBound, height: Self.rulerHeight)
            ruler.contents = LayerPicture.make(ruler.frame.size, backing) { drawRuler(range) }
        }
        var edits = model.edits
        edits.zooms = []
        edits.crop = nil
        key.edits = edits
        key.shift = trimShift?.seconds ?? 0
        key.hasWave = model.waveform != nil
        if case .section(let id) = model.selection { key.selected = id }
        if needs(waveKey, key) {
            waveKey = key
            wave.frame = CGRect(x: range.lowerBound, y: Self.track.minY + Filmstrip.height, width: range.upperBound - range.lowerBound, height: Self.waveHeight)
            wave.contents = model.waveform == nil ? nil : LayerPicture.make(wave.frame.size, backing) { drawWave(range) }
        }
    }

    private static let steps = [0.1, 0.5, 1, 2, 5, 10, 15, 30, 60, 120, 300, 600, 1800, 3600]

    private func drawRuler(_ range: ClosedRange<CGFloat>) {
        let step = Self.steps.first { $0 * scale >= 62 } ?? 3600, minor = step / (step == 0.1 ? 2 : 5)
        let attributes: [NSAttributedString.Key: Any] = [.font: NSFont.monospacedDigitSystemFont(ofSize: 10, weight: .regular), .foregroundColor: NSColor.secondaryLabelColor]
        var index = max(0, Int((output(range.lowerBound) / minor).rounded(.down)) - 8)
        while true {
            let time = Double(index) * minor, place = x(time) - range.lowerBound
            guard time <= model.duration + 1e-6, place < range.upperBound - range.lowerBound + 60 else { break }
            let isMajor = index % (step == 0.1 ? 2 : 5) == 0
            NSColor.labelColor.withAlphaComponent(isMajor ? 0.35 : 0.16).setFill()
            NSRect(x: place, y: Self.rulerHeight - (isMajor ? 8 : 4), width: 1, height: isMajor ? 8 : 4).fill()
            if isMajor {
                let label = Self.label(time, step: step) as NSString
                // The last one would run out of the picture.
                if x(time) + 4 + label.size(withAttributes: attributes).width <= bounds.width { label.draw(at: CGPoint(x: place + 4, y: 3), withAttributes: attributes) }
            }
            index += 1
        }
    }

    static func label(_ time: Double, step: Double) -> String { step < 1 ? TimeText.precise(time, digits: 1) : CardView.time(time.rounded()) }

    private func drawWave(_ range: ClosedRange<CGFloat>) {
        guard let wave = model.waveform else { return }
        let edits = model.edits, starts = edits.starts, middle = Self.waveHeight / 2
        for (index, segment) in edits.segments.enumerated() {
            let frame = sectionFrame(index, starts), left = max(frame.minX, range.lowerBound), right = min(frame.maxX, range.upperBound)
            guard right > left else { continue }
            let isSelected = model.selection == .section(segment.id)
            (segment.gain == 0 ? NSColor.tertiaryLabelColor : isSelected ? DS.Palette.accent : NSColor.secondaryLabelColor).withAlphaComponent(segment.gain == 0 ? 0.35 : 0.8).setFill()
            // Bars sit on a fixed grid, so they do not shimmer while scrolling.
            var bar = (left / 3).rounded(.up) * 3
            while bar + 2 <= right {
                let start = segment.sourceStart + Double(bar - frame.minX) / scale * segment.speed, end = start + 3 / scale * segment.speed
                let loudness = min(1, Double(wave.peak(from: start, to: end)) * (segment.gain == 0 ? 1 : segment.gain))
                let height = max(1.5, CGFloat(pow(loudness, 0.6)) * (Self.waveHeight - 6))
                NSBezierPath(roundedRect: NSRect(x: bar - range.lowerBound, y: middle - height / 2, width: 2, height: height), xRadius: 1, yRadius: 1).fill()
                bar += 3
            }
        }
    }

    private func placePlayhead(follow: Bool) {
        let place = x(model.time)
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        head.backgroundColor = DS.Palette.accent.cgColor
        grip.fillColor = DS.Palette.accent.cgColor
        head.frame = CGRect(x: place - 0.75, y: 14, width: 1.5, height: Self.track.maxY - 10)
        grip.position = CGPoint(x: place, y: 9)
        if let snapped {
            guides.backgroundColor = NSColor.systemYellow.cgColor
            guides.frame = CGRect(x: x(snapped) - 0.5, y: Self.rulerHeight, width: 1, height: Self.track.maxY - Self.rulerHeight + 4)
        }
        CATransaction.commit()
        guard follow, drag == nil, let clip = enclosingScrollView?.contentView, bounds.width > clip.bounds.width else { return }
        // Turns the page when the playhead leaves the view.
        if place > clip.bounds.maxX - 12 || place < clip.bounds.minX {
            clip.setBoundsOrigin(CGPoint(x: (place - 60).clamped(to: 0...(bounds.width - clip.bounds.width)), y: 0))
            enclosingScrollView?.reflectScrolledClipView(clip)
        }
    }

    // MARK: Hit testing

    private func selectedFirst<T>(_ items: [T], _ selection: (T) -> VideoEditorModel.Selection) -> [T] {
        items.filter { selection($0) == model.selection } + items.filter { selection($0) != model.selection }
    }

    func hit(_ point: CGPoint) -> Hit {
        let edits = model.edits, starts = edits.starts
        if point.y < Self.zoomLane.minY - 2 { return .ruler }
        if point.y <= Self.zoomLane.maxY + 2 {
            // The selected zoom wins where two touch.
            for (zoom, start, end) in selectedFirst(edits.zoomSpans, { .zoom($0.zoom.id) }) {
                let left = x(start), right = x(end), edge = min(8, (right - left) / 4)
                guard point.x >= left - 3, point.x <= right + 3 else { continue }
                if point.x <= left + edge { return .zoomStart(zoom.id) }
                if point.x >= right - edge { return .zoomEnd(zoom.id) }
                return .zoom(zoom.id)
            }
            return point.x >= Self.pad && point.x <= x(edits.duration) ? .zoomLane : .empty
        }
        guard point.y >= Self.track.minY, point.y <= Self.track.maxY else { return .empty }
        let order = selectedFirst(Array(edits.segments.indices)) { .section(edits.segments[$0].id) }
        for index in order {
            let frame = sectionFrame(index, starts), id = edits.segments[index].id, edge = min(8, frame.width / 4)
            guard point.x >= frame.minX - 4, point.x <= frame.maxX + 4 else { continue }
            if point.x <= frame.minX + edge { return .sectionStart(id) }
            if point.x >= frame.maxX - edge { return .sectionEnd(id) }
            return .section(id)
        }
        return .empty
    }

    // MARK: Pointer

    private func snap(_ time: Double, to targets: [Double], _ flags: NSEvent.ModifierFlags) -> Double {
        guard !flags.contains(.command) else {
            snapped = nil
            return time
        }
        let result = TimeSnap.snap(time, to: targets, within: 7 / scale)
        if result.target != snapped, result.target != nil { NSHapticFeedbackManager.defaultPerformer.perform(.alignment, performanceTime: .now) }
        snapped = result.target
        return result.time
    }

    override func mouseDown(with event: NSEvent) {
        window?.makeFirstResponder(self)
        press(at: convert(event.locationInWindow, from: nil), flags: event.modifierFlags, clicks: event.clickCount)
    }
    override func mouseDragged(with event: NSEvent) {
        autoscroll(with: event)
        move(to: convert(event.locationInWindow, from: nil), flags: event.modifierFlags)
    }
    override func mouseUp(with event: NSEvent) { release() }

    func press(at point: CGPoint, flags: NSEvent.ModifierFlags = [], clicks: Int = 1) {
        guard model.cropping == nil else { return }
        let edits = model.edits
        func section(_ id: UUID) -> (EditSegment, Int)? { edits.segments.firstIndex { $0.id == id }.map { (edits.segments[$0], $0) } }
        switch hit(point) {
        case .ruler, .empty, .section, .zoomLane:
            if case .section(let id) = hit(point) { model.selection = .section(id) } else { model.selection = nil }
            model.pause()
            drag = .scrub
            model.seek(to: output(point.x), exact: true)
            if case .zoomLane = hit(point), clicks == 2 {
                drag = nil
                model.addZoom()
            }
        case .sectionStart(let id):
            guard let (segment, index) = section(id) else { return }
            model.selection = .section(id)
            frozenScale = scale
            trimShift = (index, 0)
            drag = .trimStart(segment, x: point.x, output: edits.starts[index])
            model.beginTrim()
        case .sectionEnd(let id):
            guard let (segment, index) = section(id) else { return }
            model.selection = .section(id)
            frozenScale = scale
            drag = .trimEnd(segment, x: point.x, output: edits.starts[index] + segment.outputDuration)
            model.beginTrim()
        case .zoom(let id):
            guard let span = edits.zoomSpans.first(where: { $0.zoom.id == id }) else { return }
            model.selection = .zoom(id)
            model.pause()
            drag = .zoomMove(id, grab: output(point.x) - span.start, length: span.end - span.start, moved: false)
            model.beginGesture()
        case .zoomStart(let id), .zoomEnd(let id):
            model.selection = .zoom(id)
            model.pause()
            if case .zoomStart = hit(point) { drag = .zoomStart(id) } else { drag = .zoomEnd(id) }
            model.beginGesture()
        }
    }

    func move(to point: CGPoint, flags: NSEvent.ModifierFlags = []) {
        guard let drag else { return }
        let time = output(point.x), edits = model.edits
        /// Edges of other zooms and sections, and the playhead.
        func targets(besides id: UUID?) -> [Double] { model.cuts + [model.time] + edits.zoomSpans.filter { $0.zoom.id != id }.flatMap { [$0.start, $0.end] } }
        switch drag {
        case .scrub: model.seek(to: snap(time, to: model.cuts + edits.zoomSpans.flatMap { [$0.start, $0.end] }, flags), exact: false)
        case .trimStart(let old, let from, let start):
            let edge = snap(start + Double(point.x - from) / scale, to: [model.time], flags)
            // Set before the change, because the change draws the timeline.
            trimShift?.seconds = 0
            var next = edits
            next.trim(old.id, start: old.sourceStart + (edge - start) * old.speed, sourceDuration: model.source.duration)
            if let new = next.segments.first(where: { $0.id == old.id }) { trimShift?.seconds = old.outputDuration - new.outputDuration }
            model.trim(old.id, start: old.sourceStart + (edge - start) * old.speed)
        case .trimEnd(let old, let from, let end):
            let edge = snap(end + Double(point.x - from) / scale, to: [model.time], flags)
            model.trim(old.id, end: old.sourceEnd + (edge - end) * old.speed)
        case .zoomMove(let id, let grab, let length, let moved):
            // A click that wobbles is not a move.
            if !moved, abs(time - grab - (edits.zoomSpans.first { $0.zoom.id == id }?.start ?? 0)) * scale < 3 { return }
            self.drag = .zoomMove(id, grab: grab, length: length, moved: true)
            let points = targets(besides: id), start = time - grab, first = TimeSnap.snap(start, to: points, within: 7 / scale), last = TimeSnap.snap(start + length, to: points, within: 7 / scale)
            var wanted = start
            if flags.contains(.command) || (first.target == nil && last.target == nil) { snapped = nil } else if first.target != nil {
                wanted = first.time
                snapped = first.target
            } else {
                wanted = last.time - length
                snapped = last.target
            }
            model.editTimes { $0.moveZoom(id, to: wanted) }
        case .zoomStart(let id):
            let wanted = snap(time, to: targets(besides: id), flags)
            model.editTimes { $0.resizeZoom(id, start: wanted) }
        case .zoomEnd(let id):
            let wanted = snap(time, to: targets(besides: id), flags)
            model.editTimes { $0.resizeZoom(id, end: wanted) }
        }
        placePlayhead(follow: false)
    }

    func release() {
        let ended = drag
        drag = nil
        snapped = nil
        frozenScale = nil
        trimShift = nil
        switch ended {
        case .scrub: model.seek(to: model.time, exact: true)
        case .trimStart(let old, _, _): model.endTrim(old.id, atStart: true)
        case .trimEnd(let old, _, _): model.endTrim(old.id, atStart: false)
        case .zoomMove, .zoomStart, .zoomEnd:
            model.endGesture()
            refresh()
        case nil: break
        }
    }

    override func mouseMoved(with event: NSEvent) { updateCursor(convert(event.locationInWindow, from: nil)) }
    override func cursorUpdate(with event: NSEvent) { updateCursor(convert(event.locationInWindow, from: nil)) }

    private func updateCursor(_ point: CGPoint) {
        guard drag == nil else { return }
        switch hit(point) {
        case .sectionStart, .sectionEnd, .zoomStart, .zoomEnd: NSCursor.resizeLeftRight.set()
        case .zoom: NSCursor.openHand.set()
        default: NSCursor.arrow.set()
        }
    }

    override func menu(for event: NSEvent) -> NSMenu? {
        let point = convert(event.locationInWindow, from: nil)
        press(at: point, flags: event.modifierFlags)
        release()
        let menu = NSMenu()
        func add(_ title: String, _ action: Selector, enabled: Bool = true) {
            let item = menu.addItem(withTitle: title, action: enabled ? action : nil, keyEquivalent: "")
            item.target = self
        }
        add(String(localized: "Split at Playhead"), #selector(splitHere))
        add(String(localized: "Add Zoom"), #selector(zoomHere))
        menu.addItem(.separator())
        add(String(localized: "Delete"), #selector(deleteHere), enabled: model.canDelete)
        return menu
    }

    @objc private func splitHere() { model.split() }
    @objc private func zoomHere() { model.addZoom() }
    @objc private func deleteHere() { model.deleteSelection() }

    // MARK: Accessibility

    override func accessibilityChildren() -> [Any]? {
        let edits = model.edits, starts = edits.starts
        func screen(_ rect: CGRect) -> CGRect { window?.convertToScreen(convert(rect, to: nil)) ?? .zero }
        let playhead = TimelineElement(onStep: { [weak self] step in self?.model.skip(Double(step)) })
        playhead.setAccessibilityRole(.slider)
        playhead.setAccessibilityLabel(String(localized: "Playhead"))
        playhead.setAccessibilityValue(TimeText.precise(model.time))
        playhead.setAccessibilityFrame(screen(CGRect(x: x(model.time) - 6, y: 0, width: 12, height: Self.height)))
        playhead.setAccessibilityParent(self)
        let sections = edits.segments.indices.map { index in
            let segment = edits.segments[index], element = TimelineElement(onPress: { [weak self] in
                self?.model.selection = .section(segment.id)
                self?.model.seek(to: starts[index], exact: true)
            })
            element.setAccessibilityRole(.button)
            element.setAccessibilityLabel(String(localized: "Section \(index + 1) of \(edits.segments.count)"))
            element.setAccessibilityValue(TimeText.precise(segment.outputDuration))
            element.setAccessibilitySelected(model.selection == .section(segment.id))
            element.setAccessibilityFrame(screen(sectionFrame(index, starts)))
            element.setAccessibilityParent(self)
            return element
        }
        let zooms = edits.zoomSpans.map { span in
            let element = TimelineElement(onPress: { [weak self] in self?.model.selection = .zoom(span.zoom.id); self?.model.showZoomPeak() })
            element.setAccessibilityRole(.button)
            element.setAccessibilityLabel(String(localized: "Zoom at \(TimeText.precise(span.start))"))
            element.setAccessibilitySelected(model.selection == .zoom(span.zoom.id))
            element.setAccessibilityFrame(screen(CGRect(x: x(span.start), y: Self.zoomLane.minY, width: (span.end - span.start) * scale, height: Self.zoomLane.height)))
            element.setAccessibilityParent(self)
            return element
        }
        return [playhead] + zooms + sections
    }
}

/// One thing on the timeline for VoiceOver, which only ever calls on the main thread.
nonisolated final class TimelineElement: NSAccessibilityElement, @unchecked Sendable {
    private let onPress: (@MainActor () -> Void)?
    private let onStep: (@MainActor (Int) -> Void)?

    init(onPress: (@MainActor () -> Void)? = nil, onStep: (@MainActor (Int) -> Void)? = nil) {
        self.onPress = onPress
        self.onStep = onStep
        super.init()
    }

    private func step(_ direction: Int) -> Bool {
        guard let onStep else { return false }
        MainActor.assumeIsolated { onStep(direction) }
        return true
    }

    override func accessibilityPerformPress() -> Bool {
        guard let onPress else { return false }
        MainActor.assumeIsolated { onPress() }
        return true
    }
    override func accessibilityPerformIncrement() -> Bool { step(1) }
    override func accessibilityPerformDecrement() -> Bool { step(-1) }
}

nonisolated enum TimeText {
    /// "1:05.30". Always the same number of digits after the point, so it does not jump around.
    static func precise(_ seconds: Double, digits: Int = 2) -> String {
        let unit = pow(10, Double(digits)), total = Int((max(0, seconds) * unit).rounded()), whole = total / Int(unit)
        let fraction = String(format: "%0\(digits)d", total % Int(unit)), point = Locale.current.decimalSeparator ?? "."
        return (whole >= 3600 ? String(format: "%d:%02d:%02d", whole / 3600, whole / 60 % 60, whole % 60) : String(format: "%d:%02d", whole / 60, whole % 60)) + point + fraction
    }
}
