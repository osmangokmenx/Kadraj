import AppKit

/// Draws documents. The canvas uses `draw(_:in:)` per item; exports use `render`.
public struct DocumentRenderer: Sendable {
    public let images: ImageStore
    public init(images: ImageStore) { self.images = images }

    // MARK: Full render

    /// Flattens the document at full resolution.
    public func render(_ document: AnnotationDocument) throws -> CGImage {
        let state = Signposts.editor.beginInterval("render")
        defer { Signposts.editor.endInterval("render", state) }
        let content = try renderContent(document)
        guard let background = document.background else { return content }
        return try compose(content, background: background, scale: document.scale)
    }

    /// The cropped canvas with annotations, without the background.
    public func renderContent(_ document: AnnotationDocument, region: CGRect? = nil, itemsBelow limit: Int? = nil) throws -> CGImage {
        let rect = (region ?? document.canvas).integral
        guard let base = images[document.baseImage] else { throw KadrajError.imageCreationFailed }
        let bitmap = try Bitmap(width: Int(rect.width), height: Int(rect.height), colorSpace: base.colorSpace)
        let context = bitmap.context
        context.translateBy(x: 0, y: rect.height)
        context.scaleBy(x: 1, y: -1)
        context.translateBy(x: -rect.minX, y: -rect.minY)
        if let fill = document.canvasColor {
            context.setFillColor(fill.cgColor)
            context.fill(rect)
        }
        draw(base, in: document.baseRect, context: context, interpolation: .none)
        let items = limit.map { Array(document.items.prefix($0)) } ?? document.items
        for item in items where item.drawingBounds.intersects(rect) && !isSpotlight(item) {
            if item.isEffect {
                try drawEffect(item, document: document, context: context, source: { area in
                    // Read back what is already drawn; it is exactly the content below this item.
                    guard let snapshot = context.makeImage() else { return nil }
                    return snapshot.croppedClamped(to: area.offsetBy(dx: -rect.minX, dy: -rect.minY))
                }, limit: rect)
            } else {
                draw(item, in: context, document: document)
            }
        }
        drawSpotlights(items, document: document, region: rect, in: context)
        return try bitmap.makeImage()
    }

    private func isSpotlight(_ item: Annotation) -> Bool { if case .spotlight = item.shape { true } else { false } }

    // MARK: Background

    public func balancedContent(_ content: CGImage, background: BackgroundStyle) -> CGImage {
        guard background.autoBalance, let rect = ContentBalance.balancedRect(content) else { return content }
        return content.croppedClamped(to: rect) ?? content
    }

    public func compose(_ original: CGImage, background: BackgroundStyle, scale: CGFloat) throws -> CGImage {
        let content = balancedContent(original, background: background)
        let size = CGSize(width: content.width, height: content.height)
        let layout = background.layout(content: size, scale: scale)
        let bitmap = try Bitmap(width: Int(layout.size.width), height: Int(layout.size.height), colorSpace: content.colorSpace)
        let context = bitmap.context
        if let backdrop = try BackgroundRenderer.image(background.fill, size: layout.size, images: { images[$0] }, colorSpace: Bitmap.usable(content.colorSpace)) {
            context.draw(backdrop, in: CGRect(origin: .zero, size: layout.size))
        }
        let rect = CGRect(x: layout.content.minX, y: layout.size.height - layout.content.maxY, width: size.width, height: size.height)
        let radius = min(background.cornerRadius * scale, min(size.width, size.height) / 2)
        let path = CGPath(roundedRect: rect, cornerWidth: radius, cornerHeight: radius, transform: nil)
        let shadow = BackgroundRenderer.shadow(strength: background.shadow, scale: scale)
        if shadow.opacity > 0 {
            context.saveGState()
            // Shadow of the shape only, so transparent pictures do not show a dark plate through them.
            context.addRect(CGRect(origin: .zero, size: layout.size))
            context.addPath(path)
            context.clip(using: .evenOdd)
            context.setShadow(offset: CGSize(width: 0, height: -shadow.offset), blur: shadow.blur, color: CGColor(gray: 0, alpha: shadow.opacity))
            context.addPath(path)
            context.setFillColor(CGColor(gray: 0, alpha: 1))
            context.fillPath()
            context.restoreGState()
        }
        context.addPath(path)
        context.clip()
        context.interpolationQuality = .none
        context.draw(content, in: rect)
        return try bitmap.makeImage()
    }

    // MARK: Items

    private func draw(_ image: CGImage, in rect: CGRect, context: CGContext, interpolation: CGInterpolationQuality) {
        context.saveGState()
        context.interpolationQuality = interpolation
        context.translateBy(x: rect.minX, y: rect.maxY)
        context.scaleBy(x: 1, y: -1)
        context.draw(image, in: CGRect(origin: .zero, size: rect.size))
        context.restoreGState()
    }

    /// Draws one item in document coordinates into a top-left-origin context.
    public func draw(_ item: Annotation, in context: CGContext, document: AnnotationDocument) {
        context.saveGState()
        defer { context.restoreGState() }
        // Keeps the transparency layer below as small as the item instead of the whole canvas.
        context.clip(to: item.drawingBounds)
        if item.rotation != 0 {
            let c = item.frame.center
            context.translateBy(x: c.x, y: c.y)
            context.rotate(by: item.rotation)
            context.translateBy(x: -c.x, y: -c.y)
        }
        var style = item.style
        // A see-through redaction would defeat its purpose.
        if case .redaction = item.shape { style.opacity = 1 }
        context.setAlpha(style.opacity)
        if item.castsShadow {
            // Shadow offsets ignore the current transform, so scale them by hand; negative y is down on screen.
            let unit = abs(context.ctm.a) + abs(context.ctm.b)
            context.setShadow(offset: CGSize(width: 0, height: -item.shadowBlur * 0.35 * unit), blur: item.shadowBlur * unit, color: CGColor(gray: 0, alpha: 0.35))
        }
        // Highlighters must blend with the picture directly, so they never go through a layer.
        let isHighlight = switch item.shape {
        case .highlightStroke, .highlightText: true
        default: false
        }
        let layered = !isHighlight && (item.castsShadow || style.opacity < 1)
        if layered { context.beginTransparencyLayer(auxiliaryInfo: nil) }
        let color = style.color.cgColor
        context.setStrokeColor(color)
        context.setFillColor(color)
        context.setLineWidth(style.lineWidth)
        context.setLineCap(.round)
        context.setLineJoin(.round)
        if style.dashed { context.setLineDash(phase: 0, lengths: [style.lineWidth * 2.2, style.lineWidth * 2]) }

        switch item.shape {
        case .arrow(let segment): drawArrow(segment, style: style, in: context)
        case .line(let segment):
            context.addPath(path(segment))
            context.strokePath()
        case .rectangle(let rect, let filled):
            let radius = min(style.cornerRadius, min(rect.width, rect.height) / 2)
            context.addPath(CGPath(roundedRect: rect, cornerWidth: radius, cornerHeight: radius, transform: nil))
            if filled { context.fillPath() } else { context.strokePath() }
        case .ellipse(let rect): context.strokeEllipse(in: rect)
        case .pencil(let points):
            context.addPath(StrokeSmoothing.path(points))
            context.strokePath()
        case .highlightStroke(let points):
            context.setBlendMode(.multiply)
            context.setLineWidth(item.highlighterWidth)
            context.setStrokeColor(style.color.withAlpha(0.5).cgColor)
            context.addPath(StrokeSmoothing.path(points))
            context.strokePath()
        case .highlightText(let rects):
            context.setBlendMode(.multiply)
            context.setFillColor(style.color.withAlpha(0.5).cgColor)
            for rect in rects {
                let radius = min(rect.height * 0.18, rect.width / 2)
                context.addPath(CGPath(roundedRect: rect, cornerWidth: radius, cornerHeight: radius, transform: nil))
            }
            context.fillPath()
        case .text(let content): drawText(content, style: style, in: context)
        case .counter(let center, let radius, let order):
            drawCounter(document.counterLabel(order: order, format: style.counterFormat), center: center, radius: radius, style: style, in: context)
        case .redaction(let rect, let method):
            // Solid redactions are always opaque. Effects draw through `drawEffect`.
            if method == .solid {
                context.setFillColor(style.color.withAlpha(1).cgColor)
                context.setShouldAntialias(false)
                context.fill(rect.integral)
            }
        case .spotlight: break
        case .image(let rect, let id):
            if let image = images[id] { draw(image, in: rect, context: context, interpolation: .high) }
        }
        if layered { context.endTransparencyLayer() }
    }

    private func path(_ segment: Segment) -> CGPath {
        let path = CGMutablePath()
        path.move(to: segment.start)
        if segment.bend == nil { path.addLine(to: segment.end) } else { path.addQuadCurve(to: segment.end, control: segment.control) }
        return path
    }

    private func drawArrow(_ segment: Segment, style: AnnotationStyle, in context: CGContext) {
        let length = segment.length
        guard length > 1 else { return }
        let width = style.lineWidth
        let head = min(ArrowGeometry.headLength(width), length * 0.6)
        let half = ArrowGeometry.headHalfWidth(width) * head / ArrowGeometry.headLength(width)

        func headPath(at t: CGFloat, reversed: Bool, notch: CGFloat) -> CGPath {
            let tip = segment.point(at: t)
            let neck = segment.point(at: reversed ? min(1, head / length) : max(0, 1 - head / length))
            let distance = max(0.001, tip.distance(to: neck))
            let d = CGVector(dx: (tip.x - neck.x) / distance, dy: (tip.y - neck.y) / distance)
            let base = CGPoint(x: tip.x - d.dx * head, y: tip.y - d.dy * head)
            let path = CGMutablePath()
            path.move(to: tip)
            path.addLine(to: CGPoint(x: base.x - d.dy * half, y: base.y + d.dx * half))
            path.addLine(to: CGPoint(x: base.x + d.dx * head * notch, y: base.y + d.dy * head * notch))
            path.addLine(to: CGPoint(x: base.x + d.dy * half, y: base.y - d.dx * half))
            path.closeSubpath()
            return path
        }

        /// Part of the curve between two parameters, as a polyline.
        func body(from: CGFloat, to: CGFloat) -> [CGPoint] {
            let count = segment.bend == nil ? 1 : 40
            return (0...count).map { segment.point(at: from + (to - from) * CGFloat($0) / CGFloat(count)) }
        }

        // The shaft ends inside the head so no seam shows between them.
        let tuck: CGFloat = style.arrow == .double ? 0.55 : 0.8
        let neckT = max(0, 1 - head * tuck / length)
        switch style.arrow {
        case .tapered:
            let count = segment.bend == nil ? 1 : 40
            var left: [CGPoint] = [], right: [CGPoint] = []
            for i in 0...count {
                let u = CGFloat(i) / CGFloat(count), t = u * neckT
                let p = segment.point(at: t), d = segment.tangent(at: t)
                let w = width * (0.14 + 0.5 * u)
                left.append(CGPoint(x: p.x - d.dy * w, y: p.y + d.dx * w))
                right.append(CGPoint(x: p.x + d.dy * w, y: p.y - d.dx * w))
            }
            context.setLineDash(phase: 0, lengths: [])
            context.addLines(between: left + right.reversed())
            context.closePath()
            context.fillPath()
            context.addPath(headPath(at: 1, reversed: false, notch: 0.16))
            context.fillPath()
        case .solid, .double:
            let startT = style.arrow == .double ? min(1, head * tuck / length) : 0
            context.addLines(between: body(from: min(startT, neckT), to: neckT))
            if style.arrow == .double { context.setLineCap(.butt) }
            context.strokePath()
            context.addPath(headPath(at: 1, reversed: false, notch: 0))
            context.fillPath()
            if style.arrow == .double {
                context.addPath(headPath(at: 0, reversed: true, notch: 0))
                context.fillPath()
            }
        case .open:
            context.addLines(between: body(from: 0, to: 1))
            context.strokePath()
            context.setLineDash(phase: 0, lengths: [])
            let tip = segment.end, neck = segment.point(at: max(0, 1 - head / length))
            let angle = atan2(neck.y - tip.y, neck.x - tip.x)
            context.move(to: CGPoint(x: tip.x + cos(angle - 0.55) * head, y: tip.y + sin(angle - 0.55) * head))
            context.addLine(to: tip)
            context.addLine(to: CGPoint(x: tip.x + cos(angle + 0.55) * head, y: tip.y + sin(angle + 0.55) * head))
            context.strokePath()
        }
    }

    private func drawText(_ content: TextContent, style: AnnotationStyle, in context: CGContext) {
        let pad = TextLayout.padding(style)
        if style.text == .label || style.text == .mono {
            let radius = style.text == .label ? style.fontSize * 0.28 : style.fontSize * 0.1
            let fit = min(radius, min(content.rect.width, content.rect.height) / 2)
            context.addPath(CGPath(roundedRect: content.rect, cornerWidth: fit, cornerHeight: fit, transform: nil))
            context.fillPath()
        }
        var attributes = TextLayout.attributes(style)
        let frame = content.rect.insetBy(dx: pad.width, dy: pad.height)
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(cgContext: context, flipped: true)
        let options: NSString.DrawingOptions = [.usesLineFragmentOrigin, .usesFontLeading]
        if style.text == .outlined {
            // Halo first, then the fill, so the outline never eats into the letters.
            var halo = attributes
            halo[.strokeWidth] = 22
            halo[.strokeColor] = NSColor(cgColor: style.color.contrasting.cgColor) ?? .white
            context.setLineJoin(.round)
            NSAttributedString(string: content.string, attributes: halo).draw(with: frame, options: options, context: nil)
        }
        attributes[.foregroundColor] = NSColor(cgColor: TextLayout.textColor(style).cgColor) ?? .black
        NSAttributedString(string: content.string, attributes: attributes).draw(with: frame, options: options, context: nil)
        NSGraphicsContext.restoreGraphicsState()
    }

    private func drawCounter(_ label: String, center: CGPoint, radius: CGFloat, style: AnnotationStyle, in context: CGContext) {
        let rect = CGRect(center: center, size: CGSize(width: radius * 2, height: radius * 2))
        context.setLineDash(phase: 0, lengths: [])
        context.fillEllipse(in: rect)
        context.setStrokeColor(style.color.contrasting.withAlpha(0.9).cgColor)
        context.setLineWidth(max(1, radius * 0.09))
        context.strokeEllipse(in: rect.insetBy(dx: radius * 0.12, dy: radius * 0.12))
        let size = radius * (label.count > 2 ? 0.72 : label.count == 2 ? 0.9 : 1.08)
        let base = NSFont.systemFont(ofSize: size, weight: .bold)
        let font = base.fontDescriptor.withDesign(.rounded).flatMap { NSFont(descriptor: $0, size: size) } ?? base
        let text = NSAttributedString(string: label, attributes: [.font: font, .foregroundColor: NSColor(cgColor: style.color.contrasting.cgColor) ?? .white])
        let bounds = text.size()
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(cgContext: context, flipped: true)
        // Centre on the cap height: digits have no descender, so the line box alone looks too low.
        text.draw(at: CGPoint(x: center.x - bounds.width / 2, y: center.y - font.ascender + font.capHeight / 2))
        NSGraphicsContext.restoreGraphicsState()
    }

    // MARK: Effects

    /// Replaces the pixels under a pixelate or blur item. `source` returns the content below it for a document-space area.
    private func drawEffect(
        _ item: Annotation, document: AnnotationDocument, context: CGContext, source: (CGRect) -> CGImage?, limit: CGRect
    ) throws {
        guard case .redaction(let rect, let method) = item.shape else { return }
        let area = rect.integral.intersection(limit)
        guard !area.isNull, area.width >= 1, area.height >= 1, let below = source(area) else { return }
        let result = try effect(method, on: below, region: rect.size, style: item.style, scale: document.scale)
        context.saveGState()
        context.setBlendMode(.copy)
        draw(result, in: area, context: context, interpolation: .none)
        context.restoreGState()
    }

    private func effect(_ method: RedactionMethod, on image: CGImage, region: CGSize, style: AnnotationStyle, scale: CGFloat) throws -> CGImage {
        let cell = PixelEffects.cellSize(for: region, intensity: style.intensity, scale: scale)
        return method == .blur ? try PixelEffects.blur(image, cell: cell) : try PixelEffects.pixelate(image, cell: cell)
    }

    /// Finished pixels of an effect item for the editor canvas, with the document area they cover.
    public func effectImage(_ id: UUID, document: AnnotationDocument) throws -> (image: CGImage, area: CGRect)? {
        guard let index = document.index(of: id), case .redaction(let rect, let method) = document.items[index].shape, method != .solid else { return nil }
        let area = rect.integral.intersection(document.canvas)
        guard !area.isNull, area.width >= 1, area.height >= 1 else { return nil }
        let below = try renderContent(document, region: area, itemsBelow: index)
        return (try effect(method, on: below, region: rect.size, style: document.items[index].style, scale: document.scale), area)
    }

    // MARK: Spotlight

    /// All spotlights share one dimming layer with a hole for each of them.
    public func drawSpotlights(_ items: [Annotation], document: AnnotationDocument, region: CGRect, in context: CGContext) {
        let spots = items.compactMap { item -> (CGRect, Bool, AnnotationStyle)? in
            if case .spotlight(let rect, let ellipse) = item.shape { (rect, ellipse, item.style) } else { nil }
        }
        guard let strongest = spots.map(\.2.intensity).max() else { return }
        context.saveGState()
        context.beginTransparencyLayer(auxiliaryInfo: nil)
        context.setFillColor(CGColor(gray: 0, alpha: 0.35 + 0.5 * strongest))
        context.fill(region)
        context.setBlendMode(.clear)
        for (rect, ellipse, style) in spots {
            if ellipse {
                context.fillEllipse(in: rect)
            } else {
                let radius = min(max(style.cornerRadius, 6 * document.scale), min(rect.width, rect.height) / 2)
                context.addPath(CGPath(roundedRect: rect, cornerWidth: radius, cornerHeight: radius, transform: nil))
                context.fillPath()
            }
        }
        context.endTransparencyLayer()
        context.restoreGState()
    }
}
