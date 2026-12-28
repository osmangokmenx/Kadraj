import AVFoundation
import CoreMedia
import CoreVideo
import Foundation

/// Receives the separate, untouched sources of a recording. Nothing is attached by default.
public protocol RecordingSink: Sendable {
    func screen(_ frame: PixelBuffer, at time: Double)
    func webcam(_ frame: PixelBuffer, at time: Double)
    func cursor(_ index: Int, image: SendableImage)
    func audio(_ buffer: AVAudioPCMBuffer, source: AudioSource, at time: Double)
    func finish(_ document: RecordingDocument) async throws
    func cancel()
}

public struct RecordingStatistics: Sendable, Equatable {
    public var received = 0
    public var encoded = 0
    /// Frames the encoder could not take in time.
    public var droppedByEncoder = 0
    /// Animation frames skipped after a stall.
    public var droppedLate = 0
    /// Frames shown together with a neighbour because the screen updated faster than the chosen rate.
    public var coalesced = 0
    public var failedRenders = 0
    /// Seconds spent per output frame on compositing and handing over to the encoder.
    public var frameTimes: [Double] = []

    public var dropped: Int { droppedByEncoder + droppedLate + failedRenders }

    public func percentile(_ p: Double) -> Double {
        guard !frameTimes.isEmpty else { return 0 }
        let sorted = frameTimes.sorted()
        return sorted[min(sorted.count - 1, Int(Double(sorted.count) * p))]
    }
}

public struct RecordingConfiguration: Sendable {
    public var geometry: RecordingGeometry
    public var style: RecordingStyle
    public var framesPerSecond: Double
    public var codec: VideoCodecChoice
    public var quality: VideoQuality
    public var audioSources: Set<AudioSource>
    public var separateTracks: Bool

    public init(
        geometry: RecordingGeometry, style: RecordingStyle, framesPerSecond: Double = 60, codec: VideoCodecChoice = .hevc,
        quality: VideoQuality = .high, audioSources: Set<AudioSource> = [], separateTracks: Bool = false
    ) {
        self.geometry = geometry
        self.style = style
        self.framesPerSecond = framesPerSecond
        self.codec = codec
        self.quality = quality
        self.audioSources = audioSources
        self.separateTracks = separateTracks
    }
}

public enum RecordingIssue: Sendable, Equatable { case lowDiskSpace, failed(KadrajError) }

/// Collects separate streams on one timeline and renders them live.
///
/// All input times are host seconds. The engine has no clock of its own: `start(clock:)` drives it in the app, tests call
/// `tick(now:)` with invented times and get the same result.
public final class RecordingEngine: @unchecked Sendable {
    private struct Audio: @unchecked Sendable { let buffer: AVAudioPCMBuffer }

    public let configuration: RecordingConfiguration
    public let workingFile: URL
    public let compositor: FrameCompositor
    private let writer: MovieWriter
    private let sinks: [any RecordingSink]
    private let mixer: AudioMixer?
    private let lookAhead: Double
    private let smoothingReach: Double

    private let lock = NSLock()
    private var timeline = PauseTimeline()
    private var events = EventTimeline()
    private var frames: [(time: Double, frame: PixelBuffer)] = []
    /// Newest frame seen while paused, shown right after resuming.
    private var pausedFrame: PixelBuffer?
    private var webcamFrames: [(time: Double, frame: PixelBuffer)] = []
    private var lastPointer: (point: CGPoint, cursor: Int)?
    private var statistics = RecordingStatistics()
    private var ended = false
    private var issueReported = false
    private var handler: (@Sendable (RecordingIssue) -> Void)?

    private let renderQueue = DispatchQueue(label: "io.github.kadraj.render", qos: .userInteractive)
    private let audioQueue = DispatchQueue(label: "io.github.kadraj.audio", qos: .userInitiated)
    // Only touched on `renderQueue`.
    private var scheduler: FrameScheduler
    private var timer: (any DispatchSourceTimer)?
    private var lastDiskCheck = 0.0
    private let minimumFreeSpace: Int64

    public init(
        configuration: RecordingConfiguration, workingFile: URL, sinks: [any RecordingSink] = [], images: (UUID) -> CGImage? = { _ in nil },
        minimumFreeSpace: Int64 = 400 << 20
    ) throws {
        self.configuration = configuration
        self.workingFile = workingFile
        self.sinks = sinks
        self.minimumFreeSpace = minimumFreeSpace
        compositor = try FrameCompositor(geometry: configuration.geometry, style: configuration.style, images: images)
        mixer = configuration.audioSources.isEmpty ? nil : try AudioMixer(sources: configuration.audioSources, separate: configuration.separateTracks)
        let size = configuration.geometry.outputPixels
        writer = try MovieWriter(url: workingFile, configuration: MovieConfiguration(
            size: size, framesPerSecond: configuration.framesPerSecond, codec: configuration.codec,
            bitRate: RecordingGeometry.bitRate(size: size, framesPerSecond: configuration.framesPerSecond, codec: configuration.codec, quality: configuration.quality),
            audioTracks: mixer?.trackCount ?? 0
        ))
        scheduler = FrameScheduler(framesPerSecond: configuration.framesPerSecond)
        lookAhead = SceneEvaluator.lookAhead(configuration.style, framesPerSecond: configuration.framesPerSecond)
        smoothingReach = max(0, min(SceneEvaluator.smoothingReach, lookAhead - 0.01))
    }

    public func onIssue(_ handler: @escaping @Sendable (RecordingIssue) -> Void) { lock.withLock { self.handler = handler } }

    private func report(_ issue: RecordingIssue) {
        let target = lock.withLock { () -> (@Sendable (RecordingIssue) -> Void)? in
            defer { issueReported = true }
            return issueReported ? nil : handler
        }
        target?(issue)
    }

    // MARK: Input

    public func addScreen(_ frame: PixelBuffer, at host: Double) {
        lock.withLock {
            guard !ended else { return }
            timeline.begin(at: host)
            guard let time = timeline.media(host) else {
                pausedFrame = frame
                return
            }
            statistics.received += 1
            if let last = frames.last, time <= last.time { return }
            frames.append((time, frame))
        }
        if !sinks.isEmpty, let time = lock.withLock({ timeline.media(host) }) { sinks.forEach { $0.screen(frame, at: time) } }
    }

    public func addWebcam(_ frame: PixelBuffer, at host: Double) {
        guard let time = lock.withLock({ () -> Double? in
            guard !ended, let time = timeline.media(host) else { return nil }
            webcamFrames.append((time, frame))
            return time
        }) else { return }
        sinks.forEach { $0.webcam(frame, at: time) }
    }

    public func addCursor(_ index: Int, image: CGImage, info: CursorInfo) {
        compositor.setCursor(index, image: image, info: info)
        lock.withLock {
            while events.cursors.count <= index { events.cursors.append(info) }
            events.cursors[index] = info
        }
        sinks.forEach { $0.cursor(index, image: SendableImage(image)) }
    }

    /// `point` is in source points, origin top-left.
    public func addPointer(_ point: CGPoint, cursor: Int, at host: Double) {
        lock.withLock {
            lastPointer = (point, cursor)
            guard let time = timeline.media(host) else { return }
            events.add(PointerSample(time: time, x: point.x, y: point.y, cursor: cursor))
        }
    }

    public func addClick(_ button: ClickEvent.Button, down: Bool, point: CGPoint, at host: Double) {
        lock.withLock {
            guard let time = timeline.media(host) else {
                if !down { events.release(button, at: timeline.clampedMedia(host)) }
                return
            }
            if down { events.add(ClickEvent(time: time, x: point.x, y: point.y, button: button)) } else { events.release(button, at: time) }
        }
    }

    /// Ignored unless keystroke display was enabled for this recording.
    public func addKey(label: String, isShortcut: Bool, at host: Double) {
        guard configuration.style.keystrokes != .off, isShortcut || configuration.style.keystrokes == .all else { return }
        lock.withLock {
            guard let time = timeline.media(host) else { return }
            events.keys.append(KeyEvent(time: max(time, events.keys.last?.time ?? 0), label: label, isShortcut: isShortcut))
        }
    }

    public func addAudio(_ sample: CMSampleBuffer, from source: AudioSource, at host: Double) {
        guard let buffer = AudioMixer.pcm(sample) else { return }
        addAudio(buffer, from: source, at: host)
    }

    public func addAudio(_ buffer: AVAudioPCMBuffer, from source: AudioSource, at host: Double) {
        guard configuration.audioSources.contains(source) else { return }
        let rate = buffer.format.sampleRate, duration = Double(buffer.frameLength) / rate
        let parts = lock.withLock { ended ? [] : timeline.recordedParts(start: host, duration: duration) }
        guard !parts.isEmpty else { return }
        let box = Audio(buffer: buffer)
        audioQueue.async { [self] in
            for part in parts {
                let from = Int((part.offset * rate).rounded()), count = min(Int((part.length * rate).rounded()), Int(box.buffer.frameLength) - from)
                let whole = from == 0 && count == Int(box.buffer.frameLength)
                guard let piece = whole ? box.buffer : AudioMixer.slice(box.buffer, from: from, count: count) else { continue }
                do { try mixer?.add(piece, from: source, mediaTime: part.media) } catch { fail(error) }
                sinks.forEach { $0.audio(piece, source: source, at: part.media) }
            }
        }
    }

    // MARK: Control

    public func pause(at host: Double) { lock.withLock { timeline.pause(at: host) } }

    public func resume(at host: Double) {
        lock.withLock {
            guard timeline.isPaused else { return }
            timeline.resume(at: host)
            guard timeline.origin != nil else { return }
            let time = timeline.clampedMedia(host)
            // The screen may have changed while paused, and a new frame only comes when it changes again.
            if let frame = pausedFrame {
                if let last = frames.last, last.time >= time { frames.removeAll { $0.time >= time } }
                frames.append((time, frame))
            }
            pausedFrame = nil
            if let pointer = lastPointer { events.add(PointerSample(time: time, x: pointer.point.x, y: pointer.point.y, cursor: pointer.cursor)) }
        }
    }

    public var isPaused: Bool { lock.withLock { timeline.isPaused } }
    public func elapsed(at host: Double) -> Double { lock.withLock { timeline.clampedMedia(host) } }
    public var currentStatistics: RecordingStatistics { lock.withLock { statistics } }

    /// Runs the engine from a high-priority timer.
    public func start(clock: @escaping @Sendable () -> Double) {
        renderQueue.async { [self] in
            let timer = DispatchSource.makeTimerSource(flags: .strict, queue: renderQueue)
            timer.schedule(deadline: .now(), repeating: 1 / configuration.framesPerSecond, leeway: .microseconds(200))
            timer.setEventHandler { [weak self] in self?.advance(now: clock()) }
            self.timer = timer
            timer.resume()
        }
    }

    /// One manual step, for tests and offline use.
    public func tick(now: Double) { renderQueue.sync { advance(now: now) } }

    // MARK: Rendering (render queue)

    private func advance(now: Double, final: Bool = false) {
        let (limit, sources, state) = lock.withLock { () -> (Double, [Double], EventTimeline) in
            let limit = timeline.clampedMedia(final ? now : now - lookAhead)
            let last = scheduler.last ?? -1
            return (limit, frames.lazy.map(\.time).filter { $0 > last && $0 <= limit }, events)
        }
        guard scheduler.last != nil || !sources.isEmpty else { return }
        let style = configuration.style, reach = smoothingReach
        let plan = scheduler.plan(sources: sources, until: limit) { a, b in
            style.webcam != nil || SceneEvaluator.evaluate(state, style: style, time: a, reach: reach) != SceneEvaluator.evaluate(state, style: style, time: b, reach: reach)
        }
        for time in plan.times { render(time, events: state) }
        lock.withLock {
            statistics.coalesced += plan.coalesced
            statistics.droppedLate += plan.late
            // Keep the frame on screen and everything still to come.
            if let shown = frames.lastIndex(where: { $0.time <= (scheduler.last ?? 0) }), shown > 0 { frames.removeFirst(shown) }
            if let shown = webcamFrames.lastIndex(where: { $0.time <= (scheduler.last ?? 0) }), shown > 0 { webcamFrames.removeFirst(shown) }
            if sinks.isEmpty { events.trimPointer(before: (scheduler.last ?? 0) - 12) }
        }
        pumpAudio(until: limit)
        checkDisk(now)
    }

    private func render(_ time: Double, events: EventTimeline) {
        let began = ProcessInfo.processInfo.systemUptime
        let (source, webcam) = lock.withLock { (frames.last { $0.time <= time }?.frame, webcamFrames.last { $0.time <= time }?.frame ?? webcamFrames.first?.frame) }
        guard let source else { return }
        let scene = SceneEvaluator.evaluate(events, style: configuration.style, time: time, reach: smoothingReach)
        do {
            let output: PixelBuffer
            if compositor.isPassthrough(source, scene: scene) {
                FrameCompositor.tag(source.buffer)
                output = source
            } else {
                output = try compositor.render(source: source, webcam: webcam, scene: scene)
            }
            // The encoder sometimes hesitates a little longer than one frame. New frames wait in `frames` meanwhile and keep their
            // times, so it is better to catch up than to lose one.
            let accepted = try writer.append(output, at: time, patience: max(0.05, 4 / configuration.framesPerSecond))
            let elapsed = ProcessInfo.processInfo.systemUptime - began
            lock.withLock {
                if accepted { statistics.encoded += 1 } else { statistics.droppedByEncoder += 1 }
                statistics.frameTimes.append(elapsed)
            }
        } catch {
            lock.withLock { statistics.failedRenders += 1 }
            fail(error)
        }
    }

    private func pumpAudio(until time: Double, finalEnd: Double? = nil) {
        guard let mixer else { return }
        let work = { @Sendable [self] in
            do {
                for (track, chunk) in mixer.drain(deadline: time - 0.35, finalEnd: finalEnd) { try writer.append(AudioMixer.sampleBuffer(chunk), track: track) }
                try writer.flushAudio()
            } catch { fail(error) }
        }
        if finalEnd == nil { audioQueue.async(execute: work) } else { audioQueue.sync(execute: work) }
    }

    private func checkDisk(_ now: Double) {
        guard now - lastDiskCheck > 2 else { return }
        lastDiskCheck = now
        if let free = DiskSpace.available(at: workingFile), free < minimumFreeSpace { report(.lowDiskSpace) }
    }

    private func fail(_ error: any Error) { report(.failed(error as? KadrajError ?? .recordingFailed((error as NSError).localizedDescription))) }

    // MARK: Ending

    /// Renders what is pending and closes the working movie.
    @discardableResult
    public func finish(at host: Double) async throws -> RecordingDocument {
        let end = lock.withLock { () -> Double in
            let end = timeline.clampedMedia(host)
            timeline.pause(at: host)
            ended = true
            return end
        }
        await withCheckedContinuation { (done: CheckedContinuation<Void, Never>) in
            renderQueue.async { [self] in
                timer?.cancel()
                timer = nil
                advance(now: host, final: true)
                audioQueue.sync {}
                pumpAudio(until: end, finalEnd: end)
                done.resume()
            }
        }
        let document = lock.withLock {
            RecordingDocument(sourceSize: configuration.geometry.sourceSize, pixelScale: configuration.geometry.scale, framesPerSecond: configuration.framesPerSecond,
                              duration: end, events: events, style: configuration.style)
        }
        defer { lock.withLock { frames.removeAll(); webcamFrames.removeAll(); pausedFrame = nil } }
        do {
            try await writer.finish(at: end, frameDuration: 1 / configuration.framesPerSecond)
        } catch {
            await finishSinks(document)
            throw error
        }
        await finishSinks(document)
        return document
    }

    /// The finished movie matters most: when an extra output fails, only that output is thrown away.
    private func finishSinks(_ document: RecordingDocument) async {
        for sink in sinks {
            do { try await sink.finish(document) } catch { sink.cancel() }
        }
    }

    /// Stops and deletes everything.
    public func cancel() {
        lock.withLock { ended = true }
        renderQueue.sync {
            timer?.cancel()
            timer = nil
        }
        audioQueue.sync {}
        writer.cancel()
        sinks.forEach { $0.cancel() }
        lock.withLock { frames.removeAll(); webcamFrames.removeAll(); pausedFrame = nil }
        try? FileManager.default.removeItem(at: workingFile)
    }
}
