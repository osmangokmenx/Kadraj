import AppKit
import KadrajCore
import XCTest
@testable import Kadraj

/// One app instance with the synthetic desktop and settings of its own. Never touches the real screen or the user's data.
@MainActor
enum TestApp {
    static let shared: AppController = {
        UserDefaults.standard.removePersistentDomain(forName: "io.github.kadraj.tests")
        let app = AppController.shared
        app.useCapturer(SyntheticDesktop())
        app.settings.value.general.playSounds = false
        app.settings.value.general.saveFolderPath = Brand.supportFolder.appending(path: "Saved").path
        app.settings.value.recording.countdown = 0
        app.settings.value.history.indexText = false
        app.overlay.onRecordLayout = { [unowned app] rect, display in app.recorder.layoutSetup(rect, display) }
        return app
    }()

    static func wait(_ seconds: Double = 5, _ what: String = "condition", until condition: @MainActor () -> Bool, file: StaticString = #filePath, line: UInt = #line) async {
        let end = Date().addingTimeInterval(seconds)
        while !condition() {
            if Date() > end {
                XCTFail("Timed out waiting for \(what)", file: file, line: line)
                return
            }
            try? await Task.sleep(for: .milliseconds(10))
        }
    }

    /// Closes everything a test opened.
    static func cleanUp() {
        shared.overlay.cancel()
        shared.cards.closeAll()
        shared.pins.removeAll()
    }
}
