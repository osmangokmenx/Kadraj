import XCTest
@testable import KadrajCore

final class AnnotationTests: XCTestCase {
    func document(_ items: [Annotation] = []) -> AnnotationDocument {
        var d = AnnotationDocument(baseImage: UUID(), baseSize: CGSize(width: 800, height: 600), scale: 2)
        items.forEach { d.append($0) }
        return d
    }
    func box(_ x: CGFloat, _ y: CGFloat, _ w: CGFloat = 100, _ h: CGFloat = 50, filled: Bool = true) -> Annotation {
        Annotation(shape: .rectangle(CGRect(x: x, y: y, width: w, height: h), filled: filled))
    }
    func counter(_ x: CGFloat) -> Annotation { Annotation(shape: .counter(center: CGPoint(x: x, y: 50), radius: 20, order: 0)) }
    func orders(_ d: AnnotationDocument) -> [Int] { d.items.compactMap { if case .counter(_, _, let o) = $0.shape { o } else { nil } } }

    func testHitTestingShapes() {
        XCTAssertTrue(box(0, 0).hitTest(CGPoint(x: 50, y: 25), tolerance: 2))
        XCTAssertFalse(box(0, 0, 200, 200, filled: false).hitTest(CGPoint(x: 100, y: 100), tolerance: 2), "Hollow rectangles are only hit on the stroke")
        XCTAssertTrue(box(0, 0, 200, 200, filled: false).hitTest(CGPoint(x: 2, y: 100), tolerance: 2))
        let ellipse = Annotation(shape: .ellipse(CGRect(x: 0, y: 0, width: 200, height: 100)))
        XCTAssertTrue(ellipse.hitTest(CGPoint(x: 200, y: 50), tolerance: 2))
        XCTAssertFalse(ellipse.hitTest(CGPoint(x: 100, y: 50), tolerance: 2))
        let curve = Annotation(shape: .line(Segment(start: .zero, end: CGPoint(x: 200, y: 0), bend: CGPoint(x: 100, y: 80))))
        XCTAssertTrue(curve.hitTest(CGPoint(x: 100, y: 80), tolerance: 2))
        XCTAssertFalse(curve.hitTest(CGPoint(x: 100, y: 0), tolerance: 2))
    }

    func testRotatedHitTest() {
        var item = box(100, 100, 200, 20)
        item.rotation = .pi / 2
        XCTAssertTrue(item.hitTest(CGPoint(x: 200, y: 30), tolerance: 0))
        XCTAssertFalse(item.hitTest(CGPoint(x: 110, y: 110), tolerance: 0))
        XCTAssertEqual(item.visibleFrame.width, 20, accuracy: 0.01)
    }

    func testTopItemPrefersFrontAndSkipsSpotlight() {
        var spot = Annotation(shape: .spotlight(CGRect(x: 0, y: 0, width: 500, height: 500), ellipse: false))
        spot.id = UUID()
        let d = document([box(0, 0), box(20, 10), spot])
        XCTAssertEqual(d.topItem(at: CGPoint(x: 50, y: 25), tolerance: 0)?.id, d.items[1].id)
        XCTAssertEqual(d.topItem(at: CGPoint(x: 400, y: 400), tolerance: 0)?.id, spot.id)
    }

    func testResizeKeepsOppositeCorner() {
        let item = box(100, 100, 100, 50)
        XCTAssertEqual(item.frame(dragging: .topLeft, to: CGPoint(x: 80, y: 90), keepAspect: false), CGRect(x: 80, y: 90, width: 120, height: 60))
        let kept = item.frame(dragging: .bottomRight, to: CGPoint(x: 300, y: 160), keepAspect: true)
        XCTAssertEqual(kept, CGRect(x: 100, y: 100, width: 200, height: 100))
        XCTAssertEqual(item.frame(dragging: .right, to: CGPoint(x: 220, y: 0), keepAspect: false, fromCenter: true), CGRect(x: 80, y: 100, width: 140, height: 50))
    }

    func testRotatedResizeKeepsAnchorOnScreen() {
        var item = box(100, 100, 100, 50)
        item.rotation = 0.6
        let before = CGPoint(x: 100, y: 100).rotated(by: 0.6, around: item.frame.center)
        let frame = item.frame(dragging: .bottomRight, to: CGPoint(x: 260, y: 240), keepAspect: false)
        let after = frame.origin.rotated(by: 0.6, around: frame.center)
        XCTAssertEqual(before.x, after.x, accuracy: 0.001)
        XCTAssertEqual(before.y, after.y, accuracy: 0.001)
    }

    func testCannotResizeThroughZero() {
        let frame = box(100, 100, 100, 50).frame(dragging: .right, to: CGPoint(x: 0, y: 0), keepAspect: false)
        XCTAssertGreaterThanOrEqual(frame.width, 1)
    }

    func testSetFrameScalesPoints() {
        var pencil = Annotation(shape: .pencil([.zero, CGPoint(x: 10, y: 20)]))
        pencil.setFrame(CGRect(x: 100, y: 100, width: 20, height: 60))
        XCTAssertEqual(pencil.shape, .pencil([CGPoint(x: 100, y: 100), CGPoint(x: 120, y: 160)]))
    }

    func testCurvePassesThroughBend() {
        let bend = CGPoint(x: 80, y: 90), segment = Segment(start: .zero, end: CGPoint(x: 200, y: 0), bend: bend)
        XCTAssertEqual(segment.point(at: 0.5).distance(to: bend), 0, accuracy: 0.0001)
    }

    func testCountersRenumberAfterDeletionAndIgnoreZOrder() {
        var d = document([counter(10), counter(60), counter(110)])
        XCTAssertEqual(orders(d), [0, 1, 2])
        d.reorder([d.items[2].id], .back)
        XCTAssertEqual(orders(d), [2, 0, 1])
        d.remove([d.items[1].id])
        XCTAssertEqual(orders(d), [1, 0])
        d.append(counter(200))
        XCTAssertEqual(orders(d), [1, 0, 2])
    }

    func testCounterLabels() {
        var d = document()
        XCTAssertEqual(d.counterLabel(order: 3, format: .number), "4")
        XCTAssertEqual(d.counterLabel(order: 0, format: .letter), "A")
        XCTAssertEqual(d.counterLabel(order: 27, format: .letter), "AB")
        XCTAssertEqual(d.counterLabel(order: 13, format: .roman), "XIV")
        d.counterStart = 5
        XCTAssertEqual(d.counterLabel(order: 0, format: .number), "5")
    }

    func testReorder() {
        var d = document([box(0, 0), box(1, 0), box(2, 0), box(3, 0)])
        let ids = d.items.map(\.id)
        d.reorder([ids[0], ids[1]], .forward)
        XCTAssertEqual(d.items.map(\.id), [ids[2], ids[0], ids[1], ids[3]])
        d.reorder([ids[0], ids[1]], .backward)
        XCTAssertEqual(d.items.map(\.id), ids)
        d.reorder([ids[1]], .front)
        XCTAssertEqual(d.items.last?.id, ids[1])
    }

    func testAddingImagesGrowsTheCanvas() {
        var d = document()
        d.addImage(UUID(), size: CGSize(width: 300, height: 700), at: nil)
        XCTAssertEqual(d.canvas, CGRect(x: 0, y: 0, width: 1100, height: 700))
        d.addImage(UUID(), size: CGSize(width: 100, height: 100), at: CGPoint(x: 0, y: 0))
        XCTAssertEqual(d.canvas, CGRect(x: -50, y: -50, width: 1150, height: 750))
        XCTAssertEqual(d.imageIDs.count, 3)
    }

    func testDuplicateGetsNewIdentity() {
        var d = document([box(0, 0)])
        let copies = d.insertCopies(of: d.items, offset: CGVector(dx: 10, dy: 10))
        XCTAssertEqual(d.items.count, 2)
        XCTAssertNotEqual(copies[0], d.items[0].id)
        XCTAssertEqual(d.items[1].frame.origin, CGPoint(x: 10, y: 10))
    }

    // MARK: Undo

    func testUndoRedo() {
        var h = DocumentHistory(document())
        h.perform { $0.append(self.box(0, 0)) }
        h.perform { $0.append(self.box(5, 0)) }
        h.undo()
        XCTAssertEqual(h.current.items.count, 1)
        h.redo()
        XCTAssertEqual(h.current.items.count, 2)
        h.undo()
        h.perform { $0.counterStart = 4 }
        XCTAssertFalse(h.canRedo)
        XCTAssertTrue(h.hasUnsavedChanges)
    }

    func testGestureIsOneStepAndCanBeCancelled() {
        var h = DocumentHistory(document([box(0, 0)]))
        let id = h.current.items[0].id
        h.beginGesture()
        for _ in 0..<50 { h.perform { $0.update(id) { $0.translate(by: CGVector(dx: 1, dy: 0)) } } }
        h.endGesture()
        XCTAssertEqual(h.current[id]?.frame.minX, 50)
        h.undo()
        XCTAssertEqual(h.current[id]?.frame.minX, 0)
        XCTAssertFalse(h.canUndo)
        h.beginGesture()
        h.perform { $0.remove([id]) }
        h.cancelGesture()
        XCTAssertNotNil(h.current[id])
    }

    func testNoChangeMakesNoStep() {
        var h = DocumentHistory(document())
        h.perform { _ in }
        XCTAssertFalse(h.canUndo)
    }

    func testUndoLimitAndReachableImages() {
        var h = DocumentHistory(document(), limit: 3)
        let image = UUID()
        h.perform { $0.addImage(image, size: CGSize(width: 10, height: 10), at: .zero) }
        h.undo()
        XCTAssertTrue(h.reachableImages.contains(image), "Redo still needs it")
        for i in 0..<10 { h.perform { $0.counterStart = i + 10 } }
        XCTAssertFalse(h.reachableImages.contains(image))
        for _ in 0..<10 { h.undo() }
        XCTAssertEqual(h.current.counterStart, 16)
    }

    // MARK: Strokes

    func testSmoothingKeepsEndsAndRemovesJitter() {
        let noisy = (0...200).map { CGPoint(x: Double($0), y: 50 + ($0 % 2 == 0 ? 1.0 : -1.0)) }
        let smooth = StrokeSmoothing.smooth(noisy, tolerance: 3)
        XCTAssertEqual(smooth.first, noisy.first)
        XCTAssertEqual(smooth.last, noisy.last)
        XCTAssertLessThan(smooth.count, 60)
        XCTAssertLessThan(smooth.dropFirst(3).dropLast(3).map { abs($0.y - 50) }.max() ?? 0, 1)
    }

    func testVeryLongStroke() {
        let points = (0..<50_000).map { CGPoint(x: Double($0) * 0.5, y: sin(Double($0) / 40) * 200) }
        XCTAssertLessThan(StrokeSmoothing.smooth(points, tolerance: 2).count, 10_000)
    }

    func testHighlighterSnapsToLines() {
        let lines = [CGRect(x: 50, y: 100, width: 400, height: 20), CGRect(x: 50, y: 140, width: 300, height: 20), CGRect(x: 50, y: 300, width: 300, height: 20)]
        let stroke = [CGPoint(x: 55, y: 111), CGPoint(x: 250, y: 114)]
        let result = StrokeSmoothing.snapToLines(stroke, lines: lines, width: 18)
        XCTAssertEqual(result.count, 1)
        XCTAssertLessThanOrEqual(result[0].minX, 50)
        XCTAssertEqual(result[0].maxX, 251.6, accuracy: 2)
        XCTAssertTrue(StrokeSmoothing.snapToLines([CGPoint(x: 0, y: 220), CGPoint(x: 200, y: 220)], lines: lines, width: 18).isEmpty)
    }
}
