import AppKit
import KadrajCore

/// The preview with the crop frame on top of it.
final class StageView: NSView {
    private let model: VideoEditorModel
    private let overlay = CALayer()
    private let shade = CAShapeLayer()
    private let frameLine = CAShapeLayer()
    private let thirds = CAShapeLayer()
    private let handles = CAShapeLayer()

    init(model: VideoEditorModel) {
        self.model = model
        super.init(frame: .zero)
        wantsLayer = true
        addSubview(model.player)
        for item in [shade, frameLine, thirds, handles] {
            item.actions = TimelineContent.still
            item.fillColor = nil
            overlay.addSublayer(item)
        }
        overlay.actions = TimelineContent.still
        overlay.isHidden = true
        overlay.zPosition = 5
        shade.fillRule = .evenOdd
        shade.fillColor = NSColor.black.withAlphaComponent(0.55).cgColor
        frameLine.strokeColor = DS.Palette.bright.cgColor
        frameLine.lineWidth = 1.5
        thirds.strokeColor = NSColor.white.withAlphaComponent(0.4).cgColor
        thirds.lineWidth = 0.75
        handles.fillColor = NSColor.white.cgColor
        handles.strokeColor = DS.Palette.bright.cgColor
        handles.lineWidth = 1.5
        layer?.addSublayer(overlay)
        model.onCrop = { [weak self] in self?.refreshCrop() }
        model.player.onLayout = { [weak self] in self?.refreshCrop() }
        addTrackingArea(NSTrackingArea(rect: .zero, options: [.activeInKeyWindow, .mouseMoved, .cursorUpdate, .inVisibleRect], owner: self))
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("not used") }

    override var isFlipped: Bool { true }
    override var acceptsFirstResponder: Bool { true }
    override func hitTest(_ point: NSPoint) -> NSView? { super.hitTest(point) == nil ? nil : self }

    override func layout() {
        super.layout()
        model.player.frame = bounds
        overlay.frame = bounds
        refreshCrop()
    }

    // MARK: Crop

    /// View points per source pixel, once the plain picture is on screen.
    private var place: (rect: CGRect, factor: CGFloat)? {
        guard model.cropping != nil, let shown = model.player.composition?.renderer.document, shown.edits.crop == nil, shown.style.framing == nil else { return nil }
        let rect = model.player.pictureRect
        return rect.width > 0 ? (rect, rect.width / model.source.pixelSize.width) : nil
    }

    private func refreshCrop() {
        guard let (picture, factor) = place, let crop = model.cropping?.rect else {
            overlay.isHidden = true
            return
        }
        overlay.isHidden = false
        let rect = CGRect(x: picture.minX + crop.minX * factor, y: picture.minY + crop.minY * factor, width: crop.width * factor, height: crop.height * factor)
        let cover = CGMutablePath()
        cover.addRect(picture.insetBy(dx: -1, dy: -1))
        cover.addRect(rect)
        shade.path = cover
        frameLine.path = CGPath(rect: rect, transform: nil)
        let lines = CGMutablePath()
        if model.cropping?.isInteracting == true {
            for part in [1.0 / 3, 2.0 / 3] {
                lines.addLines(between: [CGPoint(x: rect.minX + rect.width * part, y: rect.minY), CGPoint(x: rect.minX + rect.width * part, y: rect.maxY)])
                lines.addLines(between: [CGPoint(x: rect.minX, y: rect.minY + rect.height * part), CGPoint(x: rect.maxX, y: rect.minY + rect.height * part)])
            }
        }
        thirds.path = lines
        let knobs = CGMutablePath()
        for handle in ResizeHandle.allCases { knobs.addEllipse(in: CGRect(center: handle.position(in: rect), size: CGSize(width: 9, height: 9))) }
        handles.path = knobs
    }

    private func source(_ event: NSEvent) -> CGPoint? {
        guard let (picture, factor) = place else { return nil }
        let point = convert(event.locationInWindow, from: nil)
        return CGPoint(x: (point.x - picture.minX) / factor, y: (point.y - picture.minY) / factor)
    }

    override func mouseDown(with event: NSEvent) {
        window?.makeFirstResponder(self)
        guard model.cropping != nil else {
            // A click on empty space around or on the video clears the selection.
            if event.clickCount == 2 { model.togglePlay() } else { model.selection = nil }
            return
        }
        guard let point = source(event), let factor = place?.factor else { return }
        model.updateCrop { crop in
            // Handles keep their size on screen, whatever the size of the video.
            if let handle = crop.handle(at: point, tolerance: 9 / factor), let rect = crop.rect { crop.beginAdjusting(at: handle.position(in: rect)) } else { crop.beginAdjusting(at: point) }
        }
    }

    override func mouseDragged(with event: NSEvent) {
        guard let point = source(event) else { return }
        var modifiers: SelectionModifiers = []
        if event.modifierFlags.contains(.option) { modifiers.insert(.fromCenter) }
        if event.modifierFlags.contains(.shift) { modifiers.insert(.axisLock) }
        model.updateCrop { $0.drag(to: point, modifiers: modifiers) }
    }

    override func mouseUp(with event: NSEvent) {
        guard model.cropping != nil else { return }
        model.updateCrop { crop in
            crop.end()
            if crop.rect == nil { crop = SelectionModel(bounds: crop.bounds, scale: 1, rect: crop.bounds) }
        }
    }

    override func mouseMoved(with event: NSEvent) { cursorUpdate(with: event) }
    override func cursorUpdate(with event: NSEvent) {
        guard let point = source(event), let factor = place?.factor, let crop = model.cropping else {
            NSCursor.arrow.set()
            return
        }
        if let handle = crop.handle(at: point, tolerance: 9 / factor) { EditorCanvas.cursor(for: handle).set() } else { (crop.rect?.contains(point) == true ? NSCursor.openHand : .crosshair).set() }
    }
}
