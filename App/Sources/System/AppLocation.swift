import AppKit

/// Quits and opens the app again. The new copy starts only once this one is gone, so both never hold the shortcuts.
enum AppRestart {
    private static var target: URL?
    private static var lastStep: () -> Void = {}
    private static var stayed: () -> Void = {}

    /// `lastStep` runs when nothing can stop the app from ending any more, `stayed` when the person decided against it.
    static func now(opening url: URL = Bundle.main.bundleURL, lastStep: @escaping () -> Void = {}, stayed: @escaping () -> Void = {}) {
        target = url
        self.lastStep = lastStep
        self.stayed = stayed
        NSApp.terminate(nil)
    }

    static func cancel() {
        guard target != nil else { return }
        target = nil
        stayed()
    }

    /// Called as the last thing before the app ends.
    static func openIfWanted() {
        guard let target else { return }
        lastStep()
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/sh")
        process.arguments = ["-c", "while kill -0 \"$1\" 2>/dev/null; do sleep 0.1; done; exec /usr/bin/open \"$2\"", "restart", "\(ProcessInfo.processInfo.processIdentifier)", target.path] // technical
        try? process.run()
    }
}

/// An app that runs from its disk image, or from the read-only copy macOS makes of a fresh download, cannot open at login,
/// update itself or keep its permissions.
nonisolated enum AppLocation {
    static func isTemporary(_ bundle: URL) -> Bool {
        bundle.path.contains("/AppTranslocation/") || (try? bundle.resourceValues(forKeys: [.volumeIsReadOnlyKey]))?.volumeIsReadOnly == true
    }

    /// Offers to move to the Applications folder. `true` when the app is about to restart from there.
    @MainActor static func offerToMove() -> Bool {
        let bundle = Bundle.main.bundleURL
        guard isTemporary(bundle) else { return false }
        let target = URL(filePath: "/Applications").appending(path: "\(Brand.name).app"), exists = FileManager.default.fileExists(atPath: target.path)
        let alert = NSAlert()
        alert.messageText = String(localized: "Move \(Brand.name) to the Applications folder?")
        alert.informativeText = exists ? String(localized: "The copy that is already there goes to the Trash. Your settings and captures stay.") : String(localized: "From here it cannot open at login, update itself or keep its permissions.")
        alert.addButton(withTitle: String(localized: "Move and Open"))
        alert.addButton(withTitle: String(localized: "Not Now"))
        NSApp.activate()
        guard alert.runModal() == .alertFirstButtonReturn else { return false }
        do {
            if exists { try FileManager.default.trashItem(at: target, resultingItemURL: nil) }
            try FileManager.default.copyItem(at: bundle, to: target)
            // The person has already allowed this very copy to run.
            try? AppInstaller.run("/usr/bin/xattr", ["-dr", "com.apple.quarantine", target.path])
            AppRestart.now(opening: target)
            return true
        } catch {
            Feedback.showError(error)
            return false
        }
    }
}
