import CoreGraphics
import Foundation

/// An sRGB colour with straight alpha.
public struct RGBAColor: Codable, Hashable, Sendable {
    public var red: Double
    public var green: Double
    public var blue: Double
    public var alpha: Double

    public init(red: Double, green: Double, blue: Double, alpha: Double = 1) {
        self.red = red.clamped(to: 0...1)
        self.green = green.clamped(to: 0...1)
        self.blue = blue.clamped(to: 0...1)
        self.alpha = alpha.clamped(to: 0...1)
    }

    public init(hex value: UInt32, alpha: Double = 1) {
        self.init(
            red: Double((value >> 16) & 0xFF) / 255, green: Double((value >> 8) & 0xFF) / 255,
            blue: Double(value & 0xFF) / 255, alpha: alpha
        )
    }

    public init(_ color: CGColor) {
        let converted = color.converted(to: Bitmap.sRGB, intent: .relativeColorimetric, options: nil) ?? color
        let c = converted.components ?? [0, 0, 0, 1]
        if c.count >= 4 {
            self.init(red: c[0], green: c[1], blue: c[2], alpha: c[3])
        } else {
            self.init(red: c.first ?? 0, green: c.first ?? 0, blue: c.first ?? 0, alpha: c.last ?? 1)
        }
    }

    /// Accepts `RGB`, `RRGGBB` and `RRGGBBAA`, with or without `#`.
    public init?(hexString: String) {
        var text = hexString.trimmingCharacters(in: .whitespacesAndNewlines)
        if text.hasPrefix("#") { text.removeFirst() }
        if text.count == 3 { text = text.map { "\($0)\($0)" }.joined() }
        guard text.count == 6 || text.count == 8, text.allSatisfy(\.isHexDigit), let value = UInt64(text, radix: 16) else { return nil }
        if text.count == 8 {
            self.init(hex: UInt32(value >> 8), alpha: Double(value & 0xFF) / 255)
        } else {
            self.init(hex: UInt32(value))
        }
    }

    public static let black = RGBAColor(hex: 0x000000)
    public static let white = RGBAColor(hex: 0xFFFFFF)

    public var cgColor: CGColor { CGColor(srgbRed: red, green: green, blue: blue, alpha: alpha) }

    private var bytes: (Int, Int, Int, Int) {
        (Int((red * 255).rounded()), Int((green * 255).rounded()), Int((blue * 255).rounded()), Int((alpha * 255).rounded()))
    }

    public var hexString: String {
        let b = bytes
        let base = String(format: "#%02X%02X%02X", b.0, b.1, b.2)
        return b.3 == 255 ? base : base + String(format: "%02X", b.3)
    }

    public var rgbString: String {
        let b = bytes
        return "rgb(\(b.0), \(b.1), \(b.2))"
    }

    public var hsl: (hue: Double, saturation: Double, lightness: Double) {
        let high = max(red, green, blue), low = min(red, green, blue)
        let lightness = (high + low) / 2
        let delta = high - low
        guard delta > 0.000_01 else { return (0, 0, lightness) }
        let saturation = delta / (1 - abs(2 * lightness - 1))
        var hue: Double
        if high == red {
            hue = ((green - blue) / delta).truncatingRemainder(dividingBy: 6)
        } else if high == green {
            hue = (blue - red) / delta + 2
        } else {
            hue = (red - green) / delta + 4
        }
        hue *= 60
        if hue < 0 { hue += 360 }
        return (hue, min(1, saturation), lightness)
    }

    public var hslString: String {
        let value = hsl
        let hue = Int(value.hue.rounded()) % 360
        return "hsl(\(hue), \(Int((value.saturation * 100).rounded()))%, \(Int((value.lightness * 100).rounded()))%)"
    }

    /// WCAG relative luminance.
    public var luminance: Double {
        func linear(_ v: Double) -> Double { v <= 0.040_45 ? v / 12.92 : pow((v + 0.055) / 1.055, 2.4) }
        return 0.2126 * linear(red) + 0.7152 * linear(green) + 0.0722 * linear(blue)
    }

    /// Dark ink or white, whichever reads better on top of this colour.
    public var contrasting: RGBAColor { luminance > 0.4 ? RGBAColor(hex: 0x16181D) : .white }

    public func withAlpha(_ value: Double) -> RGBAColor { RGBAColor(red: red, green: green, blue: blue, alpha: value) }
}

public enum ColorFormat: String, Codable, CaseIterable, Sendable {
    case hex, rgb, hsl

    public func string(for color: RGBAColor) -> String {
        switch self {
        case .hex: color.hexString
        case .rgb: color.rgbString
        case .hsl: color.hslString
        }
    }
}
