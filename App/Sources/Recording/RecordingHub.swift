import AVFoundation
import KadrajCore

/// Where every capture queue delivers to. Switching the engine or opening the gate takes one short lock.
nonisolated final class RecordingHub: @unchecked Sendable {
    private let lock = NSLock()
    private var engine: RecordingEngine?
    private var isOpen = false
    private var latest: PixelBuffer?
    private var micLevel: Float = 0
    private var stopped: (@Sendable ((any Error)?) -> Void)?

    static func now() -> Double { CMClockGetTime(CMClockGetHostTimeClock()).seconds }

    func use(_ engine: RecordingEngine?) {
        lock.withLock {
            self.engine = engine
            isOpen = false
        }
    }

    /// Starts passing frames on. The newest picture goes first, so a still screen is recorded from the first moment.
    func open(at host: Double) {
        let (target, frame) = lock.withLock { () -> (RecordingEngine?, PixelBuffer?) in
            isOpen = true
            return (engine, latest)
        }
        if let target, let frame { target.addScreen(frame, at: host) }
    }

    var hasPicture: Bool { lock.withLock { latest != nil } }
    /// Peak level of the microphone since the last call, 0...1.
    func takeLevel() -> Float { lock.withLock { defer { micLevel *= 0.75 }; return micLevel } }

    private var active: RecordingEngine? { lock.withLock { isOpen ? engine : nil } }

    func screen(_ buffer: PixelBuffer, at host: Double) {
        lock.withLock { latest = buffer }
        active?.addScreen(buffer, at: host)
    }
    func webcam(_ buffer: PixelBuffer, at host: Double) { active?.addWebcam(buffer, at: host) }
    func audio(_ sample: CMSampleBuffer, source: AudioSource, at host: Double) {
        if source == .microphone {
            let level = AudioLevel.level(sample)
            lock.withLock { micLevel = max(micLevel, level) }
        }
        active?.addAudio(sample, from: source, at: host)
    }
    func pointer(_ point: CGPoint, cursor: Int, at host: Double) { active?.addPointer(point, cursor: cursor, at: host) }
    func click(_ button: ClickEvent.Button, down: Bool, point: CGPoint, at host: Double) { active?.addClick(button, down: down, point: point, at: host) }
    func key(_ label: String, isShortcut: Bool, at host: Double) { active?.addKey(label: label, isShortcut: isShortcut, at: host) }

    func onStop(_ handler: @escaping @Sendable ((any Error)?) -> Void) { lock.withLock { stopped = handler } }
    func streamStopped(_ error: (any Error)?) { lock.withLock { stopped }?(error) }

    func reset() {
        lock.withLock {
            engine = nil
            isOpen = false
            latest = nil
            micLevel = 0
            stopped = nil
        }
    }
}
