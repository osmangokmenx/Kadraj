import AppKit
import Carbon.HIToolbox
import KadrajCore

/// Follows the pointer, clicks and, only when asked to, key presses while a recording runs.
final class InputTracker {
    /// Maps global screen points to points inside the recorded source.
    nonisolated final class Mapping: @unchecked Sendable {
        private let lock = NSLock()
        private var origin = CGPoint.zero
        private var factor = CGSize(width: 1, height: 1)
        /// `rect` is the current source area in Core Graphics global points; `size` is its size when the recording started.
        func set(_ rect: CGRect, size: CGSize) {
            lock.withLock {
                origin = rect.origin
                factor = CGSize(width: size.width / max(rect.width, 1), height: size.height / max(rect.height, 1))
            }
        }
        func local(_ p: CGPoint) -> CGPoint { lock.withLock { CGPoint(x: (p.x - origin.x) * factor.width, y: (p.y - origin.y) * factor.height) } }
    }

    let mapping = Mapping()
    private let hub: RecordingHub
    private var pointerTimer: (any DispatchSourceTimer)?
    private var cursorTimer: Timer?
    private var clickMonitor: Any?
    private var tap: CFMachPort?
    private var tapSource: CFRunLoopSource?
    private var known: [Int: Int] = [:]
    private var images: [(image: CGImage, info: CursorInfo)] = []
    private let current = CurrentCursor()
    private var engine: RecordingEngine?

    private nonisolated final class CurrentCursor: @unchecked Sendable {
        private let lock = NSLock()
        private var value = 0
        var index: Int { get { lock.withLock { value } } set { lock.withLock { value = newValue } } }
    }

    init(hub: RecordingHub) { self.hub = hub }

    /// False when macOS no longer tells apps which pointer is shown. Recordings then use the system's own pointer.
    static var canReadCursor: Bool { snapshot() != nil }

    func start(tracksPointer: Bool, tracksClicks: Bool, keys: KeystrokeMode) {
        if tracksPointer {
            updateCursor()
            let timer = DispatchSource.makeTimerSource(queue: DispatchQueue(label: "io.github.kadraj.pointer", qos: .userInteractive))
            timer.schedule(deadline: .now(), repeating: .microseconds(8333), leeway: .microseconds(500))
            timer.setEventHandler { @Sendable [hub, mapping, current] in
                guard let location = CGEvent(source: nil)?.location else { return }
                hub.pointer(mapping.local(location), cursor: current.index, at: RecordingHub.now())
            }
            timer.resume()
            pointerTimer = timer
            let cursorTimer = Timer(timeInterval: 1 / 30, repeats: true) { [weak self] _ in MainActor.assumeIsolated { self?.updateCursor() } }
            RunLoop.main.add(cursorTimer, forMode: .common)
            self.cursorTimer = cursorTimer
        }
        if tracksClicks {
            clickMonitor = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .leftMouseUp, .rightMouseDown, .rightMouseUp, .otherMouseDown, .otherMouseUp]) { [weak self] event in
                self?.click(event)
            }
        }
        if keys != .off { startKeys() }
    }

    private func click(_ event: NSEvent) {
        let (button, down): (ClickEvent.Button, Bool) = switch event.type {
        case .leftMouseDown: (.left, true)
        case .leftMouseUp: (.left, false)
        case .rightMouseDown: (.right, true)
        case .rightMouseUp: (.right, false)
        case .otherMouseDown: (.other, true)
        default: (.other, false)
        }
        let global = event.cgEvent?.location ?? DisplayLayout.current.flipped(NSEvent.mouseLocation)
        // Event timestamps and the host clock share the same origin.
        hub.click(button, down: down, point: mapping.local(global), at: event.timestamp)
    }

    // MARK: Cursor image

    /// A new engine needs the pointer pictures seen so far.
    func attach(_ engine: RecordingEngine) {
        self.engine = engine
        for (index, item) in images.enumerated() { engine.addCursor(index, image: item.image, info: item.info) }
    }

    private static func snapshot() -> (hash: Int, image: CGImage, info: CursorInfo)? {
        guard let cursor = NSCursor.currentSystem else { return nil }
        let image = cursor.image, size = image.size
        guard size.width > 0, size.height > 0 else { return nil }
        // The largest representation keeps the enlarged pointer sharp.
        let best = image.representations.max { $0.pixelsWide < $1.pixelsWide }
        var rect = CGRect(origin: .zero, size: CGSize(width: max(CGFloat(best?.pixelsWide ?? 0), size.width * 2), height: max(CGFloat(best?.pixelsHigh ?? 0), size.height * 2)))
        guard let picture = image.cgImage(forProposedRect: &rect, context: nil, hints: nil) else { return nil }
        var hasher = Hasher()
        hasher.combine(picture.width)
        hasher.combine(cursor.hotSpot.x)
        hasher.combine(cursor.hotSpot.y)
        if let data = picture.dataProvider?.data as Data? { hasher.combine(data) }
        return (hasher.finalize(), picture, CursorInfo(width: size.width, height: size.height, hotX: cursor.hotSpot.x, hotY: cursor.hotSpot.y))
    }

    private func updateCursor() {
        guard let shot = Self.snapshot() else { return }
        if let index = known[shot.hash] {
            current.index = index
            return
        }
        // Animated pointers would add pictures forever.
        guard images.count < 200 else { return }
        let index = images.count
        known[shot.hash] = index
        images.append((shot.image, shot.info))
        engine?.addCursor(index, image: shot.image, info: shot.info)
        current.index = index
    }

    // MARK: Keys

    /// A listen-only tap: it can see key presses but not change them. Needs Input Monitoring.
    private func startKeys() {
        guard CGPreflightListenEventAccess() else { return }
        let mask = CGEventMask(1 << CGEventType.keyDown.rawValue)
        let owner = Unmanaged.passUnretained(self).toOpaque()
        guard let tap = CGEvent.tapCreate(tap: .cgSessionEventTap, place: .tailAppendEventTap, options: .listenOnly, eventsOfInterest: mask, callback: { _, type, event, info in
            guard let info else { return Unmanaged.passUnretained(event) }
            // The tap is scheduled on the main run loop.
            MainActor.assumeIsolated {
                let tracker = Unmanaged<InputTracker>.fromOpaque(info).takeUnretainedValue()
                if type == .keyDown { tracker.key(event) } else if let tap = tracker.tap { CGEvent.tapEnable(tap: tap, enable: true) }
            }
            return Unmanaged.passUnretained(event)
        }, userInfo: owner) else { return }
        let source = CFMachPortCreateRunLoopSource(nil, tap, 0)
        CFRunLoopAddSource(CFRunLoopGetMain(), source, .commonModes)
        self.tap = tap
        tapSource = source
    }

    private func key(_ event: CGEvent) {
        // Password fields switch secure input on. Nothing is read while it is active.
        guard !IsSecureEventInputEnabled(), event.getIntegerValueField(.keyboardEventAutorepeat) == 0, let native = NSEvent(cgEvent: event) else { return }
        guard let label = Self.label(code: native.keyCode, flags: native.modifierFlags, characters: native.characters) else { return }
        hub.key(label.text, isShortcut: label.isShortcut, at: RecordingHub.now())
    }

    /// Text for the badge: shortcuts as symbols, plain typing as the characters it produced.
    static func label(code: UInt16, flags: NSEvent.ModifierFlags, characters: String?) -> (text: String, isShortcut: Bool)? {
        let modifiers = KeyModifiers(flags), combo = KeyCombo(keyCode: code, modifiers: modifiers), name = KeyNames.key(code)
        if modifiers.contains(.command) || modifiers.contains(.control) || combo.isFunctionKey { return (KeyNames.label(combo), true) }
        // Letters typed with ⌥, such as @ on a Turkish keyboard, count as typing.
        if let characters, characters.unicodeScalars.allSatisfy({ $0.value > 32 && $0.value != 127 && !(0xF700...0xF8FF).contains($0.value) }), !characters.isEmpty { return (characters, false) }
        return name == "?" ? nil : (name, false)
    }

    func stop() {
        pointerTimer?.cancel()
        pointerTimer = nil
        cursorTimer?.invalidate()
        cursorTimer = nil
        if let clickMonitor { NSEvent.removeMonitor(clickMonitor) }
        clickMonitor = nil
        if let tap {
            CGEvent.tapEnable(tap: tap, enable: false)
            CFMachPortInvalidate(tap)
        }
        if let tapSource { CFRunLoopRemoveSource(CFRunLoopGetMain(), tapSource, .commonModes) }
        tap = nil
        tapSource = nil
        engine = nil
    }
}
