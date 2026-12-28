import AppKit
import KadrajCore
import SwiftUI

/// Creates ordinary windows on demand and lets them go when they close.
final class WindowRouter: NSObject, NSWindowDelegate {
    private unowned let app: AppController
    private var settingsWindow: NSWindow?
    private(set) var historyPanel: HistoryPanel?
    private var onboardingWindow: NSWindow?
    private var editors: [EditorWindowController] = []
    private(set) var videoEditors: [VideoEditorWindowController] = []
    let settingsRoute = SettingsRoute()

    init(app: AppController) { self.app = app }

    var hasUnsavedEditors: Bool { editors.contains { $0.model.hasUnsavedChanges } || videoEditors.contains { $0.model.saveState != .saved || $0.model.export?.isRunning == true } }
    /// History entries that are open right now.
    var openVideos: Set<UUID> { Set(videoEditors.compactMap(\.model.itemID)) }

    /// The Dock icon appears while a window is open, so it can be reached with ⌘Tab.
    func updateActivationPolicy() {
        let open = settingsWindow != nil || onboardingWindow != nil || !editors.isEmpty || !videoEditors.isEmpty
        let policy: NSApplication.ActivationPolicy = app.settings.value.general.showDockIcon || open ? .regular : .accessory
        if NSApp.activationPolicy() != policy { NSApp.setActivationPolicy(policy) }
    }

    private func bringForward(_ window: NSWindow) {
        updateActivationPolicy()
        NSApp.activate()
        window.makeKeyAndOrderFront(nil)
    }

    private func make(_ view: some View, title: String, size: CGSize, minimum: CGSize? = nil, resizable: Bool, autosave: String) -> NSWindow {
        var mask: NSWindow.StyleMask = [.titled, .closable, .miniaturizable]
        if resizable { mask.insert(.resizable) }
        let window = NSWindow(contentRect: CGRect(origin: .zero, size: size), styleMask: mask, backing: .buffered, defer: true)
        window.title = title
        window.isReleasedWhenClosed = false
        let controller = NSHostingController(rootView: view)
        // The window decides its size, not the content.
        controller.sizingOptions = []
        window.contentViewController = controller
        window.contentMinSize = minimum ?? size
        window.setContentSize(size)
        window.center()
        if !autosave.isEmpty {
            window.setFrameAutosaveName(autosave)
            // A restored frame ignores the minimum size.
            let restored = window.contentLayoutRect.size, least = window.contentMinSize
            if restored.width < least.width || restored.height < least.height { window.setContentSize(size) }
        }
        window.delegate = self
        return window
    }

    func showSettings(_ tab: SettingsTab) {
        settingsRoute.tab = tab
        let window = settingsWindow ?? make(SettingsView(app: app, store: app.settings, route: settingsRoute), title: String(localized: "\(Brand.name) Settings"), size: CGSize(width: 820, height: 580), minimum: CGSize(width: 760, height: 460), resizable: true, autosave: "Settings")
        // The sidebar reaches up to the window buttons; the section names itself.
        window.titlebarAppearsTransparent = true
        window.titleVisibility = .hidden
        window.styleMask.insert(.fullSizeContentView)
        settingsWindow = window
        bringForward(window)
    }

    func showHistory() {
        // The same shortcut puts it away again.
        if let historyPanel { return historyPanel.close() }
        guard let screen = NSScreen.underPointer ?? NSScreen.screens.first else { return }
        let panel = HistoryPanel(app: app, screen: screen) { [weak self] in self?.historyPanel = nil }
        historyPanel = panel
        panel.show()
    }

    func showOnboarding(focusPermissions: Bool = false) {
        if let window = onboardingWindow {
            bringForward(window)
            return
        }
        let window = make(OnboardingView(app: app, start: focusPermissions ? .permissions : .welcome) { [weak self] in self?.onboardingWindow?.close() }, title: String(localized: "Welcome to \(Brand.name)"), size: CGSize(width: 600, height: 540), resizable: false, autosave: "")
        window.titlebarAppearsTransparent = true
        window.titleVisibility = .hidden
        window.styleMask.insert(.fullSizeContentView)
        window.isMovableByWindowBackground = true
        onboardingWindow = window
        bringForward(window)
    }

    func showEditor(image: SendableImage, scale: CGFloat, name: String) {
        let images = ImageStore(), id = images.add(image.cgImage)
        show(EditorModel(document: AnnotationDocument(baseImage: id, baseSize: image.size, scale: scale), images: images, name: name, url: nil, app: app))
    }

    func showProject(_ project: (document: AnnotationDocument, images: ImageStore), url: URL) {
        if let open = editors.first(where: { $0.model.projectURL == url }) {
            if let window = open.window { bringForward(window) }
            return
        }
        show(EditorModel(document: project.document, images: project.images, name: url.deletingPathExtension().lastPathComponent, url: url, app: app))
    }

    private func show(_ model: EditorModel) {
        let controller = EditorWindowController(model: model) { [weak self] controller in
            self?.editors.removeAll { $0 === controller }
            self?.updateActivationPolicy()
        }
        editors.append(controller)
        if let window = controller.window { bringForward(window) }
    }

    /// Brings an open editor for this video to the front.
    func focusVideoEditor(_ url: URL) -> Bool {
        guard let window = videoEditors.first(where: { $0.model.source.url.standardizedFileURL == url.standardizedFileURL })?.window else { return false }
        bringForward(window)
        return true
    }

    func showVideoEditor(_ model: VideoEditorModel) {
        let controller = VideoEditorWindowController(model: model) { [weak self] controller in
            self?.videoEditors.removeAll { $0 === controller }
            self?.updateActivationPolicy()
        }
        videoEditors.append(controller)
        if let window = controller.window { bringForward(window) }
    }

    /// Closes the editors of videos that are being deleted. There is nothing left to save.
    func closeVideoEditors(_ ids: Set<UUID>) { for editor in videoEditors where editor.model.itemID.map(ids.contains) == true { editor.close() } }

    /// Asks about unsaved editors one by one. `false` when the person cancelled.
    func confirmClosingEditors() async -> Bool {
        for editor in editors where editor.model.hasUnsavedChanges { if await !editor.confirmClose() { return false } }
        for editor in videoEditors where await !editor.confirmClose() { return false }
        return true
    }

    func windowWillClose(_ notification: Notification) {
        guard let window = notification.object as? NSWindow else { return }
        if window === settingsWindow { settingsWindow = nil }
        if window === onboardingWindow { onboardingWindow = nil }
        // Breaks the hosting view's references, so the memory is returned.
        DispatchQueue.main.async {
            window.contentViewController = nil
            self.updateActivationPolicy()
        }
    }
}
