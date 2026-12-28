import CoreGraphics
import Foundation

public enum ScrollAxis: String, Codable, CaseIterable, Sendable { case vertical, horizontal }

public struct StitchUpdate: Sendable, Equatable {
    public enum Status: Sendable, Equatable {
        case started
        case still
        case extended(rows: Int)
        /// Scrolled back over content that is already captured.
        case revisiting
        /// Too fast or too different; scrolling back a little recovers.
        case lost
        case limitReached
    }

    public var status: Status
    /// Length of the stitched result so far, in pixels.
    public var length: Int
    /// Position of the current frame inside the result, in pixels.
    public var position: Int
}

/// Joins the frames of a scrolling area into one long picture.
///
/// Rows that stay in place while the rest moves are treated as sticky headers and footers: the header is taken from the
/// topmost frame, the footer from the bottommost one, and only the moving part is appended in between.
public actor ScrollStitcher {
    public let axis: ScrollAxis
    public let maximumLength: Int
    private let directory: URL
    private var store: StripStore?
    private var first: Bitmap?
    /// Frames that reach furthest up and down. Their edges supply the header and footer, so the seams always line up.
    private var topFrame: Bitmap?
    private var bottomFrame: Bitmap?
    private var previous: FrameSignature?
    private var canvas = FrameSignature()
    /// Absolute position of the current frame; the first frame is at 0.
    private var position = 0
    private var contentTop = 0
    private var contentBottom = 0
    private var headerRows = 0
    private var footerRows = 0
    private var started = false
    private var velocity = 0
    private var isLost = false
    private var isFinished = false
    private var preview: Bitmap?
    private var previewRows = 0
    private let previewWidth = 200

    public init(axis: ScrollAxis = .vertical, maximumLength: Int = 60_000, directory: URL = FileManager.default.temporaryDirectory.appending(path: "Kadraj")) {
        self.axis = axis
        self.maximumLength = maximumLength
        self.directory = directory
    }

    private var length: Int { started ? headerRows + (contentBottom - contentTop) + footerRows : (first?.height ?? 0) }

    public func add(_ image: SendableImage) throws -> StitchUpdate {
        let interval = Signposts.stitch.beginInterval("frame")
        defer { Signposts.stitch.endInterval("frame", interval) }
        guard !isFinished else { return update(.limitReached) }
        let frame = try oriented(image.cgImage)
        if let first, frame.width != first.width || frame.height != first.height { return update(.lost) }
        let signature = FrameSignature(frame)
        guard let previous else {
            first = frame
            self.previous = signature
            return update(.started)
        }
        switch FrameMatcher.match(previous: previous, current: signature, expected: velocity) {
        case .still:
            if isLost { return try relocate(frame, signature) }
            self.previous = signature
            velocity = 0
            return update(.still)
        case .moved(let match) where !isLost:
            return try advance(frame, signature, to: position + match.shift, match: match)
        case .moved, .lost:
            return try relocate(frame, signature)
        }
    }

    private func update(_ status: StitchUpdate.Status) -> StitchUpdate {
        StitchUpdate(status: status, length: length, position: position - contentTop + headerRows)
    }

    private func advance(_ frame: Bitmap, _ signature: FrameSignature, to newPosition: Int, match: FrameMatch) throws -> StitchUpdate {
        let h = frame.height
        if !started, let first, let previous {
            // The first movement tells which rows are sticky.
            let store = try StripStore(width: frame.width, colorSpace: frame.colorSpace, directory: directory)
            headerRows = match.header
            footerRows = match.footer
            contentTop = match.header
            contentBottom = h - match.footer
            try store.append(first, rows: contentTop..<contentBottom)
            canvas = previous.slice(contentTop..<contentBottom)
            self.store = store
            topFrame = first
            bottomFrame = first
            started = true
            try extendPreview(first, rows: 0..<contentBottom, atTop: false)
        }
        guard let store else { return update(.lost) }
        velocity = newPosition - position
        position = newPosition
        previous = signature
        isLost = false

        let top = position + match.header, bottom = position + h - match.footer
        var added = 0
        if bottom > contentBottom {
            guard top <= contentBottom else {
                isLost = true
                return update(.lost)
            }
            let rows = (contentBottom - position)..<(bottom - position)
            try store.append(frame, rows: rows)
            canvas.append(signature.slice(rows))
            contentBottom = bottom
            footerRows = match.footer
            bottomFrame = frame
            added = rows.count
            try extendPreview(frame, rows: rows, atTop: false)
        }
        if top < contentTop {
            guard bottom >= contentTop else {
                isLost = true
                return update(.lost)
            }
            let rows = (top - position)..<(contentTop - position)
            try store.prepend(frame, rows: rows)
            canvas.prepend(signature.slice(rows))
            contentTop = top
            headerRows = match.header
            topFrame = frame
            added += rows.count
            try extendPreview(frame, rows: rows, atTop: true)
        }
        if length >= maximumLength {
            isFinished = true
            return update(.limitReached)
        }
        return update(added > 0 ? .extended(rows: added) : .revisiting)
    }

    private func relocate(_ frame: Bitmap, _ signature: FrameSignature) throws -> StitchUpdate {
        guard started else {
            // Nothing is stitched yet, so the page simply changed: start again from here.
            isLost = false
            if let previous, case .moved(let match) = FrameMatcher.match(previous: previous, current: signature, expected: 0) {
                return try advance(frame, signature, to: match.shift, match: match)
            }
            return update(.lost)
        }
        if let offset = FrameMatcher.locate(
            signature, in: canvas, header: headerRows, footer: footerRows, near: position - contentTop, window: frame.height * 3
        ) {
            let match = FrameMatch(shift: 0, header: headerRows, footer: footerRows, error: 0)
            velocity = 0
            let update = try advance(frame, signature, to: contentTop + offset, match: match)
            velocity = 0
            return update
        }
        isLost = true
        velocity = 0
        return update(.lost)
    }

    /// The stitched picture. Works at any time and does not end the session.
    public func result() throws -> SendableImage {
        guard let first else { throw KadrajError.nothingRecorded }
        guard started, let store, let topFrame, let bottomFrame else { return SendableImage(try restore(try first.makeImage())) }
        let image = try store.assemble(
            header: headerRows > 0 ? (topFrame, 0..<headerRows) : nil,
            footer: footerRows > 0 ? (bottomFrame, (bottomFrame.height - footerRows)..<bottomFrame.height) : nil
        )
        return SendableImage(try restore(image))
    }

    // MARK: Preview

    /// A narrow live preview of everything captured so far.
    public func previewImage() -> SendableImage? {
        if let preview, let image = preview.context.makeImage(),
           let used = image.cropping(to: CGRect(x: 0, y: 0, width: preview.width, height: min(previewRows, preview.height))) {
            return (try? restore(used)).map(SendableImage.init)
        }
        guard let first, let image = try? first.makeImage(),
              let small = try? image.resized(to: CGSize(width: previewWidth, height: max(1, first.height * previewWidth / first.width))) else { return nil }
        return (try? restore(small)).map(SendableImage.init)
    }

    private func extendPreview(_ frame: Bitmap, rows: Range<Int>, atTop: Bool) throws {
        guard let strip = try frame.makeImage().croppedClamped(to: CGRect(x: 0, y: rows.lowerBound, width: frame.width, height: rows.count)) else { return }
        let factor = CGFloat(previewWidth) / CGFloat(frame.width)
        let height = max(1, Int((CGFloat(rows.count) * factor).rounded()))
        let needed = previewRows + height
        if preview == nil || needed > (preview?.height ?? 0) || atTop {
            let next = try Bitmap(width: previewWidth, height: max(needed + (atTop ? 0 : 2000), 1), colorSpace: frame.colorSpace)
            if let preview {
                let image = try preview.makeImage()
                let y = next.height - preview.height - (atTop ? height : 0)
                next.context.draw(image, in: CGRect(x: 0, y: y, width: preview.width, height: preview.height))
            }
            preview = next
        }
        guard let preview else { return }
        preview.context.interpolationQuality = .medium
        let y = atTop ? preview.height - height : preview.height - previewRows - height
        preview.context.draw(strip, in: CGRect(x: 0, y: y, width: previewWidth, height: height))
        previewRows = needed
    }

    // MARK: Orientation

    /// Horizontal captures are transposed so the rest of the code only deals with rows.
    private func oriented(_ image: CGImage) throws -> Bitmap {
        let bitmap = try Bitmap(image: image)
        return axis == .vertical ? bitmap : try Self.transposed(bitmap)
    }

    private func restore(_ image: CGImage) throws -> CGImage {
        axis == .vertical ? image : try Self.transposed(try Bitmap(image: image)).makeImage()
    }

    /// Swaps rows and columns. It is its own inverse and turns "right" into "down". Works in blocks to stay in cache.
    static func transposed(_ source: Bitmap) throws -> Bitmap {
        let output = try Bitmap(width: source.height, height: source.width, colorSpace: source.colorSpace)
        let block = 64
        for top in stride(from: 0, to: source.height, by: block) {
            for left in stride(from: 0, to: source.width, by: block) {
                for x in left..<min(left + block, source.width) {
                    let target = UnsafeMutableRawPointer(output.row(x)).assumingMemoryBound(to: UInt32.self)
                    for y in top..<min(top + block, source.height) {
                        target[y] = UnsafeRawPointer(source.row(y)).assumingMemoryBound(to: UInt32.self)[x]
                    }
                }
            }
        }
        return output
    }
}
