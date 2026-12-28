import CoreGraphics
import Foundation

public struct AspectRatio: Codable, Hashable, Sendable {
    public var width: Double
    public var height: Double

    public init(_ width: Double, _ height: Double) {
        self.width = width
        self.height = height
    }

    public var value: CGFloat { height > 0 ? width / height : 1 }
    public var label: String { "\(Self.text(width)):\(Self.text(height))" }
    public var flipped: AspectRatio { AspectRatio(height, width) }

    private static func text(_ value: Double) -> String {
        value == value.rounded() ? String(Int(value)) : String(format: "%.2f", value)
    }

    public static let presets: [AspectRatio] = [
        .init(1, 1), .init(4, 3), .init(3, 2), .init(16, 10), .init(16, 9), .init(21, 9), .init(4, 5), .init(3, 4), .init(9, 16)
    ]

    /// Parses `16:9`, `16x9`, `16/9`, `1.5`.
    public init?(parsing text: String) {
        let parts = text.split { ":x×/".contains($0) }.map { $0.trimmingCharacters(in: .whitespaces).replacingOccurrences(of: ",", with: ".") }
        let numbers = parts.compactMap(Double.init)
        guard numbers.count == parts.count, numbers.allSatisfy({ $0 > 0 && $0 <= 10_000 }) else { return nil }
        switch numbers.count {
        case 1: self.init(numbers[0], 1)
        case 2: self.init(numbers[0], numbers[1])
        default: return nil
        }
    }
}
