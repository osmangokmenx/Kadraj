import CoreGraphics
import Foundation

/// Everything drawn on top of the source at one instant. Positions are source points.
public struct SceneState: Equatable, Sendable {
    public struct Pointer: Equatable, Sendable {
        public var position: CGPoint
        public var cursor: Int
        public var opacity: Double
        /// 1 at rest, smaller while a button is held.
        public var pressScale: Double
    }
    public struct Ripple: Equatable, Sendable {
        public var position: CGPoint
        /// 0...1
        public var progress: Double
        public var isSecondary: Bool
    }
    public struct Keystroke: Equatable, Sendable {
        public var label: String
        public var opacity: Double
    }

    public var pointer: Pointer?
    public var ripples: [Ripple] = []
    public var keystroke: Keystroke?
    public var viewport = Viewport.identity
    public init() {}
}

/// Turns the timeline into a scene. A pure function of its inputs, and it never needs events later than
/// `time + lookAhead`, which is why live and offline rendering agree.
public enum SceneEvaluator {
    public static let smoothingReach = 0.08
    public static let rippleDuration = 0.5
    static let idleDelay = 2.0
    static let fade = 0.25
    static let keyHold = 1.4
    static let keyGroupGap = 1.0
    static let keyLimit = 24

    /// Seconds of future events needed to render a frame.
    public static func lookAhead(_ style: RecordingStyle, framesPerSecond: Double) -> Double {
        style.pointer != .hidden && style.smoothPointer ? min(smoothingReach + 0.01, 5.5 / framesPerSecond) : 0.02
    }

    public static func evaluate(_ timeline: EventTimeline, style: RecordingStyle, time: Double, viewport: Viewport = .identity, reach: Double = smoothingReach) -> SceneState {
        var scene = SceneState()
        scene.viewport = viewport
        if style.pointer != .hidden { scene.pointer = pointer(timeline, style: style, time: time, reach: reach) }
        if style.clickRipple {
            for click in timeline.clicks.reversed() {
                if click.time > time { continue }
                if time - click.time >= rippleDuration { break }
                scene.ripples.insert(.init(position: CGPoint(x: click.x, y: click.y), progress: (time - click.time) / rippleDuration, isSecondary: click.button != .left), at: 0)
            }
        }
        if style.keystrokes != .off { scene.keystroke = keystroke(timeline.keys, mode: style.keystrokes, time: time) }
        return scene
    }

    // MARK: Pointer

    /// Recorded position, linearly interpolated.
    public static func rawPosition(_ samples: [PointerSample], at time: Double) -> CGPoint? {
        guard let first = samples.first else { return nil }
        guard let index = EventTimeline.lastIndex(samples, at: time, { $0.time }) else { return first.point }
        let a = samples[index]
        guard index + 1 < samples.count else { return a.point }
        let b = samples[index + 1], span = b.time - a.time
        let t = span > 0 ? (time - a.time) / span : 0
        return CGPoint(x: a.x + (b.x - a.x) * t, y: a.y + (b.y - a.y) * t)
    }

    /// Centred Gaussian over ±`reach`. A centred window adds no lag, and near a click or drag it hands over to the
    /// recorded position so that clicks land exactly where they happened.
    static func position(_ timeline: EventTimeline, smooth: Bool, time: Double, reach: Double) -> CGPoint? {
        guard let raw = rawPosition(timeline.pointer, at: time) else { return nil }
        guard smooth, reach > 0 else { return raw }
        var freedom = 1.0
        for click in timeline.clicks.reversed() {
            let end = click.releaseTime ?? (click.time + (click.time <= time ? 3600 : 0))
            let distance = time < click.time ? click.time - time : max(0, time - end)
            freedom = min(freedom, distance / reach)
            if click.time < time - 3600 { break }
        }
        guard freedom > 0 else { return raw }
        let steps = 8, sigma = reach / 2.2
        var x = 0.0, y = 0.0, total = 0.0
        for i in -steps...steps {
            let offset = Double(i) / Double(steps) * reach
            guard let p = rawPosition(timeline.pointer, at: time + offset) else { continue }
            let weight = exp(-offset * offset / (2 * sigma * sigma))
            x += p.x * weight
            y += p.y * weight
            total += weight
        }
        let f = min(1, freedom), blend = f * f * (3 - 2 * f)
        return CGPoint(x: raw.x + (x / total - raw.x) * blend, y: raw.y + (y / total - raw.y) * blend)
    }

    private static func pointer(_ timeline: EventTimeline, style: RecordingStyle, time: Double, reach: Double) -> SceneState.Pointer? {
        guard let position = position(timeline, smooth: style.smoothPointer, time: time, reach: reach) else { return nil }
        let index = EventTimeline.lastIndex(timeline.pointer, at: time) { $0.time } ?? 0
        var opacity = 1.0
        if style.hideIdlePointer {
            var lastActive = timeline.pointer[index].time
            for click in timeline.clicks.reversed() where click.time <= time {
                lastActive = max(lastActive, min(time, click.releaseTime ?? time))
                break
            }
            opacity = 1 - ((time - lastActive - idleDelay) / fade).clamped(to: 0...1)
            // Coming back from idle: fade in quickly from the moment it moves.
            if opacity == 1, let resumed = resumeTime(timeline.pointer, before: index), time - resumed < 0.12 { opacity = ((time - resumed) / 0.12).clamped(to: 0...1) }
        }
        return .init(position: position, cursor: timeline.pointer[index].cursor, opacity: opacity, pressScale: style.clickPress ? pressScale(timeline.clicks, time: time) : 1)
    }

    /// Start of the current movement if a long rest came before it.
    private static func resumeTime(_ samples: [PointerSample], before index: Int) -> Double? {
        var i = index
        while i > 0, samples[index].time - samples[i].time < 0.2 {
            if samples[i].time - samples[i - 1].time > idleDelay + fade { return samples[i].time }
            i -= 1
        }
        return nil
    }

    static func pressScale(_ clicks: [ClickEvent], time: Double) -> Double {
        let depth = 0.2, down = 0.07, up = 0.2
        var scale = 1.0
        for click in clicks.reversed() where click.time <= time {
            // Keep very short clicks visible.
            let release = max(click.releaseTime ?? .infinity, click.time + down)
            let pressed = min(1, (min(time, release) - click.time) / down)
            let amount = pressed * (2 - pressed)
            if time <= release {
                scale = 1 - depth * amount
            } else if time < release + up {
                let t = (time - release) / up
                // Settles with one small overshoot.
                scale = 1 - depth * amount * cos(t * .pi * 1.25) * pow(1 - t, 2)
            }
            break
        }
        return scale
    }

    // MARK: Keystrokes

    private static func keystroke(_ keys: [KeyEvent], mode: KeystrokeMode, time: Double) -> SceneState.Keystroke? {
        guard let end = EventTimeline.lastIndex(keys, at: time, { $0.time }) else { return nil }
        var index = end
        if mode == .shortcuts {
            while index >= 0, !keys[index].isShortcut { index -= 1 }
            guard index >= 0 else { return nil }
        }
        let last = keys[index]
        let age = time - last.time
        guard age < keyHold + fade else { return nil }
        var label = last.label
        if last.isShortcut {
            // Repeats read as "⌘Z ×3".
            var count = 1, i = index - 1
            while i >= 0, keys[i].label == last.label, keys[i + 1].time - keys[i].time < keyGroupGap { count += 1; i -= 1 }
            if count > 1 { label += " ×\(count)" }
        } else {
            var i = index - 1
            while i >= 0, !keys[i].isShortcut, keys[i + 1].time - keys[i].time < keyGroupGap, label.count < keyLimit { label = keys[i].label + label; i -= 1 }
            if label.count > keyLimit { label = "…" + label.suffix(keyLimit) }
        }
        return .init(label: label, opacity: 1 - ((age - keyHold) / fade).clamped(to: 0...1))
    }
}
