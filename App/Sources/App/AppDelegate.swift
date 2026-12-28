import AppKit
import KadrajCore

@main
enum Main {
    static func main() {
        let application = NSApplication.shared, delegate = AppDelegate()
        if let language = UserDefaults.standard.data(forKey: SettingsStore.key).flatMap({ try? AppSettings.decode($0) })?.general.language, !language.isEmpty,
           !CommandLine.arguments.contains("-AppleLanguages") {
            // Only for this process; the system-wide order stays as it is.
            UserDefaults.standard.setVolatileDomain(["AppleLanguages": [language]], forName: UserDefaults.argumentDomain)
        }
        application.delegate = delegate
        withExtendedLifetime(delegate) { application.run() }
    }
}

final class AppDelegate: NSObject, NSApplicationDelegate {
    private let services = ServicesProvider()
    private var pendingURLs: [URL] = []
    private var isStarted = false

    func applicationWillFinishLaunching(_ notification: Notification) { NSApp.mainMenu = MainMenu.make() }

    func applicationDidFinishLaunching(_ notification: Notification) {
        guard !Brand.isTesting else { return }
        if DemoMode.runIfRequested() { return }
        if AppLocation.offerToMove() { return }
        let app = AppController.shared
        app.start()
        NSApp.servicesProvider = services
        isStarted = true
        if !app.settings.value.onboardingDone { app.windows.showOnboarding() }
        app.open(pendingURLs)
        pendingURLs = []
    }

    func application(_ application: NSApplication, open urls: [URL]) { if isStarted { AppController.shared.open(urls) } else { pendingURLs += urls } }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows: Bool) -> Bool {
        // Opening the app again is the way back when the menu bar icon is hidden.
        if !hasVisibleWindows, isStarted { AppController.shared.openSettings() }
        return true
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { false }
    func applicationSupportsSecureRestorableState(_ app: NSApplication) -> Bool { true }

    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        guard isStarted else { return .terminateNow }
        let app = AppController.shared
        guard app.recorder.isActive || app.windows.hasUnsavedEditors else { return .terminateNow }
        Task {
            guard await app.windows.confirmClosingEditors() else {
                AppRestart.cancel()
                sender.reply(toApplicationShouldTerminate: false)
                return
            }
            await app.recorder.finishBeforeQuitting()
            sender.reply(toApplicationShouldTerminate: true)
        }
        return .terminateLater
    }

    func applicationWillTerminate(_ notification: Notification) {
        defer { AppRestart.openIfWanted() }
        guard isStarted else { return }
        AppController.shared.settings.save()
        try? FileManager.default.removeItem(at: Brand.sessionFolder)
    }
}

/// Menu bar shown while a window is open. Items without a target go to the front window.
enum MainMenu {
    static func make() -> NSMenu {
        let main = NSMenu()
        func submenu(_ title: String, _ build: (NSMenu) -> Void) {
            let item = main.addItem(withTitle: title, action: nil, keyEquivalent: ""), menu = NSMenu(title: title)
            build(menu)
            item.submenu = menu
        }
        func add(_ menu: NSMenu, _ title: String, _ action: Selector, _ key: String = "", _ mask: NSEvent.ModifierFlags = .command, target: AnyObject? = nil) {
            let item = menu.addItem(withTitle: title, action: action, keyEquivalent: key)
            item.keyEquivalentModifierMask = mask
            item.target = target
        }
        submenu(Brand.name) { menu in
            add(menu, String(localized: "About \(Brand.name)"), #selector(MenuTarget.about), target: MenuTarget.shared)
            if AppController.shared.updater.isSupported { add(menu, String(localized: "Check for Updates…"), #selector(MenuTarget.updates), target: MenuTarget.shared) }
            menu.addItem(.separator())
            add(menu, String(localized: "Settings…"), #selector(MenuTarget.settings), ",", target: MenuTarget.shared)
            menu.addItem(.separator())
            let services = NSMenu()
            menu.addItem(withTitle: String(localized: "Services"), action: nil, keyEquivalent: "").submenu = services
            NSApp.servicesMenu = services
            menu.addItem(.separator())
            add(menu, String(localized: "Hide \(Brand.name)"), #selector(NSApplication.hide(_:)), "h")
            add(menu, String(localized: "Hide Others"), #selector(NSApplication.hideOtherApplications(_:)), "h", [.command, .option])
            menu.addItem(.separator())
            add(menu, String(localized: "Quit \(Brand.name)"), #selector(NSApplication.terminate(_:)), "q")
        }
        submenu(String(localized: "File")) { menu in
            add(menu, String(localized: "Open…"), #selector(MenuTarget.open), "o", target: MenuTarget.shared)
            add(menu, String(localized: "Edit Image from Clipboard"), #selector(MenuTarget.clipboard), "n", target: MenuTarget.shared)
            add(menu, String(localized: "History"), #selector(MenuTarget.history), "h", [.command, .shift], target: MenuTarget.shared)
            menu.addItem(.separator())
            add(menu, String(localized: "Close"), #selector(NSWindow.performClose(_:)), "w")
            add(menu, String(localized: "Save"), #selector(EditorActions.saveDocument(_:)), "s")
            add(menu, String(localized: "Export As…"), #selector(EditorActions.exportAs(_:)), "s", [.command, .shift])
            add(menu, String(localized: "Export Video…"), #selector(VideoEditorWindowController.exportVideo(_:)), "e")
            add(menu, String(localized: "Save Project…"), #selector(EditorActions.saveProject(_:)), "s", [.command, .option])
        }
        submenu(String(localized: "Edit")) { menu in
            add(menu, String(localized: "Undo"), Selector(("undo:")), "z")
            add(menu, String(localized: "Redo"), Selector(("redo:")), "z", [.command, .shift])
            menu.addItem(.separator())
            add(menu, String(localized: "Cut"), #selector(NSText.cut(_:)), "x")
            add(menu, String(localized: "Copy"), #selector(NSText.copy(_:)), "c")
            add(menu, String(localized: "Copy Finished Image"), #selector(EditorActions.copyImage(_:)), "c", [.command, .shift])
            add(menu, String(localized: "Paste"), #selector(NSText.paste(_:)), "v")
            add(menu, String(localized: "Duplicate"), #selector(EditorActions.duplicateItems(_:)), "d")
            add(menu, String(localized: "Delete"), #selector(NSText.delete(_:)))
            add(menu, String(localized: "Select All"), #selector(NSText.selectAll(_:)), "a")
            menu.addItem(.separator())
            add(menu, String(localized: "Bring to Front"), #selector(EditorActions.bringToFront(_:)), "]", [.command, .shift])
            add(menu, String(localized: "Bring Forward"), #selector(EditorActions.bringForward(_:)), "]")
            add(menu, String(localized: "Send Backward"), #selector(EditorActions.sendBackward(_:)), "[")
            add(menu, String(localized: "Send to Back"), #selector(EditorActions.sendToBack(_:)), "[", [.command, .shift])
        }
        submenu(String(localized: "View")) { menu in
            add(menu, String(localized: "Zoom In"), #selector(EditorActions.zoomIn(_:)), "+")
            add(menu, String(localized: "Zoom Out"), #selector(EditorActions.zoomOut(_:)), "-")
            add(menu, String(localized: "Zoom to Fit"), #selector(EditorActions.zoomToFit(_:)), "0")
            add(menu, String(localized: "Actual Size"), #selector(EditorActions.actualSize(_:)), "1")
            menu.addItem(.separator())
            add(menu, String(localized: "Background"), #selector(EditorActions.toggleBackground(_:)), "b")
        }
        submenu(String(localized: "Window")) { menu in
            add(menu, String(localized: "Minimize"), #selector(NSWindow.performMiniaturize(_:)), "m")
            add(menu, String(localized: "Zoom"), #selector(NSWindow.performZoom(_:)))
            NSApp.windowsMenu = menu
        }
        return main
    }
}

final class MenuTarget: NSObject {
    static let shared = MenuTarget()
    @objc func settings() { AppController.shared.openSettings() }
    @objc func about() { AppController.shared.openSettings(.about) }
    @objc func updates() { AppController.shared.checkForUpdates() }
    @objc func history() { AppController.shared.windows.showHistory() }
    @objc func clipboard() { AppController.shared.openClipboard() }
    @objc func open() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = EditorWindowController.openTypes
        panel.allowsMultipleSelection = true
        if panel.runModal() == .OK { AppController.shared.open(panel.urls) }
    }
}
