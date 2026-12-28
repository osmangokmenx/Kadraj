import CoreGraphics
import Foundation

public struct GradientSpec: Codable, Equatable, Sendable, Identifiable {
    public struct Glow: Codable, Equatable, Sendable {
        public var color: RGBAColor
        /// Unit position and radius relative to the longer side.
        public var x: CGFloat
        public var y: CGFloat
        public var radius: CGFloat
    }

    public var id: String
    public var start: RGBAColor
    public var end: RGBAColor
    public var angle: CGFloat
    public var glows: [Glow]

    public init(id: String, start: UInt32, end: UInt32, angle: CGFloat, glows: [(UInt32, CGFloat, CGFloat, CGFloat)]) {
        self.id = id
        self.start = RGBAColor(hex: start)
        self.end = RGBAColor(hex: end)
        self.angle = angle
        self.glows = glows.map { Glow(color: RGBAColor(hex: $0.0), x: $0.1, y: $0.2, radius: $0.3) }
    }

    /// Kadraj's own palette. Colours were picked for this project.
    public static let library: [GradientSpec] = [
        .init(id: "ember", start: 0xF7A25B, end: 0xD93A3A, angle: 0.8, glows: [(0xFFD9A0, 0.15, 0.1, 0.55), (0x8E2457, 0.95, 0.95, 0.6)]),
        .init(id: "strait", start: 0x2B6CB0, end: 0x0C2340, angle: 1.1, glows: [(0x59C3C3, 0.1, 0.85, 0.55), (0xF2B880, 0.9, 0.05, 0.4)]),
        .init(id: "lavender", start: 0xC9B6F2, end: 0x6D5BD0, angle: 0.6, glows: [(0xF6D5E5, 0.2, 0.2, 0.5), (0x3E3A8C, 0.9, 1.0, 0.55)]),
        .init(id: "olive", start: 0xC5CC8A, end: 0x4F6B3A, angle: 0.9, glows: [(0xF1EDC4, 0.8, 0.1, 0.5), (0x23402F, 0.05, 0.95, 0.55)]),
        .init(id: "salt", start: 0xF7F3EE, end: 0xD8DDE6, angle: 1.2, glows: [(0xF5D3C8, 0.9, 0.15, 0.5), (0xBFD7EA, 0.1, 0.9, 0.55)]),
        .init(id: "pomegranate", start: 0xB3123F, end: 0x3D0B2B, angle: 0.7, glows: [(0xFF7A6B, 0.15, 0.1, 0.5), (0x7C1D6F, 0.95, 0.8, 0.5)]),
        .init(id: "tile", start: 0x1FA6A2, end: 0x155E8A, angle: 0.5, glows: [(0xA8F0D4, 0.1, 0.1, 0.5), (0x18315C, 1.0, 0.95, 0.6)]),
        .init(id: "dune", start: 0xF1D6A7, end: 0xC98B5B, angle: 1.0, glows: [(0xFFF4DC, 0.75, 0.05, 0.5), (0x9A5341, 0.1, 1.0, 0.55)]),
        .init(id: "dusk", start: 0xF2917B, end: 0x3C3A78, angle: 1.4, glows: [(0xFFD08A, 0.5, 0.0, 0.5), (0x1B1D48, 0.5, 1.05, 0.6)]),
        .init(id: "mint", start: 0xD6F5E3, end: 0x7CCBB5, angle: 0.7, glows: [(0xFDF7C9, 0.9, 0.1, 0.5), (0x3E8E9B, 0.05, 1.0, 0.5)]),
        .init(id: "graphite", start: 0x4A4F5C, end: 0x15171C, angle: 0.9, glows: [(0x7E8799, 0.1, 0.05, 0.5), (0xF0482E, 1.05, 1.05, 0.32)]),
        .init(id: "aurora", start: 0x10263B, end: 0x0B1020, angle: 0.4, glows: [(0x34D1A6, 0.25, 0.2, 0.45), (0x7B4DD6, 0.8, 0.45, 0.5), (0x1E90B8, 0.4, 1.0, 0.45)])
    ]

    public static func named(_ id: String) -> GradientSpec { library.first { $0.id == id } ?? library[0] }
}

public enum BackgroundFill: Codable, Hashable, Sendable {
    case none
    case gradient(String)
    case solid(RGBAColor)
    case image(UUID)
}

public enum CanvasAspect: String, Codable, CaseIterable, Sendable {
    case automatic, square, landscape4x3, landscape3x2, wide16x9, portrait4x5, story9x16, header3x1, link191x100

    public var value: CGFloat? {
        switch self {
        case .automatic: nil
        case .square: 1
        case .landscape4x3: 4.0 / 3
        case .landscape3x2: 1.5
        case .wide16x9: 16.0 / 9
        case .portrait4x5: 0.8
        case .story9x16: 9.0 / 16
        case .header3x1: 3
        case .link191x100: 1.91
        }
    }
}

public struct BackgroundStyle: Codable, Equatable, Sendable {
    public var fill: BackgroundFill
    /// Points; multiplied by the document scale.
    public var padding: CGFloat
    public var cornerRadius: CGFloat
    /// 0...1
    public var shadow: CGFloat
    /// Unit position of the picture in the free space.
    public var alignX: CGFloat
    public var alignY: CGFloat
    public var aspect: CanvasAspect
    /// Evens out empty margins inside the picture before placing it.
    public var autoBalance: Bool

    public init(
        fill: BackgroundFill = .gradient("ember"), padding: CGFloat = 48, cornerRadius: CGFloat = 10, shadow: CGFloat = 0.5,
        alignX: CGFloat = 0.5, alignY: CGFloat = 0.5, aspect: CanvasAspect = .automatic, autoBalance: Bool = false
    ) {
        self.fill = fill
        self.padding = padding
        self.cornerRadius = cornerRadius
        self.shadow = shadow
        self.alignX = alignX
        self.alignY = alignY
        self.aspect = aspect
        self.autoBalance = autoBalance
    }

    public struct Layout: Equatable, Sendable {
        public var size: CGSize
        public var content: CGRect
        public init(size: CGSize, content: CGRect) {
            self.size = size
            self.content = content
        }
    }

    /// Output size and picture rectangle in pixels for content of `size`.
    public func layout(content size: CGSize, scale: CGFloat) -> Layout {
        let pad = (padding * scale).rounded()
        var width = size.width + pad * 2, height = size.height + pad * 2
        if let ratio = aspect.value {
            if width / height < ratio { width = (height * ratio).rounded() } else { height = (width / ratio).rounded() }
        }
        // An edge alignment touches the edge; the centre leaves the padding on both sides.
        let x = ((width - size.width) * alignX).rounded(), y = ((height - size.height) * alignY).rounded()
        return Layout(size: CGSize(width: width, height: height), content: CGRect(origin: CGPoint(x: x, y: y), size: size))
    }
}

public enum ContentBalance {
    /// Largest crop of `image` whose uniform margins are equal on all four sides. `nil` when there is nothing to balance.
    public static func balancedRect(_ image: CGImage) -> CGRect? {
        let factor = max(1, CGFloat(max(image.width, image.height)) / 1200)
        guard let small = try? (factor > 1 ? image.resized(to: CGSize(width: CGFloat(image.width) / factor, height: CGFloat(image.height) / factor)) : image),
              let bitmap = try? Bitmap(image: small) else { return nil }
        let w = bitmap.width, h = bitmap.height
        let ref = bitmap.row(0)
        let (b, g, r) = (Int(ref[0]), Int(ref[1]), Int(ref[2]))
        func matches(_ x: Int, _ y: Int) -> Bool {
            let p = bitmap.row(y) + x * 4
            return abs(Int(p[0]) - b) + abs(Int(p[1]) - g) + abs(Int(p[2]) - r) <= 18
        }
        func rowClear(_ y: Int) -> Bool { stride(from: 0, to: w, by: 2).allSatisfy { matches($0, y) } }
        func columnClear(_ x: Int) -> Bool { stride(from: 0, to: h, by: 2).allSatisfy { matches(x, $0) } }
        guard let top = (0..<h).first(where: { !rowClear($0) }), let bottom = (0..<h).last(where: { !rowClear($0) }),
              let left = (0..<w).first(where: { !columnClear($0) }), let right = (0..<w).last(where: { !columnClear($0) }) else { return nil }
        let margins = [top, h - 1 - bottom, left, w - 1 - right]
        guard let smallest = margins.min(), let largest = margins.max(), largest - smallest > 2 else { return nil }
        let rect = CGRect(x: left - smallest, y: top - smallest, width: right - left + 1 + smallest * 2, height: bottom - top + 1 + smallest * 2)
        return rect.scaled(by: factor).integral.intersection(CGRect(x: 0, y: 0, width: image.width, height: image.height))
    }
}
