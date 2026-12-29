import AppKit
import KadrajCore
import SwiftUI

struct CanvasView: NSViewRepresentable {
    let model: EditorModel
    func makeNSView(context: Context) -> CanvasScrollView {
        let view = CanvasScrollView(model: model)
        DispatchQueue.main.async { view.window?.makeFirstResponder(view.canvas) }
        return view
    }
    func updateNSView(_ view: CanvasScrollView, context: Context) {}
}

struct EditorView: View {
    @Bindable var model: EditorModel

    var body: some View {
        VStack(spacing: 0) {
            ToolBar(model: model).frame(height: 52)
            HStack(spacing: 0) {
                CanvasView(model: model).stageSurface().padding(.horizontal, DS.Space.s)
                if model.showsBackground { BackgroundPanel(model: model).frame(width: 256).transition(.move(edge: .trailing).combined(with: .opacity)) }
            }
            BottomBar(model: model).frame(height: 52)
        }
        .background(Color.chrome)
        .ignoresSafeArea()
        .withoutTopScrollEffect()
    }
}

/// Everything to draw with in one row, and where the picture goes next to it.
struct ToolBar: View {
    @Bindable var model: EditorModel
    @Namespace private var selection
    /// The member of a family that was used last comes back with it.
    @State private var latest: [EditorTool.Family: EditorTool] = [:]

    private func button(_ family: EditorTool.Family) -> some View {
        let isSelected = model.tool.family == family, tool = isSelected ? model.tool : latest[family] ?? family.tools[0]
        return IconButton(title: family.title, symbol: tool.symbol, isSelected: isSelected, size: 30, shortcut: family.tools.map(\.key).joined(separator: " "), group: selection) { model.tool = tool }
    }

    var body: some View {
        HStack(spacing: DS.Space.s) {
            // Room for the window buttons.
            Color.clear.frame(width: 74, height: 1)
            Spacer(minLength: 0)
            HStack(spacing: 3) {
                ForEach(EditorTool.groups.indices, id: \.self) { index in
                    if index > 0 { BarDivider(height: 16).padding(.horizontal, -2) }
                    ForEach(EditorTool.groups[index]) { button($0) }
                }
            }
            .animation(DS.Motion.slide, value: model.tool)
            .onChange(of: model.tool, initial: true) { latest[model.tool.family] = model.tool }
            .padding(4)
            .raisedSurface(radius: 11)
            Spacer(minLength: 0)
            HStack(spacing: 2) {
                IconButton(title: String(localized: "Background"), symbol: "photo.artframe", isSelected: model.showsBackground, size: 28, shortcut: "⌘B") { withAnimation(DS.Motion.spring) { model.toggleBackgroundPanel() } }
                IconButton(title: String(localized: "Pin to Screen"), symbol: "pin", size: 28) { model.pin() }
                DragOutHandle(model: model).frame(width: 28, height: 28)
            }
            Menu {
                Button("Export As…") { model.exportAs(from: NSApp.keyWindow) }
                Button("Save Project…") { model.saveProject() }
            } label: { Text("Save") } primaryAction: { model.save() }
                .menuStyle(.button).controlSize(.large).fixedSize()
            Button("Copy") { model.copyImage() }.buttonStyle(PrimaryButtonStyle()).help("Copy the finished picture and close (⇧⌘C)")
        }
        .disabled(model.isExporting)
        .padding(.trailing, DS.Space.m)
        .background(WindowDragArea())
    }
}

/// Undo, the options of the chosen tool, and the zoom.
struct BottomBar: View {
    @Bindable var model: EditorModel

    var body: some View {
        HStack(spacing: DS.Space.m) {
            HStack(spacing: 0) {
                IconButton(title: String(localized: "Undo"), symbol: "arrow.uturn.backward", size: 28, shortcut: "⌘Z") { model.undo() }.disabled(!model.history.canUndo)
                IconButton(title: String(localized: "Redo"), symbol: "arrow.uturn.forward", size: 28, shortcut: "⇧⌘Z") { model.redo() }.disabled(!model.history.canRedo)
            }
            options.frame(maxWidth: .infinity)
            ZoomControls(model: model)
        }
        .padding(.horizontal, DS.Space.m)
    }

    @ViewBuilder private var options: some View {
        HStack(spacing: DS.Space.m) {
            if model.tool.family.tools.count > 1 { FamilyPicker(model: model) }
            details
        }
        .animation(DS.Motion.fade, value: model.tool.family)
    }

    @ViewBuilder private var details: some View {
        if model.tool == .crop {
            HStack(spacing: DS.Space.m) { CropOptions(model: model) }
        } else if model.optionTools.isEmpty {
            Text(verbatim: "\(Int(outputSize.width)) × \(Int(outputSize.height))").font(.system(size: 12).monospacedDigit()).foregroundStyle(.secondary)
        } else {
            ViewThatFits(in: .horizontal) {
                HStack(spacing: DS.Space.m) { StyleOptions(model: model) }
                HStack(spacing: DS.Space.s) { StyleOptions(model: model, isCompact: true) }
            }
        }
    }

    private var outputSize: CGSize {
        let document = model.document
        return document.background?.layout(content: document.canvas.size, scale: document.scale).size ?? document.canvas.size
    }
}

/// The members of the chosen family side by side.
private struct FamilyPicker: View {
    @Bindable var model: EditorModel
    @Namespace private var selection

    var body: some View {
        HStack(spacing: 2) {
            ForEach(model.tool.family.tools) { tool in
                IconButton(title: tool.title, symbol: tool.symbol, isSelected: model.tool == tool, size: 26, shortcut: tool.key, group: selection) { model.tool = tool }
            }
        }
        .animation(DS.Motion.slide, value: model.tool)
        .padding(3)
        .background(Color.primary.opacity(0.06), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
        .id(model.tool.family)
    }
}

struct CropOptions: View {
    @Bindable var model: EditorModel

    var body: some View {
        Picker("Ratio", selection: $model.cropAspect) {
            Text("Any Ratio").tag(AspectRatio?.none)
            ForEach(AspectRatio.presets, id: \.self) { Text($0.label).tag(AspectRatio?.some($0)) }
        }.labelsHidden().fixedSize()
        if let aspect = model.cropAspect, aspect.width != aspect.height {
            IconButton(title: String(localized: "Swap Width and Height"), symbol: "rectangle.portrait.rotate") { model.cropAspect = aspect.flipped }
        }
        Text(verbatim: "\(Int(model.cropPixels.width)) × \(Int(model.cropPixels.height))").font(.system(size: 12).monospacedDigit()).foregroundStyle(.secondary).fixedSize()
        Button("Cancel") { model.tool = .select }
        Button("Crop") { model.applyCrop() }.buttonStyle(.borderedProminent)
    }
}

struct StyleOptions: View {
    @Bindable var model: EditorModel
    var isCompact = false

    private var tools: Set<EditorTool> { model.optionTools }
    private func any(_ list: EditorTool...) -> Bool { !tools.isDisjoint(with: list) }

    private func bind<T: Equatable>(_ path: WritableKeyPath<AnnotationStyle, T>) -> Binding<T> {
        Binding { model.style[keyPath: path] } set: { value in if model.style[keyPath: path] != value { model.setStyle { $0[keyPath: path] = value } } }
    }

    var body: some View {
        if any(.pixelate, .blur, .redact) {
            if model.tool == .select, !model.selection.isEmpty, tools.isSubset(of: [.redact, .pixelate, .blur]) {
                Picker("Method", selection: Binding { tools.contains(.redact) ? RedactionMethod.solid : tools.contains(.pixelate) ? .pixelate : .blur } set: { model.setRedaction($0) }) {
                    Text(EditorTool.redact.title).tag(RedactionMethod.solid)
                    Text(EditorTool.pixelate.title).tag(RedactionMethod.pixelate)
                    Text(EditorTool.blur.title).tag(RedactionMethod.blur)
                }.pickerStyle(.segmented).labelsHidden().fixedSize()
            }
            if any(.pixelate, .blur) { slider(String(localized: "Strength"), bind(\.intensity), 0...1, "drop") }
            // Honest about what can be undone by others.
            Label(any(.pixelate, .blur) ? "Use Black Out for passwords and other secrets." : "The safest way to hide something.", systemImage: any(.pixelate, .blur) ? "exclamationmark.shield" : "checkmark.shield")
                .font(.system(size: 12)).foregroundStyle(.secondary).lineLimit(1)
        }
        if any(.spotlight) { slider(String(localized: "Darkness"), bind(\.intensity), 0...1, "circle.lefthalf.filled") }
        if any(.arrow, .line, .rectangle, .filledRectangle, .ellipse, .pencil, .highlighter, .text, .counter) {
            SwatchPicker(selection: bind(\.color), custom: model.app.settings.value.editor.customColors, isCompact: true) { model.addCustomColor($0) }
        }
        if any(.arrow, .line, .rectangle, .ellipse, .pencil, .highlighter) { widths }
        if any(.arrow) {
            choice(String(localized: "Arrow style"), "arrow.up.right", bind(\.arrow), ArrowStyle.allCases) { $0.title }
        }
        if any(.text) {
            choice(String(localized: "Text style"), "textformat", bind(\.text), TextStyle.allCases) { $0.title }
            Picker("Alignment", selection: bind(\.alignment)) {
                Image(systemName: "text.alignleft").tag(TextAlignmentOption.leading).accessibilityLabel("Left")
                Image(systemName: "text.aligncenter").tag(TextAlignmentOption.center).accessibilityLabel("Center")
                Image(systemName: "text.alignright").tag(TextAlignmentOption.trailing).accessibilityLabel("Right")
            }.pickerStyle(.segmented).labelsHidden().fixedSize()
        }
        if any(.text, .counter) {
            Stepper(value: bind(\.fontSize), in: 8...200, step: 2) { Text(verbatim: "\(Int(model.style.fontSize.rounded()))").font(.system(size: 12).monospacedDigit()).frame(width: 26) }.help("Size")
        }
        if any(.counter) {
            choice(String(localized: "Numbering"), "number", bind(\.counterFormat), CounterFormat.allCases) { $0.title }
            Stepper(value: Binding { model.document.counterStart } set: { value in model.perform { $0.counterStart = value } }, in: 1...99) { Text("From \(model.document.counterStart)").font(.system(size: 12).monospacedDigit()).fixedSize() }
        }
        if any(.arrow, .line, .rectangle, .filledRectangle, .ellipse, .pencil, .text, .counter, .highlighter) { more }
    }

    private var widths: some View {
        HStack(spacing: 2) {
            ForEach([2, 4, 7, 12], id: \.self) { (width: CGFloat) in
                Button { model.setStyle { $0.lineWidth = width } } label: {
                    Capsule().fill(Color.primary).frame(width: 16, height: min(10, max(1.5, width * 0.8))).frame(width: 26, height: 26)
                        .background(abs(model.style.lineWidth - width) < 0.3 ? Color.accent.opacity(0.22) : .clear, in: RoundedRectangle(cornerRadius: 6))
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain).help("Width \(Int(width))").accessibilityLabel("Width \(Int(width))")
                .accessibilityAddTraits(abs(model.style.lineWidth - width) < 0.3 ? .isSelected : [])
            }
        }
    }

    private func choice<T: Hashable>(_ title: String, _ symbol: String, _ value: Binding<T>, _ options: [T], label: @escaping (T) -> String) -> some View {
        Menu {
            Picker(title, selection: value) { ForEach(options, id: \.self) { Text(label($0)).tag($0) } }.pickerStyle(.inline)
        } label: { Label(label(value.wrappedValue), systemImage: symbol).font(.system(size: 12, weight: .medium)) }
            .menuStyle(.button).buttonStyle(.plain).fixedSize().help(title)
    }

    private func slider(_ title: String, _ value: Binding<CGFloat>, _ range: ClosedRange<CGFloat>, _ symbol: String) -> some View {
        HStack(spacing: 6) {
            Image(systemName: symbol).foregroundStyle(.secondary).accessibilityHidden(true)
            Slider(value: value, in: range) { Text(title) } onEditingChanged: { $0 ? model.beginGesture() : model.endGesture() }.labelsHidden().frame(width: 110)
        }.help(title)
    }

    @State private var showsMore = false
    private var more: some View {
        IconButton(title: String(localized: "More Options"), symbol: "slider.horizontal.3") { showsMore = true }
            .popover(isPresented: $showsMore, arrowEdge: .bottom) {
                Form {
                    if any(.arrow, .line, .rectangle, .ellipse, .pencil, .highlighter) { row("Width", bind(\.lineWidth), 1...40) }
                    if any(.rectangle, .filledRectangle) { row("Corners", bind(\.cornerRadius), 0...40) }
                    row("Opacity", bind(\.opacity), 0.1...1)
                    if !any(.highlighter) { Toggle("Shadow", isOn: bind(\.shadow)) }
                    if any(.line, .arrow, .rectangle, .ellipse, .pencil) { Toggle("Dashed", isOn: bind(\.dashed)) }
                }
                .formStyle(.columns).padding(DS.Space.l).frame(width: 280)
            }
    }

    private func row(_ title: LocalizedStringKey, _ value: Binding<CGFloat>, _ range: ClosedRange<CGFloat>) -> some View {
        Slider(value: value, in: range) { Text(title) } onEditingChanged: { $0 ? model.beginGesture() : model.endGesture() }
    }
}

/// Drag this into another app to hand over the finished picture.
struct DragOutHandle: NSViewRepresentable {
    let model: EditorModel
    func makeNSView(context: Context) -> Handle { Handle(model: model) }
    func updateNSView(_ view: Handle, context: Context) {}

    final class Handle: NSView, NSDraggingSource {
        private let model: EditorModel
        private var start: CGPoint?

        init(model: EditorModel) {
            self.model = model
            super.init(frame: .zero)
            let image = NSImageView(image: NSImage(systemSymbolName: "hand.draw", accessibilityDescription: nil) ?? NSImage())
            image.symbolConfiguration = .init(pointSize: 15, weight: .medium)
            image.contentTintColor = .labelColor
            image.frame = bounds
            image.autoresizingMask = [.width, .height]
            image.unregisterDraggedTypes()
            addSubview(image)
            toolTip = String(localized: "Drag the finished picture into another app")
            setAccessibilityElement(true)
            setAccessibilityRole(.handle)
            setAccessibilityLabel(String(localized: "Drag the finished picture into another app"))
        }

        @available(*, unavailable)
        required init?(coder: NSCoder) { fatalError("not used") }

        override func hitTest(_ point: NSPoint) -> NSView? { frame.contains(point) ? self : nil }
        override var mouseDownCanMoveWindow: Bool { false }
        override func resetCursorRects() { addCursorRect(bounds, cursor: .openHand) }
        override func mouseDown(with event: NSEvent) { start = event.locationInWindow }

        override func mouseDragged(with event: NSEvent) {
            guard let start, start.distance(to: event.locationInWindow) > 3 else { return }
            self.start = nil
            // The file is written while the drag is under way.
            Task {
                do { begin(try await model.dragFile(), event) } catch { Feedback.showError(error) }
            }
        }

        private func begin(_ file: URL, _ event: NSEvent) {
            guard NSEvent.pressedMouseButtons & 1 == 1 else { return }
            let item = NSDraggingItem(pasteboardWriter: file as NSURL)
            let picture = ImageLoader.thumbnail(file, maxPixel: 320).map { NSImage(cgImage: $0, size: .zero) } ?? NSWorkspace.shared.icon(forFile: file.path)
            let factor = min(1, 160 / max(picture.size.width, picture.size.height, 1)), point = convert(window?.mouseLocationOutsideOfEventStream ?? .zero, from: nil)
            item.setDraggingFrame(CGRect(center: point, size: CGSize(width: picture.size.width * factor, height: picture.size.height * factor)), contents: picture)
            beginDraggingSession(with: [item], event: event, source: self)
        }

        func draggingSession(_ session: NSDraggingSession, sourceOperationMaskFor context: NSDraggingContext) -> NSDragOperation { .copy }
    }
}

// MARK: - Zoom

struct ZoomControls: View {
    let model: EditorModel

    var body: some View {
        HStack(spacing: 0) {
            IconButton(title: String(localized: "Zoom Out"), symbol: "minus.magnifyingglass", size: 28, shortcut: "⌘-") { model.zoomCommand(.zoomOut) }
            Menu {
                Button("Zoom to Fit") { model.zoomCommand(.fit) }
                Button("Actual Size") { model.zoomCommand(.actual) }
            } label: { Text(model.zoom, format: .percent.precision(.fractionLength(0))).font(.system(size: 12, weight: .medium).monospacedDigit()) }
                .menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden).frame(width: 48).help("Zoom")
            IconButton(title: String(localized: "Zoom In"), symbol: "plus.magnifyingglass", size: 28, shortcut: "⌘+") { model.zoomCommand(.zoomIn) }
        }
    }
}

// MARK: - Background

struct BackgroundPanel: View {
    let model: EditorModel
    @State private var presetName = ""
    @State private var namesPreset = false

    private var style: BackgroundStyle { model.document.background ?? BackgroundStyle() }
    private var presets: [BackgroundPreset] { model.app.settings.value.editor.backgroundPresets }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: DS.Space.l) {
                BackgroundControls(style: style, isStill: true) { model.setBackground($0) } onDrag: { isDragging in
                    if isDragging { model.beginGesture() } else {
                        model.endGesture()
                        model.zoomCommand(.fit)
                    }
                } onImage: { image in
                    let id = model.images.add(image)
                    model.setBackground { $0.fill = .image(id) }
                }
                PanelSection("Presets") {
                    ForEach(presets) { preset in
                        HStack {
                            Button { apply(preset) } label: { Text(verbatim: preset.name).lineLimit(1).frame(maxWidth: .infinity, alignment: .leading).contentShape(Rectangle()) }.buttonStyle(.plain)
                            IconButton(title: String(localized: "Delete Preset"), symbol: "xmark", size: 22) { model.app.settings.value.editor.backgroundPresets.removeAll { $0.id == preset.id } }
                        }
                    }
                    if case .image = style.fill { Text("Backgrounds with your own image cannot be saved as a preset.").font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true) } else {
                        Button("Save as Preset…") { presetName = ""; namesPreset = true }
                    }
                }
                Button("Remove Background", role: .destructive) { withAnimation(DS.Motion.spring) { model.removeBackground() } }
            }
            .padding(DS.Space.l)
        }
        .alert("Name this preset", isPresented: $namesPreset) {
            TextField("Name", text: $presetName)
            Button("Save") {
                let name = presetName.trimmingCharacters(in: .whitespaces)
                if !name.isEmpty { model.app.settings.value.editor.backgroundPresets.append(BackgroundPreset(name: name, style: style)) }
            }
            Button("Cancel", role: .cancel) {}
        }
    }

    private func apply(_ preset: BackgroundPreset) {
        model.setBackground { $0 = preset.style }
        model.zoomCommand(.fit)
    }
}

struct ExportAccessoryView: View {
    @Bindable var model: ExportAccessory.Model
    let onFormat: (ImageFormat) -> Void

    var body: some View {
        HStack(spacing: DS.Space.l) {
            Picker("Format", selection: $model.options.format) { ForEach(ImageFormat.available, id: \.self) { Text($0.title).tag($0) } }.fixedSize()
            if model.options.format.isLossy {
                HStack {
                    Text("Quality")
                    Slider(value: $model.options.quality, in: 0.3...1).labelsHidden().frame(width: 110)
                }
            }
            if model.options.scale > 1 {
                Picker("Size", selection: $model.options.downscaleTo1x) {
                    Text("Full (2x)").tag(false)
                    Text("Half (1x)").tag(true)
                }.fixedSize()
            }
        }
        .padding(DS.Space.m)
        .onChange(of: model.options.format) { onFormat(model.options.format) }
    }
}
