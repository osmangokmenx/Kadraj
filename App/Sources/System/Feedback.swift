import AppKit
import KadrajCore
import SwiftUI

/// Short sounds and messages.
enum Feedback {
    /// A capture sounds like the Mac's own screenshot, played from where macOS keeps it. The others, and the stand-in for it,
    /// are made for Kadraj by scripts/make-sounds.py.
    enum Sound: String, CaseIterable { case capture = "Capture", done = "Done", stop = "Stop" }
    private static var loaded: [Sound: NSSound] = [:]
    private static let shutter = URL(fileURLWithPath: "/System/Library/Components/CoreAudio.component/Contents/SharedSupport/SystemSounds/system/Screen Capture.aif") // technical

    static func load(_ sound: Sound) -> NSSound? {
        if sound == .capture, let shutter = NSSound(contentsOf: shutter, byReference: false) { return shutter }
        return Bundle.main.url(forResource: sound.rawValue, withExtension: "wav").flatMap { NSSound(contentsOf: $0, byReference: false) }
    }

    static func play(_ sound: Sound) {
        guard AppController.shared.settings.value.general.playSounds else { return }
        guard let player = loaded[sound] ?? load(sound) else { return }
        loaded[sound] = player
        // Quick captures cut the sound of the one before.
        if player.isPlaying { player.stop() }
        player.play()
    }

    private static var toast: FloatingPanel?
    private static var hideTask: Task<Void, Never>?

    /// A small message near the bottom of the active display. Announced by VoiceOver.
    static func show(_ message: String, symbol: String = "checkmark.circle.fill", isError: Bool = false) {
        hideTask?.cancel()
        let panel = toast ?? FloatingPanel(level: .captureToolbar)
        toast = panel
        panel.allowsKey = false
        panel.ignoresMouseEvents = true
        panel.setSwiftUI(ToastView(message: message, symbol: symbol, isError: isError))
        let size = panel.contentView?.fittingSize ?? .zero
        let area = (NSScreen.underPointer ?? NSScreen.screens.first)?.visibleFrame ?? .zero
        panel.setFrame(NSRect(x: area.midX - size.width / 2, y: area.minY + 72, width: size.width, height: size.height), display: true)
        panel.present()
        NSAccessibility.post(element: NSApp as Any, notification: .announcementRequested, userInfo: [.announcement: message, .priority: NSAccessibilityPriorityLevel.high.rawValue])
        hideTask = Task {
            try? await Task.sleep(for: .seconds(isError ? 5 : 2.2))
            guard !Task.isCancelled else { return }
            panel.dismiss()
        }
    }

    static func showError(_ error: any Error) {
        guard let message = ErrorText.message(error) else { return }
        show(message, symbol: "exclamationmark.triangle.fill", isError: true)
    }
}

struct ToastView: View {
    let message: String
    let symbol: String
    let isError: Bool

    var body: some View {
        HStack(spacing: DS.Space.s) {
            Image(systemName: symbol).foregroundStyle(isError ? Color.orange : .accent)
            Text(message).font(.system(size: 13, weight: .medium)).lineLimit(4).frame(maxWidth: 420, alignment: .leading).fixedSize()
        }
        .padding(.horizontal, DS.Space.l)
        .padding(.vertical, 10)
        .panelSurface()
        .padding(6)
    }
}

/// Turns typed errors into short, helpful sentences.
enum ErrorText {
    /// `nil` when there is nothing to tell, for example after a cancel.
    static func message(_ error: any Error) -> String? {
        if error is CancellationError { return nil }
        guard let known = error as? KadrajError else { return (error as NSError).localizedDescription }
        return switch known {
        case .cancelled: nil
        case .imageCreationFailed: String(localized: "The picture could not be created. Try a smaller area.")
        case .encodingFailed: String(localized: "The file could not be written in this format. Try another one.")
        case .unsupportedFormat(let name): String(localized: "This Mac cannot write \(name.uppercased()) files.")
        case .imageTooLarge(let limit): String(localized: "This format allows \(limit) pixels per side. Use PNG instead.")
        case .projectCorrupt: String(localized: "This project is damaged and cannot be opened.")
        case .projectTooNew: String(localized: "This project was made with a newer version of \(Brand.name). Update the app to open it.")
        case .fileNotReadable: String(localized: "The file could not be read.")
        case .diskFull: String(localized: "The disk is full. Free some space and try again.")
        case .databaseFailed: String(localized: "The history could not be updated.")
        case .settingsInvalid: String(localized: "This is not a \(Brand.name) settings file.")
        case .settingsTooNew: String(localized: "These settings come from a newer version of \(Brand.name).")
        case .recordingFailed(let detail): String(localized: "Recording stopped because of a problem: \(detail)")
        case .nothingRecorded: String(localized: "Nothing was recorded.")
        }
    }
}
