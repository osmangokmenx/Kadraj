import AppKit
import KadrajCore
import SwiftUI

/// Shared tokens: spacing, type, colour and motion. Views do not invent their own values.
enum DS {
    enum Space {
        static let xs: CGFloat = 4
        static let s: CGFloat = 8
        static let m: CGFloat = 12
        static let l: CGFloat = 16
        static let xl: CGFloat = 24
    }

    enum Radius {
        static let control: CGFloat = 7
        static let card: CGFloat = 14
        static let panel: CGFloat = 18
        static let stage: CGFloat = 12
    }

    enum Motion {
        static let quick = 0.14
        static let standard = 0.22

        @MainActor static var reduced: Bool { NSWorkspace.shared.accessibilityDisplayShouldReduceMotion }
        /// Zero when the person prefers less motion.
        @MainActor static func duration(_ value: Double) -> Double { reduced ? 0 : value }
        @MainActor static var spring: Animation? { reduced ? nil : .spring(response: 0.3, dampingFraction: 0.82) }
        @MainActor static var fade: Animation? { reduced ? nil : .easeOut(duration: quick) }
        /// Under a pressed button, and for a selection that slides to its new place.
        @MainActor static var press: Animation? { reduced ? nil : .spring(response: 0.22, dampingFraction: 0.62) }
        @MainActor static var slide: Animation? { reduced ? nil : .spring(response: 0.28, dampingFraction: 0.8) }
        /// For AppKit frames: arrives a touch too far and settles.
        static let settle = CAMediaTimingFunction(controlPoints: 0.22, 1.18, 0.36, 1)
    }

    nonisolated enum Palette {
        static let accent = NSColor(named: "AccentColor") ?? .controlAccentColor
        /// The bright accent used on dark capture overlays, whatever the system appearance is.
        static let bright = NSColor(srgbRed: 0.231, green: 0.510, blue: 0.965, alpha: 1)
        /// Marks zooms on the video timeline. White text stays readable on it in both appearances.
        static let zoom = NSColor(srgbRed: 0.373, green: 0.306, blue: 0.784, alpha: 1)
        static let ink = NSColor(srgbRed: 0.086, green: 0.094, blue: 0.114, alpha: 1)

        /// Three depths of a window: the frame around everything, the sunken stage a picture lies on, and raised groups.
        static let chrome = dynamic(light: 0xF6F7F9, dark: 0x191B21)
        static let stage = dynamic(light: 0xE6E9EF, dark: 0x0E0F13)
        static let raised = dynamic(light: 0xFFFFFF, dark: 0x24272F)

        private static func dynamic(light: UInt32, dark: UInt32) -> NSColor {
            NSColor(name: nil) { appearance in
                let hex = appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua ? dark : light
                return NSColor(srgbRed: CGFloat(hex >> 16 & 0xFF) / 255, green: CGFloat(hex >> 8 & 0xFF) / 255, blue: CGFloat(hex & 0xFF) / 255, alpha: 1)
            }
        }
    }

    /// The blue of the icon, lit from above. Marks the one thing that is chosen or comes next.
    static let signature = LinearGradient(colors: [Color(.sRGB, red: 0.263, green: 0.537, blue: 0.976), Color(.sRGB, red: 0.118, green: 0.345, blue: 0.882)], startPoint: .top, endPoint: .bottom)

    /// Annotation colours offered everywhere.
    static let swatches: [RGBAColor] = [0xF0482E, 0xFF9F1C, 0xFFD23F, 0x2FA66A, 0x1FA6A2, 0x2B6CB0, 0x6D5BD0, 0xD6417F, 0x16181D, 0xFFFFFF].map { RGBAColor(hex: $0) }

    @MainActor static var opaquePanels: Bool { NSWorkspace.shared.accessibilityDisplayShouldReduceTransparency }
    @MainActor static var highContrast: Bool { NSWorkspace.shared.accessibilityDisplayShouldIncreaseContrast }
}

extension Color {
    static let accent = Color(nsColor: DS.Palette.accent)
    static let chrome = Color(nsColor: DS.Palette.chrome)
    static let stage = Color(nsColor: DS.Palette.stage)
    static let raised = Color(nsColor: DS.Palette.raised)
    init(_ color: RGBAColor) { self.init(.sRGB, red: color.red, green: color.green, blue: color.blue, opacity: color.alpha) }
}

extension NSColor {
    convenience init(_ color: RGBAColor) { self.init(srgbRed: color.red, green: color.green, blue: color.blue, alpha: color.alpha) }
}

/// The one surface of everything that floats over the screen: dark in both appearances, because it lies on top of other
/// people's windows, slightly see-through, with a light edge. Solid when transparency is reduced.
struct PanelSurface: ViewModifier {
    var radius: CGFloat
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.colorSchemeContrast) private var contrast

    func body(content: Content) -> some View {
        let shape = RoundedRectangle(cornerRadius: radius, style: .continuous)
        content
            .environment(\.colorScheme, .dark)
            .background(Color(white: 0.11).opacity(reduceTransparency ? 1 : 0.78), in: shape)
            .background { if !reduceTransparency { Rectangle().fill(.ultraThinMaterial).environment(\.colorScheme, .dark).clipShape(shape) } }
            // Light falls on the upper edge, as on a piece of glass.
            .overlay(shape.strokeBorder(contrast == .increased ? AnyShapeStyle(Color.white.opacity(0.6)) : AnyShapeStyle(LinearGradient(colors: [.white.opacity(0.3), .white.opacity(0.07)], startPoint: .top, endPoint: .bottom))).allowsHitTesting(false))
    }
}

/// A group that lies on the frame of a window.
private struct RaisedSurface: ViewModifier {
    let radius: CGFloat
    @Environment(\.colorScheme) private var scheme

    func body(content: Content) -> some View {
        let shape = RoundedRectangle(cornerRadius: radius, style: .continuous)
        content
            .background(shape.fill(Color.raised).shadow(color: .black.opacity(scheme == .dark ? 0.35 : 0.1), radius: 5, y: 2))
            .overlay(shape.strokeBorder(LinearGradient(colors: scheme == .dark ? [.white.opacity(0.13), .white.opacity(0.04)] : [.black.opacity(0.05), .black.opacity(0.1)], startPoint: .top, endPoint: .bottom)).allowsHitTesting(false))
    }
}

/// The place a picture lies on: sunken into the frame of the window.
private struct StageSurface: ViewModifier {
    @Environment(\.colorScheme) private var scheme

    func body(content: Content) -> some View {
        let shape = RoundedRectangle(cornerRadius: DS.Radius.stage, style: .continuous)
        content
            .background(Color.stage)
            .clipShape(shape)
            .overlay(shape.strokeBorder(LinearGradient(colors: scheme == .dark ? [.black.opacity(0.6), .white.opacity(0.09)] : [.black.opacity(0.14), .black.opacity(0.05)], startPoint: .top, endPoint: .bottom)).allowsHitTesting(false))
    }
}

extension View {
    func panelSurface(radius: CGFloat = DS.Radius.panel) -> some View { modifier(PanelSurface(radius: radius)) }
    func raisedSurface(radius: CGFloat = DS.Radius.card) -> some View { modifier(RaisedSurface(radius: radius)) }
    func stageSurface() -> some View { modifier(StageSurface()) }
    /// Gives way under the finger and springs back.
    func pressed(_ isPressed: Bool, scale: CGFloat = 0.95) -> some View {
        scaleEffect(isPressed && !DS.Motion.reduced ? scale : 1).animation(DS.Motion.press, value: isPressed)
    }
}

/// The two corners of the icon, drawn around anything that is being framed.
nonisolated struct FrameCorners: Shape {
    var arm: CGFloat = 22
    var radius: CGFloat = 6
    var isSecond = false

    func path(in rect: CGRect) -> Path {
        var path = Path()
        let arm = min(arm, rect.width / 2, rect.height / 2), radius = min(radius, arm)
        if isSecond {
            path.move(to: CGPoint(x: rect.maxX, y: rect.maxY - arm))
            path.addArc(tangent1End: CGPoint(x: rect.maxX, y: rect.maxY), tangent2End: CGPoint(x: rect.maxX - arm, y: rect.maxY), radius: radius)
            path.addLine(to: CGPoint(x: rect.maxX - arm, y: rect.maxY))
        } else {
            path.move(to: CGPoint(x: rect.minX, y: rect.minY + arm))
            path.addArc(tangent1End: CGPoint(x: rect.minX, y: rect.minY), tangent2End: CGPoint(x: rect.minX + arm, y: rect.minY), radius: radius)
            path.addLine(to: CGPoint(x: rect.minX + arm, y: rect.minY))
        }
        return path
    }
}

/// Icon-only button with a hover plate, a selected state, a tooltip and an accessibility label.
struct IconButtonStyle: ButtonStyle {
    var isSelected = false
    var size: CGFloat = 30
    var tint: Color?
    /// Buttons that share one selection. It slides from one to the next.
    var group: Namespace.ID?

    func makeBody(configuration: Configuration) -> some View { Plate(configuration: configuration, isSelected: isSelected, size: size, tint: tint, group: group) }

    private struct Plate: View {
        let configuration: Configuration
        let isSelected: Bool
        let size: CGFloat
        let tint: Color?
        let group: Namespace.ID?
        @State private var hovering = false
        @Environment(\.isEnabled) private var isEnabled

        var body: some View {
            let shape = RoundedRectangle(cornerRadius: DS.Radius.control, style: .continuous)
            configuration.label
                .font(.system(size: size * 0.5, weight: .medium))
                .frame(minWidth: size, minHeight: size)
                .foregroundStyle(isSelected ? Color.white : tint ?? .primary)
                .background { if isSelected { SelectionPlate(shape: shape, group: group) } else { shape.fill(Color.primary.opacity(configuration.isPressed ? 0.18 : hovering && isEnabled ? 0.1 : 0)) } }
                .pressed(configuration.isPressed, scale: 0.88)
                .contentShape(shape)
                .opacity(isEnabled ? 1 : 0.35)
                .onHover { hovering = $0 }
                .animation(DS.Motion.fade, value: hovering)
        }
    }
}

/// What is chosen, in the colour of the icon.
struct SelectionPlate: View {
    let shape: RoundedRectangle
    var group: Namespace.ID?

    var body: some View {
        let plate = shape.fill(DS.signature).overlay(shape.strokeBorder(LinearGradient(colors: [.white.opacity(0.35), .clear], startPoint: .top, endPoint: .center)))
        if let group { plate.matchedGeometryEffect(id: "selection", in: group) } else { plate }
    }
}

struct IconButton: View {
    let title: String
    let symbol: String
    var isSelected = false
    var size: CGFloat = 30
    var tint: Color?
    var shortcut: String?
    var group: Namespace.ID?
    let action: () -> Void

    var body: some View {
        Button(action: action) { Image(systemName: symbol) }
            .buttonStyle(IconButtonStyle(isSelected: isSelected, size: size, tint: tint, group: group))
            .help(shortcut.map { "\(title) (\($0))" } ?? title)
            .accessibilityLabel(title)
            .accessibilityAddTraits(isSelected ? .isSelected : [])
    }
}

/// Icon over a small label, the building block of the bars on the screen. Quiet until the pointer is on it.
struct TileStyle: ButtonStyle {
    var isSelected = false
    /// For switches: lit or dimmed. `nil` for ordinary buttons.
    var isOn: Bool?
    var width: CGFloat = 60
    var group: Namespace.ID?

    func makeBody(configuration: Configuration) -> some View { Plate(configuration: configuration, isSelected: isSelected, isOn: isOn, width: width, group: group) }

    private struct Plate: View {
        let configuration: Configuration
        let isSelected: Bool
        let isOn: Bool?
        let width: CGFloat
        let group: Namespace.ID?
        @State private var hovering = false
        @Environment(\.isEnabled) private var isEnabled

        var body: some View {
            let shape = RoundedRectangle(cornerRadius: 10, style: .continuous)
            configuration.label
                .foregroundStyle(isOn == false && !hovering ? Color.primary.opacity(0.5) : .primary)
                .padding(.horizontal, 6)
                .frame(minWidth: width, minHeight: 52)
                .background { if isSelected { SelectionPlate(shape: shape, group: group) } else { shape.fill(Color.primary.opacity(configuration.isPressed ? 0.2 : hovering && isEnabled ? 0.09 : 0)) } }
                .pressed(configuration.isPressed)
                .contentShape(shape)
                .opacity(isEnabled ? 1 : 0.35)
                .onHover { hovering = $0 }
                .animation(DS.Motion.fade, value: hovering)
        }
    }
}

struct TileLabel: View {
    let title: String
    let symbol: String
    var isLit = false

    var body: some View {
        VStack(spacing: 5) {
            Image(systemName: symbol).symbolVariant(isLit ? .fill : .none).font(.system(size: 17, weight: .medium)).foregroundStyle(isLit ? AnyShapeStyle(Color(nsColor: DS.Palette.bright)) : AnyShapeStyle(.foreground)).frame(height: 20)
            Text(title).font(.system(size: 11)).opacity(0.75).lineLimit(1).fixedSize()
        }
    }
}

/// Hairline between groups of tiles.
struct BarDivider: View {
    var height: CGFloat = 34
    var body: some View { Rectangle().fill(Color.primary.opacity(0.1)).frame(width: 1, height: height).padding(.horizontal, 5).accessibilityHidden(true) }
}

/// Filled capsule for the one main action of a panel.
struct PrimaryButtonStyle: ButtonStyle {
    /// System styles lose their colour in panels that never become key, so the colour is set here.
    var color = Color.accent
    var height: CGFloat = 30
    @Environment(\.isEnabled) private var isEnabled

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: 13, weight: .semibold))
            .lineLimit(1)
            .fixedSize()
            .foregroundStyle(.white)
            .padding(.horizontal, 14)
            .frame(height: height)
            .background {
                let shape = RoundedRectangle(cornerRadius: DS.Radius.control + 2, style: .continuous)
                shape.fill(color == .accent ? AnyShapeStyle(DS.signature) : AnyShapeStyle(color.gradient))
                    .overlay(shape.strokeBorder(LinearGradient(colors: [.white.opacity(0.35), .white.opacity(0.04)], startPoint: .top, endPoint: .bottom)))
                    .brightness(configuration.isPressed ? -0.08 : 0)
                    .shadow(color: color.opacity(isEnabled ? 0.32 : 0), radius: 5, y: 2)
            }
            .pressed(configuration.isPressed)
            .opacity(isEnabled ? 1 : 0.4)
            .contentShape(Rectangle())
    }
}

/// Filled in grey, next to a main action.
struct SecondaryButtonStyle: ButtonStyle {
    var height: CGFloat = 30
    @Environment(\.isEnabled) private var isEnabled

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: 13, weight: .medium)).lineLimit(1).fixedSize()
            .padding(.horizontal, 12).frame(height: height)
            .background(Color.primary.opacity(configuration.isPressed ? 0.2 : 0.11), in: RoundedRectangle(cornerRadius: DS.Radius.control + 2, style: .continuous))
            .pressed(configuration.isPressed)
            .opacity(isEnabled ? 1 : 0.4).contentShape(Rectangle())
    }
}

/// Row of colour dots plus the system colour well.
struct SwatchPicker: View {
    @Binding var selection: RGBAColor
    var custom: [RGBAColor] = []
    var dot: CGFloat = 18
    /// One button with the colours in a popover, for bars.
    var isCompact = false
    var onCustom: (RGBAColor) -> Void = { _ in }
    @State private var isOpen = false
    @State private var hovering = false

    var body: some View {
        if isCompact {
            Button { isOpen = true } label: {
                HStack(spacing: 5) {
                    Circle().fill(Color(selection)).overlay(Circle().strokeBorder(Color.primary.opacity(0.22), lineWidth: 1)).frame(width: 19, height: 19)
                    Image(systemName: "chevron.down").font(.system(size: 8, weight: .bold)).foregroundStyle(.secondary)
                }
                .padding(.horizontal, 7).frame(height: 28)
                .background(Color.primary.opacity(hovering || isOpen ? 0.12 : 0.06), in: Capsule())
                .contentShape(Capsule())
            }
            .buttonStyle(.plain).onHover { hovering = $0 }.animation(DS.Motion.fade, value: hovering)
            .help("Color").accessibilityLabel("Color").accessibilityValue(selection.hexString)
            .popover(isPresented: $isOpen, arrowEdge: .top) { palette }
        } else {
            HStack(spacing: 5) {
                ForEach(DS.swatches + custom.suffix(3), id: \.self) { swatch($0, dot) }
                well
            }
        }
    }

    private var palette: some View {
        VStack(alignment: .leading, spacing: DS.Space.m) {
            LazyVGrid(columns: Array(repeating: GridItem(.fixed(32), spacing: 4), count: 5), spacing: 4) {
                ForEach(DS.swatches + custom.suffix(5), id: \.self) { swatch($0, 24) }
            }
            Divider()
            HStack {
                Text("Custom color").font(.system(size: 12, weight: .medium))
                Spacer()
                well
            }
        }
        .padding(DS.Space.m).frame(width: 200)
    }

    private func swatch(_ color: RGBAColor, _ size: CGFloat) -> some View {
        Button { selection = color } label: {
            Circle().fill(Color(color))
                .overlay(Circle().strokeBorder(Color.primary.opacity(0.22), lineWidth: 1))
                .frame(width: size, height: size)
                .padding(3)
                .overlay(Circle().strokeBorder(Color.accent, lineWidth: 2).opacity(selection == color ? 1 : 0).scaleEffect(selection == color ? 1 : 0.8))
                .animation(DS.Motion.press, value: selection)
        }
        .buttonStyle(SwatchStyle())
        .accessibilityLabel(color.hexString)
        .accessibilityAddTraits(selection == color ? .isSelected : [])
    }

    private struct SwatchStyle: ButtonStyle {
        func makeBody(configuration: Configuration) -> some View { configuration.label.pressed(configuration.isPressed, scale: 0.85).contentShape(Circle()) }
    }

    private var well: some View {
        ColorPicker(String(localized: "Custom color"), selection: Binding {
            Color(selection)
        } set: { value in
            let color = RGBAColor(NSColor(value).usingColorSpace(.sRGB)?.cgColor ?? .black)
            selection = color
            onCustom(color)
        }).labelsHidden().help("Custom color")
    }
}

/// Centred message for empty, error and permission states.
struct StatusMessage<Actions: View>: View {
    let symbol: String
    let title: String
    let message: String
    @ViewBuilder var actions: Actions

    var body: some View {
        VStack(spacing: DS.Space.m) {
            Image(systemName: symbol).font(.system(size: 34, weight: .light)).foregroundStyle(.secondary).accessibilityHidden(true)
            Text(title).font(.title3.weight(.semibold))
            Text(message).foregroundStyle(.secondary).multilineTextAlignment(.center).frame(maxWidth: 360).fixedSize(horizontal: false, vertical: true)
            HStack { actions }.padding(.top, DS.Space.xs)
        }
        .padding(DS.Space.xl)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

/// A shortcut as the keys to press.
struct KeyCaps: View {
    let text: String?
    @Environment(\.colorScheme) private var scheme

    /// Every modifier is a key of its own, the rest belongs together.
    private var keys: [String] {
        let modifiers = "⌃⌥⇧⌘", text = text ?? "", rest = String(text.drop { modifiers.contains($0) })
        return text.prefix { modifiers.contains($0) }.map(String.init) + (rest.isEmpty ? [] : [rest])
    }

    var body: some View {
        HStack(spacing: 3) {
            if keys.isEmpty { Text(verbatim: "–").foregroundStyle(.secondary) }
            ForEach(Array(keys.enumerated()), id: \.offset) { _, key in
                let shape = RoundedRectangle(cornerRadius: 6, style: .continuous)
                Text(verbatim: key).font(.system(size: 12, weight: .semibold, design: .rounded))
                    .frame(minWidth: 12).padding(.horizontal, 6).frame(height: 24)
                    .background(shape.fill(scheme == .dark ? Color(white: 0.24) : .white).shadow(color: .black.opacity(scheme == .dark ? 0.6 : 0.25), radius: 0.5, y: 1))
                    .overlay(shape.strokeBorder(Color.primary.opacity(0.12)))
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(text ?? "")
    }
}
