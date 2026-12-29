import KadrajCore
import SwiftUI

/// The bar at the bottom of the screen: what to capture. A second, smaller one with the size and the main action appears
/// above it as soon as there is something to act on, so the bar itself never moves.
struct OverlayToolbar: View {
    let session: SelectionOverlay
    @Bindable var model: OverlayModel
    let accessory: AnyView?
    @Namespace private var selection

    var body: some View {
        VStack(spacing: 10) {
            if model.isReady, model.isRecordSetup || model.picking == .area { SelectionBar(session: session, model: model) }
            HStack(spacing: 2) {
                if model.isRecordSetup { recordBar } else { modes }
                BarDivider()
                IconButton(title: String(localized: "Close"), symbol: "xmark", size: 28, tint: .secondary, shortcut: "⎋") { session.cancel() }.padding(.horizontal, 3)
            }
            .animation(DS.Motion.slide, value: model.mode)
            .animation(DS.Motion.slide, value: model.recordSource)
            .padding(6)
            .panelSurface()
        }
        // Room for the window shadow while the content changes.
        .fixedSize()
        .onGeometryChange(for: CGSize.self, of: \.size) { _ in session.toolbarSizeChanged() }
    }

    @ViewBuilder private var modes: some View {
        ForEach(OverlayMode.groups.indices, id: \.self) { index in
            if index > 0 { BarDivider() }
            ForEach(OverlayMode.groups[index]) { mode in
                let selected = model.hasChosen && model.mode == mode
                Button { session.choose(mode) } label: { TileLabel(title: mode.title, symbol: mode.symbol) }
                    .buttonStyle(TileStyle(isSelected: selected, group: selection))
                    .help("\(mode.title) (\(mode.key))")
                    .accessibilityLabel(mode.title)
                    .accessibilityAddTraits(selected ? .isSelected : [])
            }
        }
        BarDivider()
        Menu {
            Picker("Timer", selection: $model.delay) {
                Text("No Delay").tag(0)
                ForEach([3, 5, 10], id: \.self) { Text("\($0) seconds").tag($0) }
            }.pickerStyle(.inline).labelsHidden()
        } label: { TileLabel(title: model.delay == 0 ? String(localized: "Timer") : String(localized: "\(model.delay) s"), symbol: "timer", isLit: model.delay > 0) }
            .menuStyle(.button).buttonStyle(TileStyle()).menuIndicator(.hidden).fixedSize()
            .help("Wait before capturing")
    }

    @ViewBuilder private var recordBar: some View {
        if !model.opensForRecording {
            IconButton(title: String(localized: "Back"), symbol: "chevron.left", size: 28, tint: .secondary) { session.leaveRecording() }.padding(.horizontal, 3)
            BarDivider()
        }
        ForEach(RecordSource.allCases) { source in
            let selected = model.recordSource == source
            Button { session.setRecordSource(source) } label: { TileLabel(title: source.mode.title, symbol: source.mode.symbol) }
                .buttonStyle(TileStyle(isSelected: selected, group: selection))
                .accessibilityLabel(source.mode.title).accessibilityAddTraits(selected ? .isSelected : [])
        }
        if let accessory {
            BarDivider()
            accessory
        }
    }
}

/// Exact size, proportions and the main action for the current selection.
private struct SelectionBar: View {
    let session: SelectionOverlay
    @Bindable var model: OverlayModel
    @State private var width = ""
    @State private var height = ""
    @FocusState private var focus: Field?

    private enum Field { case width, height }

    var body: some View {
        HStack(spacing: DS.Space.s) {
            if model.picking == .area {
                sizeField($width, .width, String(localized: "Width in pixels"))
                Text(verbatim: "×").font(.system(size: 12)).foregroundStyle(.secondary)
                sizeField($height, .height, String(localized: "Height in pixels"))
                ratioMenu
                BarDivider(height: 20)
            }
            if model.isRecordSetup {
                Button("Record GIF") { session.record(.gif) }.buttonStyle(SecondaryButtonStyle())
                Button { session.record(.mp4) } label: { Label("Record Video", systemImage: "record.circle").labelStyle(.titleAndIcon) }.buttonStyle(PrimaryButtonStyle())
            } else {
                Button(actionTitle) { session.confirm() }.buttonStyle(PrimaryButtonStyle()).help("\(actionTitle) (↩)")
            }
        }
        .padding(7)
        .padding(.leading, model.picking == .area ? 3 : 0)
        .panelSurface(radius: 15)
        .onChange(of: model.pixelSize, initial: true) { syncFields() }
        .onChange(of: focus) { old, _ in commit(old) }
    }

    private var actionTitle: String {
        switch model.mode {
        case .text: String(localized: "Copy Text")
        case .scrolling: String(localized: "Start Scrolling")
        default: String(localized: "Capture")
        }
    }

    private func sizeField(_ text: Binding<String>, _ field: Field, _ label: String) -> some View {
        TextField(label, text: text, prompt: Text(verbatim: "0"))
            .textFieldStyle(.plain)
            .multilineTextAlignment(.center)
            .font(.system(size: 13, weight: .medium).monospacedDigit())
            .frame(width: 54, height: 28)
            .background(Color.black.opacity(0.35), in: RoundedRectangle(cornerRadius: 7, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 7, style: .continuous).strokeBorder(Color.accent, lineWidth: 1.5).opacity(focus == field ? 1 : 0))
            .focused($focus, equals: field)
            .onSubmit { commit(field); focus = nil }
            .help(label)
            .accessibilityLabel(label)
    }

    private func syncFields() {
        if focus != .width { width = String(Int(model.pixelSize.width)) }
        if focus != .height { height = String(Int(model.pixelSize.height)) }
    }

    private func commit(_ field: Field?) {
        switch field {
        case .width: if let value = Int(width), value > 0, value != Int(model.pixelSize.width) { session.setPixelSize(width: value, height: nil) }
        case .height: if let value = Int(height), value > 0, value != Int(model.pixelSize.height) { session.setPixelSize(width: nil, height: value) }
        case nil: return
        }
        syncFields()
    }

    private var ratioMenu: some View {
        Menu {
            Button("Any Ratio") { session.setAspect(nil) }
            Button("Lock Current Ratio") { if model.pixelSize.height > 0 { session.setAspect(AspectRatio(model.pixelSize.width, model.pixelSize.height)) } }
            Divider()
            ForEach(AspectRatio.presets, id: \.self) { ratio in Button(ratio.label) { session.setAspect(ratio) } }
        } label: {
            HStack(spacing: 4) {
                Image(systemName: model.aspect == nil ? "aspectratio" : "lock.fill").font(.system(size: 13, weight: .medium))
                if let aspect = model.aspect { Text(AspectRatio.presets.contains(aspect) ? aspect.label : String(localized: "Locked")).font(.system(size: 12, weight: .medium)) }
            }
        }
        .menuStyle(.button).buttonStyle(QuietButtonStyle()).menuIndicator(.hidden).fixedSize()
        .help("Aspect ratio").accessibilityLabel("Aspect ratio")
    }
}
