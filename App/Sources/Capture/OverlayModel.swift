import AppKit
import KadrajCore
import Observation

enum OverlayMode: String, CaseIterable, Identifiable {
    case area, window, screen, scrolling, text, record, color, measure
    var id: String { rawValue }

    /// Modes offered in the all-in-one toolbar.
    static let switchable: [OverlayMode] = [.area, .window, .screen, .scrolling, .text, .record, .measure]
    /// The bar shows what captures first and the other tools after a divider.
    static let groups: [[OverlayMode]] = [[.area, .window, .screen, .scrolling], [.text, .record, .measure]]

    var title: String {
        switch self {
        case .area: String(localized: "Area")
        case .window: String(localized: "Window")
        case .screen: String(localized: "Screen")
        case .scrolling: String(localized: "Scrolling")
        case .text: String(localized: "Text")
        case .record: String(localized: "Record")
        case .color: String(localized: "Color")
        case .measure: String(localized: "Measure")
        }
    }

    var symbol: String {
        switch self {
        case .area: "rectangle.dashed"
        case .window: "macwindow"
        case .screen: "display"
        case .scrolling: "arrow.down.to.line"
        case .text: "text.viewfinder"
        case .record: "video"
        case .color: "eyedropper"
        case .measure: "ruler"
        }
    }

    var key: String {
        switch self {
        case .area: "A"
        case .window: "W"
        case .screen: "S"
        case .scrolling: "L"
        case .text: "T"
        case .record: "R"
        case .color: "C"
        case .measure: "M"
        }
    }
}

enum RecordSource: String, CaseIterable, Identifiable {
    case area, window, screen
    var id: String { rawValue }
    var mode: OverlayMode {
        switch self {
        case .area: .area
        case .window: .window
        case .screen: .screen
        }
    }
}

struct OverlayRequest {
    var mode: OverlayMode
    /// Keeps the selection open with handles and a toolbar until it is confirmed.
    var adjustable = false
    var freeze = true
    var recordSource = RecordSource.area
}

enum OverlayTarget {
    /// `image` is the matching part of the frozen screen, when there is one.
    case area(DisplayInfo, CGRect, image: SendableImage?)
    case window(WindowInfo)
    case screen(DisplayInfo, image: SendableImage?)
    case color(RGBAColor)
}

struct OverlayResult {
    var mode: OverlayMode
    var target: OverlayTarget
    var delay: Int
}

/// State shared by the overlay windows and their toolbar.
@Observable
final class OverlayModel {
    var mode: OverlayMode
    var recordSource: RecordSource
    var adjustable: Bool
    var pixelSize = CGSize.zero
    var hasSelection = false
    var aspect: AspectRatio?
    var delay = 0
    /// The all-in-one bar opens without a chosen mode. Dragging still selects an area right away.
    var hasChosen = false
    /// The clicked window in record mode. It stays chosen while the pointer goes to the bar.
    var hasWindow = false
    /// Recording was asked for directly, so there is nothing to go back to.
    let opensForRecording: Bool
    var isRecordSetup: Bool { mode == .record }
    /// There is something the main action can work on.
    var isReady: Bool {
        switch picking {
        case .area: hasSelection
        case .window: hasWindow
        default: true
        }
    }

    /// What the pointer picks right now.
    var picking: OverlayMode {
        switch mode {
        case .record: recordSource.mode
        case .scrolling, .text: .area
        default: mode
        }
    }

    init(_ request: OverlayRequest) {
        mode = request.mode
        opensForRecording = request.mode == .record
        recordSource = request.recordSource
        adjustable = request.adjustable
    }
}

/// Reads single pixels from a large picture without decoding all of it.
struct PixelSampler {
    private let context: CGContext?

    init() {
        context = CGContext(data: nil, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4, space: Bitmap.sRGB, bitmapInfo: Bitmap.bitmapInfo)
    }

    func color(_ image: CGImage, x: Int, y: Int) -> RGBAColor? {
        guard let context, let pixel = image.cropping(to: CGRect(x: x, y: y, width: 1, height: 1)), let data = context.data else { return nil }
        context.setBlendMode(.copy)
        context.interpolationQuality = .none
        context.draw(pixel, in: CGRect(x: 0, y: 0, width: 1, height: 1))
        let p = data.assumingMemoryBound(to: UInt8.self)
        return RGBAColor(red: Double(p[2]) / 255, green: Double(p[1]) / 255, blue: Double(p[0]) / 255)
    }
}
