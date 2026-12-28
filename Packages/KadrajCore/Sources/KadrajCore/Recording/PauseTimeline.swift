import Foundation

/// Maps host time to media time, which starts at the first frame and does not advance during pauses.
public struct PauseTimeline: Equatable, Sendable {
    public private(set) var origin: Double?
    /// Closed pauses in host time.
    private var pauses: [(start: Double, end: Double)] = []
    public private(set) var pausedSince: Double?

    public init() {}

    public static func == (a: PauseTimeline, b: PauseTimeline) -> Bool {
        a.origin == b.origin && a.pausedSince == b.pausedSince && a.pauses.elementsEqual(b.pauses, by: ==)
    }

    public var isPaused: Bool { pausedSince != nil }

    public mutating func begin(at host: Double) { if origin == nil { origin = host } }
    public mutating func pause(at host: Double) { if pausedSince == nil { pausedSince = max(host, pauses.last?.end ?? host) } }

    public mutating func resume(at host: Double) {
        guard let start = pausedSince else { return }
        pausedSince = nil
        if host > start { pauses.append((start, host)) }
    }

    /// `nil` before the start and inside a pause.
    public func media(_ host: Double) -> Double? {
        guard let origin, host >= origin else { return nil }
        if let pausedSince, host >= pausedSince { return nil }
        for pause in pauses where host >= pause.start && host < pause.end { return nil }
        return clampedMedia(host)
    }

    /// Like `media`, but a moment inside a pause maps to the instant the pause began.
    public func clampedMedia(_ host: Double) -> Double {
        guard let origin else { return 0 }
        let moment = min(max(host, origin), pausedSince ?? .infinity)
        var removed = 0.0
        for pause in pauses where moment > pause.start { removed += min(moment, pause.end) - max(pause.start, origin) }
        return max(0, moment - origin - max(0, removed))
    }

    /// The parts of `[start, start + duration)` that are recorded: offset into the buffer, length, and media time.
    public func recordedParts(start: Double, duration: Double) -> [(offset: Double, length: Double, media: Double)] {
        guard let origin else { return [] }
        var cursor = max(start, origin)
        let end = min(start + duration, pausedSince ?? .infinity)
        var parts: [(offset: Double, length: Double, media: Double)] = []
        func add(_ low: Double, _ high: Double) {
            if high - low > 1e-6 { parts.append((low - start, high - low, clampedMedia(low))) }
        }
        for pause in pauses where pause.end > cursor && pause.start < end {
            add(cursor, min(pause.start, end))
            cursor = max(cursor, pause.end)
        }
        add(cursor, end)
        return parts
    }
}
