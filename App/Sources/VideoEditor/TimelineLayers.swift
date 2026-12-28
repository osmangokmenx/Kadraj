import AppKit
import KadrajCore

/// Draws small pictures for layers, with the origin at the top left.
enum LayerPicture {
    static func make(_ size: CGSize, _ backing: CGFloat, _ draw: () -> Void) -> CGImage? {
        let width = Int((size.width * backing).rounded(.up)), height = Int((size.height * backing).rounded(.up))
        guard width > 0, height > 0, width < 16_000, let bitmap = try? Bitmap(width: width, height: height, colorSpace: Bitmap.sRGB) else { return nil }
        let context = bitmap.context
        context.translateBy(x: 0, y: CGFloat(height))
        context.scaleBy(x: backing, y: -backing)
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(cgContext: context, flipped: true)
        draw()
        NSGraphicsContext.restoreGraphicsState()
        return try? bitmap.makeImage()
    }

    /// A small dark label with an optional symbol.
    static func chip(_ text: String, symbol: String?, backing: CGFloat) -> (image: CGImage, size: CGSize)? {
        let label = NSAttributedString(string: text, attributes: [.font: NSFont.monospacedDigitSystemFont(ofSize: 10, weight: .semibold), .foregroundColor: NSColor.white])
        let icon = symbol.flatMap { NSImage(systemSymbolName: $0, accessibilityDescription: nil)?.withSymbolConfiguration(.init(pointSize: 9, weight: .bold).applying(.init(paletteColors: [.white]))) }
        let words = label.size(), left = icon.map { $0.size.width + (text.isEmpty ? 0 : 3) } ?? 0
        let size = CGSize(width: (words.width + left + 10).rounded(.up), height: 16)
        guard let image = make(size, backing, {
            NSColor.black.withAlphaComponent(0.62).setFill()
            NSBezierPath(roundedRect: CGRect(origin: .zero, size: size), xRadius: 5, yRadius: 5).fill()
            if let icon { icon.draw(in: CGRect(x: 5, y: (size.height - icon.size.height) / 2, width: icon.size.width, height: icon.size.height), from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true, hints: nil) }
            label.draw(at: CGPoint(x: 5 + left, y: (size.height - words.height) / 2))
        }) else { return nil }
        return (image, size)
    }
}

/// One section with its row of pictures.
nonisolated final class SectionLayer: CALayer {
    private let clip = CALayer()
    private let rim = CALayer()
    private let badge = CALayer()
    private var tiles: [Int: CALayer] = [:]
    private var badgeText = ""

    override init() {
        super.init()
        for item in [self, clip, rim, badge] { item.actions = TimelineContent.still }
        cornerRadius = 7
        cornerCurve = .continuous
        clip.cornerRadius = 7
        clip.cornerCurve = .continuous
        clip.masksToBounds = true
        rim.cornerRadius = 7
        rim.cornerCurve = .continuous
        rim.zPosition = 3
        badge.zPosition = 4
        [clip, rim, badge].forEach(addSublayer)
    }

    override init(layer: Any) { super.init(layer: layer) }
    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("not used") }

    @MainActor func style(isSelected: Bool, isMuted: Bool, speed: Double, volume: Double, backing: CGFloat) {
        clip.frame = bounds
        rim.frame = bounds
        backgroundColor = NSColor.labelColor.withAlphaComponent(0.07).cgColor
        rim.borderWidth = isSelected ? 2.5 : 1
        rim.borderColor = (isSelected ? DS.Palette.accent : NSColor.labelColor.withAlphaComponent(DS.highContrast ? 0.6 : 0.14)).cgColor
        var text = speed == 1 ? "" : "\(speed.formatted(.number.precision(.fractionLength(0...2))))×"
        if !isMuted, volume != 1 { text += (text.isEmpty ? "" : "  ") + volume.formatted(.percent.precision(.fractionLength(0))) }
        let symbol = isMuted ? "speaker.slash.fill" : nil, key = "\(text)|\(isMuted)|\(backing)"
        if key != badgeText {
            badgeText = key
            let chip = text.isEmpty && symbol == nil ? nil : LayerPicture.chip(text, symbol: symbol, backing: backing)
            badge.contents = chip?.image
            badge.bounds.size = chip?.size ?? .zero
        }
        badge.isHidden = badge.contents == nil || badge.bounds.width + 12 > bounds.width
        badge.position = CGPoint(x: 6 + badge.bounds.width / 2, y: 6 + badge.bounds.height / 2)
    }

    func setTiles(_ numbers: [Int], _ content: (Int) -> (CGRect, CGImage?)) {
        let wanted = Set(numbers)
        var spare = tiles.filter { !wanted.contains($0.key) }
        for number in numbers {
            let layer: CALayer
            if let existing = tiles[number] { layer = existing } else if let (old, reused) = spare.popFirst() {
                tiles[old] = nil
                layer = reused
            } else {
                layer = CALayer()
                layer.actions = TimelineContent.still
                layer.contentsGravity = .resizeAspectFill
                layer.masksToBounds = true
                clip.addSublayer(layer)
            }
            tiles[number] = layer
            let (frame, image) = content(number)
            layer.frame = frame
            layer.contents = image
        }
        for (number, layer) in spare {
            layer.removeFromSuperlayer()
            tiles[number] = nil
        }
    }
}

/// One zoom in the lane above the sections.
nonisolated final class ZoomLayer: CALayer {
    private let label = CALayer()
    private let left = CALayer()
    private let right = CALayer()
    private var key = ""

    override init() {
        super.init()
        for item in [self, label, left, right] { item.actions = TimelineContent.still }
        cornerRadius = 6
        cornerCurve = .continuous
        masksToBounds = true
        for item in [left, right] {
            item.cornerRadius = 1
            item.backgroundColor = CGColor(gray: 1, alpha: 0.75)
        }
        [label, left, right].forEach(addSublayer)
    }

    override init(layer: Any) { super.init(layer: layer) }
    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("not used") }

    @MainActor func style(isSelected: Bool, level: Double, backing: CGFloat) {
        backgroundColor = DS.Palette.zoom.withAlphaComponent(isSelected ? 1 : 0.72).cgColor
        borderWidth = isSelected ? 2 : 0
        borderColor = NSColor.white.withAlphaComponent(0.85).cgColor
        let text = "\(level.formatted(.number.precision(.fractionLength(1))))×", next = "\(text)|\(backing)"
        if next != key {
            key = next
            let words = NSAttributedString(string: text, attributes: [.font: NSFont.monospacedDigitSystemFont(ofSize: 10.5, weight: .semibold), .foregroundColor: NSColor.white]), size = words.size()
            label.contents = LayerPicture.make(size, backing) { words.draw(at: .zero) }
            label.bounds.size = size
        }
        label.isHidden = bounds.width < label.bounds.width + 20
        label.position = CGPoint(x: bounds.midX, y: bounds.midY)
        left.isHidden = bounds.width < 24
        right.isHidden = left.isHidden
        left.frame = CGRect(x: 5, y: 6, width: 2, height: bounds.height - 12)
        right.frame = CGRect(x: bounds.width - 7, y: 6, width: 2, height: bounds.height - 12)
    }
}
