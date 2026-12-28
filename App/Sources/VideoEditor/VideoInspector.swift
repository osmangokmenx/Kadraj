import KadrajCore
import SwiftUI

/// Options for whatever is selected; without a selection, for the whole video.
struct VideoInspector: View {
    let model: VideoEditorModel

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: DS.Space.l) {
                if let zoom = model.selectedZoom {
                    header("Zoomed Part", "plus.magnifyingglass")
                    ZoomOptions(model: model, zoom: zoom)
                } else if let section = model.selectedSection {
                    header("Section", "film")
                    SectionOptions(model: model, section: section)
                } else {
                    header("Whole Video", "rectangle.on.rectangle")
                    LookOptions(model: model)
                }
            }
            .padding(DS.Space.l)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .disabled(!model.isReady)
    }

    private func header(_ title: LocalizedStringKey, _ symbol: String) -> some View {
        HStack {
            Label(title, systemImage: symbol).font(.system(size: 13, weight: .semibold))
            Spacer()
            if model.selection != nil { IconButton(title: String(localized: "Deselect"), symbol: "xmark", size: 22, shortcut: "Esc") { model.selection = nil } }
        }
    }
}

private struct SectionOptions: View {
    let model: VideoEditorModel
    let section: EditSegment

    var body: some View {
        PanelSection("Speed") {
            HStack(spacing: 4) {
                ForEach([0.5, 1, 1.5, 2, 4], id: \.self) { speed in
                    let selected = section.speed == speed
                    Button { model.updateSection { $0.speed = speed } } label: {
                        Text(verbatim: "\(speed.formatted())×").font(.system(size: 12, weight: selected ? .semibold : .regular)).foregroundStyle(selected ? Color.white : .primary)
                            .frame(maxWidth: .infinity).frame(height: 26)
                            .background(selected ? AnyShapeStyle(Color.accent) : AnyShapeStyle(Color.primary.opacity(0.08)), in: RoundedRectangle(cornerRadius: 6, style: .continuous))
                    }.buttonStyle(.plain).accessibilityAddTraits(selected ? .isSelected : [])
                }
            }
            // Even steps on the slider are even ratios of speed.
            PanelSlider(title: "Fine tune", value: Binding { log2(section.speed) } set: { value in model.updateSection { $0.speed = ((pow(2, value) * 20).rounded() / 20).clamped(to: EditSegment.speeds) } },
                        range: -1...2, text: "\(section.speed.formatted(.number.precision(.fractionLength(0...2))))×") { $0 ? model.beginGesture() : model.endGesture() }
            Text("Lasts \(TimeText.precise(section.outputDuration)). Voices keep their pitch.").font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        }
        if model.source.audio.isEmpty {
            Text("This video has no sound.").font(.caption).foregroundStyle(.secondary)
        } else {
            PanelSection("Sound") {
                PanelSlider(title: "Volume", value: Binding { section.volume } set: { value in model.updateSection { $0.volume = (value * 20).rounded() / 20; $0.isMuted = false } }, range: 0...2,
                            text: section.volume.formatted(.percent.precision(.fractionLength(0)))) { $0 ? model.beginGesture() : model.endGesture() }
                    .opacity(section.isMuted ? 0.45 : 1)
                Toggle(isOn: Binding { section.isMuted } set: { on in model.updateSection { $0.isMuted = on } }) { Text("Mute (M)").font(.system(size: 12)).frame(maxWidth: .infinity, alignment: .leading) }.toggleStyle(.switch).controlSize(.small)
            }
        }
        Button("Delete Section", role: .destructive) { model.deleteSelection() }.disabled(!model.canDelete)
        if !model.canDelete { Text("Split the video first to remove a part of it.").font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true) }
    }
}

private struct ZoomOptions: View {
    let model: VideoEditorModel
    let zoom: ZoomSegment

    var body: some View {
        PanelSection("What to show") {
            FocusPicker(model: model, zoom: zoom)
            Text("Drag the frame to the part that should fill the video.").font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        }
        PanelSlider(title: "Level", value: Binding { log2(zoom.scale) } set: { value in
            model.updateZoom { $0.scale = ((pow(2, value) * 20).rounded() / 20).clamped(to: ZoomSegment.scales) }
        }, range: log2(1.1)...log2(5), text: "\(zoom.scale.formatted(.number.precision(.fractionLength(1...2))))×") { isDragging in
            if isDragging {
                model.showZoomPeak()
                model.beginGesture()
            } else { model.endGesture() }
        }
        Button("Delete Zoom", role: .destructive) { model.deleteSelection() }
    }
}

/// The frame with a movable rectangle around the part a zoom shows.
private struct FocusPicker: View {
    let model: VideoEditorModel
    let zoom: ZoomSegment
    @State private var grab: CGSize?

    var body: some View {
        let aspect = model.croppedAspect
        GeometryReader { proxy in
            let size = proxy.size, part = zoom.viewport.visible
            let frame = CGRect(x: part.minX * size.width, y: part.minY * size.height, width: part.width * size.width, height: part.height * size.height)
            ZStack(alignment: .topLeading) {
                if let still = model.focusStill { Image(decorative: still.cgImage, scale: 1).resizable() } else { Color.primary.opacity(0.08) }
                Path { path in
                    path.addRect(CGRect(origin: .zero, size: size))
                    path.addRoundedRect(in: frame, cornerSize: CGSize(width: 3, height: 3))
                }.fill(.black.opacity(0.5), style: FillStyle(eoFill: true))
                RoundedRectangle(cornerRadius: 3).strokeBorder(Color(nsColor: DS.Palette.zoom), lineWidth: 2.5).overlay(RoundedRectangle(cornerRadius: 3).inset(by: 2.5).strokeBorder(.white.opacity(0.9), lineWidth: 1))
                    .frame(width: frame.width, height: frame.height).offset(x: frame.minX, y: frame.minY)
            }
            .contentShape(Rectangle())
            .gesture(DragGesture(minimumDistance: 0).onChanged { value in
                if grab == nil {
                    model.showZoomPeak()
                    model.beginGesture()
                    // Pressing outside the frame brings it there, pressing inside picks it up.
                    grab = frame.contains(value.startLocation) ? CGSize(width: frame.midX - value.startLocation.x, height: frame.midY - value.startLocation.y) : .zero
                }
                let offset = grab ?? .zero
                move(x: (value.location.x + offset.width) / size.width, y: (value.location.y + offset.height) / size.height, part)
            }.onEnded { _ in
                grab = nil
                model.endGesture()
            })
        }
        .aspectRatio(aspect, contentMode: .fit)
        .frame(maxHeight: 220)
        .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
        .focusable()
        .onMoveCommand { direction in
            let step = 0.02, part = zoom.viewport.visible
            switch direction {
            case .left: move(x: part.midX - step, y: part.midY, part)
            case .right: move(x: part.midX + step, y: part.midY, part)
            case .up: move(x: part.midX, y: part.midY - step, part)
            case .down: move(x: part.midX, y: part.midY + step, part)
            @unknown default: break
            }
        }
        .accessibilityElement().accessibilityLabel("Zoomed part")
        .accessibilityValue("\(Int(zoom.viewport.visible.midX * 100)) percent from the left, \(Int(zoom.viewport.visible.midY * 100)) percent from the top")
        .task(id: zoom.id) { model.loadFocusStill() }
    }

    private func move(x: CGFloat, y: CGFloat, _ part: CGRect) {
        model.updateZoom {
            $0.centerX = x.clamped(to: part.width / 2...1 - part.width / 2)
            $0.centerY = y.clamped(to: part.height / 2...1 - part.height / 2)
        }
    }
}

private struct LookOptions: View {
    let model: VideoEditorModel
    private var style: RecordingStyle { model.style }

    private func bind<T: Equatable>(_ path: WritableKeyPath<RecordingStyle, T>) -> Binding<T> {
        Binding { style[keyPath: path] } set: { value in if style[keyPath: path] != value { model.editStyle { $0[keyPath: path] = value } } }
    }

    private func drag(_ isDragging: Bool) { if isDragging { model.beginGesture() } else { model.endGesture() } }

    var body: some View {
        HStack {
            Text("Crop").font(.system(size: 12))
            Spacer()
            Button(model.edits.crop == nil ? "Crop…" : "Change…") { model.beginCrop() }.controlSize(.small)
        }
        if model.source.isLayered { layers }
        Toggle(isOn: Binding { style.framing != nil } set: { on in withAnimation(DS.Motion.spring) { model.editStyle { $0.framing = on ? BackgroundStyle() : nil } } }) { Text("Background").font(.system(size: 12)).frame(maxWidth: .infinity, alignment: .leading) }
            .toggleStyle(.switch).controlSize(.small)
        if let framing = style.framing {
            BackgroundControls(style: framing, isStill: false) { model.setBackground($0) } onDrag: { drag($0) } onImage: { model.useBackgroundImage($0) }
        }
        if !model.source.isLayered, model.itemID != nil {
            VStack(alignment: .leading, spacing: 6) {
                Label("The pointer and clicks are part of this picture. To change them later, turn on “Keep recordings editable” before you record.", systemImage: "info.circle")
                    .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                Button("Recording Settings…") { model.app.openSettings(.recording) }.buttonStyle(.link).font(.caption)
            }
        }
    }

    @ViewBuilder private var layers: some View {
        PanelSection("Pointer") {
            Picker("Pointer", selection: bind(\.pointer)) { ForEach(PointerLook.allCases, id: \.self) { Text($0.title).tag($0) } }.pickerStyle(.segmented).labelsHidden()
            if style.pointer != .hidden {
                PanelSlider(title: "Size", value: bind(\.pointerSize), range: 0.75...3, text: "\(style.pointerSize.formatted(.number.precision(.fractionLength(1))))×", onDrag: drag)
                toggle("Smooth movement", \.smoothPointer)
                toggle("Hide when idle", \.hideIdlePointer)
            }
        }
        PanelSection("Clicks") {
            toggle("Ripple on click", \.clickRipple)
            if style.pointer != .hidden { toggle("Press effect on click", \.clickPress) }
            if style.clickRipple {
                HStack {
                    Text("Color").font(.system(size: 12))
                    Spacer()
                    SwatchPicker(selection: bind(\.clickColor), dot: 13, isCompact: true)
                }
            }
        }
        if model.source.hasKeys {
            Toggle(isOn: Binding { style.keystrokes != .off } set: { on in model.editStyle { $0.keystrokes = on ? model.source.document.style.keystrokes : .off } }) { Text("Show keys").font(.system(size: 12)).frame(maxWidth: .infinity, alignment: .leading) }.toggleStyle(.switch).controlSize(.small)
        }
        if model.source.webcam != nil { camera }
    }

    private func toggle(_ title: LocalizedStringKey, _ path: WritableKeyPath<RecordingStyle, Bool>) -> some View {
        Toggle(isOn: bind(path)) { Text(title).font(.system(size: 12)).frame(maxWidth: .infinity, alignment: .leading) }.toggleStyle(.switch).controlSize(.small)
    }

    private var camera: some View {
        PanelSection("Camera") {
            Toggle(isOn: Binding { style.webcam != nil } set: { on in model.editStyle { $0.webcam = on ? model.source.document.style.webcam ?? WebcamLayout() : nil } }) { Text("Show the camera").font(.system(size: 12)).frame(maxWidth: .infinity, alignment: .leading) }.toggleStyle(.switch).controlSize(.small)
            if let layout = style.webcam {
                Picker("Shape", selection: Binding { layout.shape } set: { shape in model.editStyle { $0.webcam?.shape = shape } }) { ForEach(WebcamShape.allCases, id: \.self) { Text($0.title).tag($0) } }.labelsHidden()
                PanelSlider(title: "Size", value: Binding { layout.size } set: { size in model.editStyle { $0.webcam?.size = size } }, range: 0.12...0.5, onDrag: drag)
                AlignmentGrid(x: snap(layout.x), y: snap(layout.y)) { x, y in
                    model.editStyle {
                        $0.webcam?.x = 0.12 + x * 0.76
                        $0.webcam?.y = 0.16 + y * 0.68
                    }
                }
            }
        }
    }

    private func snap(_ value: Double) -> CGFloat { value < 0.34 ? 0 : value > 0.66 ? 1 : 0.5 }
}
