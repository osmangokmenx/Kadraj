import Foundation

public enum ShortcutAction: String, Codable, CaseIterable, Sendable {
    case allInOne, captureArea, captureWindow, captureScreen, captureAllScreens, repeatArea, captureTimed, captureScrolling
    case recognizeText, pickColor, measure, startRecording, stopRecording, pauseRecording, restartRecording, discardRecording
    case openHistory, openClipboard, focusCards, reopenLast, pinLast, togglePins
}

public struct KeyModifiers: OptionSet, Codable, Hashable, Sendable {
    public let rawValue: Int
    public init(rawValue: Int) { self.rawValue = rawValue }
    public static let command = KeyModifiers(rawValue: 1)
    public static let shift = KeyModifiers(rawValue: 2)
    public static let option = KeyModifiers(rawValue: 4)
    public static let control = KeyModifiers(rawValue: 8)

    /// In the order Apple prints them.
    public var symbols: String {
        (contains(.control) ? "⌃" : "") + (contains(.option) ? "⌥" : "") + (contains(.shift) ? "⇧" : "") + (contains(.command) ? "⌘" : "")
    }
}

public struct KeyCombo: Codable, Hashable, Sendable {
    public var keyCode: UInt16
    public var modifiers: KeyModifiers

    public init(keyCode: UInt16, modifiers: KeyModifiers) {
        self.keyCode = keyCode
        self.modifiers = modifiers
    }

    private static let functionKeys: Set<UInt16> = [122, 120, 99, 118, 96, 97, 98, 100, 101, 109, 103, 111, 105, 107, 113, 106, 64, 79, 80, 90]
    public var isFunctionKey: Bool { Self.functionKeys.contains(keyCode) }

    /// A global shortcut needs ⌘, ⌃ or ⌥, unless it is a function key.
    public var isValidGlobal: Bool { isFunctionKey || !modifiers.isDisjoint(with: [.command, .control, .option]) }
}

public enum ShortcutConflict: Equatable, Sendable {
    case invalid
    case usedBy(ShortcutAction)
    case system
}

public struct ShortcutMap: Codable, Equatable, Sendable {
    private var combos: [String: KeyCombo]

    public init(_ combos: [ShortcutAction: KeyCombo] = [:]) {
        self.combos = Dictionary(uniqueKeysWithValues: combos.map { ($0.key.rawValue, $0.value) })
    }

    public subscript(action: ShortcutAction) -> KeyCombo? {
        get { combos[action.rawValue] }
        set { combos[action.rawValue] = newValue }
    }

    public var all: [(ShortcutAction, KeyCombo)] { ShortcutAction.allCases.compactMap { action in self[action].map { (action, $0) } } }

    /// Defaults use ⌃⇧ so they never collide with the built-in ⌘⇧ screenshot keys.
    public static let defaults = ShortcutMap([
        .allInOne: KeyCombo(keyCode: 18, modifiers: [.control, .shift]),
        .captureArea: KeyCombo(keyCode: 19, modifiers: [.control, .shift]),
        .captureWindow: KeyCombo(keyCode: 20, modifiers: [.control, .shift]),
        .captureScreen: KeyCombo(keyCode: 21, modifiers: [.control, .shift]),
        .startRecording: KeyCombo(keyCode: 23, modifiers: [.control, .shift]),
        .captureScrolling: KeyCombo(keyCode: 22, modifiers: [.control, .shift]),
        .recognizeText: KeyCombo(keyCode: 26, modifiers: [.control, .shift]),
        .measure: KeyCombo(keyCode: 28, modifiers: [.control, .shift]),
        .pauseRecording: KeyCombo(keyCode: 35, modifiers: [.control, .shift]),
        .stopRecording: KeyCombo(keyCode: 47, modifiers: [.control, .shift]),
        .openHistory: KeyCombo(keyCode: 4, modifiers: [.control, .shift])
    ])

    public func conflict(for combo: KeyCombo, assigning action: ShortcutAction, system: Set<KeyCombo> = []) -> ShortcutConflict? {
        guard combo.isValidGlobal else { return .invalid }
        if let other = all.first(where: { $0.1 == combo && $0.0 != action }) { return .usedBy(other.0) }
        return system.contains(combo) ? .system : nil
    }

    /// Actions that share a combination, for example after an import.
    public var duplicates: [KeyCombo: [ShortcutAction]] {
        Dictionary(grouping: all, by: \.1).mapValues { $0.map(\.0) }.filter { $0.value.count > 1 }
    }
}
