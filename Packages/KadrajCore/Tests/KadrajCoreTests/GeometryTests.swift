import XCTest
@testable import KadrajCore

final class GeometryTests: XCTestCase {
    let layout = DisplayLayout(displays: [
        DisplayInfo(id: 1, frame: CGRect(x: 0, y: 0, width: 1512, height: 982), scale: 2),
        DisplayInfo(id: 2, frame: CGRect(x: 1512, y: 200, width: 1920, height: 1080), scale: 1),
        DisplayInfo(id: 3, frame: CGRect(x: -1280, y: -300, width: 1280, height: 720), scale: 1.5)
    ])

    func testFlipRoundTrip() {
        let rect = CGRect(x: 100, y: 50, width: 300, height: 200)
        XCTAssertEqual(layout.flipped(rect), CGRect(x: 100, y: 732, width: 300, height: 200))
        XCTAssertEqual(layout.flipped(layout.flipped(rect)), rect)
        XCTAssertEqual(layout.flipped(CGPoint(x: 5, y: 982)), CGPoint(x: 5, y: 0))
    }

    func testLocalAndGlobalOnEveryDisplay() {
        for display in layout.displays {
            let local = CGRect(x: 10, y: 20, width: 30, height: 40)
            let global = layout.global(local, from: display)
            XCTAssertTrue(display.frame.contains(global))
            XCTAssertEqual(layout.local(global, in: display), local)
        }
    }

    func testPixelsUseTheDisplaysOwnScale() {
        let rect = CGRect(x: 10, y: 10, width: 100, height: 50)
        XCTAssertEqual(layout.pixels(rect, in: layout.displays[0]), CGRect(x: 20, y: 20, width: 200, height: 100))
        XCTAssertEqual(layout.pixels(rect, in: layout.displays[1]), rect)
        XCTAssertEqual(layout.pixels(rect, in: layout.displays[2]), CGRect(x: 15, y: 15, width: 150, height: 75))
    }

    func testPixelsAreClampedToTheDisplay() {
        XCTAssertEqual(layout.pixels(CGRect(x: 1500, y: 970, width: 100, height: 100), in: layout.displays[0]), CGRect(x: 3000, y: 1940, width: 24, height: 24))
    }

    func testDisplayLookup() {
        XCTAssertEqual(layout.display(containing: CGPoint(x: 10, y: 10))?.id, 1)
        XCTAssertEqual(layout.display(containing: CGPoint(x: 2000, y: 500))?.id, 2)
        XCTAssertEqual(layout.display(containing: CGPoint(x: 5000, y: 500))?.id, 2, "Falls back to the nearest display")
        XCTAssertEqual(layout.display(showing: CGRect(x: 1400, y: 300, width: 400, height: 100))?.id, 2)
    }

    func testAspectParsing() {
        XCTAssertEqual(AspectRatio(parsing: "16:9"), AspectRatio(16, 9))
        XCTAssertEqual(AspectRatio(parsing: "4 x 5"), AspectRatio(4, 5))
        XCTAssertEqual(AspectRatio(parsing: "1,5")?.value ?? 0, 1.5, accuracy: 0.001)
        for bad in ["", "0:4", "a:b", "1:2:3", "-1:2"] { XCTAssertNil(AspectRatio(parsing: bad), bad) }
        XCTAssertEqual(AspectRatio(16, 9).label, "16:9")
    }

    func testSnapFindsClosestLineAndReportsGuide() {
        let result = SnapEngine.snap(CGRect(x: 103, y: 48, width: 50, height: 50), to: [CGRect(x: 100, y: 200, width: 80, height: 40)], canvas: CGRect(x: 0, y: 0, width: 1000, height: 800), tolerance: 5)
        XCTAssertEqual(result.delta, CGVector(dx: -3, dy: 0))
        XCTAssertEqual(result.guides, [SnapGuide(isVertical: true, position: 100, start: 48, end: 240)])
    }

    func testSnapToCanvasCentre() {
        let result = SnapEngine.snap(CGRect(x: 448, y: 351, width: 100, height: 100), to: [], canvas: CGRect(x: 0, y: 0, width: 1000, height: 800), tolerance: 4)
        XCTAssertEqual(result.delta, CGVector(dx: 2, dy: -1))
        XCTAssertEqual(result.guides.count, 2)
    }

    func testNoSnapOutsideTolerance() {
        let result = SnapEngine.snap(CGRect(x: 420, y: 320, width: 10, height: 10), to: [], canvas: CGRect(x: 0, y: 0, width: 1000, height: 800), tolerance: 4)
        XCTAssertEqual(result.delta, .zero)
        XCTAssertTrue(result.guides.isEmpty)
    }
}

final class SelectionModelTests: XCTestCase {
    let bounds = CGRect(x: 0, y: 0, width: 1000, height: 700)
    func model(_ rect: CGRect? = nil, scale: CGFloat = 2) -> SelectionModel { SelectionModel(bounds: bounds, scale: scale, rect: rect) }

    func testDrawingInEveryDirection() {
        for (from, to) in [((100, 100), (300, 250)), ((300, 250), (100, 100)), ((300, 100), (100, 250))] {
            var m = model()
            m.beginDrawing(at: CGPoint(x: from.0, y: from.1))
            m.drag(to: CGPoint(x: to.0, y: to.1))
            m.end()
            XCTAssertEqual(m.rect, CGRect(x: 100, y: 100, width: 200, height: 150))
        }
    }

    func testSelectionSnapsToPixels() {
        var m = model()
        m.beginDrawing(at: CGPoint(x: 10.3, y: 10.3))
        m.drag(to: CGPoint(x: 50.6, y: 40.1))
        XCTAssertEqual(m.rect, CGRect(x: 10.5, y: 10.5, width: 40, height: 29.5))
        XCTAssertEqual(m.pixelSize, CGSize(width: 80, height: 59))
    }

    func testClickWithoutDragLeavesNothing() {
        var m = model()
        m.beginDrawing(at: CGPoint(x: 5, y: 5))
        m.end()
        XCTAssertNil(m.rect)
        XCTAssertFalse(m.hasUsableSelection)
    }

    func testSpaceMovesThenDrawingContinues() {
        var m = model()
        m.beginDrawing(at: CGPoint(x: 100, y: 100))
        m.drag(to: CGPoint(x: 200, y: 200))
        m.drag(to: CGPoint(x: 230, y: 210), modifiers: .move)
        XCTAssertEqual(m.rect, CGRect(x: 130, y: 110, width: 100, height: 100))
        m.drag(to: CGPoint(x: 240, y: 220))
        XCTAssertEqual(m.rect, CGRect(x: 130, y: 110, width: 110, height: 110))
    }

    func testShiftLocksTheDominantAxis() {
        var m = model()
        m.beginDrawing(at: CGPoint(x: 100, y: 100))
        m.drag(to: CGPoint(x: 200, y: 200))
        m.drag(to: CGPoint(x: 260, y: 210), modifiers: .axisLock)
        XCTAssertEqual(m.rect, CGRect(x: 100, y: 100, width: 160, height: 100))
        m.drag(to: CGPoint(x: 260, y: 210))
        XCTAssertEqual(m.rect, CGRect(x: 100, y: 100, width: 160, height: 110))
    }

    func testOptionGrowsFromCentreAndStaysInside() {
        var m = model()
        m.beginDrawing(at: CGPoint(x: 50, y: 300))
        m.drag(to: CGPoint(x: 150, y: 340), modifiers: .fromCenter)
        XCTAssertEqual(m.rect, CGRect(x: 0, y: 260, width: 100, height: 80))
    }

    func testAspectLockWhileDrawing() {
        var m = model()
        m.setAspect(16.0 / 9)
        m.beginDrawing(at: CGPoint(x: 100, y: 100))
        m.drag(to: CGPoint(x: 420, y: 150))
        XCTAssertEqual(m.rect, CGRect(x: 100, y: 100, width: 320, height: 180))
        m.drag(to: CGPoint(x: 5000, y: 5000))
        XCTAssertTrue(bounds.contains(m.rect ?? .infinite))
    }

    func testEveryHandleResizes() {
        let start = CGRect(x: 200, y: 200, width: 200, height: 100)
        for handle in ResizeHandle.allCases {
            var m = model(start)
            let grip = handle.position(in: start)
            m.beginAdjusting(at: grip)
            guard case .resizing(let hit, _) = m.phase else { return XCTFail("\(handle)") }
            XCTAssertEqual(hit, handle)
            m.drag(to: CGPoint(x: grip.x + (handle.unit.x - 0.5) * 40, y: grip.y + (handle.unit.y - 0.5) * 40))
            let expected = CGSize(width: handle.unit.x == 0.5 ? 200 : 220, height: handle.unit.y == 0.5 ? 100 : 120)
            XCTAssertEqual(m.rect?.size, expected, "\(handle)")
        }
    }

    func testMovingIsClamped() {
        var m = model(CGRect(x: 100, y: 100, width: 200, height: 100))
        m.beginAdjusting(at: CGPoint(x: 200, y: 150))
        m.drag(to: CGPoint(x: -500, y: 900))
        XCTAssertEqual(m.rect, CGRect(x: 0, y: 600, width: 200, height: 100))
    }

    func testNudgeMovesByOnePixel() {
        var m = model(CGRect(x: 100, y: 100, width: 50, height: 50))
        m.nudge(dx: 1, dy: -2)
        XCTAssertEqual(m.rect, CGRect(x: 100.5, y: 99, width: 50, height: 50))
        m.nudge(dx: 3, dy: 0, resizing: true)
        XCTAssertEqual(m.pixelSize, CGSize(width: 103, height: 100))
    }

    func testExactPixelSize() {
        for scale in [1.0, 1.5, 2.0] {
            var m = model(CGRect(x: 100, y: 100, width: 50, height: 50), scale: scale)
            m.setPixelSize(width: 641, height: 359)
            XCTAssertEqual(m.pixelSize, CGSize(width: 641, height: 359), "scale \(scale)")
        }
    }

    func testExactSizeWithAspect() {
        var m = model(CGRect(x: 100, y: 100, width: 50, height: 50))
        m.setAspect(2)
        m.setPixelSize(width: 400, height: nil)
        XCTAssertEqual(m.pixelSize, CGSize(width: 400, height: 200))
    }

    func testRememberedAreaIsPushedInside() {
        XCTAssertEqual(model(CGRect(x: 950, y: 690, width: 100, height: 100)).rect, CGRect(x: 900, y: 600, width: 100, height: 100))
    }
}

final class ColorTests: XCTestCase {
    func testFormats() {
        let color = RGBAColor(hex: 0x3366CC)
        XCTAssertEqual(color.hexString, "#3366CC")
        XCTAssertEqual(color.rgbString, "rgb(51, 102, 204)")
        XCTAssertEqual(color.hslString, "hsl(220, 60%, 50%)")
        XCTAssertEqual(RGBAColor.white.hslString, "hsl(0, 0%, 100%)")
        XCTAssertEqual(RGBAColor(hex: 0xFF0001).hslString, "hsl(0, 100%, 50%)")
    }

    func testParsing() {
        XCTAssertEqual(RGBAColor(hexString: "#3366cc"), RGBAColor(hex: 0x3366CC))
        XCTAssertEqual(RGBAColor(hexString: "f0a"), RGBAColor(hex: 0xFF00AA))
        XCTAssertEqual(RGBAColor(hexString: "11223380")?.hexString, "#11223380")
        for bad in ["", "#12", "zzzzzz", "+12345", "1234567"] { XCTAssertNil(RGBAColor(hexString: bad), bad) }
    }

    func testPixelReadsBackInSRGB() throws {
        let p3 = try XCTUnwrap(CGColorSpace(name: CGColorSpace.displayP3))
        let image = try Synthetic.image(4, 4, space: p3) { $0.setFillColor(RGBAColor(hex: 0x3366CC).cgColor); $0.fill(CGRect(x: 0, y: 0, width: 4, height: 4)) }
        let color = try Bitmap(image: image).color(x: 1, y: 1)
        XCTAssertEqual(color.red, 0.2, accuracy: 0.01)
        XCTAssertEqual(color.blue, 0.8, accuracy: 0.01)
    }

    func testContrast() {
        XCTAssertEqual(RGBAColor.black.contrasting, .white)
        XCTAssertNotEqual(RGBAColor(hex: 0xFFD60A).contrasting, .white)
    }
}
