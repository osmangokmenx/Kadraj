import KadrajCore
import SwiftUI

struct VideoEditorView: View {
    @Bindable var model: VideoEditorModel
    @AppStorage("videoInspector") private var showsInspector = true

    var body: some View {
        VStack(spacing: 0) {
            VideoTopBar(model: model, showsInspector: $showsInspector).frame(height: 52)
            HStack(spacing: 0) {
                VideoStage(model: model).stageSurface().padding(.horizontal, DS.Space.s)
                if showsInspector, model.cropping == nil { VideoInspector(model: model).frame(width: 256).transition(.move(edge: .trailing).combined(with: .opacity)) }
            }
            if model.cropping == nil { TransportBar(model: model).frame(height: 50) } else { CropBar(model: model).frame(height: 50) }
            Timeline(model: model).frame(height: TimelineContent.height)
                .opacity(model.cropping == nil ? 1 : 0.35).allowsHitTesting(model.cropping == nil)
                .background(Color.primary.opacity(0.03))
        }
        .background(Color.chrome)
        .ignoresSafeArea()
        .withoutTopScrollEffect()
        .sheet(item: $model.export) { export in VideoExportSheet(model: export) { model.export = nil }.interactiveDismissDisabled(export.isRunning) }
    }
}

// MARK: - Top

struct VideoTopBar: View {
    let model: VideoEditorModel
    @Binding var showsInspector: Bool

    var body: some View {
        HStack(spacing: DS.Space.s) {
            VStack(alignment: .leading, spacing: 1) {
                Text(verbatim: model.name).font(.system(size: 13, weight: .semibold)).lineLimit(1).truncationMode(.middle)
                status.font(.system(size: 11)).foregroundStyle(.secondary).lineLimit(1)
            }
            Spacer(minLength: DS.Space.m)
            IconButton(title: String(localized: "Undo"), symbol: "arrow.uturn.backward", shortcut: "⌘Z") { model.undo() }.disabled(!model.history.canUndo)
            IconButton(title: String(localized: "Redo"), symbol: "arrow.uturn.forward", shortcut: "⇧⌘Z") { model.redo() }.disabled(!model.history.canRedo)
            Button("Start Over") { model.startOver() }.buttonStyle(.borderless).font(.system(size: 12)).disabled(!model.hasChanges).help("Removes all edits. You can undo this.")
            Divider().frame(height: 20)
            IconButton(title: showsInspector ? String(localized: "Hide Options") : String(localized: "Show Options"), symbol: "sidebar.trailing") { withAnimation(DS.Motion.spring) { showsInspector.toggle() } }
            Button("Export…") {
                model.pause()
                model.export = VideoExportModel(editor: model)
            }.buttonStyle(PrimaryButtonStyle()).help("Export… (⌘E)")
        }
        .disabled(model.cropping != nil)
        // Leaves room for the window buttons.
        .padding(.leading, 84).padding(.trailing, DS.Space.m)
        .background(WindowDragArea())
    }

    @ViewBuilder private var status: some View {
        switch model.saveState {
        case .saved: if model.hasChanges { Text("Edits saved, original untouched") } else { Text("Nothing changed yet") }
        case .pending: Text("Saving edits…")
        case .failed(let reason):
            HStack(spacing: 4) {
                Label { Text("Edits not saved. \(reason)") } icon: { Image(systemName: "exclamationmark.triangle.fill") }.foregroundStyle(.orange)
                Button("Try Again") { Task { await model.save() } }.buttonStyle(.link).font(.system(size: 11))
            }
        }
    }
}

// MARK: - Preview

struct VideoStage: View {
    let model: VideoEditorModel

    var body: some View {
        ZStack {
            PlayerHost(model: model).padding(DS.Space.l)
            if !model.isReady { ProgressView().controlSize(.large) }
        }
        .frame(minWidth: 320, maxWidth: .infinity, minHeight: 180, maxHeight: .infinity)
        .clipped()
    }
}

private struct PlayerHost: NSViewRepresentable {
    let model: VideoEditorModel
    func makeNSView(context: Context) -> StageView { StageView(model: model) }
    func updateNSView(_ view: StageView, context: Context) {}
}

// MARK: - Transport

struct TransportBar: View {
    @Bindable var model: VideoEditorModel

    var body: some View {
        HStack(spacing: DS.Space.s) {
            HStack(spacing: 2) {
                action("Split", "scissors", "S") { model.split() }
                action("Zoom In Here", "plus.magnifyingglass", "Z") { model.addZoom() }
                action("Crop", "crop", "C") { model.beginCrop() }
                IconButton(title: String(localized: "Delete"), symbol: "trash", size: 28, shortcut: "⌫") { model.deleteSelection() }.disabled(!model.canDelete)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            HStack(spacing: DS.Space.xs) {
                IconButton(title: String(localized: "Previous Frame"), symbol: "backward.frame.fill", shortcut: "←") { model.stepFrames(-1) }
                Button { model.togglePlay() } label: {
                    Image(systemName: model.isPlaying ? "pause.fill" : "play.fill").font(.system(size: 15)).foregroundStyle(.white).contentTransition(.symbolEffect(.replace)).frame(width: 36, height: 36).background(DS.signature, in: Circle()).shadow(color: .accent.opacity(0.3), radius: 5, y: 2).contentShape(Circle())
                }
                .buttonStyle(RoundButtonStyle()).help(model.isPlaying ? "Pause (Space)" : "Play (Space)").accessibilityLabel(model.isPlaying ? "Pause" : "Play")
                IconButton(title: String(localized: "Next Frame"), symbol: "forward.frame.fill", shortcut: "→") { model.stepFrames(1) }
            }
            HStack(spacing: DS.Space.s) {
                HStack(spacing: 4) {
                    Text(verbatim: TimeText.precise(model.clock)).foregroundStyle(.primary)
                    Text(verbatim: "/ \(TimeText.precise(model.duration))").foregroundStyle(.secondary)
                }
                .font(.system(size: 12, weight: .medium).monospacedDigit()).fixedSize()
                .accessibilityElement(children: .ignore).accessibilityLabel("Position").accessibilityValue("\(TimeText.precise(model.clock)) of \(TimeText.precise(model.duration))")
                Spacer(minLength: 0)
                Image(systemName: "minus.magnifyingglass").foregroundStyle(.secondary).font(.system(size: 11)).accessibilityHidden(true)
                Slider(value: $model.timelineZoom, in: 0...1) { Text("Timeline zoom") }.labelsHidden().controlSize(.mini).frame(width: 90).help("Timeline zoom")
                Image(systemName: "plus.magnifyingglass").foregroundStyle(.secondary).font(.system(size: 11)).accessibilityHidden(true)
            }
            .padding(.leading, DS.Space.s)
            .frame(maxWidth: .infinity, alignment: .trailing)
        }
        .disabled(!model.isReady)
        .padding(.horizontal, DS.Space.m)
    }

    private func action(_ title: LocalizedStringKey, _ symbol: String, _ key: String, _ run: @escaping () -> Void) -> some View {
        Button(action: run) { Label(title, systemImage: symbol).font(.system(size: 12)).labelStyle(.titleAndIcon).lineLimit(1).fixedSize() }
            .buttonStyle(QuietButtonStyle()).help(Text(title) + Text(verbatim: " (\(key))"))
    }
}

private struct RoundButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View { configuration.label.pressed(configuration.isPressed, scale: 0.9) }
}

/// Text button with a plate on hover, for bars.
struct QuietButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View { Plate(configuration: configuration) }

    private struct Plate: View {
        let configuration: Configuration
        @State private var hovering = false
        @Environment(\.isEnabled) private var isEnabled

        var body: some View {
            let shape = RoundedRectangle(cornerRadius: DS.Radius.control, style: .continuous)
            configuration.label.padding(.horizontal, 9).frame(height: 28)
                .background(shape.fill(Color.primary.opacity(configuration.isPressed ? 0.18 : hovering && isEnabled ? 0.1 : 0)))
                .pressed(configuration.isPressed)
                .contentShape(shape).opacity(isEnabled ? 1 : 0.35).onHover { hovering = $0 }.animation(DS.Motion.fade, value: hovering)
        }
    }
}

struct CropBar: View {
    @Bindable var model: VideoEditorModel

    var body: some View {
        HStack(spacing: DS.Space.s) {
            Text("Crop").font(.system(size: 12, weight: .semibold))
            Picker("Proportions", selection: $model.cropAspect) { ForEach(VideoCropAspect.allCases) { Text($0.title).tag($0) } }.labelsHidden().fixedSize()
            if let size = model.cropping?.pixelSize { Text(verbatim: "\(Int(size.width)) × \(Int(size.height))").font(.system(size: 12).monospacedDigit()).foregroundStyle(.secondary) }
            Button("Whole Picture") { model.resetCrop() }.buttonStyle(QuietButtonStyle())
            Spacer()
            Button("Cancel") { model.endCrop(keep: false) }.keyboardShortcut(.cancelAction)
            Button("Done") { model.endCrop(keep: true) }.buttonStyle(PrimaryButtonStyle(height: 26)).keyboardShortcut(.defaultAction)
        }
        .padding(.horizontal, DS.Space.l)
    }
}

extension VideoCropAspect {
    var title: String {
        switch self {
        case .free: String(localized: "Any proportions")
        case .original: String(localized: "Same as the video")
        case .wide16x9: "16:9"
        case .landscape4x3: "4:3"
        case .square: "1:1"
        case .portrait4x5: "4:5"
        case .story9x16: "9:16"
        }
    }
}
