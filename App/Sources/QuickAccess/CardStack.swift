import AppKit
import KadrajCore
import SwiftUI

/// Finished captures waiting in a corner of the screen. Each card is its own small panel, so the space between them stays
/// clickable for the apps underneath, and none of them ever takes the focus on its own.
final class CardStack {
    @Observable
    final class Card: Identifiable {
        let item: CaptureItem
        var isHovering = false
        var isFocused = false
        var confirmsDelete = false
        /// 1 → 0 while the card waits to close itself.
        var remaining = 1.0
        var progressText: String?
        /// Short confirmation on the card itself before it goes away.
        var finished: String?
        /// Shrunk into the pile in the corner.
        fileprivate(set) var isPiled = false
        /// The picture is still on its way; the card appears when it lands.
        @ObservationIgnored fileprivate(set) var isArriving = false
        @ObservationIgnored fileprivate(set) var panel: CardPanel?
        @ObservationIgnored fileprivate(set) var displayID: UInt32
        init(item: CaptureItem, displayID: UInt32) {
            self.item = item
            self.displayID = displayID
        }
    }

    static let width: CGFloat = 224
    private unowned let app: AppController
    private(set) var cards: [Card] = []
    private var closed: [CaptureItem] = []
    private var timer: Task<Void, Never>?
    /// Displays whose cards lie on one small pile, and the panels that show them.
    private var piled: Set<UInt32> = []
    private(set) var piles: [UInt32: PilePanel] = [:]
    private var pileTimer: Task<Void, Never>?
    private var idle = 0.0
    /// Seconds without attention before several cards gather on the pile.
    var pileDelay = 5.0

    init(app: AppController) { self.app = app }

    private var settings: AfterCaptureSettings { app.settings.value.afterCapture }
    var hasClosed: Bool { !closed.isEmpty }

    // MARK: Adding and removing

    @discardableResult
    func show(_ item: CaptureItem, displayID: UInt32?, flight: CaptureFlight? = nil) -> Card {
        if let existing = cards.first(where: { $0.item.id == item.id }) {
            flight?.dissolve()
            return existing
        }
        closed.removeAll { $0.id == item.id }
        let target = switch settings.display {
        case .captured: displayID.flatMap { NSScreen.withID($0) }?.displayID ?? NSScreen.underPointer?.displayID
        case .pointer: NSScreen.underPointer?.displayID
        case .primary: NSScreen.screens.first?.displayID
        }
        let card = Card(item: item, displayID: target ?? CGMainDisplayID())
        let panel = CardPanel(card: card, stack: self, scale: settings.cardScale)
        card.panel = panel
        cards.insert(card, at: 0)
        // Captures in a row are all visible for a moment.
        piled.remove(card.displayID)
        let frames = layout(), frame = frames[card.id] ?? .zero
        // Only to a card on the screen it comes from. Otherwise it slides in from the nearest screen edge.
        let flies = flight != nil && (displayID == nil || displayID == card.displayID), isLeft = settings.corner == .topLeft || settings.corner == .bottomLeft
        card.isArriving = flies
        panel.setFrame(DS.Motion.reduced || flies ? frame : frame.offsetBy(dx: isLeft ? -40 : 40, dy: 0), display: true)
        panel.alphaValue = 0
        if flies {
            flight?.land(on: frame, radius: CardView.radius) { [weak card] in
                guard let card else { return }
                card.isArriving = false
                card.panel?.alphaValue = 1
            }
        } else { flight?.dissolve() }
        panel.orderFrontRegardless()
        arrange(frames)
        runTimer()
        runPileTimer()
        NSAccessibility.post(element: NSApp as Any, notification: .announcementRequested, userInfo: [.announcement: String(localized: "\(item.name) is ready"), .priority: NSAccessibilityPriorityLevel.medium.rawValue])
        return card
    }

    func close(_ card: Card, direction: CGFloat = 0, remember: Bool = true) {
        guard let index = cards.firstIndex(where: { $0.id == card.id }) else { return }
        let wasFocused = card.panel?.isKeyWindow == true
        cards.remove(at: index)
        if remember {
            closed.append(card.item)
            if closed.count > 20 { closed.removeFirst() }
        }
        if let panel = card.panel {
            let target = panel.frame.offsetBy(dx: DS.Motion.reduced ? 0 : direction, dy: 0)
            NSAnimationContext.runAnimationGroup { context in
                context.duration = DS.Motion.duration(DS.Motion.quick)
                panel.animator().alphaValue = 0
                if direction != 0 { panel.animator().setFrame(target, display: true) }
            } completionHandler: { MainActor.assumeIsolated { panel.close() } }
        }
        card.panel = nil
        arrange(layout())
        if wasFocused, !cards.isEmpty { focus(cards[min(index, cards.count - 1)]) }
    }

    func closeAll() { cards.forEach { close($0) } }

    func reopenLast() {
        if let item = closed.popLast() {
            show(item, displayID: nil)
            return
        }
        // After a relaunch the most recent history entry stands in.
        Task {
            guard let entry = try? await app.library.store?.entries(limit: 1).first, let item = try? app.library.item(for: entry) else {
                Feedback.show(String(localized: "There is nothing to reopen"), symbol: "tray")
                return
            }
            show(item, displayID: nil)
        }
    }

    /// Newest capture, open or recently closed.
    var latest: CaptureItem? { cards.first?.item ?? closed.last }

    // MARK: Layout

    private func layout() -> [Card.ID: CGRect] {
        var result: [Card.ID: CGRect] = [:]
        for (display, group) in Dictionary(grouping: cards, by: \.displayID) {
            guard let area = (NSScreen.withID(display) ?? NSScreen.main)?.visibleFrame.insetBy(dx: 16, dy: 16) else { continue }
            let isTop = settings.corner == .topLeft || settings.corner == .topRight, isLeft = settings.corner == .topLeft || settings.corner == .bottomLeft
            let start = isTop ? area.maxY : area.minY
            var y = start
            for card in group {
                let size = card.panel?.cardSize ?? .zero, x = isLeft ? area.minX : area.maxX - size.width
                if piled.contains(display) { y = start }
                if isTop { y -= size.height }
                result[card.id] = CGRect(x: x, y: y, width: size.width, height: size.height)
                y += isTop ? -10 : size.height + 10
            }
        }
        return result
    }

    private func arrange(_ frames: [Card.ID: CGRect]) {
        // Cards that no longer fit move to the recently closed list; the history keeps them anyway.
        for card in cards.reversed() where cards.count > 1 {
            guard let frame = frames[card.id], let area = (NSScreen.withID(card.displayID) ?? NSScreen.main)?.visibleFrame, !area.contains(frame) else { continue }
            if card.id != cards.first?.id {
                close(card)
                return
            }
        }
        NSAnimationContext.runAnimationGroup { context in
            context.duration = DS.Motion.duration(0.34)
            context.timingFunction = DS.Motion.settle
            for card in cards {
                guard let frame = frames[card.id], let panel = card.panel else { continue }
                panel.animator().setFrame(frame, display: true)
                let isPiled = piled.contains(card.displayID)
                if card.isPiled != isPiled {
                    card.isPiled = isPiled
                    // The shadow belongs to the full size, so it waits until the card has it.
                    panel.hasShadow = false
                    panel.ignoresMouseEvents = isPiled
                }
                if !card.isArriving { panel.animator().alphaValue = isPiled ? 0 : 1 }
            }
        } completionHandler: { [weak self] in
            MainActor.assumeIsolated {
                for card in self?.cards ?? [] where !card.isPiled && card.panel?.hasShadow == false {
                    card.panel?.hasShadow = true
                    card.panel?.invalidateShadow()
                }
            }
        }
        updatePiles()
    }

    // MARK: Pile

    /// Where cards shrink to: the corner they live in.
    var anchor: UnitPoint {
        switch settings.corner {
        case .topLeft: .topLeading
        case .topRight: .topTrailing
        case .bottomLeft: .bottomLeading
        case .bottomRight: .bottomTrailing
        }
    }

    private func updatePiles() {
        piled.formIntersection(cards.map(\.displayID))
        for (display, panel) in piles where !piled.contains(display) {
            piles[display] = nil
            panel.ignoresMouseEvents = true
            panel.dismiss { panel.close() }
        }
        for display in piled {
            guard let area = (NSScreen.withID(display) ?? NSScreen.main)?.visibleFrame.insetBy(dx: 16, dy: 16) else { continue }
            let panel = piles[display] ?? PilePanel()
            panel.show(cards.filter { $0.displayID == display }.map(\.item), stack: self, display: display)
            let size = panel.frame.size, margin = PileView.margin, isTop = anchor.y == 0, isLeft = anchor.x == 0
            panel.setFrameOrigin(CGPoint(x: isLeft ? area.minX - margin : area.maxX + margin - size.width, y: isTop ? area.maxY + margin - size.height : area.minY - margin))
            if piles[display] == nil {
                piles[display] = panel
                panel.present(duration: 0.3)
            }
        }
    }

    /// Spreads the cards out again. They gather once more when nobody needs them.
    func spread(_ display: UInt32) {
        guard piled.remove(display) != nil else { return }
        arrange(layout())
        runPileTimer()
    }

    private var crowded: Set<UInt32> {
        Set(Dictionary(grouping: cards, by: \.displayID).filter { $1.count > 1 }.keys).subtracting(piled)
    }

    private func runPileTimer() {
        idle = 0
        guard pileTimer == nil else { return }
        pileTimer = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .milliseconds(100))
                guard let self, !crowded.isEmpty else { break }
                // Not while a card is in use, a file is being dragged or a menu is open.
                let isBusy = isInUse || NSEvent.pressedMouseButtons != 0 || RunLoop.main.currentMode == .eventTracking
                idle = isBusy ? 0 : idle + 0.1
                if idle >= pileDelay {
                    piled.formUnion(crowded)
                    arrange(layout())
                }
            }
            self?.pileTimer = nil
        }
    }

    private var isInUse: Bool {
        cards.contains { $0.isHovering || $0.isFocused || $0.confirmsDelete || $0.progressText != nil || $0.finished != nil } || piles.values.contains { $0.isHovering }
    }

    func rearrange() {
        let known = Set(NSScreen.screens.map(\.displayID))
        for card in cards where !known.contains(card.displayID) { card.displayID = NSScreen.screens.first?.displayID ?? 0 }
        piled.formIntersection(known)
        arrange(layout())
        runPileTimer()
    }

    // MARK: Auto-close

    private func runTimer() {
        guard settings.autoClose > 0, timer == nil else { return }
        timer = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .milliseconds(100))
                guard let self, !cards.isEmpty, settings.autoClose > 0 else { break }
                // Reading one card pauses all of them, so nothing moves under the pointer.
                guard !isInUse else { continue }
                for card in cards {
                    card.remaining -= 0.1 / settings.autoClose
                    if card.remaining <= 0 { close(card) }
                }
            }
            self?.timer = nil
        }
    }

    func settingsChanged() {
        cards.forEach { $0.remaining = 1 }
        arrange(layout())
        runTimer()
    }

    // MARK: Keyboard

    func focusFirst() {
        if let card = cards.first { focus(card) } else { reopenLast() }
    }

    private func focus(_ card: Card) {
        spread(card.displayID)
        card.panel?.makeKeyAndOrderFront(nil)
        card.panel?.makeFirstResponder(card.panel)
    }

    func moveFocus(from card: Card, by step: Int) {
        guard let index = cards.firstIndex(where: { $0.id == card.id }), !cards.isEmpty else { return }
        focus(cards[(index + step + cards.count) % cards.count])
    }

    // MARK: Actions

    enum Action { case copy, save, open, edit, preview, pin, delete, reveal, share, close }

    func perform(_ action: Action, on card: Card) {
        let item = card.item
        switch action {
        case .copy:
            run { [self] in
                try await app.library.copy(item)
                await finish(card, String(localized: "Copied"))
            }
        case .save:
            run { [self] in
                let url = try await app.library.save(item)
                await finish(card, String(localized: "Saved to \(url.deletingLastPathComponent().lastPathComponent)"))
            }
        case .open:
            if item.isPicture {
                app.openEditor(item)
                close(card)
            } else { app.preview(item) }
        case .edit:
            if item.isPicture { app.openEditor(item) } else if item.isEditableVideo { app.editVideo(item) } else {
                app.preview(item)
                return
            }
            close(card)
        case .preview: app.preview(item)
        case .pin:
            run { [self] in
                try await app.pins.pin(item)
                close(card)
            }
        case .delete:
            guard card.confirmsDelete else {
                card.confirmsDelete = true
                return
            }
            close(card, remember: false)
            Task { await app.library.delete(item) }
        case .reveal:
            run { [self] in NSWorkspace.shared.activateFileViewerSelecting([try await app.library.save(item)]) }
        case .share:
            run {
                let url = try await item.ready().share
                guard let view = card.panel?.contentView else { return }
                NSSharingServicePicker(items: [url]).show(relativeTo: view.bounds, of: view, preferredEdge: .maxY)
            }
        case .close: close(card)
        }
    }

    /// The card itself says that it worked, then leaves.
    private func finish(_ card: Card, _ message: String) async {
        Feedback.play(.done)
        card.finished = message
        NSAccessibility.post(element: NSApp as Any, notification: .announcementRequested, userInfo: [.announcement: message, .priority: NSAccessibilityPriorityLevel.high.rawValue])
        try? await Task.sleep(for: .seconds(0.55))
        close(card)
    }

    private func run(_ work: @escaping () async throws -> Void) {
        Task { do { try await work() } catch { Feedback.showError(error) } }
    }
}

final class CardPanel: FloatingPanel {
    private unowned let card: CardStack.Card
    private unowned let stack: CardStack
    private var swipe: CGFloat = 0
    private(set) var cardSize = CGSize.zero

    init(card: CardStack.Card, stack: CardStack, scale: CGFloat) {
        self.card = card
        self.stack = stack
        super.init(level: .floating)
        becomesKeyOnlyIfNeeded = true
        let view = CardView(card: card, stack: stack, width: CardStack.width * scale)
        setSwiftUI(view)
        cardSize = contentView?.fittingSize ?? .zero
        setAccessibilityLabel(card.item.name)
        setAccessibilityRole(.group)
    }

    override func becomeKey() {
        super.becomeKey()
        card.isFocused = true
    }

    override func resignKey() {
        super.resignKey()
        card.isFocused = false
        card.confirmsDelete = false
    }

    /// Two-finger swipe towards either side throws the card away.
    override func scrollWheel(with event: NSEvent) {
        guard event.hasPreciseScrollingDeltas else { return }
        if event.phase == .began { swipe = 0 }
        guard event.momentumPhase.isEmpty else { return }
        swipe += event.scrollingDeltaX
        alphaValue = max(0.35, 1 - abs(swipe) / 220)
        if event.phase == .ended || event.phase == .cancelled || abs(swipe) > 130 {
            if abs(swipe) > 60 { stack.close(card, direction: swipe > 0 ? 120 : -120) } else { animator().alphaValue = 1 }
            swipe = 0
        }
    }

    override func keyDown(with event: NSEvent) {
        let command = event.modifierFlags.contains(.command)
        switch (Int(event.keyCode), event.charactersIgnoringModifiers?.lowercased()) {
        case (53, _): if card.confirmsDelete { card.confirmsDelete = false } else { stack.perform(.close, on: card) }
        case (36, _), (76, _): stack.perform(card.confirmsDelete ? .delete : .open, on: card)
        case (49, _): stack.perform(.preview, on: card)
        case (51, _), (117, _): stack.perform(.delete, on: card)
        case (125, _), (124, _): stack.moveFocus(from: card, by: 1)
        case (126, _), (123, _): stack.moveFocus(from: card, by: -1)
        case (_, "c"): stack.perform(.copy, on: card)
        case (_, "s"): stack.perform(.save, on: card)
        case (_, "e") where !command: stack.perform(.edit, on: card)
        case (_, "p") where !command: stack.perform(.pin, on: card)
        case (_, "w") where command: stack.perform(.close, on: card)
        default: super.keyDown(with: event)
        }
    }
}
