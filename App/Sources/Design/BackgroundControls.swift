import KadrajCore
import SwiftUI
import UniformTypeIdentifiers

/// Titled group inside a side panel.
struct PanelSection<Content: View>: View {
    let title: LocalizedStringKey
    @ViewBuilder let content: Content

    init(_ title: LocalizedStringKey, @ViewBuilder content: () -> Content) {
        self.title = title
        self.content = content()
    }

    var body: some View {
        VStack(alignment: .leading, spacing: DS.Space.s) {
            Text(title).font(.system(size: 11, weight: .semibold)).foregroundStyle(.secondary)
            content
        }
    }
}

/// Labelled slider for side panels. `onDrag` brackets one continuous change, so it becomes a single undo step.
struct PanelSlider: View {
    let title: LocalizedStringKey
    @Binding var value: Double
    let range: ClosedRange<Double>
    var text: String?
    var onDrag: (Bool) -> Void = { _ in }

    var body: some View {
        HStack {
            Text(title).font(.system(size: 12)).lineLimit(1).minimumScaleFactor(0.8).frame(width: 78, alignment: .leading)
            Slider(value: $value, in: range) { Text(title) } onEditingChanged: { onDrag($0) }.labelsHidden().controlSize(.small)
            if let text { Text(verbatim: text).font(.system(size: 11).monospacedDigit()).foregroundStyle(.secondary).frame(width: 40, alignment: .trailing) }
        }
    }
}

/// Fill, spacing and shape of the background behind a picture or video. Used by both editors.
struct BackgroundControls: View {
    let style: BackgroundStyle
    /// Pictures can also be transparent and have their margins evened out.
    let isStill: Bool
    let onChange: ((inout BackgroundStyle) -> Void) -> Void
    let onDrag: (Bool) -> Void
    let onImage: (CGImage) -> Void

    private func bind<T: Equatable>(_ path: WritableKeyPath<BackgroundStyle, T>) -> Binding<T> {
        Binding { style[keyPath: path] } set: { value in if style[keyPath: path] != value { onChange { $0[keyPath: path] = value } } }
    }

    private func number(_ path: WritableKeyPath<BackgroundStyle, CGFloat>) -> Binding<Double> {
        Binding { Double(style[keyPath: path]) } set: { value in if style[keyPath: path] != CGFloat(value) { onChange { $0[keyPath: path] = CGFloat(value) } } }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: DS.Space.l) {
            PanelSection("Gradients") {
                LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 8), count: 4), spacing: 8) {
                    ForEach(GradientSpec.library) { spec in swatch(spec) }
                }
            }
            PanelSection("Other Fills") {
                HStack(spacing: DS.Space.s) {
                    ColorPicker("Solid color", selection: Binding { if case .solid(let c) = style.fill { Color(c) } else { .white } } set: { color in
                        let value = RGBAColor(NSColor(color).usingColorSpace(.sRGB)?.cgColor ?? .white)
                        onChange { $0.fill = .solid(value) }
                    }).labelsHidden().help("Solid color")
                    IconButton(title: String(localized: "Choose Image…"), symbol: "photo") { chooseImage() }
                    IconButton(title: String(localized: "Desktop Picture"), symbol: "menubar.dock.rectangle") { useWallpaper() }
                    if isStill { IconButton(title: String(localized: "Transparent"), symbol: "square.dashed", isSelected: style.fill == .none) { onChange { $0.fill = .none } } }
                }
            }
            VStack(alignment: .leading, spacing: 10) {
                PanelSlider(title: "Padding", value: number(\.padding), range: 0...200, onDrag: onDrag)
                PanelSlider(title: "Corners", value: number(\.cornerRadius), range: 0...60, onDrag: onDrag)
                PanelSlider(title: "Shadow", value: number(\.shadow), range: 0...1, onDrag: onDrag)
            }
            if isStill { Toggle(isOn: bind(\.autoBalance)) { Text("Balance empty edges").frame(maxWidth: .infinity, alignment: .leading) }.toggleStyle(.switch).controlSize(.small) }
            PanelSection("Canvas") {
                Picker("Canvas", selection: bind(\.aspect)) { ForEach(CanvasAspect.allCases, id: \.self) { Text($0.title).tag($0) } }.labelsHidden()
                if style.aspect != .automatic { AlignmentGrid(x: style.alignX, y: style.alignY) { x, y in onChange { $0.alignX = x; $0.alignY = y } } }
            }
        }
    }

    private func swatch(_ spec: GradientSpec) -> some View {
        let selected = style.fill == .gradient(spec.id)
        return Button { onChange { $0.fill = .gradient(spec.id) } } label: {
            GradientSwatch(id: spec.id).frame(height: 38).clipShape(RoundedRectangle(cornerRadius: 7, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: 7, style: .continuous).strokeBorder(Color.primary.opacity(0.1)))
                .padding(2).overlay(RoundedRectangle(cornerRadius: 9, style: .continuous).strokeBorder(Color.accent, lineWidth: 2).opacity(selected ? 1 : 0))
        }
        .buttonStyle(.plain).help(spec.title).accessibilityLabel(spec.title).accessibilityAddTraits(selected ? .isSelected : [])
    }

    private func chooseImage() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.image]
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do { onImage(try ImageLoader.load(url).image) } catch { Feedback.showError(error) }
    }

    private func useWallpaper() {
        Task {
            if let image = await Wallpaper.image(display: NSApp.keyWindow?.screen?.displayID) { onImage(image.cgImage) } else {
                Feedback.show(String(localized: "macOS does not share this desktop picture."), symbol: "photo.badge.exclamationmark", isError: true)
            }
        }
    }
}

/// Nine positions for the picture inside its background.
struct AlignmentGrid: View {
    let x: CGFloat
    let y: CGFloat
    let action: (CGFloat, CGFloat) -> Void

    private static let names: [String] = [
        String(localized: "Top left"), String(localized: "Top"), String(localized: "Top right"), String(localized: "Left"), String(localized: "Center"),
        String(localized: "Right"), String(localized: "Bottom left"), String(localized: "Bottom"), String(localized: "Bottom right")
    ]

    var body: some View {
        Grid(horizontalSpacing: 4, verticalSpacing: 4) {
            ForEach(0..<3, id: \.self) { row in
                GridRow {
                    ForEach(0..<3, id: \.self) { column in
                        let selected = x == CGFloat(column) / 2 && y == CGFloat(row) / 2, name = Self.names[row * 3 + column]
                        Button { action(CGFloat(column) / 2, CGFloat(row) / 2) } label: {
                            RoundedRectangle(cornerRadius: 4).fill(selected ? Color.accent : Color.primary.opacity(0.1)).frame(width: 34, height: 22)
                        }.buttonStyle(.plain).help(name).accessibilityLabel(name).accessibilityAddTraits(selected ? .isSelected : [])
                    }
                }
            }
        }
    }
}
