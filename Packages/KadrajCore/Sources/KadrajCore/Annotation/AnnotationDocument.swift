import CoreGraphics
import Foundation

/// Everything the editor knows about one picture. Pixels live in `ImageStore` and are referenced by ID.
public struct AnnotationDocument: Codable, Equatable, Sendable {
    public var baseImage: UUID
    public var baseSize: CGSize
    /// Pixels per point of the base image (2 for Retina captures).
    public var scale: CGFloat
    /// Visible part of the document in pixels. Smaller than the image after a crop, larger after an expansion.
    public var canvas: CGRect
    public var canvasColor: RGBAColor?
    public var items: [Annotation]
    public var counterStart: Int
    public var background: BackgroundStyle?

    public init(baseImage: UUID, baseSize: CGSize, scale: CGFloat) {
        self.baseImage = baseImage
        self.baseSize = baseSize
        self.scale = max(scale, 0.1)
        canvas = CGRect(origin: .zero, size: baseSize)
        items = []
        counterStart = 1
    }

    public var baseRect: CGRect { CGRect(origin: .zero, size: baseSize) }
    public var imageIDs: Set<UUID> {
        var ids: Set<UUID> = [baseImage]
        for item in items { if case .image(_, let id) = item.shape { ids.insert(id) } }
        if case .image(let id)? = background?.fill { ids.insert(id) }
        return ids
    }

    // MARK: Lookup

    public func index(of id: UUID) -> Int? { items.firstIndex { $0.id == id } }
    public subscript(id: UUID) -> Annotation? { items.first { $0.id == id } }

    public func topItem(at point: CGPoint, tolerance: CGFloat) -> Annotation? {
        // Spotlights cover large areas, so anything drawn over or under them wins first.
        let hits = items.reversed().filter { $0.hitTest(point, tolerance: tolerance) }
        return hits.first { if case .spotlight = $0.shape { false } else { true } } ?? hits.first
    }

    public func items(intersecting rect: CGRect) -> [Annotation] { items.filter { $0.visibleFrame.intersects(rect) } }

    // MARK: Editing

    public mutating func append(_ annotation: Annotation) {
        var item = annotation
        if case .counter(let center, let radius, _) = item.shape {
            item.shape = .counter(center: center, radius: radius, order: nextCounterOrder)
        }
        items.append(item)
    }

    public mutating func update(_ id: UUID, _ change: (inout Annotation) -> Void) {
        guard let index = index(of: id) else { return }
        change(&items[index])
    }

    public mutating func remove(_ ids: Set<UUID>) {
        items.removeAll { ids.contains($0.id) }
        compactCounters()
    }

    /// Copies items with fresh IDs and returns them.
    @discardableResult
    public mutating func insertCopies(of annotations: [Annotation], offset: CGVector) -> [UUID] {
        annotations.map { original in
            var copy = original
            copy.id = UUID()
            copy.translate(by: offset)
            append(copy)
            return copy.id
        }
    }

    public enum ZMove: Sendable { case front, back, forward, backward }

    public mutating func reorder(_ ids: Set<UUID>, _ move: ZMove) {
        let moving = items.filter { ids.contains($0.id) }
        guard !moving.isEmpty else { return }
        switch move {
        case .front: items = items.filter { !ids.contains($0.id) } + moving
        case .back: items = moving + items.filter { !ids.contains($0.id) }
        case .forward:
            for i in items.indices.dropLast().reversed() where ids.contains(items[i].id) && !ids.contains(items[i + 1].id) { items.swapAt(i, i + 1) }
        case .backward:
            for i in items.indices.dropFirst() where ids.contains(items[i].id) && !ids.contains(items[i - 1].id) { items.swapAt(i, i - 1) }
        }
    }

    // MARK: Counters

    private var nextCounterOrder: Int {
        (items.compactMap { if case .counter(_, _, let order) = $0.shape { order } else { nil } }.max() ?? -1) + 1
    }

    /// Orders become 0, 1, 2… so numbers close up after a deletion, whatever the z-order is.
    public mutating func compactCounters() {
        let sorted = items.indices.compactMap { index -> (Int, Int)? in
            if case .counter(_, _, let order) = items[index].shape { (index, order) } else { nil }
        }.sorted { $0.1 < $1.1 }
        for (order, entry) in sorted.enumerated() {
            if case .counter(let center, let radius, _) = items[entry.0].shape {
                items[entry.0].shape = .counter(center: center, radius: radius, order: order)
            }
        }
    }

    public func counterLabel(order: Int, format: CounterFormat) -> String {
        let value = max(1, counterStart + order)
        switch format {
        case .number: return String(value)
        case .letter:
            var n = value, text = ""
            while n > 0 {
                n -= 1
                text = String(UnicodeScalar(UInt8(65 + n % 26))) + text
                n /= 26
            }
            return text
        case .roman:
            guard value < 4000 else { return String(value) }
            let table = [(1000, "M"), (900, "CM"), (500, "D"), (400, "CD"), (100, "C"), (90, "XC"), (50, "L"), (40, "XL"), (10, "X"), (9, "IX"), (5, "V"), (4, "IV"), (1, "I")]
            var n = value, text = ""
            for (unit, symbol) in table { while n >= unit { text += symbol; n -= unit } }
            return text
        }
    }

    // MARK: Canvas

    public mutating func crop(to rect: CGRect) {
        let target = rect.standardized.integral
        guard target.width >= 1, target.height >= 1 else { return }
        canvas = target
    }

    /// Grows the canvas so that `rect` is fully visible.
    public mutating func expandCanvas(toInclude rect: CGRect) { canvas = canvas.union(rect.integral) }

    /// Places an image next to the current content and grows the canvas. Returns the new item's ID.
    @discardableResult
    public mutating func addImage(_ id: UUID, size: CGSize, at point: CGPoint?) -> UUID {
        let rect: CGRect
        if let point {
            rect = CGRect(center: point, size: size)
        } else if canvas.width >= canvas.height * 1.6 {
            rect = CGRect(x: canvas.minX, y: canvas.maxY, width: size.width, height: size.height)
        } else {
            rect = CGRect(x: canvas.maxX, y: canvas.minY, width: size.width, height: size.height)
        }
        let item = Annotation(shape: .image(rect.integral, id: id))
        items.append(item)
        expandCanvas(toInclude: rect)
        return item.id
    }
}

/// Undo by value: documents are small because pixels and media are stored elsewhere.
public struct UndoHistory<Document: Equatable & Sendable>: Sendable {
    public private(set) var current: Document
    private var undoStack: [Document] = []
    private var redoStack: [Document] = []
    private var gestureStart: Document?
    public private(set) var savedState: Document?
    public let limit: Int

    public init(_ document: Document, limit: Int = 200) {
        current = document
        savedState = document
        self.limit = limit
    }

    public var canUndo: Bool { !undoStack.isEmpty }
    public var canRedo: Bool { !redoStack.isEmpty }
    public var hasUnsavedChanges: Bool { current != savedState }

    public mutating func markSaved() { savedState = current }

    /// One undoable step.
    public mutating func perform(_ change: (inout Document) -> Void) {
        let before = current
        change(&current)
        guard gestureStart == nil else { return }
        record(before)
    }

    /// Changes between `beginGesture` and `endGesture` become a single step.
    public mutating func beginGesture() { if gestureStart == nil { gestureStart = current } }

    public mutating func endGesture() {
        guard let before = gestureStart else { return }
        gestureStart = nil
        record(before)
    }

    public mutating func cancelGesture() {
        guard let before = gestureStart else { return }
        gestureStart = nil
        current = before
    }

    private mutating func record(_ before: Document) {
        guard before != current else { return }
        undoStack.append(before)
        if undoStack.count > limit { undoStack.removeFirst(undoStack.count - limit) }
        redoStack.removeAll()
    }

    public mutating func undo() {
        endGesture()
        guard let previous = undoStack.popLast() else { return }
        redoStack.append(current)
        current = previous
    }

    public mutating func redo() {
        endGesture()
        guard let next = redoStack.popLast() else { return }
        undoStack.append(current)
        current = next
    }

    /// Every state that undo or redo could bring back, and the current one.
    public var reachable: [Document] { undoStack + redoStack + [current] }
}

public typealias DocumentHistory = UndoHistory<AnnotationDocument>

public extension UndoHistory where Document == AnnotationDocument {
    /// Images that undo or redo could bring back.
    var reachableImages: Set<UUID> { reachable.reduce(into: []) { $0.formUnion($1.imageIDs) } }
}

/// Decoded images shared by every state of a document.
public final class ImageStore: @unchecked Sendable {
    private let lock = NSLock()
    private var images: [UUID: SendableImage] = [:]

    public init() {}

    @discardableResult
    public func add(_ image: CGImage, id: UUID = UUID()) -> UUID {
        lock.withLock { images[id] = SendableImage(image) }
        return id
    }

    public subscript(id: UUID) -> CGImage? { lock.withLock { images[id]?.cgImage } }

    public func keepOnly(_ ids: Set<UUID>) { lock.withLock { images = images.filter { ids.contains($0.key) } } }
}
