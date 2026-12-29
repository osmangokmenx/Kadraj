import AppKit
import KadrajCore
import XCTest
@testable import Kadraj

// Set in setUp and released in tearDown, as XCTest intends.
// swiftlint:disable implicitly_unwrapped_optional

/// Drives the real canvas with the same calls the mouse and keyboard make.
@MainActor
final class EditorTests: XCTestCase {
    private var model: EditorModel!
    private var scroll: CanvasScrollView!
    private var canvas: EditorCanvas { scroll.canvas }
    private var window: NSWindow!

    override func setUp() async throws {
        // The same size on every Mac, whatever display it has.
        let picture = SendableImage(try SyntheticDesktop.windowImage(0, size: CGSize(width: 818, height: 628), scale: 2)), images = ImageStore(), id = images.add(picture.cgImage)
        TestApp.shared.settings.value.editor = EditorSettings()
        model = EditorModel(document: AnnotationDocument(baseImage: id, baseSize: picture.size, scale: 2), images: images, name: "Test", url: nil, app: TestApp.shared)
        scroll = CanvasScrollView(model: model)
        window = NSWindow(contentRect: CGRect(x: 0, y: 0, width: 900, height: 700), styleMask: .borderless, backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.contentView = scroll
        scroll.layoutSubtreeIfNeeded()
    }

    override func tearDown() async throws {
        window.close()
        window = nil
        scroll = nil
        model = nil
    }

    private func draw(_ tool: EditorTool, from a: CGPoint = CGPoint(x: 100, y: 100), to b: CGPoint = CGPoint(x: 300, y: 220), flags: NSEvent.ModifierFlags = []) {
        model.tool = tool
        canvas.press(at: a, flags: flags)
        for step in 1...8 { canvas.dragged(to: CGPoint(x: a.x + (b.x - a.x) * CGFloat(step) / 8, y: a.y + (b.y - a.y) * CGFloat(step) / 8), flags: flags) }
        canvas.release()
    }

    func testEveryDrawingToolAddsOneItemAndOneUndoStep() {
        for tool in EditorTool.allCases where ![.select, .crop, .text].contains(tool) {
            let before = model.document
            draw(tool)
            XCTAssertEqual(model.document.items.count, before.items.count + 1, "\(tool)")
            XCTAssertEqual(model.document.items.last.map(EditorTool.init), tool)
            model.undo()
            XCTAssertEqual(model.document, before, "\(tool)")
            model.redo()
        }
        XCTAssertNoThrow(try model.renderer.render(model.document))
    }

    func testShiftConstrainsAndClickDoesNotDraw() throws {
        draw(.rectangle, flags: .shift)
        let frame = try XCTUnwrap(model.document.items.last).frame
        XCTAssertEqual(frame.width, frame.height, accuracy: 0.01)
        let count = model.document.items.count
        model.tool = .rectangle
        canvas.press(at: CGPoint(x: 600, y: 700))
        canvas.release()
        XCTAssertEqual(model.document.items.count, count)
    }

    func testMoveDuplicateResizeAndRotate() throws {
        draw(.filledRectangle)
        model.tool = .select
        let id = try XCTUnwrap(model.document.items.last).id
        canvas.press(at: CGPoint(x: 200, y: 160))
        canvas.dragged(to: CGPoint(x: 250, y: 190), flags: .command)
        canvas.release()
        XCTAssertEqual(model.document[id]?.frame, CGRect(x: 150, y: 130, width: 200, height: 120))
        // ⌥ leaves the original and moves a copy.
        canvas.press(at: CGPoint(x: 250, y: 190), flags: .option)
        canvas.dragged(to: CGPoint(x: 450, y: 390), flags: [.option, .command])
        canvas.release()
        XCTAssertEqual(model.document.items.count, 2)
        XCTAssertEqual(model.document[id]?.frame, CGRect(x: 150, y: 130, width: 200, height: 120))
        let copy = try XCTUnwrap(model.selectedItems.first)
        XCTAssertEqual(copy.frame.origin, CGPoint(x: 350, y: 330))
        // Bottom right handle.
        canvas.press(at: CGPoint(x: 550, y: 450))
        canvas.dragged(to: CGPoint(x: 650, y: 500))
        canvas.release()
        XCTAssertEqual(model.document[copy.id]?.frame.size, CGSize(width: 300, height: 170))
        model.undo()
        XCTAssertEqual(model.document[copy.id]?.frame.size, CGSize(width: 200, height: 120))
    }

    func testArrowBend() throws {
        draw(.arrow, from: CGPoint(x: 100, y: 400), to: CGPoint(x: 500, y: 400))
        canvas.press(at: CGPoint(x: 300, y: 400))
        canvas.dragged(to: CGPoint(x: 300, y: 300))
        canvas.release()
        guard case .arrow(let segment)? = model.document.items.last?.shape else { return XCTFail("no arrow") }
        XCTAssertEqual(segment.bend, CGPoint(x: 300, y: 300))
        XCTAssertEqual(segment.start, CGPoint(x: 100, y: 400))
    }

    func testInlineTextWithTurkishAndEmptyTextDisappears() throws {
        model.tool = .text
        canvas.press(at: CGPoint(x: 200, y: 300))
        let editor = try XCTUnwrap(canvas.subviews.compactMap { $0 as? NSTextView }.first)
        editor.insertText("Iğdır’da şöyle çay", replacementRange: NSRange(location: NSNotFound, length: 0))
        // An unfinished input-method composition keeps working.
        editor.setMarkedText("ğ", selectedRange: NSRange(location: 1, length: 0), replacementRange: NSRange(location: NSNotFound, length: 0))
        XCTAssertTrue(editor.hasMarkedText())
        editor.insertText("ü", replacementRange: NSRange(location: NSNotFound, length: 0))
        canvas.endEditing(commit: true)
        guard case .text(let content)? = model.document.items.last?.shape else { return XCTFail("no text") }
        XCTAssertEqual(content.string, "Iğdır’da şöyle çayü")
        XCTAssertTrue(canvas.subviews.isEmpty)
        let before = model.document
        model.selection = []
        model.tool = .arrow
        model.tool = .text
        canvas.press(at: CGPoint(x: 600, y: 700))
        canvas.endEditing(commit: true)
        XCTAssertEqual(model.document, before)
    }

    func testEveryToolBelongsToOneButton() {
        let tools = EditorTool.groups.joined().flatMap(\.tools)
        XCTAssertEqual(tools.count, EditorTool.allCases.count)
        XCTAssertEqual(Set(tools), Set(EditorTool.allCases))
        XCTAssertTrue(tools.allSatisfy { $0.family.tools.contains($0) })
    }

    func testCropAndCanvasExpansion() {
        model.tool = .crop
        let canvasRect = model.document.canvas
        canvas.press(at: CGPoint(x: canvasRect.maxX, y: canvasRect.maxY))
        canvas.dragged(to: CGPoint(x: canvasRect.maxX + 60, y: canvasRect.maxY + 40))
        canvas.release()
        model.applyCrop()
        XCTAssertEqual(model.document.canvas.size, CGSize(width: canvasRect.width + 60, height: canvasRect.height + 40))
        XCTAssertEqual(model.tool, .select)
        model.undo()
        XCTAssertEqual(model.document.canvas, canvasRect)
    }

    func testMarqueeKeyboardAndZOrder() throws {
        draw(.rectangle, from: CGPoint(x: 100, y: 100), to: CGPoint(x: 200, y: 200))
        draw(.ellipse, from: CGPoint(x: 300, y: 100), to: CGPoint(x: 400, y: 200))
        model.tool = .select
        canvas.press(at: CGPoint(x: 40, y: 40))
        canvas.dragged(to: CGPoint(x: 450, y: 260))
        canvas.release()
        XCTAssertEqual(model.selection.count, 2)
        func key(_ code: UInt16, _ characters: String) throws -> NSEvent {
            try XCTUnwrap(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [], timestamp: 0, windowNumber: 0, context: nil, characters: characters, charactersIgnoringModifiers: characters, isARepeat: false, keyCode: code))
        }
        let frame = try XCTUnwrap(model.document.items.first).frame
        canvas.keyDown(with: try key(124, "\u{F703}"))
        XCTAssertEqual(model.document.items.first?.frame.minX, frame.minX + 2, "one point is two pixels")
        canvas.keyDown(with: try key(51, "\u{7F}"))
        XCTAssertTrue(model.document.items.isEmpty)
        canvas.keyDown(with: try key(0, "a"))
        XCTAssertEqual(model.tool, .arrow)
    }

    func testBackgroundChangesOutputSize() throws {
        model.setBackground { $0.fill = .gradient("ember") }
        let layout = try XCTUnwrap(model.document.background).layout(content: model.document.canvas.size, scale: 2)
        let output = try model.renderer.render(model.document)
        XCTAssertEqual(CGSize(width: output.width, height: output.height), layout.size)
        model.removeBackground()
        XCTAssertNil(model.document.background)
    }

    /// Dragging an item over a large picture has to stay far below one frame.
    func testDragPerformance() throws {
        for index in 0..<20 { draw(.arrow, from: CGPoint(x: 100, y: 60 + CGFloat(index) * 40), to: CGPoint(x: 600, y: 80 + CGFloat(index) * 40)) }
        model.tool = .select
        canvas.press(at: CGPoint(x: 220, y: 65))
        XCTAssertFalse(model.selection.isEmpty)
        var times: [Double] = []
        for step in 0..<240 {
            let start = ProcessInfo.processInfo.systemUptime
            canvas.dragged(to: CGPoint(x: 220 + CGFloat(step), y: 65 + CGFloat(step % 50)))
            times.append(ProcessInfo.processInfo.systemUptime - start)
        }
        canvas.release()
        times.sort()
        print(String(format: "MEASURED canvas drag step: median %.2f ms, p95 %.2f ms, worst %.2f ms", times[120] * 1000, times[228] * 1000, times[239] * 1000))
        // Shared build machines are too uneven to judge speed.
        if ProcessInfo.processInfo.environment["CI"] == nil { XCTAssertLessThan(times[228], 0.0083) }
    }
}
// swiftlint:enable implicitly_unwrapped_optional
