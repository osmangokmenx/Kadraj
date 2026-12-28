import XCTest
@testable import KadrajCore

final class MeasuringTests: TemporaryFolderTestCase {
    func fill(_ context: CGContext, _ rect: CGRect, _ color: UInt32) {
        context.setFillColor(RGBAColor(hex: color).cgColor)
        context.fill(rect)
    }

    func testFindsBoxHairlinesAndScreenBorders() throws {
        let detector = try EdgeDetector(Synthetic.image(400, 300) { context in
            fill(context, CGRect(x: 0, y: 0, width: 400, height: 300), 0xFFFFFF)
            fill(context, CGRect(x: 100, y: 50, width: 120, height: 80), 0x3366CC)
            fill(context, CGRect(x: 300, y: 0, width: 1, height: 300), 0xD0D0D0)
        })
        XCTAssertEqual(detector.reach(x: 150, y: 90, tolerance: 14), CGRect(x: 100, y: 50, width: 120, height: 80))
        // Beside the box: from the box to the hairline, and the whole height of the picture.
        XCTAssertEqual(detector.reach(x: 250, y: 90, tolerance: 14), CGRect(x: 220, y: 0, width: 80, height: 300))
        // On the hairline itself.
        XCTAssertEqual(detector.reach(x: 300, y: 10, tolerance: 14), CGRect(x: 300, y: 0, width: 1, height: 300))
        // The very corner pixels.
        XCTAssertEqual(detector.reach(x: 0, y: 0, tolerance: 14), CGRect(x: 0, y: 0, width: 300, height: 300))
        XCTAssertEqual(detector.reach(x: 399, y: 299, tolerance: 14), CGRect(x: 301, y: 0, width: 99, height: 300))
        XCTAssertNil(detector.reach(x: 400, y: 0, tolerance: 14))
        // A faint line disappears with a higher tolerance.
        XCTAssertEqual(detector.reach(x: 250, y: 90, tolerance: 60), CGRect(x: 220, y: 0, width: 180, height: 300))
    }

    func testIgnoresGradientsAndNoiseButNotTheirEdges() throws {
        let bitmap = try Bitmap(width: 600, height: 200, colorSpace: Bitmap.sRGB)
        var random = SystemRandomNumberGenerator()
        for y in 0..<200 {
            for x in 0..<600 {
                let inside = (150..<450).contains(x) && (40..<160).contains(y), p = bitmap.row(y) + x * 4
                // Outside: 0 to 150 across the width. Inside: light with noise of ±4.
                let value = inside ? 225 + Int.random(in: -4...4, using: &random) : x / 4
                (p[0], p[1], p[2], p[3]) = (UInt8(value), UInt8(value), UInt8(value), 255)
            }
        }
        let detector = try EdgeDetector(bitmap.makeImage())
        XCTAssertEqual(detector.reach(x: 300, y: 100, tolerance: 14), CGRect(x: 150, y: 40, width: 300, height: 120))
        XCTAssertEqual(detector.reach(x: 300, y: 10, tolerance: 14), CGRect(x: 0, y: 0, width: 600, height: 40), "The gradient is one surface")
        XCTAssertEqual(detector.reach(x: 20, y: 100, tolerance: 14), CGRect(x: 0, y: 0, width: 150, height: 200))
    }

    func testSoftEdgesAreAtMostOnePixelOff() throws {
        let detector = try EdgeDetector(Synthetic.image(300, 300) { context in
            fill(context, CGRect(x: 0, y: 0, width: 300, height: 300), 0xFFFFFF)
            context.setFillColor(CGColor(gray: 0.2, alpha: 1))
            context.fillEllipse(in: CGRect(x: 50.4, y: 50.4, width: 200, height: 200))
        })
        let reach = try XCTUnwrap(detector.reach(x: 150, y: 150, tolerance: 14))
        XCTAssertEqual(reach.minX, 50.4, accuracy: 1.1)
        XCTAssertEqual(reach.maxX, 250.4, accuracy: 1.1)
        XCTAssertEqual(reach.minY, 50.4, accuracy: 1.1)
        XCTAssertEqual(reach.maxY, 250.4, accuracy: 1.1)
    }

    func testSnapping() throws {
        let detector = try EdgeDetector(Synthetic.image(400, 300) { context in
            fill(context, CGRect(x: 0, y: 0, width: 400, height: 300), 0xF6F6F6)
            context.setFillColor(RGBAColor(hex: 0x222222).cgColor)
            context.addPath(CGPath(roundedRect: CGRect(x: 100, y: 60, width: 160, height: 90), cornerWidth: 14, cornerHeight: 14, transform: nil))
            context.fillPath()
        })
        let wanted = CGRect(x: 100, y: 60, width: 160, height: 90)
        XCTAssertEqual(detector.snapped(CGRect(x: 95, y: 66, width: 170, height: 80), radius: 12, tolerance: 14), wanted, "Rounded corners do not matter")
        XCTAssertEqual(detector.snapped(CGRect(x: 80, y: 40, width: 200, height: 130), radius: 12, tolerance: 14), CGRect(x: 80, y: 40, width: 200, height: 130), "Nothing near enough")
        XCTAssertEqual(detector.snapped(CGRect(x: 105, y: 85, width: 290, height: 210), radius: 12, tolerance: 14), CGRect(x: 105, y: 85, width: 295, height: 215), "Only the display border is close")
        XCTAssertEqual(detector.snapped(wanted, radius: 12, tolerance: 14), wanted)
    }

    func testUnitsOnMixedScales() {
        let gap = ScreenMeasure(.gaps(CGPoint(x: 60, y: 60), CGRect(x: 0, y: 10, width: 245, height: 90))), english = Locale(identifier: "en_US"), turkish = Locale(identifier: "tr_TR")
        XCTAssertEqual(gap.text(scale: 2, unit: .points, locale: english), "122.5 × 45 pt")
        XCTAssertEqual(gap.text(scale: 2, unit: .points, locale: turkish), "122,5 × 45 pt")
        XCTAssertEqual(gap.text(scale: 2, unit: .pixels, locale: english), "245 × 90 px")
        XCTAssertEqual(gap.text(scale: 1, unit: .points, locale: english), "245 × 90 pt")
        XCTAssertEqual(ScreenMeasure(.area(CGRect(x: 4, y: 9, width: 3000, height: 0))).text(scale: 2, unit: .pixels, locale: english), "3000 px")
        XCTAssertEqual(ScreenMeasure(.area(CGRect(x: 4, y: 9, width: 0, height: 0))).text(scale: 2, unit: .pixels, locale: english), "0 px")
    }

    func testLabelsNeverLeaveTheDisplay() {
        let bounds = CGRect(x: 0, y: 0, width: 500, height: 400), size = CGSize(width: 90, height: 24)
        for x in stride(from: 0, through: 1000, by: 50) {
            for y in stride(from: 0, through: 800, by: 50) {
                for (w, h) in [(0, 0), (0, 300), (300, 0), (40, 40), (1000, 800)] {
                    let r = CGRect(x: x, y: y, width: min(w, 1000 - x), height: min(h, 800 - y))
                    XCTAssertTrue(bounds.contains(MeasureLabels.place(ScreenMeasure(.area(r)), size: size, scale: 2, in: bounds)), "\(r)")
                }
                XCTAssertTrue(bounds.contains(MeasureLabels.place(ScreenMeasure(.gaps(CGPoint(x: min(x, 999), y: min(y, 799)), .zero)), size: size, scale: 2, in: bounds)))
            }
        }
    }

    func testLabelsAvoidEachOtherTheToolbarAndText() throws {
        let bounds = CGRect(x: 0, y: 0, width: 800, height: 600), size = CGSize(width: 90, height: 24)
        // The toolbar sits exactly where the label would go, also in corners and along the edges.
        for area in [CGRect(x: 300, y: 200, width: 200, height: 100), CGRect(x: 0, y: 0, width: 120, height: 60), CGRect(x: 690, y: 500, width: 110, height: 100), CGRect(x: 0, y: 500, width: 800, height: 100), bounds] {
            let measure = ScreenMeasure(.area(area.scaled(by: 2))), usual = MeasureLabels.place(measure, size: size, scale: 2, in: bounds)
            let toolbar = CGRect(center: usual.center, size: CGSize(width: 300, height: 60)), moved = MeasureLabels.place(measure, size: size, scale: 2, in: bounds, avoiding: [toolbar])
            XCTAssertFalse(moved.intersects(toolbar), "\(area)")
            XCTAssertTrue(bounds.contains(moved))
        }
        // Many measurements of the same thing.
        let same = (0..<6).map { ScreenMeasure(.area(CGRect(x: 600 + $0 * 4, y: 400, width: 300, height: 200))) }
        let frames = MeasureLabels.layout(same, sizes: Array(repeating: size, count: 6), scale: 2, in: bounds)
        for a in frames.indices { for b in frames.indices where a < b { XCTAssertFalse(frames[a].intersects(frames[b]), "\(a) \(b)") } }
        XCTAssertEqual(MeasureLabels.layout(Array(same.prefix(3)), sizes: Array(repeating: size, count: 3), scale: 2, in: bounds), Array(frames.prefix(3)).map { $0 }, "Adding one moves nobody")
        // A line under a headline with text right below: beside it is free.
        let image = try Synthetic.image(800, 400) { context in
            fill(context, CGRect(x: 0, y: 0, width: 800, height: 400), 0xFFFFFF)
            for row in 0..<4 { for x in stride(from: 40, to: 500, by: 6) { fill(context, CGRect(x: x, y: 60 + row * 44, width: 3, height: 26), 0x202020) } }
        }
        let detector = try EdgeDetector(image), line = ScreenMeasure(.area(CGRect(x: 40, y: 96, width: 470, height: 0)))
        XCTAssertGreaterThan(detector.detail(in: CGRect(x: 60, y: 60, width: 200, height: 26)), 0.8)
        XCTAssertEqual(detector.detail(in: CGRect(x: 560, y: 60, width: 200, height: 48)), 0)
        let place = MeasureLabels.place(line, size: size, scale: 2, in: CGRect(x: 0, y: 0, width: 400, height: 200)) { detector.detail(in: $0.scaled(by: 2)) }
        XCTAssertEqual(detector.detail(in: place.scaled(by: 2)), 0, "\(place)")
    }

    func testMeasurementsAreDrawnIntoTheCapture() throws {
        let page = try Synthetic.image(800, 600) { context in
            fill(context, CGRect(x: 0, y: 0, width: 800, height: 600), 0xFFFFFF)
            fill(context, CGRect(x: 100, y: 100, width: 300, height: 160), 0xFF6A4D)
            fill(context, CGRect(x: 480, y: 300, width: 240, height: 200), 0x20242C)
        }
        let shapes = [ScreenMeasure(.area(CGRect(x: 100, y: 100, width: 300, height: 160))), ScreenMeasure(.gaps(CGPoint(x: 600, y: 420), CGRect(x: 480, y: 300, width: 240, height: 200))), ScreenMeasure(.area(CGRect(x: 400, y: 60, width: 80, height: 0)))]
        let result = try MeasureRenderer.render(shapes, on: page, scale: 2, unit: .points, locale: Locale(identifier: "en_US"))
        XCTAssertEqual(result.width, 800)
        keepImage(result, as: "measure.png")
        let bitmap = try Bitmap(image: result, colorSpace: Bitmap.sRGB)
        XCTAssertEqual(bitmap.color(x: 780, y: 20).hexString, "#FFFFFF", "The rest stays as it was")
        XCTAssertNotEqual(bitmap.color(x: 600, y: 330).hexString, "#20242C", "A line on a dark area")
    }

    func testDetectionIsFast() throws {
        let detector = try EdgeDetector(Synthetic.solid(3024, 1964, RGBAColor(hex: 0xEEEEEE)))
        var times: [Double] = []
        for i in 0..<200 {
            let start = ProcessInfo.processInfo.systemUptime
            _ = detector.reach(x: 1000 + i, y: 900, tolerance: 14)
            _ = detector.snapped(CGRect(x: 300 + i, y: 300, width: 1800, height: 1200), radius: 12, tolerance: 14)
            times.append(ProcessInfo.processInfo.systemUptime - start)
        }
        let sorted = times.sorted()
        print(String(format: "BENCH edge detection and snapping: median %.3f ms, worst %.3f ms", sorted[100] * 1000, sorted[199] * 1000))
        // Shared build machines are too uneven to judge speed.
        if ProcessInfo.processInfo.environment["CI"] == nil { XCTAssertLessThan(sorted[100], 0.004) }
    }
}
