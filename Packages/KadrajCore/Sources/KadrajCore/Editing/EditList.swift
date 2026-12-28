import CoreGraphics
import Foundation

/// Which part of the content is visible. `scale` 1 centred on (0.5, 0.5) shows all of it.
public struct Viewport: Codable, Equatable, Sendable {
    public var scale: Double
    public var centerX: Double
    public var centerY: Double
    public init(scale: Double = 1, centerX: Double = 0.5, centerY: Double = 0.5) {
        self.scale = scale
        self.centerX = centerX
        self.centerY = centerY
    }

    public static let identity = Viewport()

    /// Visible unit rectangle, always inside the content.
    public var visible: CGRect {
        let side = 1 / max(1, scale)
        return CGRect(x: (centerX - side / 2).clamped(to: 0...(1 - side)), y: (centerY - side / 2).clamped(to: 0...(1 - side)), width: side, height: side)
    }

    /// Eased move to another viewport. The scale changes geometrically, so the zoom feels even, and the visible rectangle
    /// travels in proportion to its size, so the movement has no kinks at the edges.
    public func interpolated(to other: Viewport, progress: Double) -> Viewport {
        let p = progress.clamped(to: 0...1), eased = p * p * p * (p * (p * 6 - 15) + 10)
        let from = visible, to = other.visible
        let side = from.width * pow(to.width / from.width, eased)
        let share = abs(to.width - from.width) > 1e-6 ? (side - from.width) / (to.width - from.width) : eased
        let x = from.minX + (to.minX - from.minX) * share, y = from.minY + (to.minY - from.minY) * share
        return Viewport(scale: 1 / side, centerX: x + side / 2, centerY: y + side / 2)
    }
}

/// One uninterrupted piece of the source, played at one speed.
public struct EditSegment: Codable, Equatable, Sendable, Identifiable {
    public static let speeds = 0.5...4.0
    /// Shortest piece an edit may leave, in source seconds.
    public static let minimumDuration = 0.1

    public var id: UUID
    /// Media seconds in the recorded sources.
    public var sourceStart: Double
    public var sourceDuration: Double
    public var speed: Double
    /// 0...2, where 1 is the recorded loudness.
    public var volume: Double
    public var isMuted: Bool

    public init(id: UUID = UUID(), sourceStart: Double, sourceDuration: Double, speed: Double = 1, volume: Double = 1, isMuted: Bool = false) {
        self.id = id
        self.sourceStart = sourceStart
        self.sourceDuration = sourceDuration
        self.speed = speed
        self.volume = volume
        self.isMuted = isMuted
    }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(UUID.self, forKey: .id)
        sourceStart = try c.decode(Double.self, forKey: .sourceStart)
        sourceDuration = try c.decode(Double.self, forKey: .sourceDuration)
        speed = try c.decodeIfPresent(Double.self, forKey: .speed) ?? 1
        volume = try c.decodeIfPresent(Double.self, forKey: .volume) ?? 1
        isMuted = try c.decodeIfPresent(Bool.self, forKey: .isMuted) ?? false
    }

    public var sourceEnd: Double { sourceStart + sourceDuration }
    public var outputDuration: Double { sourceDuration / max(speed, 0.01) }
    public var gain: Double { isMuted ? 0 : volume }
}

/// A stretch during which part of the picture fills the frame. It is tied to source time, so it stays with what it shows
/// when something before it is cut or sped up.
public struct ZoomSegment: Codable, Equatable, Sendable, Identifiable {
    public static let scales = 1.1...5.0
    /// Shortest zoom, in output seconds.
    public static let minimumDuration = 0.5

    public var id: UUID
    public var start: Double
    public var end: Double
    public var scale: Double
    /// Focus point inside the cropped picture, 0...1.
    public var centerX: Double
    public var centerY: Double

    public init(id: UUID = UUID(), start: Double, end: Double, scale: Double = 1.8, centerX: Double = 0.5, centerY: Double = 0.5) {
        self.id = id
        self.start = start
        self.end = end
        self.scale = scale
        self.centerX = centerX
        self.centerY = centerY
    }

    public var viewport: Viewport { Viewport(scale: scale, centerX: centerX, centerY: centerY) }
}

/// Everything an edit changes about time and view. The source files are never touched.
public struct EditList: Codable, Equatable, Sendable {
    /// Seconds a zoom takes to move in or out.
    public static let zoomRamp = 0.6
    /// Zooms closer than this move straight from one to the next.
    static let chainGap = 0.05

    /// In source order and never overlapping.
    public var segments: [EditSegment]
    public var zooms: [ZoomSegment]
    /// Visible part of the source, 0...1. `nil` shows all of it.
    public var crop: CGRect?

    public init(segments: [EditSegment], zooms: [ZoomSegment] = [], crop: CGRect? = nil) {
        self.segments = segments
        self.zooms = zooms
        self.crop = crop
    }

    public init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        segments = try c.decode([EditSegment].self, forKey: .segments)
        zooms = try c.decodeIfPresent([ZoomSegment].self, forKey: .zooms) ?? []
        crop = try c.decodeIfPresent(CGRect.self, forKey: .crop)
    }

    /// What every recording starts with: all of it, at normal speed, without a zoom.
    public static func full(duration: Double) -> EditList { EditList(segments: [EditSegment(sourceStart: 0, sourceDuration: duration)]) }

    public var duration: Double { segments.reduce(0) { $0 + $1.outputDuration } }

    /// The cuts and speeds alone, without boundaries that change nothing. Lists with equal pieces show the same source
    /// moment at every output time.
    public struct Piece: Equatable, Sendable {
        public var start: Double
        public var end: Double
        public var speed: Double
    }

    public var pieces: [Piece] {
        segments.reduce(into: []) { result, segment in
            if let last = result.last, last.speed == segment.speed, abs(last.end - segment.sourceStart) < 1e-9 {
                result[result.count - 1].end = segment.sourceEnd
            } else { result.append(Piece(start: segment.sourceStart, end: segment.sourceEnd, speed: segment.speed)) }
        }
    }

    // MARK: Time mapping

    /// Output time at which each segment begins.
    public var starts: [Double] {
        var time = 0.0
        return segments.map { segment in
            defer { time += segment.outputDuration }
            return time
        }
    }

    public func segmentIndex(at output: Double) -> Int? {
        guard output >= 0 else { return nil }
        var start = 0.0
        for (index, segment) in segments.enumerated() {
            let end = start + segment.outputDuration
            if output < end || (index == segments.count - 1 && output <= end + 1e-9) { return index }
            start = end
        }
        return nil
    }

    /// Source time and viewport for a moment of the output. `nil` outside the output.
    public func resolve(_ output: Double) -> (source: Double, viewport: Viewport, segment: Int)? {
        guard let index = segmentIndex(at: output) else { return nil }
        let segment = segments[index]
        return (segment.sourceStart + (output - starts[index]) * segment.speed, viewport(at: output), index)
    }

    /// Where a source moment appears. Moments that were cut out map to the cut.
    public func output(at source: Double) -> Double {
        var start = 0.0
        for segment in segments {
            if source <= segment.sourceStart { return start }
            if source < segment.sourceEnd { return start + (source - segment.sourceStart) / segment.speed }
            start += segment.outputDuration
        }
        return start
    }

    /// Zooms as they appear in the output, in order. Those whose content was cut out are left out.
    public var zoomSpans: [(zoom: ZoomSegment, start: Double, end: Double)] {
        zooms.map { ($0, output(at: $0.start), output(at: $0.end)) }.filter { $0.2 - $0.1 > 0.02 }.sorted { $0.1 < $1.1 }
    }

    public func viewport(at output: Double) -> Viewport {
        guard !zooms.isEmpty else { return .identity }
        let spans = zoomSpans
        guard let index = spans.lastIndex(where: { $0.start <= output }) else { return .identity }
        let (zoom, start, end) = spans[index], target = zoom.viewport
        let leadsOn = index + 1 < spans.count && spans[index + 1].start - end < Self.chainGap
        guard output < end || leadsOn else { return .identity }
        let ramp = min(Self.zoomRamp, (end - start) / 2)
        if output - start < ramp {
            let follows = index > 0 && start - spans[index - 1].end < Self.chainGap
            return (follows ? spans[index - 1].zoom.viewport : .identity).interpolated(to: target, progress: (output - start) / ramp)
        }
        if !leadsOn, end - output < ramp { return target.interpolated(to: .identity, progress: 1 - (end - output) / ramp) }
        return target
    }

    // MARK: Editing

    /// Cuts the segment under `output` in two and returns the second part.
    @discardableResult
    public mutating func split(at output: Double) -> UUID? {
        guard let (source, _, index) = resolve(output) else { return nil }
        var second = segments[index]
        guard source - second.sourceStart >= EditSegment.minimumDuration, second.sourceEnd - source >= EditSegment.minimumDuration else { return nil }
        segments[index].sourceDuration = source - second.sourceStart
        second.id = UUID()
        second.sourceDuration = second.sourceEnd - source
        second.sourceStart = source
        segments.insert(second, at: index + 1)
        return second.id
    }

    /// The last remaining segment stays.
    @discardableResult
    public mutating func remove(_ id: UUID) -> Bool {
        guard segments.count > 1, let index = segments.firstIndex(where: { $0.id == id }) else { return false }
        segments.remove(at: index)
        return true
    }

    /// Leaves out everything before `output`. A remainder too short to keep goes as well.
    public mutating func removeAll(before output: Double) {
        guard let (source, _, index) = resolve(output) else { return }
        let keepsRest = segments[index].sourceEnd - source >= EditSegment.minimumDuration
        guard keepsRest || index + 1 < segments.count else { return }
        segments.removeFirst(keepsRest ? index : index + 1)
        if keepsRest {
            segments[0].sourceDuration = segments[0].sourceEnd - source
            segments[0].sourceStart = source
        }
    }

    public mutating func removeAll(after output: Double) {
        guard let (source, _, index) = resolve(output) else { return }
        let keepsRest = source - segments[index].sourceStart >= EditSegment.minimumDuration
        guard keepsRest || index > 0 else { return }
        segments.removeLast(segments.count - index - (keepsRest ? 1 : 0))
        if keepsRest { segments[index].sourceDuration = source - segments[index].sourceStart }
    }

    /// Moves an edge of a segment. Neighbours and the ends of the source limit it, so cut material can also be brought back.
    public mutating func trim(_ id: UUID, start: Double? = nil, end: Double? = nil, sourceDuration: Double) {
        guard let index = segments.firstIndex(where: { $0.id == id }) else { return }
        let old = segments[index], least = min(EditSegment.minimumDuration, old.sourceDuration)
        if let start {
            let lowest = index > 0 ? segments[index - 1].sourceEnd : 0
            let new = start.clamped(to: lowest...max(lowest, old.sourceEnd - least))
            segments[index].sourceStart = new
            segments[index].sourceDuration = old.sourceEnd - new
        }
        if let end {
            let begin = segments[index].sourceStart, highest = index + 1 < segments.count ? segments[index + 1].sourceStart : sourceDuration
            segments[index].sourceDuration = end.clamped(to: min(begin + least, highest)...highest) - begin
        }
    }

    /// Adds a zoom at `output`, shortened or moved to fit between its neighbours.
    @discardableResult
    public mutating func addZoom(at output: Double, length: Double = 2.5, scale: Double = 1.8, center: CGPoint = CGPoint(x: 0.5, y: 0.5)) -> UUID? {
        let spans = zoomSpans, total = duration
        guard !spans.contains(where: { $0.start <= output && output < $0.end }) else { return nil }
        let low = spans.last { $0.end <= output }?.end ?? 0, high = spans.first { $0.start > output }?.start ?? total
        let size = min(length, high - low)
        guard size >= min(ZoomSegment.minimumDuration, total) - 1e-9 else { return nil }
        let start = min(output, high - size), zoom = ZoomSegment(start: source(at: start, leading: true), end: source(at: start + size, leading: false), scale: scale, centerX: center.x, centerY: center.y)
        zooms.append(zoom)
        return zoom.id
    }

    /// Free room around a zoom and its current place, in output time.
    private func room(_ id: UUID) -> (low: Double, high: Double, start: Double, end: Double)? {
        let spans = zoomSpans
        guard let i = spans.firstIndex(where: { $0.zoom.id == id }) else { return nil }
        return (i > 0 ? spans[i - 1].end : 0, i + 1 < spans.count ? spans[i + 1].start : duration, spans[i].start, spans[i].end)
    }

    private mutating func place(_ id: UUID, _ start: Double, _ end: Double) {
        guard let index = zooms.firstIndex(where: { $0.id == id }) else { return }
        zooms[index].start = source(at: start, leading: true)
        zooms[index].end = source(at: end, leading: false)
    }

    /// Slides a zoom without changing its length. It stops at its neighbours.
    public mutating func moveZoom(_ id: UUID, to start: Double) {
        guard let r = room(id) else { return }
        let length = r.end - r.start, first = start.clamped(to: r.low...max(r.low, r.high - length))
        place(id, first, first + length)
    }

    public mutating func resizeZoom(_ id: UUID, start: Double) {
        guard let r = room(id) else { return }
        place(id, start.clamped(to: r.low...max(r.low, r.end - ZoomSegment.minimumDuration)), r.end)
    }

    public mutating func resizeZoom(_ id: UUID, end: Double) {
        guard let r = room(id) else { return }
        place(id, r.start, end.clamped(to: min(r.high, r.start + ZoomSegment.minimumDuration)...r.high))
    }

    /// At a cut two source times share one output time: `leading` picks the one after the cut.
    public func source(at output: Double, leading: Bool) -> Double {
        var start = 0.0
        for (index, segment) in segments.enumerated() {
            let end = start + segment.outputDuration
            if output < end - 1e-9 || (!leading && output <= end + 1e-9) || index == segments.count - 1 {
                return segment.sourceStart + (output - start).clamped(to: 0...segment.outputDuration) * segment.speed
            }
            start = end
        }
        return 0
    }

    /// Repairs values from damaged or hand-edited files. `nil` when nothing usable is left.
    public func validated(sourceDuration: Double) -> EditList? {
        guard sourceDuration.isFinite, sourceDuration > 0 else { return nil }
        var result = self, last = 0.0
        result.segments = segments.sorted { $0.sourceStart < $1.sourceStart }.compactMap { segment in
            var s = segment
            guard s.sourceStart.isFinite, s.sourceDuration.isFinite, s.speed.isFinite, s.volume.isFinite else { return nil }
            let end = min(s.sourceEnd, sourceDuration)
            s.sourceStart = max(s.sourceStart, last)
            s.sourceDuration = end - s.sourceStart
            s.speed = s.speed.clamped(to: EditSegment.speeds)
            s.volume = s.volume.clamped(to: 0...2)
            guard s.sourceDuration > 0.001 else { return nil }
            last = end
            return s
        }
        guard !result.segments.isEmpty else { return nil }
        result.zooms = zooms.filter { $0.start.isFinite && $0.end > $0.start && $0.scale.isFinite && $0.centerX.isFinite && $0.centerY.isFinite }.map { zoom in
            var z = zoom
            z.scale = z.scale.clamped(to: ZoomSegment.scales)
            z.centerX = z.centerX.clamped(to: 0...1)
            z.centerY = z.centerY.clamped(to: 0...1)
            return z
        }
        if let crop {
            let safe = crop.intersection(CGRect(x: 0, y: 0, width: 1, height: 1))
            result.crop = safe.isNull || safe.width < 0.01 || safe.height < 0.01 || safe == CGRect(x: 0, y: 0, width: 1, height: 1) ? nil : safe
        }
        return result
    }
}

/// Pulls a dragged time onto nearby points of interest.
public enum TimeSnap {
    public static func snap(_ time: Double, to targets: [Double], within tolerance: Double) -> (time: Double, target: Double?) {
        guard let nearest = targets.min(by: { abs($0 - time) < abs($1 - time) }), abs(nearest - time) <= tolerance else { return (time, nil) }
        return (nearest, nearest)
    }
}
