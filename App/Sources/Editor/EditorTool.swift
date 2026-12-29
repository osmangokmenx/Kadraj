import KadrajCore
import SwiftUI

enum EditorTool: String, CaseIterable, Identifiable {
    case select, crop, arrow, line, rectangle, filledRectangle, ellipse, pencil, highlighter, text, counter, redact, pixelate, blur, spotlight
    var id: String { rawValue }

    /// The bar shows one button per family; its members appear below the picture once it is chosen.
    static let groups: [[Family]] = [[.select, .crop], [.arrow, .shapes, .pens, .text, .counter], [.hiding, .spotlight]]

    enum Family: Int, Identifiable {
        case select, crop, arrow, shapes, pens, text, counter, hiding, spotlight
        var id: Int { rawValue }

        var tools: [EditorTool] {
            switch self {
            case .select: [.select]
            case .crop: [.crop]
            case .arrow: [.arrow]
            case .shapes: [.rectangle, .filledRectangle, .ellipse, .line]
            case .pens: [.pencil, .highlighter]
            case .text: [.text]
            case .counter: [.counter]
            case .hiding: [.redact, .pixelate, .blur]
            case .spotlight: [.spotlight]
            }
        }

        var title: String {
            switch self {
            case .shapes: String(localized: "Shapes")
            case .pens: String(localized: "Draw")
            case .hiding: String(localized: "Hide")
            default: tools[0].title
            }
        }
    }

    var family: Family { Self.groups.joined().first { $0.tools.contains(self) } ?? .select }

    var title: String {
        switch self {
        case .select: String(localized: "Select")
        case .crop: String(localized: "Crop")
        case .arrow: String(localized: "Arrow")
        case .line: String(localized: "Line")
        case .rectangle: String(localized: "Rectangle")
        case .filledRectangle: String(localized: "Filled Rectangle")
        case .ellipse: String(localized: "Ellipse")
        case .pencil: String(localized: "Pencil")
        case .highlighter: String(localized: "Highlighter")
        case .text: String(localized: "Text")
        case .counter: String(localized: "Counter")
        case .redact: String(localized: "Black Out")
        case .pixelate: String(localized: "Pixelate")
        case .blur: String(localized: "Blur")
        case .spotlight: String(localized: "Spotlight")
        }
    }

    var symbol: String {
        switch self {
        case .select: "cursorarrow"
        case .crop: "crop"
        case .arrow: "arrow.up.right"
        case .line: "line.diagonal"
        case .rectangle: "rectangle"
        case .filledRectangle: "rectangle.fill"
        case .ellipse: "circle"
        case .pencil: "scribble"
        case .highlighter: "highlighter"
        case .text: "textformat"
        case .counter: "1.circle"
        case .redact: "rectangle.inset.filled"
        case .pixelate: "squareshape.split.3x3"
        case .blur: "drop.halffull"
        case .spotlight: "flashlight.on.fill"
        }
    }

    var key: String {
        switch self {
        case .select: "V"
        case .crop: "C"
        case .arrow: "A"
        case .line: "L"
        case .rectangle: "R"
        case .filledRectangle: "F"
        case .ellipse: "O"
        case .pencil: "P"
        case .highlighter: "H"
        case .text: "T"
        case .counter: "N"
        case .redact: "M"
        case .pixelate: "X"
        case .blur: "B"
        case .spotlight: "S"
        }
    }

    /// Starting style in points; the document scale is applied when an item is created.
    var defaultStyle: AnnotationStyle {
        var style = AnnotationStyle(lineWidth: 4, fontSize: 20)
        switch self {
        case .filledRectangle: style.cornerRadius = 4
        case .pencil: style.lineWidth = 3
        case .highlighter: style = AnnotationStyle(color: RGBAColor(hex: 0xFFD23F), lineWidth: 6, shadow: false)
        case .redact: style = AnnotationStyle(color: RGBAColor(hex: 0x16181D), shadow: false)
        case .pixelate, .blur, .spotlight: style.shadow = false
        default: break
        }
        return style
    }

    init(_ item: Annotation) {
        self = switch item.shape {
        case .arrow: .arrow
        case .line: .line
        case .rectangle(_, let filled): filled ? .filledRectangle : .rectangle
        case .ellipse: .ellipse
        case .pencil: .pencil
        case .highlightStroke, .highlightText: .highlighter
        case .text: .text
        case .counter: .counter
        case .redaction(_, .solid): .redact
        case .redaction(_, .pixelate): .pixelate
        case .redaction(_, .blur): .blur
        case .spotlight: .spotlight
        case .image: .select
        }
    }
}

extension ArrowStyle {
    var title: String {
        switch self {
        case .tapered: String(localized: "Tapered")
        case .solid: String(localized: "Solid")
        case .open: String(localized: "Open")
        case .double: String(localized: "Double")
        }
    }
}

extension TextStyle {
    var title: String {
        switch self {
        case .plain: String(localized: "Plain")
        case .label: String(localized: "Label")
        case .outlined: String(localized: "Outlined")
        case .serif: String(localized: "Serif")
        case .mono: String(localized: "Code")
        }
    }
}

extension CounterFormat {
    var title: String {
        switch self {
        case .number: "1, 2, 3"
        case .letter: "A, B, C"
        case .roman: "I, II, III"
        }
    }
}

extension AnnotationStyle {
    /// Converts between points and document pixels.
    func scaled(by factor: CGFloat) -> AnnotationStyle {
        var copy = self
        copy.lineWidth *= factor
        copy.cornerRadius *= factor
        copy.fontSize *= factor
        return copy
    }
}
