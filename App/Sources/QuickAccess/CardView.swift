import AppKit
import KadrajCore
import SwiftUI

/// The picture itself is the card. Its actions appear on it when the pointer or the keyboard gets there.
struct CardView: View {
    let card: CardStack.Card
    let stack: CardStack
    let width: CGFloat

    private var item: CaptureItem { card.item }
    private var showsActions: Bool { card.isHovering || card.isFocused || card.confirmsDelete || card.finished != nil }
    static let radius: CGFloat = 18
    private let shape = RoundedRectangle(cornerRadius: CardView.radius, style: .continuous)

    private var height: CGFloat {
        let ratio = item.pixelSize.width > 0 ? item.pixelSize.height / item.pixelSize.width : 0.6
        return (width * ratio).clamped(to: 136...max(136, width * 0.76))
    }

    var body: some View {
        picture
            .overlay {
                FileDragView(item: item, onClick: { stack.perform(.open, on: card) }, onDropped: { stack.close(card) })
                    .accessibilityLabel(item.isVideo ? String(localized: "Play \(item.name)") : String(localized: "Edit \(item.name)"))
                    .accessibilityAddTraits(.isButton)
                    .accessibilityAction { stack.perform(.open, on: card) }
            }
            .overlay {
                if let message = card.finished { finished(message) } else if card.confirmsDelete { confirmation } else {
                    actions.scaleEffect(showsActions || DS.Motion.reduced ? 1 : 0.94).opacity(showsActions ? 1 : 0).allowsHitTesting(showsActions)
                }
            }
            .overlay(alignment: .bottomLeading) {
                if card.remaining < 0.995, !showsActions {
                    Capsule().fill(.white.opacity(0.85)).frame(width: max(4, (width - 20) * card.remaining), height: 3).padding(10).shadow(radius: 2)
                        .animation(.linear(duration: 0.1), value: card.remaining).allowsHitTesting(false).accessibilityHidden(true)
                }
            }
            .clipShape(shape)
            // Light outside, dark inside: visible on any desktop and any picture.
            .overlay(shape.strokeBorder(LinearGradient(colors: [.white.opacity(0.6), .white.opacity(0.22)], startPoint: .top, endPoint: .bottom)).allowsHitTesting(false))
            .overlay(shape.strokeBorder(Color.accent, lineWidth: 2.5).opacity(card.isFocused ? 1 : 0).allowsHitTesting(false))
            .scaleEffect(card.isPiled ? PileView.size.width / width : 1, anchor: stack.anchor)
            .animation(DS.Motion.reduced ? nil : .spring(response: 0.36, dampingFraction: 0.86), value: card.isPiled)
            .environment(\.colorScheme, .dark)
            .animation(DS.Motion.slide, value: showsActions)
            .animation(DS.Motion.spring, value: card.finished)
            .onHover { card.isHovering = $0 }
            .contextMenu { menu }
    }

    private var picture: some View {
        ZStack {
            Color(white: 0.14)
            if let thumbnail = item.thumbnail {
                Image(decorative: thumbnail.cgImage, scale: 1).resizable().interpolation(.high).scaledToFill()
                    .frame(width: width, height: height, alignment: item.kind == .scrolling ? .top : .center)
                    .blur(radius: showsActions ? 18 : 0, opaque: true)
            } else {
                Image(systemName: "photo").font(.title).foregroundStyle(.secondary)
            }
            Color.black.opacity(showsActions ? 0.38 : 0)
        }
        .frame(width: width, height: height)
        .clipped()
        .overlay {
            if item.isVideo, !showsActions {
                Image(systemName: "play.fill").font(.system(size: 17)).foregroundStyle(.white).frame(width: 44, height: 44)
                    .background(.black.opacity(0.5), in: Circle()).accessibilityHidden(true)
            }
        }
        .overlay(alignment: .bottomTrailing) { if item.isVideo, !showsActions { Text(verbatim: details).modifier(Badge()).padding(8) } }
    }

    private struct Badge: ViewModifier {
        func body(content: Content) -> some View {
            content.font(.system(size: 11, weight: .semibold).monospacedDigit()).foregroundStyle(.white)
                .padding(.horizontal, 7).padding(.vertical, 3).background(.black.opacity(0.55), in: Capsule())
        }
    }

    private var details: String {
        let text = if let duration = item.duration { Self.time(duration) } else { "\(Int(item.pixelSize.width)) × \(Int(item.pixelSize.height))" }
        return item.kind == .gif ? "GIF \(text)" : text
    }

    static func time(_ seconds: Double) -> String {
        let total = Int(seconds.rounded(.down))
        return total >= 3600 ? String(format: "%d:%02d:%02d", total / 3600, total / 60 % 60, total % 60) : String(format: "%d:%02d", total / 60, total % 60)
    }

    /// The two things people do most in the middle, everything else in the corners.
    private var actions: some View {
        ZStack {
            VStack(spacing: 8) {
                main(String(localized: "Copy"), "C", .copy)
                main(String(localized: "Save"), "S", .save)
            }
            VStack {
                HStack {
                    if item.isVideo { corner(String(localized: "Show in Finder"), "folder.fill", nil, .reveal) } else { corner(String(localized: "Pin to Screen"), "pin.fill", "P", .pin) }
                    Spacer()
                    corner(String(localized: "Close"), "xmark", "⎋", .close)
                }
                Spacer(minLength: 0)
                HStack {
                    if item.isVideo {
                        if item.isEditableVideo { corner(String(localized: "Edit"), "scissors", "E", .edit) } else { corner(String(localized: "Play"), "play.fill", "↩", .open) }
                    } else { corner(String(localized: "Edit"), "pencil", "E", .open) }
                    Spacer()
                    corner(String(localized: "Delete"), "trash.fill", "⌫", .delete)
                }
                .overlay(alignment: .bottom) {
                    // Low pictures have no room for it between the buttons.
                    if height >= 150 { Text(verbatim: details).font(.system(size: 11, weight: .medium).monospacedDigit()).foregroundStyle(.white.opacity(0.8)).allowsHitTesting(false) }
                }
            }
            .padding(9)
        }
    }

    private func corner(_ title: String, _ symbol: String, _ key: String?, _ action: CardStack.Action) -> some View {
        Button { stack.perform(action, on: card) } label: { Image(systemName: symbol) }
            .buttonStyle(CardButtonStyle(isRound: true)).help(key.map { "\(title) (\($0))" } ?? title).accessibilityLabel(title)
    }

    private func main(_ title: String, _ key: String, _ action: CardStack.Action) -> some View {
        Button(title) { stack.perform(action, on: card) }.buttonStyle(CardButtonStyle(isRound: false)).help("\(title) (\(key))")
    }

    private func finished(_ message: String) -> some View {
        VStack(spacing: 9) {
            Image(systemName: "checkmark").font(.system(size: 19, weight: .bold)).foregroundStyle(.white)
                .frame(width: 44, height: 44).background(DS.signature, in: Circle()).shadow(color: .accent.opacity(0.5), radius: 10)
                .transition(.scale(scale: 0.4).combined(with: .opacity))
            Text(verbatim: message).font(.system(size: 12, weight: .semibold)).foregroundStyle(.white).lineLimit(1).truncationMode(.middle).padding(.horizontal, 12)
        }
        .transition(DS.Motion.reduced ? .opacity : .scale(scale: 0.6).combined(with: .opacity))
    }

    private var confirmation: some View {
        VStack(spacing: DS.Space.m) {
            Text("Delete this?").font(.system(size: 13, weight: .semibold)).foregroundStyle(.white)
            HStack(spacing: DS.Space.s) {
                Button("Keep") { card.confirmsDelete = false }.buttonStyle(SecondaryButtonStyle(height: 28))
                Button("Delete", role: .destructive) { stack.perform(.delete, on: card) }.buttonStyle(PrimaryButtonStyle(color: .red, height: 28))
            }
        }
    }

    @ViewBuilder private var menu: some View {
        Button("Preview") { stack.perform(.preview, on: card) }
        if item.isPicture || item.isEditableVideo { Button("Edit") { stack.perform(.edit, on: card) } }
        Divider()
        Button("Copy") { stack.perform(.copy, on: card) }
        Button("Save") { stack.perform(.save, on: card) }
        Button("Save and Show in Finder") { stack.perform(.reveal, on: card) }
        Button("Share…") { stack.perform(.share, on: card) }
        if item.isPicture { Button("Pin to Screen") { stack.perform(.pin, on: card) } }
        Divider()
        Button("Close All Cards") { stack.closeAll() }
        Button("Delete…", role: .destructive) { stack.perform(.delete, on: card) }
    }
}

/// Light buttons on a darkened picture.
struct CardButtonStyle: ButtonStyle {
    let isRound: Bool
    /// For pictures that are not darkened: stands out on white and on black.
    var isDark = false

    func makeBody(configuration: Configuration) -> some View { Plate(configuration: configuration, isRound: isRound, isDark: isDark) }

    private struct Plate: View {
        let configuration: Configuration
        let isRound: Bool
        let isDark: Bool
        @State private var hovering = false

        var body: some View {
            configuration.label
                .font(.system(size: isRound ? 12 : 14, weight: .semibold)).lineLimit(1).fixedSize()
                .foregroundStyle(isDark ? Color.white : Color.black.opacity(0.85))
                .padding(.horizontal, isRound ? 0 : 14)
                .frame(minWidth: isRound ? 27 : 84, minHeight: isRound ? 27 : 33)
                .background(Capsule().fill((isDark ? Color(white: hovering ? 0.28 : 0.12) : .white).opacity(configuration.isPressed ? 0.75 : hovering ? 1 : 0.85)).stroke(.white.opacity(isDark ? 0.4 : 0)).shadow(color: .black.opacity(0.22), radius: 4, y: 1))
                .scaleEffect(hovering && !configuration.isPressed && !DS.Motion.reduced ? 1.04 : 1)
                .animation(DS.Motion.press, value: hovering)
                .pressed(configuration.isPressed, scale: 0.9)
                .contentShape(Capsule())
                .onHover { hovering = $0 }
                .animation(DS.Motion.fade, value: hovering)
        }
    }
}

/// Starts a real file drag; a plain click opens the item.
struct FileDragView: NSViewRepresentable {
    let item: CaptureItem
    let onClick: () -> Void
    var onDropped: () -> Void = {}

    func makeNSView(context: Context) -> DragSourceView { DragSourceView() }
    func updateNSView(_ view: DragSourceView, context: Context) {
        view.item = item
        view.onClick = onClick
        view.onDropped = onDropped
    }
}

final class DragSourceView: NSView, NSDraggingSource {
    var item: CaptureItem?
    var onClick: () -> Void = {}
    var onDropped: () -> Void = {}
    private var start: CGPoint?

    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
    override var mouseDownCanMoveWindow: Bool { false }
    override func mouseDown(with event: NSEvent) { start = event.locationInWindow }

    override func mouseDragged(with event: NSEvent) {
        guard let start, start.distance(to: event.locationInWindow) > 4, let item, let file = item.shareFile else { return }
        self.start = nil
        let dragging = NSDraggingItem(pasteboardWriter: file as NSURL)
        let picture = item.thumbnail.map { NSImage(cgImage: $0.cgImage, size: .zero) } ?? NSWorkspace.shared.icon(forFile: file.path)
        let size = picture.size, factor = min(1, 160 / max(size.width, size.height, 1)), point = convert(event.locationInWindow, from: nil)
        dragging.setDraggingFrame(CGRect(center: point, size: CGSize(width: size.width * factor, height: size.height * factor)), contents: picture)
        beginDraggingSession(with: [dragging], event: event, source: self)
    }

    override func mouseUp(with event: NSEvent) {
        if start != nil { onClick() }
        start = nil
    }

    func draggingSession(_ session: NSDraggingSession, sourceOperationMaskFor context: NSDraggingContext) -> NSDragOperation { .copy }
    func draggingSession(_ session: NSDraggingSession, endedAt screenPoint: NSPoint, operation: NSDragOperation) { if !operation.isEmpty { onDropped() } }
}
