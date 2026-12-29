import AppKit
import KadrajCore
@preconcurrency import ScreenCaptureKit
import XCTest
@testable import Kadraj

@MainActor
final class CaptureTests: XCTestCase {
    private var app: AppController { TestApp.shared }

    override func setUp() async throws {
        app.settings.value.afterCapture.actions = [.showCard]
        app.settings.value.capture = CaptureSettings()
        TestApp.cleanUp()
    }
    override func tearDown() async throws { TestApp.cleanUp() }

    func testAreaCaptureHasExactPixels() async throws {
        app.capture.begin(.area)
        let view = try XCTUnwrap(app.overlay.views.first)
        await TestApp.wait(until: { view.snapshot != nil })
        view.press(at: CGPoint(x: 200, y: 150))
        view.drag(to: CGPoint(x: 500, y: 350))
        view.release()
        await TestApp.wait(until: { !self.app.cards.cards.isEmpty })
        let item = try XCTUnwrap(app.cards.cards.first?.item), scale = view.display.scale
        XCTAssertEqual(item.pixelSize, CGSize(width: 300 * scale, height: 200 * scale))
        let expected = try await SyntheticDesktop().region(CGRect(x: 200, y: 150, width: 300, height: 200), display: view.display.id, options: .init())
        let file = try await item.ready().file, image = try ImageLoader.load(file).image
        XCTAssertEqual(PixelSampler().color(image, x: 10, y: 10), PixelSampler().color(expected.cgImage, x: 10, y: 10))
        XCTAssertFalse(app.overlay.isOpen)
        XCTAssertTrue(app.overlay.panels.allSatisfy { !$0.isVisible })
    }

    func testOverlayOpensQuicklyAndEscapeAlwaysCloses() async throws {
        app.overlay.prepare()
        var latencies: [Double] = []
        for _ in 0..<10 {
            app.capture.begin(.area)
            XCTAssertTrue(app.overlay.panels.allSatisfy(\.isVisible))
            latencies.append(app.overlay.lastLatency)
            app.overlay.panels[0].cancelOperation(nil)
            XCTAssertFalse(app.overlay.isOpen)
        }
        let worst = latencies.dropFirst().max() ?? 1
        print(String(format: "MEASURED overlay latency: median %.1f ms, worst %.1f ms", latencies.sorted()[5] * 1000, worst * 1000))
        XCTAssertLessThan(worst, 0.1)
    }

    /// A failing capture service must not leave a window that blocks the screen.
    func testFailureClosesOverlay() async {
        struct Broken: ScreenCapturing {
            func snapshots(_ displays: [CGDirectDisplayID], options: CaptureOptions) async throws -> [DisplaySnapshot] { throw CaptureError.sourceGone }
            func region(_ rect: CGRect, display: CGDirectDisplayID, options: CaptureOptions) async throws -> SendableImage { throw CaptureError.sourceGone }
            func windows() async throws -> [WindowInfo] { [] }
            func window(_ id: CGWindowID) async throws -> DisplaySnapshot { throw CaptureError.sourceGone }
            func frames(_ rect: CGRect, display: CGDirectDisplayID, options: CaptureOptions) async throws -> AsyncStream<SendableImage> { throw CaptureError.sourceGone }
        }
        let overlay = SelectionOverlay(capturer: Broken(), settings: app.settings)
        var result: OverlayResult? = OverlayResult(mode: .area, target: .color(.black), delay: 0)
        overlay.begin(OverlayRequest(mode: .area)) { result = $0 }
        await TestApp.wait(until: { !overlay.isOpen })
        XCTAssertNil(result)
        XCTAssertTrue(overlay.panels.allSatisfy { !$0.isVisible })
    }

    func testWindowCaptureUsesHoveredWindow() async throws {
        app.settings.value.capture.windowShadow = false
        app.capture.begin(.window)
        let view = try XCTUnwrap(app.overlay.views.first)
        await TestApp.wait(until: { !view.windows.isEmpty })
        let target = try XCTUnwrap(view.windows.first)
        view.pointerMoved(to: target.rect.center)
        view.press(at: target.rect.center)
        view.release()
        await TestApp.wait(until: { !self.app.cards.cards.isEmpty })
        let item = try XCTUnwrap(app.cards.cards.first?.item)
        XCTAssertEqual(item.appName, target.info.appName)
        let image = try await item.image()
        XCTAssertEqual(try Bitmap(image: image.cgImage).color(x: 0, y: 0).alpha, 0, accuracy: 0.01, "corners stay transparent")
    }

    func testAllInOneStartsEmptyWithItsToolbarAtTheBottom() async throws {
        let display = try XCTUnwrap(DisplayLayout.current.displays.first)
        app.settings.value.capture.lastArea = RememberedArea(displayID: display.id, rect: CGRect(x: 100, y: 120, width: 400, height: 300))
        app.capture.begin(.area, adjustable: true)
        let view = app.overlay.views[0], toolbar = try XCTUnwrap(app.overlay.panels.last)
        XCTAssertNil(view.selection.rect, "nothing is selected until the person does it")
        XCTAssertFalse(app.overlay.model.hasChosen, "no mode is lit either")
        XCTAssertGreaterThan(toolbar.frame.width, 400, "the toolbar has its full size")
        XCTAssertEqual(toolbar.frame.midX, display.frame.midX, accuracy: 1)
        XCTAssertLessThan(toolbar.frame.minY - display.frame.minY, 40)
        app.overlay.confirm()
        XCTAssertTrue(app.overlay.isOpen, "there is nothing to capture yet")

        let before = toolbar.frame
        view.press(at: CGPoint(x: 100, y: 100))
        view.drag(to: CGPoint(x: 500, y: 300))
        view.release()
        XCTAssertEqual(view.selection.rect, CGRect(x: 100, y: 100, width: 400, height: 200))
        XCTAssertEqual(toolbar.frame.minY, before.minY, "the toolbar does not follow the selection")
        // A plain click elsewhere clears it.
        view.press(at: CGPoint(x: 700, y: 500))
        view.release()
        XCTAssertNil(view.selection.rect)

        app.overlay.setPixelSize(width: 640, height: 480)
        XCTAssertEqual(app.overlay.model.pixelSize, CGSize(width: 640, height: 480))
        app.overlay.setAspect(AspectRatio(1, 1))
        XCTAssertEqual(app.overlay.model.pixelSize.width, app.overlay.model.pixelSize.height)
        app.overlay.confirm()
        await TestApp.wait(until: { !self.app.cards.cards.isEmpty })
    }

    func testChoosingAModeActsOnTheSelection() async throws {
        app.capture.begin(.area, adjustable: true)
        app.overlay.choose(.area)
        XCTAssertTrue(app.overlay.isOpen, "without a selection the mode is only chosen")
        XCTAssertTrue(app.overlay.model.hasChosen)
        app.overlay.choose(.screen)
        XCTAssertFalse(app.overlay.isOpen, "a whole screen needs nothing else")
        await TestApp.wait(until: { !self.app.cards.cards.isEmpty })
        app.cards.closeAll()

        app.capture.begin(.area, adjustable: true)
        let view = app.overlay.views[0]
        view.press(at: CGPoint(x: 100, y: 100))
        view.drag(to: CGPoint(x: 300, y: 250))
        view.release()
        app.overlay.choose(.area)
        await TestApp.wait(until: { !self.app.cards.cards.isEmpty })
        XCTAssertEqual(app.cards.cards.first?.item.pixelSize, CGSize(width: 200 * view.display.scale, height: 150 * view.display.scale))
    }

    /// The clicked window stays the one to record while the pointer goes to the buttons.
    func testClickedWindowStaysChosenForRecording() async throws {
        app.overlay.begin(OverlayRequest(mode: .record, adjustable: true, recordSource: .window)) { _ in }
        defer { app.overlay.cancel() }
        let view = app.overlay.views[0]
        await TestApp.wait(until: { !view.windows.isEmpty })
        XCTAssertFalse(app.overlay.model.isReady)
        let first = try XCTUnwrap(view.windows.first)
        view.press(at: first.rect.center)
        XCTAssertTrue(app.overlay.model.isReady)
        let chosen = try XCTUnwrap(view.hovered)
        view.pointerMoved(to: CGPoint(x: 2, y: view.bounds.maxY - 2))
        XCTAssertEqual(view.hovered?.id, chosen.id)
        app.overlay.setRecordSource(.area)
        XCTAssertFalse(app.overlay.model.isReady)
    }

    func testMagnifierOnlyAppearsForPickingAColor() async throws {
        func magnifier(_ view: OverlayView) -> CALayer? { view.layer?.sublayers?.first { $0 is MagnifierLayer } }
        for (mode, adjustable) in [(OverlayMode.area, false), (.area, true), (.color, false)] {
            app.capture.begin(mode, adjustable: adjustable)
            let view = try XCTUnwrap(app.overlay.views.first)
            await TestApp.wait(until: { view.snapshot != nil })
            view.pointerMoved(to: CGPoint(x: 300, y: 300))
            XCTAssertEqual(magnifier(view)?.isHidden, mode != .color, "\(mode) \(adjustable)")
            if mode == .area {
                view.press(at: CGPoint(x: 300, y: 300))
                view.drag(to: CGPoint(x: 420, y: 380))
                XCTAssertEqual(magnifier(view)?.isHidden, true)
            }
            app.overlay.cancel()
        }
    }

    func testShadeCoversEverythingButTheRegion() throws {
        let screen = try XCTUnwrap(NSScreen.screens.first).frame
        let shade = RegionShade(around: CGRect(x: screen.minX + 200, y: screen.minY + 150, width: 400, height: 300))
        func check(_ region: CGRect) {
            let area = shade.shaded.reduce(0) { $0 + $1.width * $1.height }
            XCTAssertEqual(area, screen.width * screen.height - region.width * region.height, accuracy: 1)
            XCTAssertTrue(shade.shaded.allSatisfy { let part = $0.intersection(region); return part.isNull || part.width * part.height < 0.01 })
        }
        check(CGRect(x: screen.minX + 200, y: screen.minY + 150, width: 400, height: 300))
        // Half outside the screen, as a moved window can be.
        shade.move(to: CGRect(x: screen.minX - 100, y: screen.minY + 50, width: 400, height: 300))
        check(CGRect(x: screen.minX, y: screen.minY + 50, width: 300, height: 300))
        shade.close()
    }

    func testTextRecognitionCopiesTurkishAndEnglish() async throws {
        let picture = try await SyntheticDesktop().window(9001)
        try await app.capture.recognize(picture.image)
        let text = try XCTUnwrap(Brand.pasteboard.string(forType: .string))
        XCTAssertTrue(text.contains("Ayvalık"), text)
        XCTAssertTrue(text.contains("KDR-4821"), text)
    }

    func testScrollingCaptureJoinsFrames() async throws {
        app.capture.begin(.scrolling)
        let view = try XCTUnwrap(app.overlay.views.first)
        view.press(at: CGPoint(x: 100, y: 100))
        view.drag(to: CGPoint(x: 500, y: 400))
        view.release()
        await TestApp.wait(until: { self.app.capture.scrolling != nil })
        try await Task.sleep(for: .seconds(4))
        app.capture.scrolling?.finish()
        await TestApp.wait(15, until: { !self.app.cards.cards.isEmpty })
        let item = try XCTUnwrap(app.cards.cards.first?.item)
        XCTAssertEqual(item.kind, .scrolling)
        XCTAssertEqual(item.pixelSize.width, 400 * view.display.scale)
        XCTAssertEqual(item.pixelSize.height, 5 * 300 * view.display.scale, accuracy: 120, "the whole page, once")
    }

    func testCapturedPictureFliesToItsCard() async throws {
        let picture = try await SyntheticDesktop().window(9002).image, screen = try XCTUnwrap(NSScreen.screens.first)
        guard let flight = CaptureFlight(picture, from: CGRect(x: 300, y: 300, width: 400, height: 300), fromOverlay: true) else { throw XCTSkip("Reduced motion is on") }
        let item = await app.library.add(picture, scale: 2, app: "Charts")
        app.cards.show(item, displayID: screen.displayID, flight: flight)
        XCTAssertTrue(try XCTUnwrap(app.cards.cards.first).isArriving)
        await TestApp.wait(until: { self.app.cards.cards.first?.isArriving == false })
        XCTAssertEqual(app.cards.cards.first?.isArriving, false, "the card takes over from the flying picture")
    }

    func testURLCommands() async throws {
        app.handle(try XCTUnwrap(URL(string: "kadraj://capture/area")))
        XCTAssertTrue(app.overlay.isOpen)
        app.overlay.cancel()
        // Nothing starts from an unknown command.
        app.handle(try XCTUnwrap(URL(string: "kadraj://delete/everything")))
        XCTAssertFalse(app.overlay.isOpen)
    }

    /// Runs the real ScreenCaptureKit code on a window of this app, which needs no permission.
    func testRealScreenCaptureOfOwnWindow() async throws {
        let window = NSWindow(contentRect: CGRect(x: 120, y: 120, width: 200, height: 160), styleMask: .borderless, backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.colorSpace = .sRGB
        window.backgroundColor = NSColor(srgbRed: 1, green: 0, blue: 0, alpha: 1)
        window.orderFrontRegardless()
        defer { window.close() }
        try await Task.sleep(for: .milliseconds(300))
        let content = try await SCShareableContent.currentProcess
        let own = try XCTUnwrap(content.windows.first { $0.windowID == window.captureID })
        let shot = try await SystemCapturer.capture(own)
        XCTAssertEqual(CGFloat(shot.image.width), 200 * shot.scale)
        let color = try XCTUnwrap(PixelSampler().color(shot.image.cgImage, x: 50, y: 50))
        XCTAssertGreaterThan(color.red, 0.95)
        XCTAssertLessThan(color.green, 0.05)
    }
}
