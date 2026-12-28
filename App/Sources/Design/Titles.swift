import KadrajCore
import SwiftUI

/// SwiftUI has a type of the same name.
typealias BackgroundStyle = KadrajCore.BackgroundStyle

// Display names of core values. The core package itself has no user-facing text.

extension ShortcutAction {
    var title: String {
        switch self {
        case .allInOne: String(localized: "All-in-One")
        case .captureArea: String(localized: "Capture Area")
        case .captureWindow: String(localized: "Capture Window")
        case .captureScreen: String(localized: "Capture Screen")
        case .captureAllScreens: String(localized: "Capture All Screens")
        case .repeatArea: String(localized: "Repeat Last Area")
        case .captureTimed: String(localized: "Capture with Timer")
        case .captureScrolling: String(localized: "Scrolling Capture")
        case .recognizeText: String(localized: "Copy Text from Screen")
        case .pickColor: String(localized: "Pick Color")
        case .measure: String(localized: "Measure Pixels")
        case .startRecording: String(localized: "Record Screen")
        case .stopRecording: String(localized: "Stop Recording")
        case .pauseRecording: String(localized: "Pause or Resume Recording")
        case .restartRecording: String(localized: "Start Recording Over")
        case .discardRecording: String(localized: "Discard Recording")
        case .openHistory: String(localized: "Open History")
        case .openClipboard: String(localized: "Edit Image from Clipboard")
        case .focusCards: String(localized: "Select Newest Card")
        case .reopenLast: String(localized: "Reopen Last Closed Card")
        case .pinLast: String(localized: "Pin Last Capture")
        case .togglePins: String(localized: "Show or Hide Pins")
        }
    }

    var symbol: String {
        switch self {
        case .allInOne: "square.grid.2x2"
        case .captureArea: "rectangle.dashed"
        case .captureWindow: "macwindow"
        case .captureScreen: "display"
        case .captureAllScreens: "display.2"
        case .repeatArea: "arrow.clockwise"
        case .captureTimed: "timer"
        case .captureScrolling: "arrow.up.and.down.text.horizontal"
        case .recognizeText: "text.viewfinder"
        case .pickColor: "eyedropper"
        case .measure: "ruler"
        case .startRecording: "record.circle"
        case .stopRecording: "stop.circle"
        case .pauseRecording: "pause.circle"
        case .restartRecording: "arrow.counterclockwise"
        case .discardRecording: "trash"
        case .openHistory: "clock"
        case .openClipboard: "doc.on.clipboard"
        case .focusCards: "rectangle.stack"
        case .reopenLast: "arrow.uturn.backward"
        case .pinLast: "pin"
        case .togglePins: "eye"
        }
    }
}

extension AfterCaptureAction {
    var title: String {
        switch self {
        case .showCard: String(localized: "Show a card")
        case .copy: String(localized: "Copy to the clipboard")
        case .save: String(localized: "Save to the folder")
        case .annotate: String(localized: "Open in the editor")
        case .pin: String(localized: "Pin to the screen")
        }
    }
}

extension ScreenCorner {
    var title: String {
        switch self {
        case .topLeft: String(localized: "Top left")
        case .topRight: String(localized: "Top right")
        case .bottomLeft: String(localized: "Bottom left")
        case .bottomRight: String(localized: "Bottom right")
        }
    }
}

extension CardDisplay {
    var title: String {
        switch self {
        case .captured: String(localized: "Where it was captured")
        case .pointer: String(localized: "Where the pointer is")
        case .primary: String(localized: "Main display")
        }
    }
}

extension WindowBackdrop {
    var title: String {
        switch self {
        case .transparent: String(localized: "Transparent")
        case .wallpaper: String(localized: "Desktop picture")
        case .color: String(localized: "Color")
        case .gradient: String(localized: "Gradient")
        }
    }
}

extension ResolutionLimit {
    var title: String {
        switch self {
        case .native: String(localized: "Full resolution")
        case .uhd: "2160p"
        case .qhd: "1440p"
        case .fullHD: "1080p"
        case .hd: "720p"
        }
    }
}

extension VideoQuality {
    var title: String {
        switch self {
        case .compact: String(localized: "Small file")
        case .standard: String(localized: "Balanced")
        case .high: String(localized: "Best")
        }
    }
}

extension KeystrokeMode {
    var title: String {
        switch self {
        case .off: String(localized: "Off")
        case .shortcuts: String(localized: "Shortcuts only")
        case .all: String(localized: "All keys")
        }
    }
}

extension PointerLook {
    var title: String {
        switch self {
        case .system: String(localized: "Mac pointer")
        case .dot: String(localized: "Dot")
        case .hidden: String(localized: "Hidden")
        }
    }
}

extension WebcamShape {
    var title: String {
        switch self {
        case .circle: String(localized: "Circle")
        case .rounded: String(localized: "Rounded square")
        case .rectangle: String(localized: "Rectangle")
        }
    }
}

extension CaptureKind {
    var title: String {
        switch self {
        case .screenshot: String(localized: "Screenshots")
        case .scrolling: String(localized: "Scrolling")
        case .recording: String(localized: "Recordings")
        case .gif: String(localized: "GIFs")
        }
    }
}

extension GradientSpec {
    var title: String {
        switch id {
        case "ember": String(localized: "Ember")
        case "strait": String(localized: "Strait")
        case "lavender": String(localized: "Lavender")
        case "olive": String(localized: "Olive")
        case "salt": String(localized: "Salt")
        case "pomegranate": String(localized: "Pomegranate")
        case "tile": String(localized: "Tile")
        case "dune": String(localized: "Dune")
        case "dusk": String(localized: "Dusk")
        case "mint": String(localized: "Mint")
        case "graphite": String(localized: "Graphite")
        case "aurora": String(localized: "Aurora")
        default: id
        }
    }
}

extension CanvasAspect {
    var title: String {
        switch self {
        case .automatic: String(localized: "Automatic")
        case .square: String(localized: "Square 1:1")
        case .landscape4x3: "4:3"
        case .landscape3x2: "3:2"
        case .wide16x9: String(localized: "Wide 16:9")
        case .portrait4x5: String(localized: "Portrait 4:5")
        case .story9x16: String(localized: "Story 9:16")
        case .header3x1: String(localized: "Header 3:1")
        case .link191x100: String(localized: "Link preview 1.91:1")
        }
    }
}

extension ImageFormat { var title: String { self == .jpeg ? "JPEG" : rawValue.uppercased() } }
extension ColorFormat { var title: String { rawValue.uppercased() } }

/// Small gradient sample, cached because the menus and panels show many of them.
struct GradientSwatch: View {
    let id: String
    private static var cache: [String: CGImage] = [:]

    var body: some View {
        if let image = Self.image(id) { Image(decorative: image, scale: 2).resizable() } else { Color.gray }
    }

    static func image(_ id: String) -> CGImage? {
        if let hit = cache[id] { return hit }
        let image = try? BackgroundRenderer.image(.gradient(id), size: CGSize(width: 96, height: 72), images: { _ in nil })
        cache[id] = image
        return image
    }
}
