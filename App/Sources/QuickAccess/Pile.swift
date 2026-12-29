import AppKit
import KadrajCore
import SwiftUI

/// Several cards on one small pile in the corner, like a stack in the Dock. A click spreads them out again.
final class PilePanel: FloatingPanel {
    fileprivate(set) var isHovering = false
    private var shown: [UUID] = []

    init() {
        super.init(level: .floating)
        hasShadow = false
        allowsKey = false
    }

    func show(_ items: [CaptureItem], stack: CardStack, display: UInt32) {
        guard shown != items.map(\.id) else { return }
        shown = items.map(\.id)
        setSwiftUI(PileView(items: items, onHover: { [weak self] in self?.isHovering = $0 }, onOpen: { [weak stack] in stack?.spread(display) }, onClose: { [weak stack] in stack?.closeAll() }))
    }
}

struct PileView: View {
    static let size = CGSize(width: 96, height: 68)
    /// Room for the shadow and the badge.
    static let margin: CGFloat = 14
    /// How far each picture looks out from behind the one before.
    private static let step: CGFloat = 6
    let items: [CaptureItem]
    let onHover: (Bool) -> Void
    let onOpen: () -> Void
    let onClose: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: onOpen) {
            ZStack(alignment: .bottom) {
                ForEach(Array(items.prefix(3).enumerated().reversed()), id: \.element.id) { index, item in
                    picture(item).scaleEffect(1 - CGFloat(index) * 0.08, anchor: .top)
                        .offset(y: -CGFloat(index) * Self.step * (hovering && !DS.Motion.reduced ? 1.5 : 1))
                        .brightness(-0.1 * Double(index))
                }
            }
            .overlay(alignment: .topTrailing) { badge }
            .contentShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
        }
        .buttonStyle(PileStyle())
        .animation(DS.Motion.press, value: hovering)
        .onHover {
            hovering = $0
            onHover($0)
        }
        .help("Show all cards")
        .accessibilityLabel("\(items.count) captures")
        .accessibilityHint("Show all cards")
        .contextMenu {
            Button("Show all cards", action: onOpen)
            Button("Close All Cards", action: onClose)
        }
        .padding(Self.margin).padding(.top, Self.step * 2)
    }

    private func picture(_ item: CaptureItem) -> some View {
        let shape = RoundedRectangle(cornerRadius: 10, style: .continuous)
        return ZStack {
            Color(white: 0.14)
            if let thumbnail = item.thumbnail {
                Image(decorative: thumbnail.cgImage, scale: 1).resizable().interpolation(.high).scaledToFill()
                    .frame(width: Self.size.width, height: Self.size.height, alignment: item.kind == .scrolling ? .top : .center)
            }
        }
        .frame(width: Self.size.width, height: Self.size.height)
        .clipShape(shape)
        .overlay(shape.strokeBorder(.white.opacity(0.55)))
        .shadow(color: .black.opacity(0.35), radius: 5, y: 2)
    }

    private var badge: some View {
        Text(verbatim: "\(items.count)").font(.system(size: 11, weight: .bold).monospacedDigit()).foregroundStyle(.white)
            .padding(.horizontal, 6).frame(minWidth: 20, minHeight: 20).background(DS.signature, in: Capsule())
            .overlay(Capsule().strokeBorder(.white.opacity(0.85), lineWidth: 1.5))
            .offset(x: 8, y: -8)
    }

    private struct PileStyle: ButtonStyle {
        func makeBody(configuration: Configuration) -> some View { configuration.label.pressed(configuration.isPressed, scale: 0.95) }
    }
}
