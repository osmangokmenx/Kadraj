import AppKit
import KadrajCore

/// Status item and its menu. During a recording it shows the elapsed time.
final class MenuBarController: NSObject, NSMenuDelegate {
    private unowned let app: AppController
    private var item: NSStatusItem?
    private var lastTitle: String?

    init(app: AppController) { self.app = app }

    /// The two frame corners of the app icon as a template image.
    static let icon: NSImage = {
        let image = NSImage(size: NSSize(width: 18, height: 18), flipped: true) { _ in
            NSColor.black.setStroke()
            for points in [[CGPoint(x: 3.2, y: 10.4), CGPoint(x: 3.2, y: 3.8), CGPoint(x: 10.8, y: 3.8)], [CGPoint(x: 14.8, y: 7.6), CGPoint(x: 14.8, y: 14.2), CGPoint(x: 7.2, y: 14.2)]] {
                let path = NSBezierPath()
                path.lineWidth = 2.4
                path.lineCapStyle = .round
                path.lineJoinStyle = .round
                path.move(to: points[0])
                path.line(to: points[1])
                path.line(to: points[2])
                path.stroke()
            }
            return true
        }
        image.isTemplate = true
        image.accessibilityDescription = Brand.name
        return image
    }()

    private static let autosaveName = "KadrajMenu", positionKey = "NSStatusItem Preferred Position KadrajMenu" // technical
    /// Points from the right edge: left of the clock and Control Center.
    private static let startPosition = 300.0

    /// The icon is on, but the menu bar has no room to show it.
    var isCrowdedOut: Bool { item?.button?.window.map { !$0.occlusionState.contains(.visible) } ?? false }

    /// Puts the icon back to where there is always room. It can be moved with ⌘ and the mouse afterwards.
    func bringIntoView() {
        guard item != nil else { return }
        setVisible(false)
        UserDefaults.standard.removeObject(forKey: Self.positionKey)
        setVisible(true)
    }

    func setVisible(_ visible: Bool) {
        if visible, item == nil {
            // macOS puts new items at the far left. On a full menu bar that is behind the notch, where nobody finds them.
            if UserDefaults.standard.object(forKey: Self.positionKey) == nil { UserDefaults.standard.set(Self.startPosition, forKey: Self.positionKey) }
            let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
            item.autosaveName = Self.autosaveName
            item.button?.image = Self.icon
            item.button?.imagePosition = .imageLeading
            item.button?.setAccessibilityLabel(Brand.name)
            let menu = NSMenu()
            menu.delegate = self
            item.menu = menu
            self.item = item
        } else if !visible, let item {
            NSStatusBar.system.removeStatusItem(item)
            self.item = nil
        }
    }

    func recordingChanged() {
        guard let button = item?.button else { return }
        let title: String? = switch app.recorder.phase {
        case .recording, .paused: CardView.time(app.recorder.elapsed)
        default: nil
        }
        if let title {
            button.image = NSImage(systemSymbolName: app.recorder.phase == .paused ? "pause.circle.fill" : "record.circle.fill", accessibilityDescription: String(localized: "Recording"))
            button.attributedTitle = NSAttributedString(string: " \(title)", attributes: [.font: NSFont.monospacedDigitSystemFont(ofSize: 12, weight: .medium)])
        } else if lastTitle != nil {
            button.image = Self.icon
            button.title = ""
        }
        lastTitle = title
    }

    func rebuild() { item?.menu.map(menuNeedsUpdate) }

    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()
        let recorder = app.recorder
        if recorder.isActive {
            if recorder.phase == .recording || recorder.phase == .paused {
                add(.stopRecording, to: menu)
                add(.pauseRecording, to: menu, title: recorder.phase == .paused ? String(localized: "Resume Recording") : String(localized: "Pause Recording"))
                add(.restartRecording, to: menu)
                add(.discardRecording, to: menu)
            } else { menu.addItem(withTitle: String(localized: "Working on the recording…"), action: nil, keyEquivalent: "") }
            menu.addItem(.separator())
        }
        if !app.permissions.isScreenReady, app.usesRealScreen {
            let entry = command(String(localized: "Allow Screen Recording…"), "exclamationmark.triangle", #selector(showPermissions))
            menu.addItem(entry)
            menu.addItem(.separator())
        }
        if let release = app.updater.available {
            menu.addItem(command(String(localized: "Update to \(release.version.description)…"), "arrow.down.circle", #selector(checkForUpdates)))
            menu.addItem(.separator())
        }
        for action in [ShortcutAction.allInOne, .captureArea, .captureWindow, .captureScreen, .captureScrolling] { add(action, to: menu) }
        if !recorder.isActive { add(.startRecording, to: menu) }
        menu.addItem(.separator())
        add(.recognizeText, to: menu)
        add(.measure, to: menu)
        // Everything that is needed now and then, so the menu itself stays short.
        let more = NSMenu()
        for action in [ShortcutAction.pickColor, .captureTimed, .repeatArea] { add(action, to: more) }
        if NSScreen.screens.count > 1 { add(.captureAllScreens, to: more) }
        more.addItem(.separator())
        more.addItem(command(String(localized: "Open…"), "folder", #selector(openFile)))
        add(.openClipboard, to: more)
        add(.reopenLast, to: more)
        let entry = NSMenuItem(title: String(localized: "More"), action: nil, keyEquivalent: "")
        entry.image = NSImage(systemSymbolName: "ellipsis.circle", accessibilityDescription: nil)
        entry.submenu = more
        menu.addItem(entry)
        menu.addItem(.separator())
        add(.openHistory, to: menu)
        if !app.pins.isEmpty {
            add(.togglePins, to: menu)
            if app.pins.hasLocked { menu.addItem(command(String(localized: "Unlock Pins"), "lock.open", #selector(unlockPins))) }
            menu.addItem(command(String(localized: "Close All Pins"), "pin.slash", #selector(closePins)))
        }
        menu.addItem(.separator())
        let settings = command(String(localized: "Settings…"), "gearshape", #selector(showSettings))
        settings.keyEquivalent = ","
        menu.addItem(settings)
        if app.updater.isSupported, app.updater.available == nil { menu.addItem(command(String(localized: "Check for Updates…"), "arrow.triangle.2.circlepath", #selector(checkForUpdates))) }
        let quit = NSMenuItem(title: String(localized: "Quit \(Brand.name)"), action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        menu.addItem(quit)
    }

    private func command(_ title: String, _ symbol: String, _ action: Selector) -> NSMenuItem {
        let item = NSMenuItem(title: title, action: action, keyEquivalent: "")
        item.target = self
        item.image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)
        return item
    }

    private func add(_ action: ShortcutAction, to menu: NSMenu, title: String? = nil) {
        let item = command(title ?? action.title, action.symbol, #selector(runCommand(_:)))
        item.representedObject = action.rawValue
        if let combo = app.settings.value.shortcuts[action], let key = KeyNames.menuEquivalent(combo) {
            item.keyEquivalent = key
            item.keyEquivalentModifierMask = combo.modifiers.flags
        }
        menu.addItem(item)
    }

    @objc private func runCommand(_ sender: NSMenuItem) {
        guard let action = (sender.representedObject as? String).flatMap(ShortcutAction.init) else { return }
        // Lets the menu fade out first, so it is not in the picture.
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.12) { self.app.run(action) }
    }

    @objc private func openFile() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = EditorWindowController.openTypes
        panel.allowsMultipleSelection = true
        NSApp.activate()
        if panel.runModal() == .OK { app.open(panel.urls) }
    }

    @objc private func showSettings() { app.openSettings() }
    @objc private func checkForUpdates() { app.checkForUpdates() }
    @objc private func showPermissions() { app.windows.showOnboarding(focusPermissions: true) }
    @objc private func unlockPins() { app.pins.unlockAll() }
    @objc private func closePins() { app.pins.removeAll() }
}

extension Permissions { var isScreenReady: Bool { CGPreflightScreenCaptureAccess() } }
