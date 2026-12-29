import AppKit
import KadrajCore
import SwiftUI
import XCTest
@testable import Kadraj

@MainActor
final class MeasureTests: XCTestCase {
    private var app: AppController { TestApp.shared }

    override func setUp() async throws {
        app.settings.value.measure = MeasureSettings()
        app.settings.value.afterCapture.actions = [.showCard]
        TestApp.cleanUp()
        app.measure.end()
    }
    override func tearDown() async throws {
        app.measure.end()
        TestApp.cleanUp()
    }

    private func open() async throws -> MeasureView {
        app.measure.begin()
        await TestApp.wait(until: { self.app.measure.views.first?.detector != nil })
        return try XCTUnwrap(app.measure.views.first)
    }

    /// The second bar chart window of the invented desktop, in points.
    private func bar(_ view: MeasureView) -> CGRect {
        let window = SyntheticDesktop.windowFrames(in: view.bounds.size)[1], values: [CGFloat] = [0.42, 0.58, 0.5, 0.74, 0.66, 0.92, 0.8]
        let width = (window.width - 56) / 7, area = window.height - 190
        return CGRect(x: window.minX + 28 + 5 * width, y: window.minY + 130 + area * (1 - values[5]), width: width - 14, height: area * values[5])
    }

    func testHoverMeasuresAndClickKeeps() async throws {
        let view = try await open(), bar = bar(view), scale = view.display.scale
        view.pointerMoved(to: bar.center)
        // Not the measurement at the real pointer, which may arrive first.
        let point = CGPoint(x: (bar.midX * scale).rounded(.down), y: (bar.midY * scale).rounded(.down))
        await TestApp.wait(until: { if case .gaps(point, _) = view.live?.shape { true } else { false } })
        XCTAssertEqual(try XCTUnwrap(view.live?.rect.width) / scale, bar.width, accuracy: 2 / scale)
        XCTAssertEqual(view.live?.rect.height, 0, "one direction at a time")
        view.press(at: bar.center)
        view.release(at: bar.center)
        XCTAssertEqual(view.kept.count, 1)
        XCTAssertEqual(app.measure.model.count, 1)
        app.measure.copy()
        XCTAssertEqual(Brand.pasteboard.string(forType: .string), "\(Int(view.kept[0].rect.width)) px", "pixels unless asked otherwise")
        app.measure.toggleUnit()
        XCTAssertTrue(try XCTUnwrap(app.measure.model.value).hasSuffix("pt"))
    }

    func testClickingAMeasurementAgainTurnsIt() async throws {
        let view = try await open(), bar = bar(view), scale = view.display.scale
        func click(_ point: CGPoint) {
            view.press(at: point)
            view.release(at: point)
        }
        click(bar.center)
        XCTAssertEqual(view.kept.map(\.axis), [.horizontal])
        XCTAssertNil(view.live, "nothing is drawn on top of a kept measurement")
        // Away from the middle of the line, twice at the same place.
        let place = CGPoint(x: bar.midX + 9, y: bar.midY)
        click(place)
        XCTAssertEqual(view.kept.map(\.axis), [.vertical])
        XCTAssertEqual(view.kept[0].rect.height / scale, bar.height, accuracy: 2 / scale)
        XCTAssertEqual(view.kept[0].rect.width, 0)
        XCTAssertEqual(view.kept[0].lines(scale: scale).count, 3, "one line with two end marks")
        click(place)
        XCTAssertEqual(view.kept.map(\.axis), [.horizontal])
        click(try XCTUnwrap(view.readouts.first).center)
        XCTAssertEqual(view.kept.map(\.axis), [.vertical], "the number turns it as well")
        app.measure.toggleAxis()
        XCTAssertEqual(view.kept.map(\.axis), [.horizontal])
        XCTAssertEqual(app.settings.value.measure.axis, .horizontal)
        click(CGPoint(x: bar.midX, y: bar.midY + 60))
        XCTAssertEqual(view.kept.count, 2, "elsewhere a new one is kept")
    }

    func testDragSnapsNudgesAndCaptures() async throws {
        let view = try await open(), bar = bar(view), scale = view.display.scale
        view.press(at: CGPoint(x: bar.minX - 4, y: bar.minY + 3))
        view.drag(to: CGPoint(x: bar.maxX + 3, y: bar.maxY - 4))
        view.release(at: CGPoint(x: bar.maxX + 3, y: bar.maxY - 4))
        let snapped = try XCTUnwrap(view.kept.first?.rect)
        XCTAssertEqual(snapped.minX / scale, bar.minX, accuracy: 1)
        XCTAssertEqual(snapped.maxY / scale, bar.maxY, accuracy: 1)
        view.nudge(1, 0)
        XCTAssertEqual(view.kept[0].rect.minX, snapped.minX + 1)
        view.nudge(0, -10)
        XCTAssertEqual(view.kept[0].rect.minY, snapped.minY - 10)
        view.nudge(10, 0, .option)
        XCTAssertEqual(view.kept[0].rect.width, snapped.width + 10)

        app.settings.value.measure.snapsToEdges = false
        view.press(at: CGPoint(x: 200, y: 200))
        view.drag(to: CGPoint(x: 320, y: 230), flags: .shift)
        view.release(at: CGPoint(x: 320, y: 230), flags: .shift)
        XCTAssertEqual(view.kept.count, 2)
        XCTAssertEqual(view.kept[1].rect.size, CGSize(width: 120 * scale, height: 0), "Shift measures along one axis")

        app.measure.capture()
        await TestApp.wait(until: { !self.app.cards.cards.isEmpty })
        XCTAssertFalse(app.measure.isOpen)
        XCTAssertEqual(app.cards.cards.first?.item.pixelSize, view.display.pixelSize)
    }

    /// A bar narrower than its buttons would cut them off at both ends.
    func testToolbarHasRoomForItsContent() async throws {
        _ = try await open()
        let toolbar = try XCTUnwrap(app.measure.panels.last), content = try XCTUnwrap(toolbar.contentView)
        XCTAssertFalse(toolbar is OverlayPanel)
        XCTAssertEqual(toolbar.frame.width, content.fittingSize.width, accuracy: 1)
        let ideal = NSHostingView(rootView: MeasureToolbar(session: app.measure, store: app.settings, model: app.measure.model).fixedSize()).fittingSize
        XCTAssertGreaterThanOrEqual(toolbar.frame.width, ideal.width - 1)
    }

    func testEscapeAndShortcutClose() async throws {
        _ = try await open()
        app.measure.panels[0].cancelOperation(nil)
        XCTAssertFalse(app.measure.isOpen)
        app.run(.measure)
        XCTAssertTrue(app.measure.isOpen)
        app.run(.measure)
        XCTAssertFalse(app.measure.isOpen, "Also before the picture has arrived")
        XCTAssertFalse(NSApp.windows.contains { $0 is OverlayPanel && $0.isVisible })
    }

    func testAllInOneHandsOver() async throws {
        app.overlay.onMeasure = { [app] in app.measure.begin() }
        app.capture.begin(.area, adjustable: true)
        app.overlay.switchMode(.measure)
        XCTAssertFalse(app.overlay.isOpen)
        XCTAssertTrue(app.measure.isOpen)
        app.capture.begin(.area)
        XCTAssertFalse(app.measure.isOpen, "A capture takes over")
    }

    /// The main thread only moves layers, whatever the pointer does.
    func testPointerWorkOnMainIsShort() async throws {
        let view = try await open()
        for i in 0..<6 {
            let p = CGPoint(x: 150 + i * 100, y: 200 + i * 40)
            view.press(at: p)
            view.release(at: p)
        }
        var times: [Double] = []
        for i in 0..<400 {
            let start = ProcessInfo.processInfo.systemUptime
            view.pointerMoved(to: CGPoint(x: 100 + Double(i) * 2, y: 300 + Double(i % 90)))
            CATransaction.flush()
            times.append(ProcessInfo.processInfo.systemUptime - start)
            // As often as a 120 Hz display asks for it. Faster commits would only measure waiting for the display.
            try await Task.sleep(for: .milliseconds(8))
        }
        let sorted = times.sorted()
        print(String(format: "MEASURED measuring pointer move: median %.2f ms, 99%% %.2f ms, worst %.2f ms", sorted[200] * 1000, sorted[396] * 1000, sorted[399] * 1000))
        // A sanitizer makes everything several times slower, and shared build machines are too uneven to judge speed.
        if ProcessInfo.processInfo.environment["CI"] == nil, dlsym(UnsafeMutableRawPointer(bitPattern: -2), "__tsan_init") == nil { XCTAssertLessThan(sorted[396], 0.004) }
    }
}
