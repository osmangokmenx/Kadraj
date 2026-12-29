import AppKit
import KadrajCore
import SwiftUI

struct ShortcutSettingsView: View {
    let app: AppController
    @Bindable var store: SettingsStore
    @State private var recording: ShortcutAction?
    @State private var message: (action: ShortcutAction, text: String)?
    @State private var system: Set<KeyCombo> = []

    private static let groups: [(LocalizedStringKey, [ShortcutAction])] = [
        ("Capture", [.allInOne, .captureArea, .captureWindow, .captureScreen, .captureAllScreens, .captureScrolling, .captureTimed, .repeatArea]),
        ("Recording", [.startRecording, .stopRecording, .pauseRecording, .restartRecording, .discardRecording]),
        ("Tools", [.recognizeText, .pickColor, .measure, .openHistory, .openClipboard, .focusCards, .reopenLast, .pinLast, .togglePins])
    ]

    var body: some View {
        Form {
            ForEach(Self.groups.indices, id: \.self) { index in
                Section(Self.groups[index].0) { ForEach(Self.groups[index].1, id: \.self) { row($0) } }
            }
            Section("Built-In Screenshot Keys") {
                VStack(alignment: .leading, spacing: 8) {
                    Text("macOS keeps ⇧⌘3, ⇧⌘4 and ⇧⌘5 for its own screenshots. To use them here, turn them off in System Settings under Keyboard, Keyboard Shortcuts, Screenshots.").fixedSize(horizontal: false, vertical: true)
                    Button("Open Keyboard Settings…") { if let url = URL(string: "x-apple.systempreferences:com.apple.Keyboard-Settings.extension") { NSWorkspace.shared.open(url) } }
                }
            }
            Section { Button("Restore Default Shortcuts") { store.value.shortcuts = .defaults; message = nil } }
        }
        .onAppear { system = HotKeyCenter.systemShortcuts() }
        .onDisappear { endRecording() }
    }

    @ViewBuilder private func row(_ action: ShortcutAction) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                Label { Text(action.title) } icon: { Image(systemName: action.symbol).frame(width: 24) }
                Spacer()
                ShortcutField(combo: store.value.shortcuts[action], isRecording: recording == action, label: action.title) {
                    message = nil
                    if recording == action { endRecording() } else {
                        recording = action
                        // Existing shortcuts would fire instead of being recorded.
                        HotKeyCenter.shared.suspend()
                    }
                } onKey: { assign($0, to: action) } onClear: {
                    store.value.shortcuts[action] = nil
                    message = nil
                    endRecording()
                }
            }
            if let message, message.action == action {
                note(verbatim: message.text, symbol: "exclamationmark.triangle")
            } else if app.unavailableShortcuts.contains(action), store.value.shortcuts[action] != nil {
                note("Another app is using this shortcut.", symbol: "exclamationmark.triangle")
            }
        }
    }

    private func assign(_ combo: KeyCombo?, to action: ShortcutAction) {
        guard let combo else {
            endRecording()
            return
        }
        switch store.value.shortcuts.conflict(for: combo, assigning: action, system: system) {
        case .invalid: message = (action, String(localized: "Use ⌘, ⌃ or ⌥ together with another key."))
        case .usedBy(let other): message = (action, String(localized: "\(KeyNames.label(combo)) already belongs to “\(other.title)”."))
        case .system: message = (action, String(localized: "macOS uses \(KeyNames.label(combo)). Turn it off there first."))
        case nil:
            message = nil
            store.value.shortcuts[action] = combo
            endRecording()
        }
    }

    private func endRecording() {
        guard recording != nil else { return }
        recording = nil
        app.applyShortcuts()
    }
}

struct ShortcutField: View {
    let combo: KeyCombo?
    let isRecording: Bool
    let label: String
    let onStart: () -> Void
    let onKey: (KeyCombo?) -> Void
    let onClear: () -> Void

    var body: some View {
        HStack(spacing: 4) {
            Button(action: onStart) {
                Group {
                    if let combo, !isRecording { KeyCaps(text: KeyNames.label(combo)) } else {
                        Text(isRecording ? String(localized: "Press keys…") : String(localized: "None")).font(.system(size: 12, weight: .medium)).foregroundStyle(isRecording ? Color.accent : .secondary)
                            .padding(.horizontal, 10).frame(height: 24)
                            .background(Color.primary.opacity(0.05), in: RoundedRectangle(cornerRadius: 6, style: .continuous))
                            .overlay(RoundedRectangle(cornerRadius: 6, style: .continuous).strokeBorder(isRecording ? Color.accent : .clear))
                    }
                }
                .frame(minWidth: 104, minHeight: 26, alignment: .trailing).contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .background { if isRecording { KeyCatcher(onKey: onKey) } }
            .accessibilityLabel("Shortcut for \(label)")
            .accessibilityValue(combo.map(KeyNames.label) ?? String(localized: "None"))
            Button(action: onClear) { Image(systemName: "xmark.circle.fill").foregroundStyle(.secondary) }
                .buttonStyle(.plain).help("Remove shortcut").accessibilityLabel("Remove shortcut").opacity(combo == nil || isRecording ? 0 : 1).disabled(combo == nil || isRecording)
        }
    }
}

/// Receives the next key press while a shortcut is being recorded. Escape ends recording.
private struct KeyCatcher: NSViewRepresentable {
    let onKey: (KeyCombo?) -> Void

    func makeNSView(context: Context) -> Catcher {
        let view = Catcher()
        view.onKey = onKey
        return view
    }
    func updateNSView(_ view: Catcher, context: Context) { view.onKey = onKey }
    static func dismantleNSView(_ view: Catcher, coordinator: ()) { view.stop() }

    final class Catcher: NSView {
        var onKey: (KeyCombo?) -> Void = { _ in }
        private var monitor: Any?

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            guard window != nil, monitor == nil else { return }
            monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
                let combo = KeyCombo(keyCode: event.keyCode, modifiers: KeyModifiers(event.modifierFlags))
                self?.onKey(event.keyCode == 53 && combo.modifiers.isEmpty ? nil : combo)
                return nil
            }
        }

        func stop() {
            if let monitor { NSEvent.removeMonitor(monitor) }
            monitor = nil
        }
    }
}
