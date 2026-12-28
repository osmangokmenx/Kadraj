import CoreGraphics
import Foundation

// MARK: - Events

public struct PointerSample: Codable, Equatable, Sendable {
    /// Media seconds.
    public var time: Double
    /// Points inside the recorded region, origin top-left.
    public var x: Double
    public var y: Double
    /// Index into `EventTimeline.cursors`; -1 when the image is unknown.
    public var cursor: Int
    public init(time: Double, x: Double, y: Double, cursor: Int = -1) {
        self.time = time
        self.x = x
        self.y = y
        self.cursor = cursor
    }
    public var point: CGPoint { CGPoint(x: x, y: y) }
}

public struct ClickEvent: Codable, Equatable, Sendable {
    public enum Button: String, Codable, Sendable { case left, right, other }
    public var time: Double
    public var releaseTime: Double?
    public var x: Double
    public var y: Double
    public var button: Button
    public init(time: Double, releaseTime: Double? = nil, x: Double, y: Double, button: Button = .left) {
        self.time = time
        self.releaseTime = releaseTime
        self.x = x
        self.y = y
        self.button = button
    }
}

public struct KeyEvent: Codable, Equatable, Sendable {
    public var time: Double
    /// Ready to display, for example "⇧⌘K" or "a".
    public var label: String
    public var isShortcut: Bool
    public init(time: Double, label: String, isShortcut: Bool) {
        self.time = time
        self.label = label
        self.isShortcut = isShortcut
    }
}

public struct CursorInfo: Codable, Equatable, Sendable {
    /// Points.
    public var width: Double
    public var height: Double
    public var hotX: Double
    public var hotY: Double
    public init(width: Double, height: Double, hotX: Double, hotY: Double) {
        self.width = width
        self.height = height
        self.hotX = hotX
        self.hotY = hotY
    }
}

/// Everything that happened besides pixels and sound. Each stream is sorted by time.
public struct EventTimeline: Codable, Equatable, Sendable {
    public var pointer: [PointerSample] = []
    public var clicks: [ClickEvent] = []
    public var keys: [KeyEvent] = []
    public var cursors: [CursorInfo] = []
    public init() {}

    /// Index of the last element at or before `time`.
    static func lastIndex<T>(_ values: [T], at time: Double, _ key: (T) -> Double) -> Int? {
        var low = 0, high = values.count
        while low < high {
            let middle = (low + high) / 2
            if key(values[middle]) <= time { low = middle + 1 } else { high = middle }
        }
        return low > 0 ? low - 1 : nil
    }

    public mutating func add(_ sample: PointerSample) {
        if let last = pointer.last {
            guard sample.time > last.time else { return }
            if last.x == sample.x, last.y == sample.y, last.cursor == sample.cursor { return }
            // The pointer rested until just now; without this anchor it would drift slowly across the gap.
            if sample.time - last.time > 0.03 {
                pointer.append(PointerSample(time: sample.time - 0.008, x: last.x, y: last.y, cursor: last.cursor))
            }
        }
        pointer.append(sample)
    }

    public mutating func add(_ click: ClickEvent) {
        let index = (Self.lastIndex(clicks, at: click.time) { $0.time }).map { $0 + 1 } ?? 0
        clicks.insert(click, at: index)
    }

    public mutating func release(_ button: ClickEvent.Button, at time: Double) {
        guard let index = clicks.lastIndex(where: { $0.button == button && $0.releaseTime == nil && $0.time <= time }) else { return }
        clicks[index].releaseTime = time
    }

    /// Drops pointer samples a live recording no longer needs.
    mutating func trimPointer(before time: Double) {
        guard let keep = Self.lastIndex(pointer, at: time, { $0.time }), keep > 512 else { return }
        pointer.removeFirst(keep)
    }
}

// MARK: - Style

public struct RecordingStyle: Codable, Equatable, Sendable {
    public var pointer = PointerLook.system
    public var pointerSize: Double = 1.25
    public var smoothPointer = true
    public var hideIdlePointer = false
    public var clickRipple = true
    public var clickPress = true
    public var clickColor = RGBAColor(hex: 0xF0482E)
    public var keystrokes = KeystrokeMode.off
    public var keystrokeX: Double = 0.5
    public var keystrokeY: Double = 0.92
    /// `nil` when the webcam is off.
    public var webcam: WebcamLayout?
    /// `nil` records without a frame around the content.
    public var framing: BackgroundStyle?

    public init() {}

    public init(_ settings: RecordingSettings, allowsFraming: Bool) {
        pointer = settings.pointer
        pointerSize = settings.pointerSize
        smoothPointer = settings.smoothPointer
        hideIdlePointer = settings.hideIdlePointer
        clickRipple = settings.clickRipple
        clickPress = settings.clickPress
        clickColor = settings.clickColor
        keystrokes = settings.keystrokes
        keystrokeX = settings.keystrokeX
        keystrokeY = settings.keystrokeY
        webcam = settings.webcam.enabled ? WebcamLayout(settings.webcam) : nil
        framing = settings.framing && allowsFraming ? settings.framingBackground : nil
    }
}

public struct WebcamLayout: Codable, Equatable, Sendable {
    public var shape: WebcamShape
    public var size: Double
    public var x: Double
    public var y: Double
    public var mirrored: Bool

    public init(shape: WebcamShape = .circle, size: Double = 0.24, x: Double = 0.88, y: Double = 0.84, mirrored: Bool = true) {
        self.shape = shape
        self.size = size
        self.x = x
        self.y = y
        self.mirrored = mirrored
    }

    public init(_ s: WebcamSettings) { self.init(shape: s.shape, size: s.size, x: s.x, y: s.y, mirrored: s.mirrored) }

    /// Rectangle inside a canvas of `size`, kept fully visible.
    public func rect(in canvas: CGSize) -> CGRect {
        let side = min(canvas.width, canvas.height) * size
        let box = shape == .rectangle ? CGSize(width: side * 4 / 3, height: side) : CGSize(width: side, height: side)
        let margin = min(canvas.width, canvas.height) * 0.02
        return CGRect(center: CGPoint(x: canvas.width * x, y: canvas.height * y), size: box)
            .pushed(inside: CGRect(origin: .zero, size: canvas).insetBy(dx: margin, dy: margin))
    }

    public func cornerRadius(for rect: CGRect) -> CGFloat {
        switch shape {
        case .circle: min(rect.width, rect.height) / 2
        case .rounded: min(rect.width, rect.height) * 0.22
        case .rectangle: min(rect.width, rect.height) * 0.08
        }
    }
}

// MARK: - Document

public struct MediaReference: Codable, Equatable, Sendable {
    public enum Role: String, Codable, Sendable { case screen, webcam, systemAudio, microphone }
    public var role: Role
    public var file: String
    public init(role: Role, file: String) {
        self.role = role
        self.file = file
    }
}

/// A complete description of a recording and its edits. Together with its media it can be rendered again at any time.
/// Imported movies use it too; they simply have no events.
public struct RecordingDocument: Equatable, Sendable {
    public static let currentVersion = 1

    struct Fields: Codable, Equatable, Sendable {
        var formatVersion = RecordingDocument.currentVersion
        /// Oldest reader that can still interpret the file.
        var minimumReader = 1
        var sourceWidth = 0.0
        var sourceHeight = 0.0
        var pixelScale = 2.0
        var framesPerSecond = 60.0
        var duration = 0.0
        var media: [MediaReference] = []
        var events = EventTimeline()
        var style = RecordingStyle()
        var edits = EditList(segments: [])
    }

    var fields = Fields()
    /// What was read from disk, kept so that fields written by a newer version survive.
    private var original: JSONValue?

    /// Size of the recorded region in points.
    public var sourceSize: CGSize {
        get { CGSize(width: fields.sourceWidth, height: fields.sourceHeight) }
        set { fields.sourceWidth = newValue.width; fields.sourceHeight = newValue.height }
    }
    public var pixelScale: Double { get { fields.pixelScale } set { fields.pixelScale = newValue } }
    public var framesPerSecond: Double { get { fields.framesPerSecond } set { fields.framesPerSecond = newValue } }
    public var duration: Double { get { fields.duration } set { fields.duration = newValue } }
    public var media: [MediaReference] { get { fields.media } set { fields.media = newValue } }
    public var events: EventTimeline { get { fields.events } set { fields.events = newValue } }
    public var style: RecordingStyle { get { fields.style } set { fields.style = newValue } }
    public var edits: EditList { get { fields.edits } set { fields.edits = newValue } }

    public init(sourceSize: CGSize, pixelScale: Double, framesPerSecond: Double, duration: Double, events: EventTimeline, style: RecordingStyle, media: [MediaReference] = []) {
        self.sourceSize = sourceSize
        self.pixelScale = pixelScale
        self.framesPerSecond = framesPerSecond
        self.duration = duration
        self.events = events
        self.style = style
        self.media = media
        edits = .full(duration: duration)
        // Typed text is only ever kept when the person chose to show it.
        if style.keystrokes == .off { self.events.keys = [] }
    }

    public init(data: Data) throws {
        guard let json = try? JSONDecoder().decode(JSONValue.self, from: data) else { throw KadrajError.projectCorrupt }
        guard case .object(let root) = json, case .number(let reader)? = root["minimumReader"] else { throw KadrajError.projectCorrupt }
        guard Int(reader) <= Self.currentVersion else { throw KadrajError.projectTooNew(version: Int(reader)) }
        guard let fields = try? JSONDecoder().decode(Fields.self, from: data) else { throw KadrajError.projectCorrupt }
        self.fields = fields
        original = json
    }

    public func encoded() throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        let current = try JSONDecoder().decode(JSONValue.self, from: encoder.encode(fields))
        guard let original else { return try encoder.encode(current) }
        // `known` is what this version understood of the original, so removed values stay removed.
        let known = try JSONDecoder().decode(JSONValue.self, from: encoder.encode(JSONDecoder().decode(Fields.self, from: encoder.encode(original))))
        return try encoder.encode(JSONValue.merge(original: original, known: known, current: current))
    }
}

/// Minimal JSON tree used to carry unknown fields through a round trip.
enum JSONValue: Codable, Equatable, Sendable {
    case null, bool(Bool), number(Double), string(String), array([JSONValue]), object([String: JSONValue])

    init(from decoder: any Decoder) throws {
        let container = try decoder.singleValueContainer()
        if container.decodeNil() { self = .null
        } else if let value = try? container.decode(Bool.self) { self = .bool(value)
        } else if let value = try? container.decode(Double.self) { self = .number(value)
        } else if let value = try? container.decode(String.self) { self = .string(value)
        } else if let value = try? container.decode([JSONValue].self) { self = .array(value)
        } else { self = .object(try container.decode([String: JSONValue].self)) }
    }

    func encode(to encoder: any Encoder) throws {
        var container = encoder.singleValueContainer()
        switch self {
        case .null: try container.encodeNil()
        case .bool(let value): try container.encode(value)
        case .number(let value): if let whole = Int64(exactly: value) { try container.encode(whole) } else { try container.encode(value) }
        case .string(let value): try container.encode(value)
        case .array(let value): try container.encode(value)
        case .object(let value): try container.encode(value)
        }
    }

    private var identifier: String? {
        if case .object(let fields) = self, case .string(let id)? = fields["id"] { return id }
        return nil
    }

    static func merge(original: JSONValue, known: JSONValue, current: JSONValue) -> JSONValue {
        switch (original, known, current) {
        case (.object(let old), .object(let understood), .object(let new)):
            var result = new
            for (key, value) in old {
                if let currentValue = new[key] {
                    result[key] = merge(original: value, known: understood[key] ?? .null, current: currentValue)
                } else if understood[key] == nil {
                    result[key] = value
                }
            }
            return .object(result)
        case (.array(let old), .array(let understood), .array(let new)) where old.count == understood.count:
            // Items with an identity keep their extra fields when reordered; others only while the list is unchanged in length.
            let positions = Dictionary(old.indices.compactMap { index in old[index].identifier.map { ($0, index) } }) { first, _ in first }
            return .array(new.enumerated().map { index, item in
                if let id = item.identifier { return positions[id].map { merge(original: old[$0], known: understood[$0], current: item) } ?? item }
                return old.count == new.count ? merge(original: old[index], known: understood[index], current: item) : item
            })
        default: return current
        }
    }
}
