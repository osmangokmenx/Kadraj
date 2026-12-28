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
    }

    enum Motion {
        static let quick = 0.14
        static let standard = 0.22

        @MainActor static var reduced: Bool { NSWorkspace.shared.accessibilityDisplayShouldReduceMotion }
        /// Zero when the person prefers less motion.
        @MainActor static func duration(_ value: Double) -> Double { reduced ? 0 : value }
        @MainActor static var spring: Animation? { reduced ? nil : .spring(response: 0.3, dampingFraction: 0.82) }
        @MainActor static var fade: Animation? { reduced ? nil : .easeOut(duration: quick) }
    }

    nonisolated enum Palette {
        static let accent = NSColor(named: "AccentColor") ?? .controlAccentColor
        /// The bright accent used on dark capture overlays, whatever the system appearance is.
        static let bright = NSColor(srgbRed: 0.231, green: 0.510, blue: 0.965, alpha: 1)
        /// Marks zooms on the video timeline. White text stays readable on it in both appearances.
        static let zoom = NSColor(srgbRed: 0.373, green: 0.306, blue: 0.784, alpha: 1)
        static let ink = NSColor(srgbRed: 0.086, green: 0.094, blue: 0.114, alpha: 1)
    }

    /// Annotation colours offered everywhere.
    static let swatches: [RGBAColor] = [0xF0482E, 0xFF9F1C, 0xFFD23F, 0x2FA66A, 0x1FA6A2, 0x2B6CB0, 0x6D5BD0, 0xD6417F, 0x16181D, 0xFFFFFF].map { RGBAColor(hex: $0) }

    @MainActor static var opaquePanels: Bool { NSWorkspace.shared.accessibilityDisplayShouldReduceTransparency }
    @MainActor static var highContrast: Bool { NSWorkspace.shared.accessibilityDisplayShouldIncreaseContrast }
}

extension Color {
    static let accent = Color(nsColor: DS.Palette.accent)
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
            .overlay(shape.strokeBorder(Color.white.opacity(contrast == .increased ? 0.6 : 0.14)))
    }
}

extension View {
    func panelSurface(radius: CGFloat = DS.Radius.panel) -> some View { modifier(PanelSurface(radius: radius)) }
}

/// Icon-only button with a hover plate, a selected state, a tooltip and an accessibility label.
struct IconButtonStyle: ButtonStyle {
    var isSelected = false
    var size: CGFloat = 30
    var tint: Color?

    func makeBody(configuration: Configuration) -> some View { Plate(configuration: configuration, isSelected: isSelected, size: size, tint: tint) }

    private struct Plate: View {
        let configuration: Configuration
        let isSelected: Bool
        let size: CGFloat
        let tint: Color?
        @State private var hovering = false
        @Environment(\.isEnabled) private var isEnabled

        var body: some View {
            let shape = RoundedRectangle(cornerRadius: DS.Radius.control, style: .continuous)
            configuration.label
                .font(.system(size: size * 0.5, weight: .medium))
                .frame(minWidth: size, minHeight: size)
                .foregroundStyle(isSelected ? Color.white : tint ?? .primary)
                .background(shape.fill(isSelected ? AnyShapeStyle(Color.accent) : AnyShapeStyle(Color.primary.opacity(configuration.isPressed ? 0.18 : hovering && isEnabled ? 0.1 : 0))))
                .contentShape(shape)
                .opacity(isEnabled ? 1 : 0.35)
                .onHover { hovering = $0 }
                .animation(DS.Motion.fade, value: hovering)
        }
    }
}

struct IconButton: View {
    let title: String
    let symbol: String
    var isSelected = false
    var size: CGFloat = 30
    var tint: Color?
    var shortcut: String?
    let action: () -> Void

    var body: some View {
        Button(action: action) { Image(systemName: symbol) }
            .buttonStyle(IconButtonStyle(isSelected: isSelected, size: size, tint: tint))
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

    func makeBody(configuration: Configuration) -> some View { Plate(configuration: configuration, isSelected: isSelected, isOn: isOn, width: width) }

    private struct Plate: View {
        let configuration: Configuration
        let isSelected: Bool
        let isOn: Bool?
        let width: CGFloat
        @State private var hovering = false
        @Environment(\.isEnabled) private var isEnabled

        var body: some View {
            let shape = RoundedRectangle(cornerRadius: 10, style: .continuous)
            configuration.label
                .foregroundStyle(isOn == false && !hovering ? Color.primary.opacity(0.5) : .primary)
                .padding(.horizontal, 6)
                .frame(minWidth: width, minHeight: 52)
                .background(shape.fill(Color.primary.opacity(configuration.isPressed ? 0.2 : isSelected ? 0.16 : hovering && isEnabled ? 0.09 : 0)))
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
            .background(color.opacity(configuration.isPressed ? 0.8 : 1), in: RoundedRectangle(cornerRadius: DS.Radius.control + 1, style: .continuous))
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
            .background(Color.primary.opacity(configuration.isPressed ? 0.22 : 0.12), in: RoundedRectangle(cornerRadius: DS.Radius.control + 1, style: .continuous))
            .opacity(isEnabled ? 1 : 0.4).contentShape(Rectangle())
    }
}

/// Row of colour dots plus the system colour well.
struct SwatchPicker: View {
    @Binding var selection: RGBAColor
    var custom: [RGBAColor] = []
    var dot: CGFloat = 18
    /// One button with the colours in a popover, for narrow windows.
    var isCompact = false
    var onCustom: (RGBAColor) -> Void = { _ in }
    @State private var isOpen = false

    var body: some View {
        if isCompact {
            Button { isOpen = true } label: {
                Circle().fill(Color(selection)).overlay(Circle().strokeBorder(Color.primary.opacity(0.22), lineWidth: 1)).frame(width: 22, height: 22).padding(4).contentShape(Rectangle())
            }
            .buttonStyle(.plain).help("Color").accessibilityLabel("Color").accessibilityValue(selection.hexString)
            .popover(isPresented: $isOpen, arrowEdge: .bottom) { row.padding(DS.Space.m) }
        } else { row }
    }

    private var row: some View {
        HStack(spacing: 5) {
            ForEach(DS.swatches + custom.suffix(3), id: \.self) { color in
                Button { selection = color } label: {
                    Circle().fill(Color(color))
                        .overlay(Circle().strokeBorder(Color.primary.opacity(0.22), lineWidth: 1))
                        .frame(width: dot, height: dot)
                        .padding(3)
                        .overlay(Circle().strokeBorder(Color.accent, lineWidth: 2).opacity(selection == color ? 1 : 0))
                }
                .buttonStyle(.plain)
                .accessibilityLabel(color.hexString)
                .accessibilityAddTraits(selection == color ? .isSelected : [])
            }
            ColorPicker(String(localized: "Custom color"), selection: Binding {
                Color(selection)
            } set: { value in
                let color = RGBAColor(NSColor(value).usingColorSpace(.sRGB)?.cgColor ?? .black)
                selection = color
                onCustom(color)
            }).labelsHidden().help("Custom color")
        }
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
