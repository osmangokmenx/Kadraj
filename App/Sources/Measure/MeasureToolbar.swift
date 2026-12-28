import KadrajCore
import SwiftUI

/// Options and commands of the measuring tool.
struct MeasureToolbar: View {
    let session: MeasureOverlay
    @Bindable var store: SettingsStore
    let model: MeasureModel

    var body: some View {
        VStack(spacing: DS.Space.s) {
            Text(model.count == 0 ? "Click to keep a distance, or drag over an area." : "Click a distance again to switch between across and down. ⌫ removes it.")
                .font(.system(size: 11, weight: .medium)).foregroundStyle(.secondary).lineLimit(1)
                .padding(.horizontal, DS.Space.m).frame(height: 24).panelSurface(radius: 12)
            HStack(spacing: DS.Space.s) {
                Picker("Unit", selection: Binding { store.value.measure.displayUnit } set: { session.setUnit($0) }) {
                    Text(verbatim: "px").tag(MeasureUnit.pixels).help("Pixels")
                    Text(verbatim: "pt").tag(MeasureUnit.points).help("Points")
                }
                .pickerStyle(.segmented).labelsHidden().fixedSize()
                .help("Points or pixels (U)")
                IconButton(title: store.value.measure.axis == .horizontal ? String(localized: "Measuring across") : String(localized: "Measuring down"), symbol: store.value.measure.axis == .horizontal ? "arrow.left.and.right" : "arrow.up.and.down", shortcut: "X") { session.toggleAxis() }
                divider
                Image(systemName: "circle.lefthalf.filled").foregroundStyle(.secondary).accessibilityHidden(true)
                Slider(value: Binding { Double(store.value.measure.tolerance) } set: { session.setTolerance(Int($0.rounded())) }, in: Double(EdgeDetector.tolerances.lowerBound)...Double(EdgeDetector.tolerances.upperBound)) { Text("Edge tolerance") }
                    .labelsHidden().controlSize(.small).frame(width: 96)
                    .help("Edge tolerance: how different a color must be to count as an edge (scroll, + or −)")
                    .accessibilityValue(String(store.value.measure.tolerance))
                IconButton(title: String(localized: "Snap areas to edges"), symbol: "square.dashed.inset.filled", isSelected: store.value.measure.snapsToEdges, shortcut: "E") { session.toggleSnapping() }
                divider
                IconButton(title: String(localized: "Copy Value"), symbol: "doc.on.doc", shortcut: "C") { session.copy() }
                IconButton(title: String(localized: "Remove All Measurements"), symbol: "eraser") { session.clear() }.disabled(model.count == 0)
                IconButton(title: String(localized: "Close"), symbol: "xmark", shortcut: "⎋") { session.end() }
                Button("Capture") { session.capture() }
                    .buttonStyle(PrimaryButtonStyle())
                    .disabled(model.isBusy)
                    .help("Capture the screen with the measurements (S)")
            }
            .padding(.leading, 10).padding(.trailing, DS.Space.s).padding(.vertical, DS.Space.s)
            .panelSurface()
        }
        // As wide as its content in every language.
        .fixedSize()
    }

    private var divider: some View { BarDivider(height: 20) }
}
