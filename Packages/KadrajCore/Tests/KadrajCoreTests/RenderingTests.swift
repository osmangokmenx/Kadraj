import XCTest
@testable import KadrajCore

final class RenderingTests: TemporaryFolderTestCase {
    func make(_ image: CGImage, scale: CGFloat = 2) -> (AnnotationDocument, ImageStore) {
        let store = ImageStore(), id = store.add(image)
        return (AnnotationDocument(baseImage: id, baseSize: CGSize(width: image.width, height: image.height), scale: scale), store)
    }

    func testPlainRenderIsPixelExact() throws {
        let page = try Synthetic.page(width: 300, height: 200)
        let (document, store) = make(page)
        XCTAssertEqual(try difference(DocumentRenderer(images: store).render(document), page), 0)
    }

    func testWindowComposer() throws {
        let window = try Synthetic.solid(200, 120, RGBAColor(hex: 0x3366CC))
        let bare = try WindowComposer.compose(window, scale: 2, backdrop: .transparent, padding: 32, shadow: false)
        XCTAssertEqual(try difference(bare, window), 0, "without a shadow or backdrop nothing changes")
        let shadowed = try Bitmap(image: WindowComposer.compose(window, scale: 2, backdrop: .transparent, padding: 0, shadow: true))
        XCTAssertGreaterThan(shadowed.width, 200)
        XCTAssertLessThan(shadowed.color(x: 0, y: 0).alpha, 0.1, "the edge stays transparent")
        XCTAssertEqual(shadowed.color(x: shadowed.width / 2, y: shadowed.height / 2).hexString, "#3366CC")
        let framed = try Bitmap(image: WindowComposer.compose(window, scale: 2, backdrop: .color(RGBAColor(hex: 0xFFFFFF)), padding: 32, shadow: false))
        XCTAssertEqual(framed.width, 200 + 2 * 64)
        XCTAssertEqual(framed.color(x: 5, y: 5).hexString, "#FFFFFF")
    }

    func testCropAndExpansion() throws {
        let page = try Synthetic.page(width: 300, height: 200)
        var (document, store) = make(page)
        document.crop(to: CGRect(x: 50, y: 20, width: 100, height: 80))
        let cropped = try DocumentRenderer(images: store).render(document)
        XCTAssertEqual(try difference(cropped, XCTUnwrap(page.cropping(to: CGRect(x: 50, y: 20, width: 100, height: 80)))), 0)
        document.crop(to: CGRect(x: -20, y: -10, width: 340, height: 220))
        document.canvasColor = RGBAColor(hex: 0x00FF00)
        let grown = try Bitmap(image: DocumentRenderer(images: store).render(document))
        XCTAssertEqual(grown.color(x: 3, y: 3).hexString, "#00FF00")
        XCTAssertEqual(grown.width, 340)
    }

    /// Every tool at once, for the eye and to make sure each of them draws something.
    func testEveryToolDraws() throws {
        let base = try Synthetic.solid(1200, 800, RGBAColor(hex: 0xF4F5F7))
        let (empty, store) = make(base)
        let photo = store.add(try Synthetic.page(width: 200, height: 140))
        func style(_ hex: UInt32, _ change: (inout AnnotationStyle) -> Void = { _ in }) -> AnnotationStyle {
            var s = AnnotationStyle(color: RGBAColor(hex: hex))
            change(&s)
            return s
        }
        func rect(_ x: CGFloat, _ y: CGFloat, _ w: CGFloat, _ h: CGFloat) -> CGRect { CGRect(x: x, y: y, width: w, height: h) }
        func segment(_ x: CGFloat, _ y: CGFloat, bend: Bool = false) -> Segment {
            Segment(start: CGPoint(x: x, y: y + 60), end: CGPoint(x: x + 170, y: y), bend: bend ? CGPoint(x: x + 60, y: y - 20) : nil)
        }
        var items: [Annotation] = []
        for (i, arrow) in ArrowStyle.allCases.enumerated() {
            items.append(Annotation(shape: .arrow(segment(40 + CGFloat(i) * 220, 50, bend: i % 2 == 1)), style: style(0xF0482E) { $0.arrow = arrow }))
        }
        items.append(Annotation(shape: .line(segment(920, 50)), style: style(0x2B6CB0) { $0.dashed = true }))
        items.append(Annotation(shape: .rectangle(rect(40, 160, 170, 90), filled: false), style: style(0x1FA6A2) { $0.cornerRadius = 16 }))
        items.append(Annotation(shape: .rectangle(rect(250, 160, 170, 90), filled: true), style: style(0xFFC53D)))
        items.append(Annotation(shape: .ellipse(rect(460, 160, 170, 90)), style: style(0x6D5BD0)))
        items.append(Annotation(shape: .pencil((0...40).map { CGPoint(x: 670 + Double($0) * 4, y: 205 + sin(Double($0) / 4) * 35) }), style: style(0x16181D)))
        for (i, text) in TextStyle.allCases.enumerated() {
            var item = Annotation(shape: .text(TextContent(rect: rect(40 + CGFloat(i) * 230, 300, 0, 0), string: "Işık ğüşöç")), style: style(0xF0482E) { $0.text = text; $0.fontSize = 34 })
            TextLayout.fit(&item)
            items.append(item)
        }
        for i in 0..<3 {
            items.append(Annotation(shape: .counter(center: CGPoint(x: 70 + CGFloat(i) * 80, y: 440), radius: 28, order: 0), style: style([0xF0482E, 0x2B6CB0, 0xFFC53D][i])))
        }
        items.append(Annotation(shape: .image(rect(320, 390, 200, 140), id: photo)))
        items.append(Annotation(shape: .highlightText([rect(560, 400, 260, 34), rect(560, 440, 180, 34)]), style: style(0xFFE14D)))
        items.append(Annotation(shape: .redaction(rect(860, 390, 130, 60), .solid), style: style(0x16181D)))
        items.append(Annotation(shape: .redaction(rect(330, 400, 90, 60), .pixelate)))
        items.append(Annotation(shape: .redaction(rect(430, 400, 80, 60), .blur)))
        for item in items {
            var single = empty
            single.append(item)
            let result = try DocumentRenderer(images: store).render(single)
            if item.isEffect { continue }
            XCTAssertGreaterThan(try difference(result, base), 0.01, "\(item.shape)")
        }
        var all = empty
        items.forEach { all.append($0) }
        keepImage(try DocumentRenderer(images: store).render(all), as: "tools.png")
        all.append(Annotation(shape: .spotlight(rect(300, 370, 240, 180), ellipse: false)))
        all.background = BackgroundStyle(fill: .gradient("strait"), aspect: .wide16x9)
        keepImage(try DocumentRenderer(images: store).render(all), as: "tools-spotlight.png")
    }

    func testDrawingStaysInsideDrawingBounds() throws {
        let base = try Synthetic.solid(600, 400, .white)
        let (document, store) = make(base)
        let shapes: [Annotation.Shape] = [
            .arrow(Segment(start: CGPoint(x: 200, y: 200), end: CGPoint(x: 400, y: 150), bend: CGPoint(x: 280, y: 120))),
            .rectangle(CGRect(x: 200, y: 150, width: 150, height: 90), filled: false), .counter(center: CGPoint(x: 300, y: 200), radius: 30, order: 0),
            .highlightStroke([CGPoint(x: 200, y: 200), CGPoint(x: 350, y: 210)])
        ]
        for shape in shapes {
            var d = document
            d.append(Annotation(shape: shape))
            let bounds = d.items[0].drawingBounds, result = try Bitmap(image: DocumentRenderer(images: store).render(d))
            for y in 0..<400 { for x in 0..<600 where !bounds.contains(CGPoint(x: Double(x) + 0.5, y: Double(y) + 0.5)) {
                let p = result.pixel(x: x, y: y)
                if p.green < 252 { return XCTFail("\(shape) leaks at \(x),\(y)") }
            } }
        }
    }

    // MARK: Redaction

    func testSolidRedactionLeavesNothing() throws {
        let store = ImageStore(), a = store.add(try Synthetic.page(width: 300, height: 200)), b = store.add(try Synthetic.solid(300, 200, RGBAColor(hex: 0x123456)))
        let area = CGRect(x: 40, y: 30, width: 200, height: 100)
        let results = try [a, b].map { id -> CGImage in
            var d = AnnotationDocument(baseImage: id, baseSize: CGSize(width: 300, height: 200), scale: 2)
            d.append(Annotation(shape: .redaction(area, .solid), style: AnnotationStyle(color: .black, opacity: 0.3)))
            return try XCTUnwrap(DocumentRenderer(images: store).render(d).cropping(to: area))
        }
        XCTAssertEqual(try difference(results[0], results[1]), 0, "The result must not depend on what was covered")
        XCTAssertEqual(try Bitmap(image: results[0]).color(x: 5, y: 5), .black, "Opacity must not weaken a redaction")
    }

    /// Two different secrets with the same coarse averages must give the same output: nothing finer survives.
    func testPixelateAndBlurDiscardDetail() throws {
        let cell = 16
        func pattern(_ phase: Int) throws -> CGImage {
            try Synthetic.image(160, 96) { context in
                for y in 0..<96 { for x in 0..<160 where (x / 4 + y / 4 + phase) % 2 == 0 { context.fill(CGRect(x: x, y: y, width: 1, height: 1)) } }
            }
        }
        let first = try pattern(0), second = try pattern(1)
        XCTAssertGreaterThan(try difference(first, second), 50)
        XCTAssertEqual(try difference(PixelEffects.pixelate(first, cell: cell), PixelEffects.pixelate(second, cell: cell)), 0)
        XCTAssertEqual(try difference(PixelEffects.blur(first, cell: cell), PixelEffects.blur(second, cell: cell)), 0)
    }

    func testEffectsCoverAnnotationsBelowAndMatchTheCanvas() throws {
        let page = try Synthetic.page(width: 400, height: 300)
        var (document, store) = make(page)
        document.append(Annotation(shape: .rectangle(CGRect(x: 50, y: 50, width: 100, height: 100), filled: true)))
        let effect = Annotation(shape: .redaction(CGRect(x: 40, y: 40, width: 200, height: 160), .pixelate))
        document.append(effect)
        let renderer = DocumentRenderer(images: store)
        let export = try renderer.render(document), canvas = try XCTUnwrap(renderer.effectImage(effect.id, document: document))
        XCTAssertEqual(try difference(XCTUnwrap(export.cropping(to: canvas.area)), canvas.image), 0)
        XCTAssertGreaterThan(try Bitmap(image: export).color(x: 100, y: 100).red, 0.7, "The red rectangle is part of what gets pixelated")
    }

    func testPrivacyEffectsNeverUseTinyCells() {
        for intensity in [0.0, 0.5, 1.0] {
            XCTAssertGreaterThanOrEqual(PixelEffects.cellSize(for: CGSize(width: 300, height: 60), intensity: intensity, scale: 2), 10)
        }
    }

    // MARK: Background

    func testBackgroundLayout() {
        let content = CGSize(width: 800, height: 400)
        var style = BackgroundStyle(padding: 50)
        XCTAssertEqual(style.layout(content: content, scale: 2), .init(size: CGSize(width: 1000, height: 600), content: CGRect(x: 100, y: 100, width: 800, height: 400)))
        for aspect in CanvasAspect.allCases {
            style.aspect = aspect
            let layout = style.layout(content: content, scale: 1)
            if let value = aspect.value { XCTAssertEqual(layout.size.width / layout.size.height, value, accuracy: 0.01, aspect.rawValue) }
            XCTAssertTrue(CGRect(origin: .zero, size: layout.size).insetBy(dx: 49, dy: 49).contains(layout.content), aspect.rawValue)
        }
        style.aspect = .square
        style.alignY = 1
        let bottom = style.layout(content: content, scale: 1)
        XCTAssertEqual(bottom.content.maxY, bottom.size.height)
    }

    func testAutoBalance() throws {
        let image = try Synthetic.image(400, 300) { context in
            context.setFillColor(CGColor(gray: 1, alpha: 1))
            context.fill(CGRect(x: 0, y: 0, width: 400, height: 300))
            context.setFillColor(CGColor(gray: 0, alpha: 1))
            context.fill(CGRect(x: 20, y: 60, width: 200, height: 150))
        }
        XCTAssertEqual(ContentBalance.balancedRect(image), CGRect(x: 0, y: 40, width: 240, height: 190))
        XCTAssertNil(ContentBalance.balancedRect(try Synthetic.solid(50, 50, .white)))
    }

    func testTransparentContentKeepsBackgroundVisible() throws {
        let clear = try Synthetic.image(200, 100) { _ in }
        var (document, store) = make(clear)
        document.background = BackgroundStyle(fill: .solid(RGBAColor(hex: 0x3366CC)), padding: 20, cornerRadius: 0, shadow: 1)
        let result = try Bitmap(image: DocumentRenderer(images: store).render(document))
        XCTAssertEqual(result.color(x: result.width / 2, y: result.height / 2).hexString, "#3366CC", "No shadow plate behind transparent pixels")
    }

    func testGradientsAreDistinctAndDeterministic() throws {
        let size = CGSize(width: 320, height: 200)
        var seen: [CGImage] = []
        for spec in GradientSpec.library {
            let image = try XCTUnwrap(BackgroundRenderer.image(.gradient(spec.id), size: size, images: { _ in nil }))
            XCTAssertEqual(try difference(image, XCTUnwrap(BackgroundRenderer.image(.gradient(spec.id), size: size, images: { _ in nil }))), 0)
            for other in seen { XCTAssertGreaterThan(try difference(image, other), 5) }
            seen.append(image)
        }
        let sheet = try Synthetic.image(1280, 600) { context in
            for (i, image) in seen.enumerated() { context.draw(image, in: CGRect(x: i % 4 * 320, y: i / 4 * 200, width: 320, height: 200)) }
        }
        keepImage(sheet, as: "gradients.png")
    }

    func testTextFitKeepsAnchor() {
        var item = Annotation(shape: .text(TextContent(rect: CGRect(x: 100, y: 100, width: 0, height: 0), string: "Merhaba")))
        TextLayout.fit(&item)
        let first = item.frame
        XCTAssertEqual(first.origin, CGPoint(x: 100, y: 100))
        item.shape = .text(TextContent(rect: first, string: "Merhaba dünya\nikinci satır"))
        TextLayout.fit(&item)
        XCTAssertEqual(item.frame.origin, first.origin)
        XCTAssertGreaterThan(item.frame.height, first.height * 1.7)
        item.style.alignment = .center
        let centre = item.frame.midX
        item.shape = .text(TextContent(rect: item.frame, string: "kısa"))
        TextLayout.fit(&item)
        XCTAssertEqual(item.frame.midX, centre, accuracy: 0.01)
    }
}
