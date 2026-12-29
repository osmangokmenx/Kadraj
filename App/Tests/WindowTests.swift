import AppKit
import KadrajCore
import XCTest
@testable import Kadraj

/// Goes through the real windows, so nothing AppKit puts in between can swallow a click or a command unnoticed.
@MainActor
final class WindowTests: XCTestCase {
    private var app: AppController { TestApp.shared }

    private func editorWindow() async throws -> (NSWindow, EditorModel) {
        let picture = try await SyntheticDesktop().window(9001).image
        app.windows.showEditor(image: picture, scale: 2, name: "Window test")
        let window = try XCTUnwrap(NSApp.windows.first { $0.title == "Window test" && $0.isVisible })
        let model = try XCTUnwrap((window.windowController as? EditorWindowController)?.model)
        window.layoutIfNeeded()
        try await Task.sleep(for: .milliseconds(400))
        return (window, model)
    }

    /// A view that is much taller than the bar comes from the part below it.
    static func belongsToBar(_ hit: NSView?, _ content: NSView) -> Bool { hit === content || (hit?.frame.height ?? 0) <= 60 }

    static func path(_ view: NSView?) -> String {
        var parts: [String] = [], current = view
        while let item = current, parts.count < 9 { parts.append("\(type(of: item))\(Int(item.frame.width))x\(Int(item.frame.height))".replacingOccurrences(of: "NSHostingView", with: "HV")); current = item.superview }
        return parts.joined(separator: " < ")
    }

    /// Every point of the bar, apart from the window buttons, has to reach the content.
    private func assertBarIsReachable(_ window: NSWindow, file: StaticString = #filePath, line: UInt = #line) throws {
        let content = try XCTUnwrap(window.contentView), frame = try XCTUnwrap(content.superview)
        var blocked: [String: [Int]] = [:]
        for y in stride(from: 12.0, through: 46, by: 8) {
            for x in stride(from: 90.0, to: Double(frame.bounds.width) - 12, by: 10) {
                let hit = frame.hitTest(CGPoint(x: x, y: Double(frame.bounds.height) - y))
                if hit?.isDescendant(of: content) != true || !Self.belongsToBar(hit, content) { blocked["\(Self.path(hit)) y\(Int(y))", default: []].append(Int(x)) }
            }
        }
        XCTAssertTrue(blocked.isEmpty, "blocked: \(blocked.mapValues { "\($0.first ?? 0)…\($0.last ?? 0) (\($0.count))" })", file: file, line: line)
    }

    /// Rows once scrolled through the title of the page. The part that scrolls has to begin below it.
    func testSettingsScrollBelowTheTitle() async throws {
        for tab in SettingsTab.allCases where tab != .about {
            app.windows.showSettings(tab)
            try await Task.sleep(for: .milliseconds(200))
            let window = try XCTUnwrap(NSApp.windows.first { $0.isVisible && $0.windowController == nil && $0.styleMask.contains(.titled) && $0.contentView.map { !Self.scrolls($0).isEmpty } == true })
            let content = try XCTUnwrap(window.contentView), page = try XCTUnwrap(Self.scrolls(content).max { $0.frame.width < $1.frame.width })
            let frame = page.convert(page.bounds, to: nil), titleBar = content.frame.height - window.contentLayoutRect.height
            XCTAssertLessThanOrEqual(frame.maxY, content.frame.height - titleBar - 24, "\(tab)")
        }
        NSApp.windows.filter { $0.isVisible && $0.styleMask.contains(.titled) }.forEach { $0.close() }
    }

    static func scrolls(_ view: NSView) -> [NSScrollView] { (view as? NSScrollView).map { [$0] } ?? view.subviews.flatMap(scrolls) }

    func testImageEditorBarReceivesClicks() async throws {
        let (window, model) = try await editorWindow()
        defer { window.close() }
        // Side panels scroll, and AppKit likes to stretch scroll views up under the title bar.
        if !model.showsBackground { model.toggleBackgroundPanel() }
        try await Task.sleep(for: .milliseconds(500))
        try assertBarIsReachable(window)
        window.setContentSize(CGSize(width: 900, height: 560))
        window.layoutIfNeeded()
        try assertBarIsReachable(window)
    }

    func testUndoCommandReachesTheImageEditor() async throws {
        let (window, model) = try await editorWindow()
        defer { window.close() }
        let count = model.document.items.count
        model.perform { $0.append(Annotation(shape: .rectangle(CGRect(x: 20, y: 20, width: 100, height: 80), filled: false))) }
        XCTAssertEqual(model.document.items.count, count + 1)
        // The same walk AppKit does for a menu command.
        let item = NSMenuItem(title: "", action: #selector(ContentWindow.undoCommand(_:)), keyEquivalent: "")
        XCTAssertTrue(window.validateMenuItem(item))
        XCTAssertEqual(window.firstResponder?.tryToPerform(#selector(ContentWindow.undoCommand(_:)), with: nil), true)
        XCTAssertEqual(model.document.items.count, count)
        XCTAssertFalse(window.validateMenuItem(item))
        XCTAssertEqual(window.firstResponder?.tryToPerform(#selector(ContentWindow.redoCommand(_:)), with: nil), true)
        XCTAssertEqual(model.document.items.count, count + 1)
    }

    /// Copying ends the work: the window goes, and the finished picture is still in the history.
    func testCopyClosesTheEditorAndKeepsThePicture() async throws {
        let (window, model) = try await editorWindow()
        let store = try XCTUnwrap(app.library.store), before = try await store.usage().count
        model.perform { $0.append(Annotation(shape: .rectangle(CGRect(x: 20, y: 20, width: 100, height: 80), filled: false))) }
        XCTAssertTrue(model.hasUnsavedChanges)
        model.copyImage()
        await TestApp.wait(until: { !window.isVisible })
        XCTAssertNotNil(Brand.pasteboard.data(forType: .png))
        let end = ContinuousClock.now + .seconds(5)
        while try await store.usage().count == before, ContinuousClock.now < end { try await Task.sleep(for: .milliseconds(50)) }
        let after = try await store.usage().count
        XCTAssertEqual(after, before + 1)
    }

    func testCopyKeepsTheEditorOpenWhenAskedTo() async throws {
        let (window, model) = try await editorWindow()
        defer { window.close() }
        app.settings.value.editor.closeAfterCopy = false
        defer { app.settings.value.editor.closeAfterCopy = true }
        Brand.pasteboard.clearContents()
        model.copyImage()
        await TestApp.wait(until: { Brand.pasteboard.data(forType: .png) != nil })
        try await Task.sleep(for: .milliseconds(200))
        XCTAssertTrue(window.isVisible)
    }

    /// Presses a real button of the bar with real mouse events.
    func testClickOnTheBackgroundButton() async throws {
        let (window, model) = try await editorWindow()
        defer { window.close() }
        let shown = model.showsBackground
        // Somewhere in the row of buttons one click has to open the panel.
        for x in stride(from: window.frame.width - 330, to: window.frame.width - 200, by: 12) where model.showsBackground == shown {
            for (type, dx) in [(NSEvent.EventType.leftMouseDown, 0.0), (.leftMouseDragged, 1.5), (.leftMouseUp, 1.5)] {
                let point = CGPoint(x: x + dx, y: window.frame.height - 26)
                let event = try XCTUnwrap(NSEvent.mouseEvent(with: type, location: point, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: 1))
                window.sendEvent(event)
            }
            try await Task.sleep(for: .milliseconds(60))
        }
        XCTAssertNotEqual(model.showsBackground, shown)
    }

    /// A bar that counts as draggable turns a click with the slightest movement into a window move.
    func testControlsInTheBarDoNotMoveTheWindow() async throws {
        let (window, _) = try await editorWindow()
        defer { window.close() }
        let content = try XCTUnwrap(window.contentView), frame = try XCTUnwrap(content.superview)
        var draggable: Set<String> = []
        for x in stride(from: 90.0, to: Double(frame.bounds.width) - 12, by: 10) {
            if let hit = frame.hitTest(CGPoint(x: x, y: Double(frame.bounds.height) - 26)), hit.mouseDownCanMoveWindow { draggable.insert(String(describing: type(of: hit)).prefix(60).description) }
        }
        XCTAssertTrue(draggable.isEmpty, "draggable: \(draggable)")
    }
}
