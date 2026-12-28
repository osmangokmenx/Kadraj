import XCTest
@testable import KadrajCore

final class StitchingTests: TemporaryFolderTestCase {
    let width = 420, height = 360

    /// What a scrolling window shows at `offset`, with optional sticky bars and noise.
    func frame(_ page: CGImage, offset: Int, header: Int = 0, footer: Int = 0, noise: Int = 0, blink: Bool = false) throws -> SendableImage {
        let bitmap = try Bitmap(image: XCTUnwrap(page.cropping(to: CGRect(x: 0, y: offset, width: width, height: height))))
        let context = bitmap.context
        if header > 0 {
            context.setFillColor(CGColor(srgbRed: 0.1, green: 0.2, blue: 0.5, alpha: 1))
            context.fill(CGRect(x: 0, y: height - header, width: width, height: header))
            context.setFillColor(CGColor(gray: 1, alpha: 1))
            context.fill(CGRect(x: 20, y: height - header + 10, width: 120, height: 8))
        }
        if footer > 0 {
            context.setFillColor(CGColor(srgbRed: 0.6, green: 0.2, blue: 0.1, alpha: 1))
            context.fill(CGRect(x: 0, y: 0, width: width, height: footer))
        }
        if blink {
            context.setFillColor(CGColor(gray: 0, alpha: 1))
            context.fill(CGRect(x: 200, y: 150, width: 2, height: 16))
        }
        if noise > 0 {
            var state = UInt32(offset &* 7919 &+ 17)
            for y in 0..<height {
                let row = bitmap.row(y)
                for i in 0..<(width * 4) where i % 4 != 3 {
                    state = state &* 1_664_525 &+ 1_013_904_223
                    row[i] = UInt8((Int(row[i]) + Int(state >> 24) % (noise * 2 + 1) - noise).clamped(to: 0...255))
                }
            }
        }
        return SendableImage(try bitmap.makeImage())
    }

    func stitch(_ frames: [SendableImage], axis: ScrollAxis = .vertical, limit: Int = 60_000) async throws -> (CGImage, [StitchUpdate]) {
        let stitcher = ScrollStitcher(axis: axis, maximumLength: limit, directory: folder)
        var updates: [StitchUpdate] = []
        for frame in frames { updates.append(try await stitcher.add(frame)) }
        return (try await stitcher.result().cgImage, updates)
    }

    func expectPage(_ result: CGImage, _ page: CGImage, _ range: Range<Int>, tolerance: Double = 0, file: StaticString = #filePath, line: UInt = #line) throws {
        XCTAssertEqual(result.height, range.count, file: file, line: line)
        let expected = try XCTUnwrap(page.cropping(to: CGRect(x: 0, y: range.lowerBound, width: width, height: range.count)))
        XCTAssertLessThanOrEqual(try difference(result, expected), tolerance, file: file, line: line)
    }

    func testVariableSpeed() async throws {
        let page = try Synthetic.page(width: width, height: 2400)
        let offsets = [0, 3, 40, 41, 200, 420, 660, 661, 900, 1100]
        let (result, _) = try await stitch(offsets.map { try frame(page, offset: $0) })
        try expectPage(result, page, 0..<1460)
    }

    func testStickyHeaderAndFooter() async throws {
        let page = try Synthetic.page(width: width, height: 2400)
        let offsets = [0, 90, 210, 330, 500]
        let (result, _) = try await stitch(offsets.map { try frame(page, offset: $0, header: 44, footer: 30) })
        XCTAssertEqual(result.height, 500 + height)
        keepImage(result, as: "stitch-sticky.png")
        let inner = CGRect(x: 0, y: 44, width: width, height: 500 + height - 74)
        XCTAssertEqual(try difference(XCTUnwrap(result.cropping(to: inner)), XCTUnwrap(page.cropping(to: inner))), 0, "The bars appear once, at the ends")
        let bottom = try Bitmap(image: result)
        XCTAssertEqual(bottom.color(x: 5, y: result.height - 5).red, 0.6, accuracy: 0.02)
        XCTAssertEqual(bottom.color(x: 5, y: 2).blue, 0.5, accuracy: 0.02)
    }

    func testRepeatedRows() async throws {
        let page = try Synthetic.page(width: width, height: 2400, repeated: true)
        let offsets = [0, 34, 102, 170, 272, 340, 500]
        let (result, _) = try await stitch(offsets.map { try frame(page, offset: $0) })
        try expectPage(result, page, 0..<860)
    }

    func testNoise() async throws {
        let page = try Synthetic.page(width: width, height: 2000)
        let (result, _) = try await stitch([0, 60, 170, 300, 480].map { try frame(page, offset: $0, noise: 5) })
        try expectPage(result, page, 0..<840, tolerance: 4)
    }

    func testReversalDoesNotDuplicate() async throws {
        let page = try Synthetic.page(width: width, height: 2000)
        let (result, updates) = try await stitch([0, 150, 300, 180, 60, 200, 380].map { try frame(page, offset: $0) })
        try expectPage(result, page, 0..<740)
        XCTAssertEqual(updates[4].status, .revisiting)
    }

    func testScrollingUpFromTheMiddlePrepends() async throws {
        let page = try Synthetic.page(width: width, height: 2000)
        let (result, _) = try await stitch([600, 480, 300, 420, 650, 760].map { try frame(page, offset: $0, header: 40) })
        XCTAssertEqual(result.height, 460 + height)
        let inner = CGRect(x: 0, y: 340, width: width, height: 460 + height - 40)
        XCTAssertEqual(try difference(XCTUnwrap(result.cropping(to: CGRect(x: 0, y: 40, width: width, height: Int(inner.height)))), XCTUnwrap(page.cropping(to: inner))), 0)
    }

    func testTinyOverlap() async throws {
        let page = try Synthetic.page(width: width, height: 2000)
        let (result, _) = try await stitch([0, height - 70, 2 * (height - 70)].map { try frame(page, offset: $0) })
        try expectPage(result, page, 0..<(2 * (height - 70) + height))
    }

    func testLostMatchIsReportedAndRecovers() async throws {
        let page = try Synthetic.page(width: width, height: 4000)
        let (result, updates) = try await stitch([0, 120, 240, 2500, 300, 420].map { try frame(page, offset: $0) })
        XCTAssertEqual(updates[3].status, .lost)
        XCTAssertNotEqual(updates[4].status, .lost)
        try expectPage(result, page, 0..<780)
    }

    func testBlinkingCaretIsHarmless() async throws {
        let page = try Synthetic.page(width: width, height: 2000)
        let frames = try [0, 0, 100, 220].enumerated().map { try frame(page, offset: $1, blink: $0 % 2 == 1) }
        let (result, _) = try await stitch(frames)
        XCTAssertEqual(result.height, 580)
    }

    func testNoMovementReturnsTheFrame() async throws {
        let page = try Synthetic.page(width: width, height: 1000)
        let (result, updates) = try await stitch([0, 0, 0].map { try frame(page, offset: $0) })
        XCTAssertEqual(updates.last?.status, .still)
        try expectPage(result, page, 0..<height)
    }

    func testHorizontal() async throws {
        let page = try Synthetic.image(2000, height) { context in
            context.setFillColor(CGColor(gray: 1, alpha: 1))
            context.fill(CGRect(x: 0, y: 0, width: 2000, height: height))
            for i in 0..<40 { for j in 0..<8 { Synthetic.text("\((i * 31 + j * 17) % 97)", at: CGPoint(x: i * 50 + j, y: j * 44 + 4), size: 18, in: context) } }
        }
        let frames = try [0, 70, 200, 390].map { SendableImage(try XCTUnwrap(page.cropping(to: CGRect(x: $0, y: 0, width: width, height: height)))) }
        let (result, _) = try await stitch(frames, axis: .horizontal)
        XCTAssertEqual(result.width, 390 + width)
        XCTAssertEqual(try difference(result, XCTUnwrap(page.cropping(to: CGRect(x: 0, y: 0, width: 390 + width, height: height)))), 0)
    }

    func testLimitStopsGrowth() async throws {
        let page = try Synthetic.page(width: width, height: 4000)
        let (result, updates) = try await stitch(stride(from: 0, to: 3000, by: 200).map { try frame(page, offset: $0) }, limit: 1000)
        XCTAssertEqual(updates.last?.status, .limitReached)
        XCTAssertLessThan(result.height, 1000 + height)
    }

    func testPreviewFollowsTheResult() async throws {
        let page = try Synthetic.page(width: width, height: 2400)
        let stitcher = ScrollStitcher(directory: folder)
        for offset in [300, 200, 420, 600] { _ = try await stitcher.add(frame(page, offset: offset)) }
        let maybePreview = await stitcher.previewImage()
        let preview = try XCTUnwrap(maybePreview)
        let full = try await stitcher.result()
        XCTAssertEqual(Double(preview.height) / Double(preview.width), Double(full.height) / Double(full.width), accuracy: 0.05)
        keepImage(preview.cgImage, as: "stitch-preview.png")
        XCTAssertLessThan(try difference(preview.cgImage, full.cgImage.resized(to: preview.size)), 18)
    }

    func testTemporaryFilesAreRemoved() async throws {
        let page = try Synthetic.page(width: width, height: 1200)
        do {
            let (result, _) = try await stitch([0, 100, 200].map { try frame(page, offset: $0) })
            XCTAssertEqual(result.height, 560)
        }
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: folder.path).filter { $0.contains("strips") }, [])
    }

    func testTransposeIsItsOwnInverse() throws {
        let page = try Synthetic.page(width: 133, height: 77)
        let bitmap = try Bitmap(image: page)
        let twice = try ScrollStitcher.transposed(ScrollStitcher.transposed(bitmap))
        XCTAssertEqual(difference(bitmap, twice), 0)
    }
}
