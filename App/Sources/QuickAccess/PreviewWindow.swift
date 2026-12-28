import AppKit
import AVKit
import KadrajCore

/// View-only preview of one capture. Space or Escape closes it.
final class PreviewWindow: NSPanel {
    private var player: AVPlayer?
    private static var open: [UUID: PreviewWindow] = [:]

    static func show(_ item: CaptureItem) async throws {
        if let existing = open[item.id] {
            existing.makeKeyAndOrderFront(nil)
            return
        }
        let file = try await item.ready().file
        let window = try PreviewWindow(item: item, file: file)
        open[item.id] = window
        window.center()
        window.present()
        window.makeKey()
        window.player?.play()
    }

    private init(item: CaptureItem, file: URL) throws {
        let area = NSScreen.underPointer?.visibleFrame.size ?? CGSize(width: 1200, height: 800), points = item.pointSize
        let factor = min(1, area.width * 0.8 / max(points.width, 1), area.height * 0.8 / max(points.height, 1))
        let size = CGSize(width: max(320, points.width * factor), height: max(200, points.height * factor))
        super.init(contentRect: CGRect(origin: .zero, size: size), styleMask: [.titled, .closable, .resizable, .fullSizeContentView, .nonactivatingPanel], backing: .buffered, defer: false)
        title = item.name
        isReleasedWhenClosed = false
        level = .floating
        hidesOnDeactivate = false
        titlebarAppearsTransparent = true
        titleVisibility = .hidden
        isMovableByWindowBackground = true
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        backgroundColor = .black
        minSize = CGSize(width: 240, height: 160)
        if item.kind == .recording {
            let view = AVPlayerView(), player = AVPlayer(url: file)
            view.controlsStyle = .floating
            view.videoGravity = .resizeAspect
            view.showsFullScreenToggleButton = true
            view.player = player
            self.player = player
            contentView = view
        } else {
            guard let image = NSImage(contentsOf: file) else { throw KadrajError.fileNotReadable }
            image.size = points
            let view = NSImageView(image: image)
            view.imageScaling = .scaleProportionallyUpOrDown
            view.animates = true
            view.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
            view.setContentCompressionResistancePriority(.defaultLow, for: .vertical)
            contentView = view
        }
        setContentSize(size)
    }

    override var canBecomeKey: Bool { true }

    override func close() {
        player?.pause()
        player?.replaceCurrentItem(with: nil)
        Self.open = Self.open.filter { $0.value !== self }
        super.close()
    }

    override func cancelOperation(_ sender: Any?) { close() }
    override func sendEvent(_ event: NSEvent) {
        if event.type == .keyDown, event.keyCode == 49 { close() } else { super.sendEvent(event) }
    }
}
