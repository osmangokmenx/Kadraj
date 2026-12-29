import AppKit
import KadrajCore

/// The moment of a capture: the corners of the frame lock around what was taken, then the picture leaves its place and
/// becomes the card. Only decoration. It ignores the mouse, is never part of a capture, and nothing waits for it.
final class CaptureFlight {
    private static var active: Set<ObjectIdentifier> = []
    static var isAnyActive: Bool { !active.isEmpty }

    private let panel: FloatingPanel
    private let dim = CALayer()
    /// Casts the shadow, because the picture itself is clipped to its rounded corners.
    private let carrier = CALayer()
    private let picture = CALayer()
    private let flash = CALayer()
    private let corners = [CAShapeLayer(), CAShapeLayer()]
    private let start: CGRect
    private let origin: CGPoint
    private let began = CACurrentMediaTime()
    private var isOver = false

    /// Seconds the frame stays locked before anything moves.
    private static var hold: Double { 0.13 * pace }
    private static var travel: Double { 0.46 * pace }
    /// Slows everything down, to look at single moments.
    static var pace = 1.0

    /// `nil` when the person prefers less motion, or when there is nothing on a screen to start from.
    /// - Parameters:
    ///   - rect: Where the picture was taken, in screen coordinates.
    ///   - fromOverlay: The rest of the screen was dark a moment ago and lights up again.
    init?(_ image: SendableImage, from rect: CGRect, fromOverlay: Bool) {
        guard !DS.Motion.reduced, rect.width >= 4, rect.height >= 4,
              let screen = NSScreen.screens.first(where: { $0.frame.contains(rect.center) }) else { return nil }
        origin = screen.frame.origin
        start = rect.offsetBy(dx: -origin.x, dy: -origin.y)
        panel = FloatingPanel(level: .captureOverlay)
        panel.hasShadow = false
        panel.ignoresMouseEvents = true
        panel.allowsKey = false
        let view = NSView()
        view.wantsLayer = true
        panel.contentView = view
        panel.setFrame(screen.frame, display: false)
        guard let root = view.layer else { return nil }
        root.frame = CGRect(origin: .zero, size: screen.frame.size)

        dim.frame = root.bounds
        dim.backgroundColor = NSColor.black.withAlphaComponent(0.42).cgColor
        dim.opacity = 0
        carrier.frame = start
        carrier.shadowColor = NSColor.black.cgColor
        carrier.shadowRadius = 26
        carrier.shadowOffset = CGSize(width: 0, height: -12)
        carrier.shadowOpacity = 0
        carrier.shadowPath = Self.outline(start.size, radius: 0)
        picture.frame = carrier.bounds
        picture.contents = image.cgImage
        picture.contentsGravity = .resizeAspectFill
        picture.contentsScale = screen.backingScaleFactor
        picture.minificationFilter = .trilinear
        picture.masksToBounds = true
        picture.cornerCurve = .continuous
        flash.frame = carrier.bounds
        flash.backgroundColor = NSColor.white.cgColor
        flash.opacity = 0
        picture.addSublayer(flash)
        carrier.addSublayer(picture)
        root.addSublayer(dim)
        root.addSublayer(carrier)
        for (index, shape) in corners.enumerated() {
            shape.frame = start.insetBy(dx: -3, dy: -3)
            shape.path = Self.corner(shape.bounds, isSecond: index == 1)
            shape.fillColor = nil
            shape.strokeColor = (index == 0 ? NSColor.white : DS.Palette.bright).cgColor
            shape.lineWidth = 4
            shape.lineCap = .round
            shape.lineJoin = .round
            shape.shadowOpacity = 0.4
            shape.shadowRadius = 2
            shape.shadowOffset = .zero
            root.addSublayer(shape)
        }
        Self.active.insert(ObjectIdentifier(self))
        panel.orderFrontRegardless()
        lock(fromOverlay: fromOverlay)
    }

    // MARK: Steps

    private func lock(fromOverlay: Bool) {
        if fromOverlay { fade(dim, from: 1, to: 0, duration: 0.24 * Self.pace) }
        fade(flash, from: 0.34, to: 0, duration: 0.26 * Self.pace)
        for (index, shape) in corners.enumerated() {
            // From a little outside onto the edge. AppKit layers count upwards, so the first corner is at the top left.
            let way: CGFloat = index == 0 ? -1 : 1, snap = CASpringAnimation(perceptualDuration: 0.2 * Self.pace, bounce: 0.42)
            snap.keyPath = "position"
            snap.fromValue = CGPoint(x: shape.position.x + way * 11, y: shape.position.y - way * 11)
            snap.toValue = shape.position
            snap.duration = snap.settlingDuration
            shape.add(snap, forKey: "snap")
            let leave = CABasicAnimation(keyPath: "opacity")
            leave.fromValue = 1
            leave.toValue = 0
            leave.beginTime = CACurrentMediaTime() + Self.hold * 0.8
            leave.duration = 0.09 * Self.pace
            leave.fillMode = .both
            leave.isRemovedOnCompletion = false
            shape.add(leave, forKey: "leave")
        }
    }

    /// Runs once the frame has been locked long enough to be seen.
    private func afterHold(_ work: @escaping () -> Void) {
        let left = began + Self.hold - CACurrentMediaTime()
        guard left > 0 else { return work() }
        Task {
            try? await Task.sleep(for: .seconds(left))
            work()
        }
    }

    /// Flies to the card. `landed` puts the real card in its place.
    func land(on card: CGRect, radius: CGFloat, landed: @escaping () -> Void) {
        afterHold { [self] in
            guard !isOver else { return }
            let target = card.offsetBy(dx: -origin.x, dy: -origin.y), travel = Self.travel
            let local = CGRect(origin: .zero, size: target.size)
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            // Sideways and downwards at slightly different speeds bend the way into an arc.
            spring(carrier, "position.x", from: start.midX, to: target.midX, travel * 0.92)
            spring(carrier, "position.y", from: start.midY, to: target.midY, travel)
            spring(carrier, "bounds", from: carrier.bounds, to: local, travel * 0.94)
            spring(carrier, "shadowPath", from: carrier.shadowPath, to: Self.outline(target.size, radius: radius), travel * 0.94)
            spring(picture, "position", from: picture.position, to: local.center, travel * 0.94)
            spring(picture, "bounds", from: picture.bounds, to: local, travel * 0.94)
            spring(picture, "cornerRadius", from: 0, to: radius, travel * 0.6)
            let shadow = CAKeyframeAnimation(keyPath: "shadowOpacity")
            shadow.values = [0, 0.5, 0.28]
            shadow.keyTimes = [0, 0.4, 1]
            shadow.duration = travel
            carrier.add(shadow, forKey: "shadowOpacity")
            carrier.shadowOpacity = 0.28
            carrier.bounds = local
            carrier.position = target.center
            carrier.shadowPath = Self.outline(target.size, radius: radius)
            picture.frame = local
            picture.cornerRadius = radius
            CATransaction.commit()
            Task {
                try? await Task.sleep(for: .seconds(travel))
                guard !self.isOver else { return }
                landed()
                self.end(0.12)
            }
        }
    }

    /// For captures that go somewhere else: the picture sinks back into the screen.
    func dissolve() {
        afterHold { [self] in
            guard !isOver else { return }
            let sink = CABasicAnimation(keyPath: "transform.scale")
            sink.fromValue = 1
            sink.toValue = 0.97
            sink.duration = 0.2
            sink.timingFunction = CAMediaTimingFunction(name: .easeOut)
            carrier.add(sink, forKey: "sink")
            end(0.18)
        }
    }

    private func end(_ duration: Double) {
        isOver = true
        panel.dismiss(duration: duration) { [self] in
            picture.contents = nil
            panel.close()
            Self.active.remove(ObjectIdentifier(self))
        }
    }

    // MARK: Helpers

    private func fade(_ layer: CALayer, from: Float, to: Float, duration: Double) {
        let animation = CABasicAnimation(keyPath: "opacity")
        animation.fromValue = from
        animation.toValue = to
        animation.duration = duration
        animation.timingFunction = CAMediaTimingFunction(name: .easeOut)
        layer.add(animation, forKey: "fade")
    }

    private func spring(_ layer: CALayer, _ key: String, from: Any?, to: Any, _ duration: Double) {
        let animation = CASpringAnimation(perceptualDuration: duration, bounce: 0)
        animation.keyPath = key
        animation.fromValue = from
        animation.toValue = to
        animation.duration = animation.settlingDuration
        layer.add(animation, forKey: key)
    }

    private static func outline(_ size: CGSize, radius: CGFloat) -> CGPath {
        let radius = min(radius, size.width / 2, size.height / 2)
        return CGPath(roundedRect: CGRect(origin: .zero, size: size), cornerWidth: radius, cornerHeight: radius, transform: nil)
    }

    private static func corner(_ rect: CGRect, isSecond: Bool) -> CGPath {
        // The shape is written for a coordinate system that counts downwards.
        var flip = CGAffineTransform(translationX: 0, y: rect.height).scaledBy(x: 1, y: -1)
        let path = FrameCorners(arm: 24, radius: 5, isSecond: isSecond).path(in: rect).cgPath
        return path.copy(using: &flip) ?? path
    }
}
