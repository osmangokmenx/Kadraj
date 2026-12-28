import XCTest
@testable import KadrajCore

final class PauseTimelineTests: XCTestCase {
    func testMapping() {
        var t = PauseTimeline()
        XCTAssertNil(t.media(5))
        t.begin(at: 100)
        t.pause(at: 103)
        XCTAssertNil(t.media(104))
        XCTAssertEqual(t.clampedMedia(104), 3)
        t.resume(at: 110)
        t.pause(at: 112)
        t.resume(at: 112.5)
        XCTAssertNil(t.media(99))
        XCTAssertEqual(t.media(102), 2)
        XCTAssertNil(t.media(105))
        XCTAssertEqual(t.media(111) ?? 0, 4, accuracy: 1e-9)
        XCTAssertEqual(t.media(113) ?? 0, 5.5, accuracy: 1e-9)
    }

    func testBuffersAreSplitAroundPauses() {
        var t = PauseTimeline()
        t.begin(at: 10)
        t.pause(at: 12)
        t.resume(at: 13)
        let parts = t.recordedParts(start: 9.5, duration: 4)
        XCTAssertEqual(parts.count, 2)
        XCTAssertEqual(parts[0].offset, 0.5, accuracy: 1e-9)
        XCTAssertEqual(parts[0].length, 2, accuracy: 1e-9)
        XCTAssertEqual(parts[1].offset, 3.5, accuracy: 1e-9)
        XCTAssertEqual(parts[1].media, 2, accuracy: 1e-9)
        XCTAssertTrue(t.recordedParts(start: 12.1, duration: 0.5).isEmpty)
    }

    func testPauseBeforeStartAndDoubleCalls() {
        var t = PauseTimeline()
        t.begin(at: 0)
        t.pause(at: 1)
        t.pause(at: 2)
        t.resume(at: 3)
        t.resume(at: 4)
        XCTAssertEqual(t.media(4), 2)
    }
}

final class FrameSchedulerTests: XCTestCase {
    func testScreenFramesKeepTheirTimestamps() {
        var s = FrameScheduler(framesPerSecond: 60)
        let sources: [Double] = (0..<60).map { (i: Int) -> Double in
            let jitter: Double = i % 2 == 0 ? 0 : 0.001
            return Double(i) / 60 + jitter
        }
        XCTAssertEqual(s.plan(sources: sources, until: 1, animating: { _, _ in true }).times, sources)
    }

    func testStillScreenOnlyGetsHeartbeats() {
        var s = FrameScheduler(framesPerSecond: 60)
        let plan = s.plan(sources: [0], until: 3, animating: { _, _ in false })
        XCTAssertLessThanOrEqual(plan.times.count, 7)
        XCTAssertGreaterThanOrEqual(plan.times.count, 5)
        XCTAssertEqual(plan.late, 0)
    }

    func testAnimationFillsAtTheChosenRate() {
        var s = FrameScheduler(framesPerSecond: 60)
        var times: [Double] = []
        for i in 0...60 { times += s.plan(sources: i == 0 ? [0] : [], until: Double(i) / 60, animating: { _, _ in true }).times }
        XCTAssertGreaterThanOrEqual(times.count, 59)
        for (a, b) in zip(times, times.dropFirst()) { XCTAssertEqual(b - a, 1.0 / 60, accuracy: 1e-6) }
    }

    func testFasterSourceIsCoalescedNotDropped() {
        var s = FrameScheduler(framesPerSecond: 30)
        let plan = s.plan(sources: (0..<120).map { Double($0) / 120 }, until: 1, animating: { _, _ in false })
        XCTAssertEqual(plan.times.count, 30, accuracy: 10)
        XCTAssertEqual(plan.times.count + plan.coalesced, 120)
        for (a, b) in zip(plan.times, plan.times.dropFirst()) { XCTAssertGreaterThan(b - a, 0.6 / 30) }
    }

    func testStallIsCountedAndSkipped() {
        var s = FrameScheduler(framesPerSecond: 60)
        _ = s.plan(sources: [0], until: 0, animating: { _, _ in true })
        let plan = s.plan(sources: [], until: 1, animating: { _, _ in true })
        XCTAssertGreaterThan(plan.late, 40)
        XCTAssertLessThan(plan.times.count, 10)
    }
}

func XCTAssertEqual(_ a: Int, _ b: Int, accuracy: Int, file: StaticString = #filePath, line: UInt = #line) {
    XCTAssertLessThanOrEqual(abs(a - b), accuracy, "\(a) vs \(b)", file: file, line: line)
}

final class SceneEvaluatorTests: XCTestCase {
    /// A smooth path with hand jitter, sampled at 120 Hz.
    func path(_ t: Double) -> CGPoint { CGPoint(x: 200 + 150 * sin(t * 1.7), y: 300 + 100 * cos(t * 1.1)) }
    func timeline(jitter: Double = 0) -> EventTimeline {
        var e = EventTimeline()
        for i in 0..<600 {
            let t = Double(i) / 120, p = path(t)
            e.add(PointerSample(time: t, x: p.x + (i % 2 == 0 ? jitter : -jitter), y: p.y, cursor: 0))
        }
        return e
    }

    func testSmoothingFollowsThePathWithoutLag() {
        let e = timeline(jitter: 2)
        var worst = 0.0, roughRaw = 0.0, roughSmooth = 0.0, previous: (CGPoint, CGPoint)?
        // A step that does not divide the sample rate, so the jitter cannot hide between output frames.
        let step = 1.0 / 47
        for i in 20..<210 {
            let t = Double(i) * step
            guard let smooth = SceneEvaluator.position(e, smooth: true, time: t, reach: 0.08), let raw = SceneEvaluator.rawPosition(e.pointer, at: t) else { return XCTFail("no position") }
            worst = max(worst, smooth.distance(to: path(t)))
            if let previous {
                roughRaw += abs((raw.x - previous.0.x) - (path(t).x - path(t - step).x))
                roughSmooth += abs((smooth.x - previous.1.x) - (path(t).x - path(t - step).x))
            }
            previous = (raw, smooth)
        }
        XCTAssertLessThan(worst, 1.5, "Stays on the true path, so there is no visible lag")
        XCTAssertLessThan(roughSmooth, roughRaw * 0.8)
    }

    func testClicksLandExactly() {
        var e = timeline(jitter: 3)
        for i in 1..<8 {
            let t = Double(i) * 0.5 + 0.0033, p = SceneEvaluator.rawPosition(e.pointer, at: t) ?? .zero
            e.add(ClickEvent(time: t, releaseTime: t + 0.06, x: p.x, y: p.y))
        }
        for click in e.clicks {
            for t in [click.time, click.time + 0.03, click.time + 0.06] {
                XCTAssertEqual(SceneEvaluator.position(e, smooth: true, time: t, reach: 0.08), SceneEvaluator.rawPosition(e.pointer, at: t))
            }
        }
        // The hand-over is continuous: no jump between neighbouring frames beyond the real movement.
        var last: CGPoint?
        for i in 0..<2000 {
            let p = SceneEvaluator.position(e, smooth: true, time: 0.2 + Double(i) / 500, reach: 0.08) ?? .zero
            if let last { XCTAssertLessThan(p.distance(to: last), 4) }
            last = p
        }
    }

    func testRestDoesNotDriftBeforeTheNextMove() {
        var e = EventTimeline()
        e.add(PointerSample(time: 0, x: 10, y: 10))
        e.add(PointerSample(time: 5, x: 200, y: 10))
        XCTAssertEqual(SceneEvaluator.rawPosition(e.pointer, at: 4.9), CGPoint(x: 10, y: 10))
        XCTAssertEqual(SceneEvaluator.rawPosition(e.pointer, at: 5), CGPoint(x: 200, y: 10))
    }

    func testResultOnlyDependsOnTheLookAheadWindow() {
        let full = timeline(jitter: 2), style = RecordingStyle()
        let look = SceneEvaluator.lookAhead(style, framesPerSecond: 60)
        for i in 10..<200 {
            let t = Double(i) / 50
            var known = full
            known.pointer.removeAll { $0.time > t + look }
            XCTAssertEqual(SceneEvaluator.evaluate(known, style: style, time: t), SceneEvaluator.evaluate(full, style: style, time: t))
        }
    }

    func testRippleStartsWithTheClick() {
        var e = timeline()
        e.add(ClickEvent(time: 1, releaseTime: 1.1, x: 50, y: 60, button: .right))
        let style = RecordingStyle()
        XCTAssertTrue(SceneEvaluator.evaluate(e, style: style, time: 0.999).ripples.isEmpty)
        XCTAssertEqual(SceneEvaluator.evaluate(e, style: style, time: 1).ripples, [.init(position: CGPoint(x: 50, y: 60), progress: 0, isSecondary: true)])
        XCTAssertTrue(SceneEvaluator.evaluate(e, style: style, time: 1.51).ripples.isEmpty)
        var off = style
        off.clickRipple = false
        XCTAssertTrue(SceneEvaluator.evaluate(e, style: off, time: 1.1).ripples.isEmpty)
    }

    func testPressEffect() {
        let clicks = [ClickEvent(time: 1, releaseTime: 1.01, x: 0, y: 0), ClickEvent(time: 3, x: 0, y: 0)]
        XCTAssertEqual(SceneEvaluator.pressScale(clicks, time: 0.5), 1)
        XCTAssertEqual(SceneEvaluator.pressScale(clicks, time: 1.07), 0.8, accuracy: 0.01, "A very short click still shows the full press")
        XCTAssertEqual(SceneEvaluator.pressScale(clicks, time: 1.5), 1)
        XCTAssertEqual(SceneEvaluator.pressScale(clicks, time: 20), 0.8, accuracy: 0.01, "Stays pressed while held")
    }

    func testIdlePointerFades() {
        var e = EventTimeline()
        for i in 0...10 { e.add(PointerSample(time: Double(i) / 10, x: Double(i), y: 0)) }
        e.add(PointerSample(time: 9, x: 90, y: 0))
        var style = RecordingStyle()
        style.hideIdlePointer = true
        func opacity(_ t: Double) -> Double { SceneEvaluator.evaluate(e, style: style, time: t).pointer?.opacity ?? -1 }
        XCTAssertEqual(opacity(2.5), 1)
        XCTAssertEqual(opacity(5), 0)
        XCTAssertGreaterThan(opacity(9.1), 0.8)
        style.hideIdlePointer = false
        XCTAssertEqual(opacity(5), 1)
    }

    func testKeystrokes() {
        var e = EventTimeline(), style = RecordingStyle()
        for (i, letter) in ["s", "e", "l", "a", "m"].enumerated() { e.keys.append(KeyEvent(time: 1 + Double(i) * 0.2, label: letter, isShortcut: false)) }
        for i in 0..<3 { e.keys.append(KeyEvent(time: 5 + Double(i) * 0.3, label: "⌘Z", isShortcut: true)) }
        func label(_ t: Double) -> String? { SceneEvaluator.evaluate(e, style: style, time: t).keystroke?.label }
        XCTAssertNil(label(2), "Off by default")
        style.keystrokes = .all
        XCTAssertNil(label(0.9))
        XCTAssertEqual(label(1.45), "sel")
        XCTAssertEqual(label(2), "selam")
        XCTAssertNil(label(4))
        XCTAssertEqual(label(5.7), "⌘Z ×3")
        style.keystrokes = .shortcuts
        XCTAssertNil(label(2))
        XCTAssertEqual(label(5.1), "⌘Z")
    }
}

final class RecordingDocumentTests: XCTestCase {
    func document(keys: KeystrokeMode = .all) -> RecordingDocument {
        var events = EventTimeline(), style = RecordingStyle()
        events.add(PointerSample(time: 0, x: 1, y: 2, cursor: 0))
        events.add(ClickEvent(time: 1, releaseTime: 1.2, x: 3, y: 4))
        events.keys = [KeyEvent(time: 2, label: "secret", isShortcut: false)]
        style.keystrokes = keys
        style.webcam = WebcamLayout()
        return RecordingDocument(sourceSize: CGSize(width: 640, height: 360), pixelScale: 2, framesPerSecond: 60, duration: 10, events: events, style: style, media: [.init(role: .screen, file: "screen.mov")])
    }

    func testStartsWithOneIdentitySegment() {
        let d = document()
        XCTAssertEqual(d.edits.segments.count, 1)
        XCTAssertEqual(d.edits.duration, 10)
        XCTAssertEqual(d.edits.resolve(4)?.source, 4)
        XCTAssertEqual(d.edits.resolve(4)?.viewport, .identity)
        XCTAssertNil(d.edits.resolve(10.5))
    }

    func testTimeMappingWithCutsSpeedAndZoom() throws {
        let list = EditList(segments: [
            EditSegment(sourceStart: 2, sourceDuration: 4, speed: 2),
            EditSegment(sourceStart: 8, sourceDuration: 1, speed: 0.5)
        ], zooms: [ZoomSegment(start: 8, end: 9, scale: 4, centerX: 0.25, centerY: 0.25)])
        XCTAssertEqual(list.duration, 4)
        XCTAssertEqual(try XCTUnwrap(list.resolve(1)).source, 4)
        let middle = try XCTUnwrap(list.resolve(3))
        XCTAssertEqual(middle.source, 8.5)
        XCTAssertEqual(middle.segment, 1)
        XCTAssertEqual(middle.viewport.scale, 4, accuracy: 1e-9)
        XCTAssertEqual(try XCTUnwrap(list.resolve(2.3)).viewport.scale, 2, accuracy: 1e-9, "Halfway through the move the scale is the geometric middle")
        XCTAssertEqual(middle.viewport.visible, CGRect(x: 0.125, y: 0.125, width: 0.25, height: 0.25))
        XCTAssertEqual(Viewport(scale: 2, centerX: 1, centerY: 0).visible, CGRect(x: 0.5, y: 0, width: 0.5, height: 0.5), "Never shows anything outside the content")
    }

    func testRoundTrip() throws {
        let d = document(), decoded = try RecordingDocument(data: d.encoded())
        XCTAssertEqual(decoded.events, d.events)
        XCTAssertEqual(decoded.style, d.style)
        XCTAssertEqual(decoded.edits, d.edits)
    }

    func testUnknownFieldsSurviveEditing() throws {
        var d = document()
        d.edits = EditList(segments: [EditSegment(sourceStart: 0, sourceDuration: 5), EditSegment(sourceStart: 5, sourceDuration: 5)])
        var json = try XCTUnwrap(JSONSerialization.jsonObject(with: d.encoded()) as? [String: Any])
        json["formatVersion"] = 7
        json["chapters"] = [["title": "Giriş", "time": 3]]
        var style = try XCTUnwrap(json["style"] as? [String: Any])
        style["captions"] = ["font": "x"]
        json["style"] = style
        var edits = try XCTUnwrap(json["edits"] as? [String: Any]), segments = try XCTUnwrap(edits["segments"] as? [[String: Any]])
        segments[1]["transition"] = "fade"
        edits["segments"] = segments
        json["edits"] = edits

        var loaded = try RecordingDocument(data: JSONSerialization.data(withJSONObject: json))
        // Edit with today's version: swap the segments, change the style, turn the webcam off.
        loaded.edits.segments.reverse()
        loaded.style.pointerSize = 2
        loaded.style.webcam = nil
        let saved = try XCTUnwrap(JSONSerialization.jsonObject(with: loaded.encoded()) as? [String: Any])
        XCTAssertEqual((saved["chapters"] as? [[String: Any]])?.first?["title"] as? String, "Giriş")
        let savedStyle = try XCTUnwrap(saved["style"] as? [String: Any])
        XCTAssertNotNil(savedStyle["captions"])
        XCTAssertEqual(savedStyle["pointerSize"] as? Double, 2)
        XCTAssertNil(savedStyle["webcam"], "Something removed on purpose must not come back")
        let savedSegments = try XCTUnwrap((saved["edits"] as? [String: Any])?["segments"] as? [[String: Any]])
        XCTAssertEqual(savedSegments[0]["transition"] as? String, "fade", "Extra fields follow their segment")
        XCTAssertNil(savedSegments[1]["transition"])
    }

    func testNewerReaderRequirementIsRefused() throws {
        var json = try XCTUnwrap(JSONSerialization.jsonObject(with: document().encoded()) as? [String: Any])
        json["minimumReader"] = 9
        XCTAssertThrowsError(try RecordingDocument(data: JSONSerialization.data(withJSONObject: json))) { XCTAssertEqual($0 as? KadrajError, .projectTooNew(version: 9)) }
        XCTAssertThrowsError(try RecordingDocument(data: Data("{}".utf8)))
    }

    func testTypedTextIsNotStoredUnlessKeystrokesWereShown() throws {
        XCTAssertFalse(try XCTUnwrap(String(data: document(keys: .off).encoded(), encoding: .utf8)).contains("secret"))
        XCTAssertTrue(try XCTUnwrap(String(data: document(keys: .all).encoded(), encoding: .utf8)).contains("secret"))
    }
}

final class RecordingGeometryTests: XCTestCase {
    func testNativeAndLimited() {
        let native = RecordingGeometry(sourceSize: CGSize(width: 1512, height: 982), displayScale: 2, resolution: .native, codec: .hevc, framing: nil)
        XCTAssertEqual(native.outputPixels, CGSize(width: 3024, height: 1964))
        XCTAssertEqual(native.scale, 2)
        let hd = RecordingGeometry(sourceSize: CGSize(width: 1512, height: 982), displayScale: 2, resolution: .fullHD, codec: .hevc, framing: nil)
        XCTAssertLessThanOrEqual(hd.outputPixels.height, 1082)
        let portrait = RecordingGeometry(sourceSize: CGSize(width: 600, height: 1200), displayScale: 2, resolution: .hd, codec: .hevc, framing: nil)
        XCTAssertEqual(portrait.outputPixels, CGSize(width: 720, height: 1440))
        XCTAssertEqual(RecordingGeometry(sourceSize: CGSize(width: 200, height: 100), displayScale: 1, resolution: .uhd, codec: .hevc, framing: nil).outputPixels, CGSize(width: 200, height: 100), "Never enlarges")
    }

    func testAlwaysEvenAndWithinCodecLimits() {
        for width in stride(from: 101.0, to: 3000, by: 377) {
            for framing in [nil, BackgroundStyle(padding: 33, aspect: .wide16x9)] {
                let g = RecordingGeometry(sourceSize: CGSize(width: width, height: 777), displayScale: 2, resolution: .native, codec: .h264, framing: framing)
                for value in [g.outputPixels.width, g.outputPixels.height, g.contentPixels.width, g.contentPixels.height] { XCTAssertEqual(value.truncatingRemainder(dividingBy: 2), 0) }
                XCTAssertLessThanOrEqual(g.outputPixels.width, 4098)
                XCTAssertTrue(CGRect(origin: .zero, size: g.outputPixels).contains(g.contentRect))
            }
        }
    }

    func testBitRateGrowsWithAreaAndRate() {
        func rate(_ w: CGFloat, _ fps: Double, _ q: VideoQuality = .high) -> Int { RecordingGeometry.bitRate(size: CGSize(width: w, height: w * 0.6), framesPerSecond: fps, codec: .hevc, quality: q) }
        XCTAssertGreaterThan(rate(3000, 60), rate(3000, 30))
        XCTAssertGreaterThan(rate(3000, 60), rate(1500, 60))
        XCTAssertGreaterThan(rate(3000, 60), rate(3000, 60, .compact))
    }

    func testWebcamStaysInside() {
        for shape in WebcamShape.allCases {
            for (x, y) in [(0.0, 0.0), (1, 1), (0.5, 0.5)] {
                let rect = WebcamLayout(shape: shape, size: 0.4, x: x, y: y).rect(in: CGSize(width: 1000, height: 500))
                XCTAssertTrue(CGRect(x: 0, y: 0, width: 1000, height: 500).contains(rect))
            }
        }
    }
}
