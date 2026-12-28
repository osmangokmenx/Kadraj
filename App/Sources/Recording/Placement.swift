import AppKit
import AVFoundation
import KadrajCore

/// Shows the camera picture and a sample key badge exactly where they will be in the output, and lets the person drag
/// them there before recording.
final class PlacementController {
    private let settings: SettingsStore
    private var webcamPanel: PlacementPanel?
    private var badgePanel: PlacementPanel?
    private let webcamView = WebcamPreviewView()
    private let badgeView = NSImageView()
    private var geometry: RecordingGeometry?
    private var region = CGRect.zero
    private var session: AVCaptureSession?

    init(settings: SettingsStore) { self.settings = settings }

    /// `scale` is output pixels per point.
    func show(global rect: CGRect, scale: CGFloat, geometry fixed: RecordingGeometry? = nil, session: AVCaptureSession?, level: NSWindow.Level, draggable: Bool, badge: Bool = true, framing: Bool = true) {
        let recording = settings.value.recording
        region = rect
        self.session = session
        let geometry = fixed ?? RecordingGeometry(sourceSize: rect.size, displayScale: scale, resolution: recording.resolution, codec: recording.codec, framing: recording.framing && framing ? recording.framingBackground : nil)
        self.geometry = geometry

        if recording.webcam.enabled, session != nil {
            let layout = WebcamLayout(recording.webcam), box = layout.rect(in: geometry.outputPixels), frame = screen(box)
            let panel = webcamPanel ?? makePanel(webcamView) { [weak self] center in
                self?.settings.value.recording.webcam.x = center.x
                self?.settings.value.recording.webcam.y = center.y
            }
            webcamPanel = panel
            webcamView.set(session: session, mirrored: layout.mirrored, radius: layout.cornerRadius(for: box) / geometry.scale)
            place(panel, frame, level: level, draggable: draggable)
        } else { webcamPanel?.orderOut(nil) }

        if recording.keystrokes != .off, badge {
            let height = FrameCompositor.badgeHeight(canvas: geometry.outputPixels)
            if let image = FrameCompositor.keystrokeBadge("⌘ K", height: height, maxWidth: geometry.outputPixels.width * 0.9) {
                let size = CGSize(width: image.width, height: image.height), canvas = geometry.outputPixels, margin = min(canvas.width, canvas.height) * 0.02
                let box = CGRect(center: CGPoint(x: canvas.width * recording.keystrokeX, y: canvas.height * recording.keystrokeY), size: size)
                    .pushed(inside: CGRect(origin: .zero, size: canvas).insetBy(dx: margin, dy: margin))
                let panel = badgePanel ?? makePanel(badgeView) { [weak self] center in
                    self?.settings.value.recording.keystrokeX = center.x
                    self?.settings.value.recording.keystrokeY = center.y
                }
                badgePanel = panel
                badgeView.image = NSImage(cgImage: image, size: CGSize(width: size.width / geometry.scale, height: size.height / geometry.scale))
                badgeView.imageScaling = .scaleProportionallyUpOrDown
                place(panel, screen(box), level: level, draggable: draggable)
            }
        } else { badgePanel?.orderOut(nil) }
    }

    func setSession(_ session: AVCaptureSession?) {
        self.session = session
        webcamView.set(session: session)
        if session == nil { webcamPanel?.orderOut(nil) }
    }

    func hide() {
        webcamPanel?.orderOut(nil)
        badgePanel?.orderOut(nil)
    }

    private func makePanel(_ view: NSView, moved: @escaping (CGPoint) -> Void) -> PlacementPanel {
        let panel = PlacementPanel()
        panel.contentView = view
        panel.onMove = { [weak self, weak panel] in
            guard let self, let panel, let geometry else { return }
            // Back to unit coordinates of the output.
            let center = panel.frame.center
            let x = geometry.contentRect.minX + (center.x - region.minX) * geometry.scale, y = geometry.contentRect.minY + (region.maxY - center.y) * geometry.scale
            moved(CGPoint(x: (x / geometry.outputPixels.width).clamped(to: 0...1), y: (y / geometry.outputPixels.height).clamped(to: 0...1)))
        }
        return panel
    }

    private func screen(_ box: CGRect) -> CGRect {
        guard let geometry else { return .zero }
        let s = geometry.scale, c = geometry.contentRect
        return CGRect(x: region.minX + (box.minX - c.minX) / s, y: region.maxY - (box.maxY - c.minY) / s, width: box.width / s, height: box.height / s)
    }

    private func place(_ panel: PlacementPanel, _ frame: CGRect, level: NSWindow.Level, draggable: Bool) {
        panel.level = level
        panel.ignoresMouseEvents = !draggable
        if !panel.isDragging { panel.setFrame(frame, display: true) }
        if !panel.isVisible { panel.orderFrontRegardless() }
    }
}

final class PlacementPanel: FloatingPanel {
    var onMove: () -> Void = {}
    private(set) var isDragging = false
    private var grab = CGPoint.zero

    init() {
        super.init()
        allowsKey = false
    }

    override func sendEvent(_ event: NSEvent) {
        switch event.type {
        case .leftMouseDown:
            isDragging = true
            grab = CGPoint(x: NSEvent.mouseLocation.x - frame.minX, y: NSEvent.mouseLocation.y - frame.minY)
            NSCursor.closedHand.set()
        case .leftMouseDragged: setFrameOrigin(CGPoint(x: NSEvent.mouseLocation.x - grab.x, y: NSEvent.mouseLocation.y - grab.y))
        case .leftMouseUp:
            isDragging = false
            NSCursor.openHand.set()
            onMove()
        default: super.sendEvent(event)
        }
    }
}

final class WebcamPreviewView: NSView {
    private let preview = AVCaptureVideoPreviewLayer()

    init() {
        super.init(frame: .zero)
        wantsLayer = true
        layer?.masksToBounds = true
        layer?.backgroundColor = DS.Palette.ink.cgColor
        layer?.borderColor = NSColor.white.withAlphaComponent(0.9).cgColor
        layer?.borderWidth = 2
        preview.videoGravity = .resizeAspectFill
        layer?.addSublayer(preview)
        setAccessibilityElement(true)
        setAccessibilityLabel(String(localized: "Camera preview. Drag to move it."))
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("not used") }

    override func layout() {
        super.layout()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        preview.frame = bounds
        CATransaction.commit()
    }

    func set(session: AVCaptureSession?, mirrored: Bool = true, radius: CGFloat? = nil) {
        if preview.session !== session { preview.session = session }
        if let connection = preview.connection, connection.isVideoMirroringSupported {
            connection.automaticallyAdjustsVideoMirroring = false
            connection.isVideoMirrored = mirrored
        }
        if let radius { layer?.cornerRadius = radius }
        window?.invalidateShadow()
    }
}
