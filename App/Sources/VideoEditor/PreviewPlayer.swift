import AppKit
import AVFoundation
import KadrajCore

/// Plays an edit. A changed cut loads in a second, hidden player and takes over once its first picture is ready, so the
/// preview never flashes while someone edits.
final class PreviewPlayer: NSView {
    private final class Stage {
        let player = AVPlayer()
        let layer: AVPlayerLayer
        var watchers: [NSKeyValueObservation] = []

        init() {
            layer = AVPlayerLayer(player: player)
            layer.videoGravity = .resizeAspect
            layer.actions = ["bounds": NSNull(), "position": NSNull(), "opacity": NSNull()]
            player.actionAtItemEnd = .pause
            player.allowsExternalPlayback = false
        }

        func clear() {
            watchers = []
            player.pause()
            player.replaceCurrentItem(with: nil)
        }
    }

    private struct Pending {
        var composition: EditComposition
        var hasSeeked = false
        var hasLanded = false
    }

    private var front = Stage()
    private var back = Stage()
    private let still = CALayer()
    private var pending: Pending?
    private var link: CADisplayLink?
    private(set) var composition: EditComposition?
    private(set) var isPlaying = false
    /// Where the person wants to be. While playing this follows the player.
    private(set) var time = 0.0
    private var isSeeking = false
    /// The cut changed and its new version is still being put together, so the times of the old one mean nothing.
    private var isHeld = false
    private var lastSeek: (time: Double, exact: Bool)?
    private var wantsExact = true

    var onTime: () -> Void = {}
    var onPlaying: () -> Void = {}
    var onFailure: (any Error) -> Void = { _ in }
    var onLayout: () -> Void = {}
    /// Called whenever a new edit became visible.
    var onSwap: () -> Void = {}
    /// Time from the request to the picture, newest last. Read by the performance test.
    private(set) var seekTimes: [Double] = []

    init() {
        super.init(frame: .zero)
        wantsLayer = true
        still.contentsGravity = .resizeAspect
        still.isHidden = true
        still.actions = ["contents": NSNull(), "hidden": NSNull(), "bounds": NSNull(), "position": NSNull()]
        for item in [back.layer, front.layer, still] { layer?.addSublayer(item) }
        back.layer.opacity = 0
        setAccessibilityElement(true)
        setAccessibilityRole(.image)
        setAccessibilityLabel(String(localized: "Video preview"))
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("not used") }

    override var isFlipped: Bool { true }

    override func layout() {
        super.layout()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        for item in [front.layer, back.layer, still] { item.frame = bounds }
        CATransaction.commit()
        onLayout()
    }

    /// Where the picture sits inside the view.
    var pictureRect: CGRect {
        guard let size = composition?.videoComposition.renderSize, size.width > 0, bounds.width > 0 else { return .zero }
        return AVMakeRect(aspectRatio: size, insideRect: bounds)
    }

    var duration: Double { composition?.duration ?? 0 }

    // MARK: Content

    /// Shows another version of the edit at `time`. Same cuts only swap the drawing, so playback goes on.
    func show(_ next: EditComposition, at time: Double) {
        isHeld = false
        let current = pending?.composition ?? composition
        if let current, current.renderer.document.edits.pieces == next.renderer.document.edits.pieces, (current.renderer.document.style.webcam == nil) == (next.renderer.document.style.webcam == nil),
           let item = (pending == nil ? front : back).player.currentItem {
            item.videoComposition = next.videoComposition
            item.audioMix = next.audioMix
            if pending == nil {
                composition = next
                // A paused player keeps showing the old drawing until it is asked for the frame again.
                if !isPlaying { seek(to: time, exact: true, force: true) }
                onSwap()
            } else { pending?.composition = next }
            return
        }
        self.time = time
        pending = Pending(composition: next)
        back.clear()
        let item = AVPlayerItem(asset: next.composition)
        item.videoComposition = next.videoComposition
        item.audioMix = next.audioMix
        item.audioTimePitchAlgorithm = .spectral
        let update: @Sendable () -> Void = { [weak self] in DispatchQueue.main.async { self?.advance(item) } }
        back.watchers = [
            item.observe(\.status) { _, _ in update() },
            back.layer.observe(\.isReadyForDisplay) { _, _ in update() }
        ]
        back.player.replaceCurrentItem(with: item)
    }

    private func advance(_ item: AVPlayerItem) {
        guard var next = pending, back.player.currentItem === item else { return }
        if item.status == .failed {
            pending = nil
            back.clear()
            onFailure(item.error ?? KadrajError.fileNotReadable)
            return
        }
        guard item.status == .readyToPlay else { return }
        if !next.hasSeeked {
            next.hasSeeked = true
            pending = next
            let start = EditTime.media(min(time, next.composition.duration))
            back.player.seek(to: start, toleranceBefore: .zero, toleranceAfter: .zero) { [weak self] _ in
                DispatchQueue.main.async {
                    guard let self, self.back.player.currentItem === item else { return }
                    self.pending?.hasLanded = true
                    self.advance(item)
                }
            }
            return
        }
        guard next.hasLanded, back.layer.isReadyForDisplay else { return }
        pending = nil
        swap(&front, &back)
        composition = next.composition
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        front.layer.opacity = 1
        back.layer.opacity = 0
        CATransaction.commit()
        front.watchers = []
        back.clear()
        isSeeking = false
        lastSeek = nil
        if isPlaying { front.player.play() } else { seek(to: time, exact: true) }
        onSwap()
        onLayout()
    }

    /// A single picture in front of the video, for looking at material that is not part of the edit right now.
    func showStill(_ image: CGImage?) {
        still.contents = image
        still.isHidden = image == nil
    }

    /// Remembers a time in a cut that is about to arrive with `show`, and leaves the picture alone until then.
    func hold(at time: Double) {
        self.time = max(0, time)
        isHeld = true
    }

    /// Nothing new will arrive after all.
    func release() {
        isHeld = false
        time = min(time, duration)
    }

    // MARK: Transport

    func play() {
        guard !isPlaying, composition != nil else { return }
        isPlaying = true
        if time >= duration - 0.02 { time = 0 }
        if pending == nil, !isHeld {
            let player = front.player
            player.seek(to: EditTime.media(time), toleranceBefore: .zero, toleranceAfter: .zero) { [weak self] _ in
                DispatchQueue.main.async { if let self, self.isPlaying, self.front.player === player { player.play() } }
            }
        }
        if link == nil {
            link = displayLink(target: self, selector: #selector(tick))
            link?.add(to: .main, forMode: .common)
        }
        onPlaying()
    }

    func pause() {
        guard isPlaying else { return }
        isPlaying = false
        front.player.pause()
        link?.invalidate()
        link = nil
        if pending == nil, !isHeld { time = front.player.currentTime().seconds.clamped(to: 0...max(0, duration)) }
        onTime()
        onPlaying()
    }

    @objc private func tick() {
        guard isPlaying, !isHeld, pending == nil, front.player.timeControlStatus == .playing || time > 0 else { return }
        let now = front.player.currentTime().seconds
        guard now.isFinite else { return }
        if now >= duration - 0.005 {
            pause()
            time = duration
            onTime()
        } else if front.player.timeControlStatus == .playing {
            time = now
            onTime()
        }
    }

    /// Follows the pointer: while one seek is on its way only the newest target is remembered.
    func seek(to wanted: Double, exact: Bool, force: Bool = false) {
        time = max(0, isHeld ? wanted : min(wanted, pending?.composition.duration ?? duration))
        wantsExact = exact
        if force { lastSeek = nil }
        guard !isSeeking, !isHeld, pending == nil, composition != nil else { return }
        startSeek()
    }

    private func startSeek() {
        let target = time, exact = wantsExact, player = front.player
        guard lastSeek?.time != target || (exact && lastSeek?.exact != true) else { return }
        isSeeking = true
        lastSeek = (target, exact)
        let slack = exact ? CMTime.zero : EditTime.media(0.05), began = CACurrentMediaTime()
        // The very last moment has no picture of its own.
        let safe = min(target, max(0, duration - 0.001))
        player.seek(to: EditTime.media(safe), toleranceBefore: slack, toleranceAfter: slack) { [weak self] done in
            DispatchQueue.main.async {
                guard let self, self.front.player === player else { return }
                self.isSeeking = false
                if done {
                    self.seekTimes.append(CACurrentMediaTime() - began)
                    if self.seekTimes.count > 2000 { self.seekTimes.removeFirst(1000) }
                }
                if !self.isPlaying, !self.isHeld { self.startSeek() }
            }
        }
    }

    var isIdle: Bool { !isSeeking && !isHeld && pending == nil && composition != nil }

    func tearDown() {
        link?.invalidate()
        link = nil
        isPlaying = false
        pending = nil
        composition = nil
        front.clear()
        back.clear()
        still.contents = nil
    }
}

nonisolated enum EditTime {
    static func media(_ seconds: Double) -> CMTime { CMTime(seconds: seconds, preferredTimescale: 60_000) }
}
