import AppKit
import KadrajCore
@preconcurrency import ScreenCaptureKit

struct DisplaySnapshot: Sendable {
    let displayID: CGDirectDisplayID
    let image: SendableImage
    let scale: CGFloat
}

struct WindowInfo: Sendable, Equatable, Identifiable {
    let id: CGWindowID
    /// Core Graphics global points.
    let frame: CGRect
    let title: String
    let appName: String
    let bundleID: String
}

struct CaptureOptions: Sendable {
    var includeCursor = false
    var hideDesktopIcons = false
    var hideWidgets = false
    /// Kadraj's own floating panels.
    var excludedWindows: Set<CGWindowID> = []
}

enum CaptureError: Error { case permissionMissing, sourceGone }

/// What the capture flows need from the system. Tests and the snapshot mode use a synthetic desktop instead.
nonisolated protocol ScreenCapturing: RegionStreaming {
    func snapshots(_ displays: [CGDirectDisplayID], options: CaptureOptions) async throws -> [DisplaySnapshot]
    /// Part of a display, in display-local points.
    func region(_ rect: CGRect, display: CGDirectDisplayID, options: CaptureOptions) async throws -> SendableImage
    /// Ordinary windows, front to back.
    func windows() async throws -> [WindowInfo]
    /// One window with its real transparency and without a shadow.
    func window(_ id: CGWindowID) async throws -> DisplaySnapshot
}

nonisolated struct SystemCapturer: ScreenCapturing, Sendable {
    private static let finder = "com.apple.finder"
    private static let widgetHosts: Set<String> = ["com.apple.notificationcenterui", "com.apple.chronod", "com.apple.widgetkit.simulator"]

    static func content(onScreenOnly: Bool = true) async throws -> SCShareableContent {
        guard CGPreflightScreenCaptureAccess() else { throw CaptureError.permissionMissing }
        do {
            return try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: onScreenOnly)
        } catch let error as SCStreamError where error.code == .userDeclined { throw CaptureError.permissionMissing }
    }

    /// Windows to leave out: our own panels and, on request, the desktop icons and widgets. Nothing on the desktop is changed.
    static func excluded(_ content: SCShareableContent, options: CaptureOptions) -> [SCWindow] {
        let iconLevel = Int(CGWindowLevelForKey(.desktopIconWindow))
        return content.windows.filter { window in
            if options.excludedWindows.contains(window.windowID) { return true }
            let bundle = window.owningApplication?.bundleIdentifier ?? ""
            if options.hideDesktopIcons, bundle == finder, window.windowLayer == iconLevel { return true }
            return options.hideWidgets && widgetHosts.contains(bundle) && window.windowLayer < 0
        }
    }

    private static func capture(_ filter: SCContentFilter, _ configuration: SCStreamConfiguration) async throws -> SendableImage {
        do {
            return SendableImage(try await SCScreenshotManager.captureImage(contentFilter: filter, configuration: configuration))
        } catch let error as SCStreamError where error.code == .userDeclined { throw CaptureError.permissionMissing }
    }

    func snapshots(_ displays: [CGDirectDisplayID], options: CaptureOptions) async throws -> [DisplaySnapshot] {
        let content = try await Self.content(), excluded = Self.excluded(content, options: options)
        return try await withThrowingTaskGroup(of: DisplaySnapshot.self) { group in
            for display in content.displays where displays.contains(display.displayID) {
                nonisolated(unsafe) let filter = SCContentFilter(display: display, excludingWindows: excluded)
                let id = display.displayID
                group.addTask {
                    let scale = CGFloat(filter.pointPixelScale), configuration = SCStreamConfiguration()
                    configuration.width = Int((filter.contentRect.width * scale).rounded())
                    configuration.height = Int((filter.contentRect.height * scale).rounded())
                    configuration.captureResolution = .best
                    configuration.showsCursor = options.includeCursor
                    return DisplaySnapshot(displayID: id, image: try await Self.capture(filter, configuration), scale: scale)
                }
            }
            var result: [DisplaySnapshot] = []
            for try await snapshot in group { result.append(snapshot) }
            return result
        }
    }

    func region(_ rect: CGRect, display id: CGDirectDisplayID, options: CaptureOptions) async throws -> SendableImage {
        let content = try await Self.content()
        guard let display = content.displays.first(where: { $0.displayID == id }) else { throw CaptureError.sourceGone }
        let filter = SCContentFilter(display: display, excludingWindows: Self.excluded(content, options: options))
        let scale = CGFloat(filter.pointPixelScale), configuration = SCStreamConfiguration()
        configuration.sourceRect = rect
        configuration.width = max(1, Int((rect.width * scale).rounded()))
        configuration.height = max(1, Int((rect.height * scale).rounded()))
        configuration.captureResolution = .best
        configuration.showsCursor = options.includeCursor
        return try await Self.capture(filter, configuration)
    }

    func windows() async throws -> [WindowInfo] { Self.ordered(try await Self.content().windows) }

    /// The window server's list is in front-to-back order and needs no permission; names come from ScreenCaptureKit.
    static func ordered(_ windows: [SCWindow]) -> [WindowInfo] {
        let byID = Dictionary(windows.map { ($0.windowID, $0) }) { first, _ in first }
        let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly, .excludeDesktopElements], kCGNullWindowID) as? [[String: Any]] ?? []
        return list.compactMap { entry in
            guard let id = entry[kCGWindowNumber as String] as? CGWindowID, entry[kCGWindowLayer as String] as? Int == 0, (entry[kCGWindowAlpha as String] as? Double ?? 1) > 0.05,
                  let window = byID[id], window.frame.width >= 40, window.frame.height >= 40 else { return nil }
            let app = window.owningApplication
            return WindowInfo(id: id, frame: window.frame, title: window.title ?? "", appName: app?.applicationName ?? "", bundleID: app?.bundleIdentifier ?? "")
        }
    }

    func window(_ id: CGWindowID) async throws -> DisplaySnapshot {
        guard let window = try await Self.content().windows.first(where: { $0.windowID == id }) else { throw CaptureError.sourceGone }
        return try await Self.capture(window)
    }

    static func capture(_ window: SCWindow) async throws -> DisplaySnapshot {
        let filter = SCContentFilter(desktopIndependentWindow: window), scale = CGFloat(filter.pointPixelScale), configuration = SCStreamConfiguration()
        configuration.width = Int((filter.contentRect.width * scale).rounded())
        configuration.height = Int((filter.contentRect.height * scale).rounded())
        configuration.captureResolution = .best
        configuration.ignoreShadowsSingleWindow = true
        configuration.shouldBeOpaque = false
        configuration.backgroundColor = .clear
        configuration.showsCursor = false
        return DisplaySnapshot(displayID: 0, image: try await capture(filter, configuration), scale: scale)
    }
}

extension DisplayLayout {
    /// Current arrangement of the connected displays.
    static var current: DisplayLayout {
        DisplayLayout(displays: NSScreen.screens.map { DisplayInfo(id: $0.displayID, frame: $0.frame, scale: $0.backingScaleFactor) })
    }
}

extension FloatingPanel {
    /// IDs of all visible Kadraj panels, which stay out of captures.
    static var hiddenFromCapture: Set<CGWindowID> {
        Set(NSApp.windows.filter { $0 is FloatingPanel && !($0 is PinPanel) }.compactMap(\.captureID))
    }
}
