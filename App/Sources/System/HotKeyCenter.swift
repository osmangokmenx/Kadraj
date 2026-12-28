import AppKit
import Carbon.HIToolbox
import KadrajCore

/// Global shortcuts through the Carbon hot-key API, which needs no permission and swallows the key press.
final class HotKeyCenter {
    static let shared = HotKeyCenter()

    private struct Registration {
        let reference: EventHotKeyRef
        let handler: () -> Void
    }

    private var registrations: [UInt32: Registration] = [:]
    private var actionIDs: [UInt32] = []
    private var nextID: UInt32 = 1
    private var eventHandler: EventHandlerRef?

    private init() {
        var type = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
        InstallEventHandler(GetApplicationEventTarget(), { _, event, _ in
            var id = EventHotKeyID()
            GetEventParameter(event, EventParamName(kEventParamDirectObject), EventParamType(typeEventHotKeyID), nil, MemoryLayout<EventHotKeyID>.size, nil, &id)
            let number = id.id
            // Carbon delivers application events on the main thread.
            MainActor.assumeIsolated { HotKeyCenter.shared.registrations[number]?.handler() }
            return noErr
        }, 1, &type, nil, &eventHandler)
    }

    /// Returns `nil` when another app owns the combination.
    func register(_ combo: KeyCombo, handler: @escaping () -> Void) -> UInt32? {
        let id = nextID
        nextID += 1
        var reference: EventHotKeyRef?
        let status = RegisterEventHotKey(UInt32(combo.keyCode), combo.modifiers.carbon, EventHotKeyID(signature: 0x4B44_524A, id: id), GetApplicationEventTarget(), 0, &reference)
        guard status == noErr, let reference else { return nil }
        registrations[id] = Registration(reference: reference, handler: handler)
        return id
    }

    func unregister(_ id: UInt32) {
        if let registration = registrations.removeValue(forKey: id) { UnregisterEventHotKey(registration.reference) }
    }

    /// Replaces all action shortcuts. Returns the ones that could not be registered.
    @discardableResult
    func apply(_ map: ShortcutMap, perform: @escaping (ShortcutAction) -> Void) -> Set<ShortcutAction> {
        suspend()
        var failed: Set<ShortcutAction> = []
        for (action, combo) in map.all {
            if let id = register(combo, handler: { perform(action) }) { actionIDs.append(id) } else { failed.insert(action) }
        }
        return failed
    }

    /// Releases the action shortcuts, for example while a new one is being recorded.
    func suspend() {
        actionIDs.forEach(unregister)
        actionIDs = []
    }

    /// Enabled macOS shortcuts, to warn about clashes.
    static func systemShortcuts() -> Set<KeyCombo> {
        var list: Unmanaged<CFArray>?
        guard CopySymbolicHotKeys(&list) == noErr, let entries = list?.takeRetainedValue() as? [[String: Any]] else { return [] }
        return Set(entries.compactMap { entry in
            guard entry[kHISymbolicHotKeyEnabled] as? Bool == true, let code = entry[kHISymbolicHotKeyCode] as? Int, code >= 0, code < 0xFFFF,
                  let modifiers = entry[kHISymbolicHotKeyModifiers] as? Int else { return nil }
            return KeyCombo(keyCode: UInt16(code), modifiers: KeyModifiers(carbon: UInt32(truncatingIfNeeded: modifiers)))
        })
    }
}

extension KeyModifiers {
    var carbon: UInt32 {
        var value = 0
        if contains(.command) { value |= cmdKey }
        if contains(.shift) { value |= shiftKey }
        if contains(.option) { value |= optionKey }
        if contains(.control) { value |= controlKey }
        return UInt32(value)
    }

    init(carbon: UInt32) {
        var value: KeyModifiers = []
        if carbon & UInt32(cmdKey) != 0 { value.insert(.command) }
        if carbon & UInt32(shiftKey) != 0 { value.insert(.shift) }
        if carbon & UInt32(optionKey) != 0 { value.insert(.option) }
        if carbon & UInt32(controlKey) != 0 { value.insert(.control) }
        self = value
    }

    nonisolated init(_ flags: NSEvent.ModifierFlags) {
        var value: KeyModifiers = []
        if flags.contains(.command) { value.insert(.command) }
        if flags.contains(.shift) { value.insert(.shift) }
        if flags.contains(.option) { value.insert(.option) }
        if flags.contains(.control) { value.insert(.control) }
        self = value
    }

    var flags: NSEvent.ModifierFlags {
        var value: NSEvent.ModifierFlags = []
        if contains(.command) { value.insert(.command) }
        if contains(.shift) { value.insert(.shift) }
        if contains(.option) { value.insert(.option) }
        if contains(.control) { value.insert(.control) }
        return value
    }
}

enum KeyNames {
    private static let special: [Int: String] = [
        kVK_Return: "↩", kVK_Tab: "⇥", kVK_Space: "␣", kVK_Delete: "⌫", kVK_Escape: "⎋", kVK_ForwardDelete: "⌦", kVK_ANSI_KeypadEnter: "⌤",
        kVK_LeftArrow: "←", kVK_RightArrow: "→", kVK_UpArrow: "↑", kVK_DownArrow: "↓", kVK_Home: "↖", kVK_End: "↘", kVK_PageUp: "⇞", kVK_PageDown: "⇟",
        kVK_F1: "F1", kVK_F2: "F2", kVK_F3: "F3", kVK_F4: "F4", kVK_F5: "F5", kVK_F6: "F6", kVK_F7: "F7", kVK_F8: "F8", kVK_F9: "F9", kVK_F10: "F10",
        kVK_F11: "F11", kVK_F12: "F12", kVK_F13: "F13", kVK_F14: "F14", kVK_F15: "F15", kVK_F16: "F16", kVK_F17: "F17", kVK_F18: "F18", kVK_F19: "F19", kVK_F20: "F20"
    ]

    /// What is printed on the key in the current keyboard layout.
    static func key(_ code: UInt16) -> String {
        if let name = special[Int(code)] { return name }
        guard let source = TISCopyCurrentASCIICapableKeyboardLayoutInputSource()?.takeRetainedValue(), let pointer = TISGetInputSourceProperty(source, kTISPropertyUnicodeKeyLayoutData) else { return "?" }
        let data = Unmanaged<CFData>.fromOpaque(pointer).takeUnretainedValue() as Data
        var dead: UInt32 = 0, length = 0, characters = [UniChar](repeating: 0, count: 4)
        let status = data.withUnsafeBytes { raw -> OSStatus in
            guard let layout = raw.bindMemory(to: UCKeyboardLayout.self).baseAddress else { return -1 }
            return UCKeyTranslate(layout, code, UInt16(kUCKeyActionDisplay), 0, UInt32(LMGetKbdType()), OptionBits(kUCKeyTranslateNoDeadKeysBit), &dead, characters.count, &length, &characters)
        }
        guard status == noErr, length > 0 else { return "?" }
        return String(utf16CodeUnits: characters, count: length).uppercased()
    }

    static func label(_ combo: KeyCombo) -> String { combo.modifiers.symbols + key(combo.keyCode) }

    /// Key equivalent for a menu item, so menus show the same shortcut.
    static func menuEquivalent(_ combo: KeyCombo) -> String? {
        let functionKeys = [kVK_F1, kVK_F2, kVK_F3, kVK_F4, kVK_F5, kVK_F6, kVK_F7, kVK_F8, kVK_F9, kVK_F10, kVK_F11, kVK_F12]
        if let index = functionKeys.firstIndex(of: Int(combo.keyCode)) { return UnicodeScalar(NSF1FunctionKey + index).map(String.init) }
        let name = key(combo.keyCode)
        return special[Int(combo.keyCode)] == nil && name.count == 1 ? name.lowercased() : nil
    }
}
