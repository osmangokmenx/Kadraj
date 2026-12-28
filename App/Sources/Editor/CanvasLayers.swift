import AppKit
import KadrajCore

/// Bitmap of one annotation. Moving it only changes its position; it is drawn again when its look or size changes.
nonisolated final class ItemLayer: CALayer {
    private(set) var item: Annotation?
    private var label = ""
    private var resolution: CGFloat = 0

    override init() {
        super.init()
        anchorPoint = .zero
        contentsGravity = .resize
        actions = ["contents": NSNull(), "position": NSNull(), "bounds": NSNull(), "hidden": NSNull(), "zPosition": NSNull()]
    }

    override init(layer: Any) { super.init(layer: layer) }
    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("not used") }

    /// `resolution` is bitmap pixels per document pixel.
    func show(_ item: Annotation, document: AnnotationDocument, renderer: DocumentRenderer, resolution wanted: CGFloat, effectsChanged: Bool) {
        var text = ""
        if case .counter(_, _, let order) = item.shape { text = document.counterLabel(order: order, format: item.style.counterFormat) }
        if case .redaction(_, let method) = item.shape, method != .solid {
            guard effectsChanged || self.item != item else { return }
            self.item = item
            compositingFilter = nil
            guard let effect = try? renderer.effectImage(item.id, document: document) else {
                contents = nil
                return
            }
            contents = effect.image
            magnificationFilter = method == .pixelate ? .nearest : .linear
            frame = effect.area
            return
        }
        let area = item.drawingBounds
        guard area.width.isFinite, area.height.isFinite, area.width > 0, area.height > 0 else { return }
        let scale = min(wanted, 4096 / max(area.width, area.height))
        if let old = self.item, label == text, abs(resolution - scale) < 0.01 * scale, let delta = item.translation(from: old) {
            if delta != .zero { position = CGPoint(x: position.x + delta.dx, y: position.y + delta.dy) }
            self.item = item
            return
        }
        self.item = item
        label = text
        resolution = scale
        switch item.shape {
        case .highlightStroke, .highlightText: compositingFilter = "multiplyBlendMode"
        default: compositingFilter = nil
        }
        // Whole bitmap pixels, so the picture is not resampled.
        let origin = CGPoint(x: (area.minX * scale).rounded(.down) / scale, y: (area.minY * scale).rounded(.down) / scale)
        let width = Int(((area.maxX - origin.x) * scale).rounded(.up)), height = Int(((area.maxY - origin.y) * scale).rounded(.up))
        guard width > 0, height > 0, let bitmap = try? Bitmap(width: width, height: height, colorSpace: Bitmap.sRGB) else { return }
        let context = bitmap.context
        context.translateBy(x: 0, y: CGFloat(height))
        context.scaleBy(x: scale, y: -scale)
        context.translateBy(x: -origin.x, y: -origin.y)
        renderer.draw(item, in: context, document: document)
        contents = try? bitmap.makeImage()
        frame = CGRect(x: origin.x, y: origin.y, width: CGFloat(width) / scale, height: CGFloat(height) / scale)
    }
}

nonisolated extension Annotation {
    /// Offset between two states when nothing but the position differs.
    func translation(from old: Annotation) -> CGVector? {
        guard style == old.style, rotation == old.rotation else { return nil }
        let a = old.keyPoints, b = keyPoints
        guard a.kind == b.kind, a.points.count == b.points.count, let first = a.points.first, let moved = b.points.first else { return nil }
        let delta = moved - first
        for (p, q) in zip(a.points, b.points) where abs(q.x - p.x - delta.dx) > 0.01 || abs(q.y - p.y - delta.dy) > 0.01 { return nil }
        return delta
    }

    private var keyPoints: (kind: String, points: [CGPoint]) {
        func corners(_ r: CGRect) -> [CGPoint] { [r.origin, CGPoint(x: r.maxX, y: r.maxY)] }
        return switch shape {
        case .arrow(let s): ("arrow", [s.start, s.end, s.middle, s.bend == nil ? s.start : s.end])
        case .line(let s): ("line", [s.start, s.end, s.middle, s.bend == nil ? s.start : s.end])
        case .rectangle(let r, let filled): (filled ? "filled" : "rectangle", corners(r))
        case .ellipse(let r): ("ellipse", corners(r))
        case .pencil(let p): ("pencil", p)
        case .highlightStroke(let p): ("stroke", p)
        case .highlightText(let rects): ("textLines", rects.flatMap(corners))
        case .text(let t): ("text \(t.wraps) \(t.string)", corners(t.rect))
        case .counter(let c, let r, _): ("counter", [c, CGPoint(x: c.x + r, y: c.y)])
        case .redaction(let r, let m): ("redaction \(m)", corners(r))
        case .spotlight(let r, let e): ("spotlight \(e)", corners(r))
        case .image(let r, let id): ("image \(id)", corners(r))
        }
    }
}

/// Keeps the canvas centred while it is smaller than the window.
final class CenteringClipView: NSClipView {
    override func constrainBoundsRect(_ proposedBounds: NSRect) -> NSRect {
        var rect = super.constrainBoundsRect(proposedBounds)
        guard let frame = documentView?.frame else { return rect }
        if rect.width > frame.width { rect.origin.x = (frame.width - rect.width) / 2 }
        if rect.height > frame.height { rect.origin.y = (frame.height - rect.height) / 2 }
        return rect
    }
}
