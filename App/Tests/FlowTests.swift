import AppKit
import AVFoundation
import KadrajCore
@preconcurrency import ScreenCaptureKit
import XCTest
@testable import Kadraj

@MainActor
final class FlowTests: XCTestCase {
    private var app: AppController { TestApp.shared }

    override func setUp() async throws {
        app.settings.value.afterCapture = AfterCaptureSettings()
        app.settings.value.history.enabled = true
        TestApp.cleanUp()
    }
    override func tearDown() async throws { TestApp.cleanUp() }

    private func addCard() async throws -> CardStack.Card {
        let item = await app.library.add(try await SyntheticDesktop().window(9002).image, scale: 2, app: "Charts")
        return app.cards.show(item, displayID: nil)
    }

    // MARK: Cards

    func testCardActions() async throws {
        let first = try await addCard()
        XCTAssertTrue(NSApp.keyWindow == nil || !(NSApp.keyWindow is CardPanel), "a new card never takes the focus")
        app.cards.perform(.copy, on: first)
        await TestApp.wait(until: { self.app.cards.cards.isEmpty })
        XCTAssertNotNil(Brand.pasteboard.data(forType: .png))
        app.cards.reopenLast()
        XCTAssertEqual(app.cards.cards.count, 1)
        let reopened = try XCTUnwrap(app.cards.cards.first)
        app.cards.perform(.save, on: reopened)
        await TestApp.wait(until: { self.app.cards.cards.isEmpty })
        let saved = try XCTUnwrap(reopened.item.savedFile)
        XCTAssertTrue(FileManager.default.fileExists(atPath: saved.path))
        // Deleting asks first and never touches the saved copy.
        app.cards.reopenLast()
        let last = try XCTUnwrap(app.cards.cards.first)
        app.cards.perform(.delete, on: last)
        XCTAssertEqual(app.cards.cards.count, 1)
        app.cards.perform(.delete, on: last)
        XCTAssertTrue(app.cards.cards.isEmpty)
        let id = last.item.id
        for _ in 0..<100 where try await app.library.store?.entry(id) != nil { try await Task.sleep(for: .milliseconds(20)) }
        XCTAssertTrue(FileManager.default.fileExists(atPath: saved.path))
    }

    func testAutoCloseWaitsWhileHovering() async throws {
        app.settings.value.afterCapture.autoClose = 0.5
        let card = try await addCard()
        card.isHovering = true
        try await Task.sleep(for: .seconds(1))
        XCTAssertEqual(app.cards.cards.count, 1)
        card.isHovering = false
        await TestApp.wait(until: { self.app.cards.cards.isEmpty })
    }

    func testCardsGatherOnAPileAndSpread() async throws {
        app.cards.pileDelay = 0.4
        defer { app.cards.pileDelay = 5 }
        let first = try await addCard()
        try await Task.sleep(for: .seconds(0.8))
        XCTAssertTrue(app.cards.piles.isEmpty, "one card stays as it is")
        let second = try await addCard()
        second.isHovering = true
        try await Task.sleep(for: .seconds(0.8))
        XCTAssertTrue(app.cards.piles.isEmpty, "never under the pointer")
        second.isHovering = false
        await TestApp.wait(until: { !self.app.cards.piles.isEmpty })
        XCTAssertTrue(first.isPiled && second.isPiled)
        XCTAssertTrue(try XCTUnwrap(first.panel).ignoresMouseEvents, "invisible cards never catch a click")
        app.cards.pileDelay = 5
        app.cards.spread(first.displayID)
        XCTAssertTrue(app.cards.piles.isEmpty)
        XCTAssertFalse(first.isPiled || second.isPiled)
        XCTAssertFalse(try XCTUnwrap(first.panel).ignoresMouseEvents)
        XCTAssertEqual(app.cards.cards.count, 2)
    }

    func testCaptureSoundsLikeTheMac() throws {
        XCTAssertGreaterThan(try XCTUnwrap(Feedback.load(.capture)).duration, 0.3)
    }

    func testPinShowsItsButtonsUnderThePointer() async throws {
        let item = await app.library.add(try await SyntheticDesktop().window(9002).image, scale: 2)
        let pin = app.pins.add(try await item.image(), item: item), view = try XCTUnwrap(pin.contentView as? PinView)
        view.layoutSubtreeIfNeeded()
        XCTAssertEqual(view.subviews.filter { !$0.isHidden }.count, 4)
        view.showsControls = true
        pin.setLocked(true)
        XCTAssertFalse(view.showsControls, "a click-through pin has no buttons")
        pin.setLocked(false)
        pin.setFrame(CGRect(x: 100, y: 100, width: 60, height: 47), display: true)
        view.layoutSubtreeIfNeeded()
        XCTAssertEqual(view.subviews.filter { !$0.isHidden }.count, 1, "a small pin keeps the one that removes it")
        app.pins.removeAll()
    }

    func testPinLocksAndCloses() async throws {
        let item = await app.library.add(try await SyntheticDesktop().window(9002).image, scale: 2)
        let pin = app.pins.add(try await item.image(), item: item)
        XCTAssertTrue(pin.collectionBehavior.contains(.canJoinAllSpaces))
        pin.setLocked(true)
        XCTAssertTrue(pin.ignoresMouseEvents)
        app.pins.unlockAll()
        XCTAssertFalse(pin.ignoresMouseEvents)
        app.pins.removeAll()
        XCTAssertTrue(app.pins.isEmpty)
    }

    // MARK: Recording

    private func startRecording(framing: Bool = false) async throws {
        app.recorder.makeSource = { (try? SyntheticScreenSource.make(pixels: CGSize(width: 640, height: 480))) ?? SyntheticScreenSource(frames: []) }
        app.settings.value.recording = RecordingSettings()
        app.settings.value.recording.countdown = 0
        app.settings.value.recording.systemAudio = false
        app.settings.value.recording.framing = framing
        let display = try XCTUnwrap(DisplayLayout.current.displays.first)
        app.recorder.start(.area(display, CGRect(x: 100, y: 100, width: 640 / display.scale, height: 480 / display.scale), image: nil))
        await TestApp.wait(until: { self.app.recorder.phase == .recording })
    }

    func testRecordPauseResumeStop() async throws {
        try await startRecording()
        try await Task.sleep(for: .seconds(1))
        app.recorder.togglePause()
        XCTAssertEqual(app.recorder.phase, .paused)
        try await Task.sleep(for: .seconds(1))
        app.recorder.togglePause()
        try await Task.sleep(for: .seconds(1))
        app.recorder.stop()
        await TestApp.wait(15, until: { !self.app.recorder.isActive && !self.app.cards.cards.isEmpty })
        let item = try XCTUnwrap(app.cards.cards.first?.item)
        XCTAssertEqual(item.kind, .recording)
        XCTAssertEqual(try XCTUnwrap(item.duration), 2, accuracy: 0.25, "the pause is not part of the video")
        XCTAssertEqual(app.recorder.lastStatistics?.dropped, 0)
        let asset = AVURLAsset(url: try await item.ready().share), playable = try await asset.load(.isPlayable)
        XCTAssertTrue(playable)
        XCTAssertTrue((try? FileManager.default.contentsOfDirectory(atPath: Brand.workFolder.path))?.isEmpty ?? true)
    }

    func testDiscardAsksAndRemovesFile() async throws {
        try await startRecording()
        app.recorder.requestDiscard()
        XCTAssertTrue(app.recorder.confirmsDiscard)
        XCTAssertEqual(app.recorder.phase, .recording)
        app.recorder.discard()
        XCTAssertFalse(app.recorder.isActive)
        for _ in 0..<100 where !((try? FileManager.default.contentsOfDirectory(atPath: Brand.workFolder.path)) ?? []).isEmpty { try await Task.sleep(for: .milliseconds(20)) }
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: Brand.workFolder.path), [])
        XCTAssertTrue(app.cards.cards.isEmpty)
    }

    func testRestartStartsFromZero() async throws {
        try await startRecording(framing: true)
        try await Task.sleep(for: .seconds(1.2))
        app.recorder.restart()
        await TestApp.wait(until: { self.app.recorder.phase == .recording })
        try await Task.sleep(for: .seconds(0.6))
        app.recorder.stop()
        await TestApp.wait(15, until: { !self.app.recorder.isActive && !self.app.cards.cards.isEmpty })
        XCTAssertLessThan(try XCTUnwrap(app.cards.cards.first?.item.duration), 1)
    }

    /// The real stream code records a window of this app, which needs no permission.
    func testRealStreamOfOwnWindow() async throws {
        let window = NSWindow(contentRect: CGRect(x: 140, y: 140, width: 320, height: 240), styleMask: .borderless, backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.backgroundColor = .blue
        window.orderFrontRegardless()
        defer { window.close() }
        try await Task.sleep(for: .milliseconds(300))
        let content = try await SCShareableContent.currentProcess
        let own = try XCTUnwrap(content.windows.first { $0.windowID == window.captureID })
        let request = ScreenSourceRequest(target: .window(own.windowID), pixels: CGSize(width: 640, height: 480), framesPerSecond: 60, showsCursor: false, systemAudio: false, options: .init(), ownWindows: [])
        let configuration = SCStreamConfiguration(), hub = RecordingHub(), source = SystemScreenSource()
        SystemScreenSource.configure(configuration, request)
        try await source.start(SCContentFilter(desktopIndependentWindow: own), configuration, audio: false, hub: hub)
        await TestApp.wait(until: { hub.hasPicture })
        await source.stop()
    }

    // MARK: Settings

    func testSettingsWindowAndHistoryOpenAndRelease() async throws {
        weak var window: NSWindow?
        app.windows.showSettings(.shortcuts)
        window = NSApp.windows.first { $0.isVisible && $0.styleMask.contains(.titled) && $0.contentViewController != nil }
        XCTAssertNotNil(window)
        window?.close()
        app.windows.showHistory()
        let panel = app.windows.historyPanel
        XCTAssertEqual(panel?.isVisible, true)
        let frame = try XCTUnwrap(panel?.contentView?.frame), area = try XCTUnwrap(NSScreen.screens.first?.visibleFrame)
        XCTAssertEqual(frame.width, area.width - 24, accuracy: 1)
        app.windows.showHistory()
        XCTAssertNil(app.windows.historyPanel, "the shortcut puts the history away again")
        await TestApp.wait(until: { panel?.isVisible != true })
    }

    func testShortcutsAvoidSystemOnes() {
        let system: Set<KeyCombo> = [KeyCombo(keyCode: 20, modifiers: [.command, .shift]), KeyCombo(keyCode: 21, modifiers: [.command, .shift]), KeyCombo(keyCode: 23, modifiers: [.command, .shift])]
        for action in ShortcutAction.allCases { if let combo = ShortcutMap.defaults[action] { XCTAssertFalse(system.contains(combo), "\(action)") } }
    }

    func testKeyLabels() {
        XCTAssertEqual(InputTracker.label(code: 0, flags: [], characters: "ş")?.text, "ş")
        XCTAssertEqual(InputTracker.label(code: 0, flags: .command, characters: "a")?.isShortcut, true)
        XCTAssertNil(InputTracker.label(code: 200, flags: [], characters: nil))
    }
}
