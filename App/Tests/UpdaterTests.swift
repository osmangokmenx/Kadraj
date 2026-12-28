import AppKit
import CryptoKit
import KadrajCore
import XCTest
@testable import Kadraj

@MainActor
final class UpdaterTests: XCTestCase {
    private let repository = URL(string: "https://github.com/someone/Kadraj")!
    private var app: AppController { TestApp.shared }
    private var folder = URL.temporaryDirectory
    private var defaults = UserDefaults()
    private let suite = "io.github.kadraj.tests.updates"

    override func setUp() async throws {
        folder = FileManager.default.temporaryDirectory.appending(path: "Updates-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        defaults.removePersistentDomain(forName: suite)
        app.settings.value.general.checksForUpdates = true
        app.settings.value.onboardingDone = true
    }

    override func tearDown() async throws {
        try? FileManager.default.removeItem(at: folder)
        defaults.removePersistentDomain(forName: suite)
        app.settings.value.onboardingDone = false
    }

    private final class Calls: @unchecked Sendable { var count = 0 }

    private func updater(tag: String, calls: Calls = Calls(), error: UpdateError? = nil) -> Updater {
        Updater(app: app, repository: repository, version: "1.0.0", defaults: defaults) { _ in
            calls.count += 1
            if let error { throw error }
            return Data("{\"tag_name\": \"\(tag)\", \"html_url\": \"https://github.com/someone/Kadraj/releases/tag/\(tag)\", \"assets\": []}".utf8)
        }
    }

    func testOffersOnlyNewerVersions() async {
        let newer = updater(tag: "v1.0.1"), same = updater(tag: "v1.0.0"), older = updater(tag: "v0.9")
        for item in [newer, same, older] { await item.check() }
        XCTAssertEqual(newer.available?.version.description, "1.0.1")
        XCTAssertEqual(same.state, .upToDate)
        XCTAssertEqual(older.state, .upToDate)
    }

    func testFailuresAreOnlyShownWhenAsked() async {
        let updater = updater(tag: "", error: .serverAnswer)
        await updater.check(quietly: true)
        XCTAssertEqual(updater.state, .idle)
        await updater.check()
        guard case .failed = updater.state else { return XCTFail("a failure has to be visible") }
        let empty = self.updater(tag: "", error: .nothingPublished)
        await empty.check()
        XCTAssertEqual(empty.state, .upToDate)
    }

    func testAsksOnceADayAndOnlyWhenAllowed() async throws {
        let calls = Calls(), updater = updater(tag: "v1.0.0", calls: calls)
        app.settings.value.general.checksForUpdates = false
        updater.checkIfDue()
        app.settings.value.general.checksForUpdates = true
        app.settings.value.onboardingDone = false
        updater.checkIfDue()
        try await Task.sleep(for: .milliseconds(50))
        XCTAssertEqual(calls.count, 0, "nothing is sent while it is off or before the introduction")
        app.settings.value.onboardingDone = true
        updater.checkIfDue()
        await TestApp.wait(until: { updater.state == .upToDate })
        updater.checkIfDue()
        try await Task.sleep(for: .milliseconds(50))
        XCTAssertEqual(calls.count, 1)
        updater.checkIfDue(now: Date().addingTimeInterval(90_000))
        await TestApp.wait(until: { calls.count == 2 })
        XCTAssertEqual(calls.count, 2)
    }

    func testDevelopmentBuildsAskNobody() async {
        let calls = Calls(), updater = Updater(app: app, repository: nil, version: "1.0.0", defaults: defaults) { _ in
            calls.count += 1
            return Data()
        }
        XCTAssertFalse(updater.isSupported)
        await updater.check()
        XCTAssertEqual(calls.count, 0)
    }

    // MARK: Installing

    /// A tiny signed app that is thrown away afterwards.
    private func makeApp(_ place: String, version: String, id: String = "io.github.kadraj.update-test") throws -> URL {
        let bundle = folder.appending(path: place).appending(path: "Sample.app"), code = bundle.appending(path: "Contents/MacOS")
        try FileManager.default.createDirectory(at: code, withIntermediateDirectories: true)
        try FileManager.default.copyItem(at: URL(filePath: "/usr/bin/true"), to: code.appending(path: "Sample"))
        let info: NSDictionary = ["CFBundleIdentifier": id, "CFBundleShortVersionString": version, "CFBundleExecutable": "Sample", "CFBundlePackageType": "APPL"]
        try info.write(to: bundle.appending(path: "Contents/Info.plist"))
        try AppInstaller.run("/usr/bin/codesign", ["--force", "--sign", "-", bundle.path])
        return bundle
    }

    private func zip(_ bundle: URL) throws -> (data: Data, sha256: String) {
        let file = folder.appending(path: "\(UUID().uuidString).zip")
        try AppInstaller.run("/usr/bin/ditto", ["-c", "-k", "--keepParent", bundle.path, file.path])
        let data = try Data(contentsOf: file)
        return (data, SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined())
    }

    private func installedVersion(_ bundle: URL) -> String? { NSDictionary(contentsOf: bundle.appending(path: "Contents/Info.plist"))?["CFBundleShortVersionString"] as? String }

    func testReplacesTheInstalledApp() throws {
        let installed = try makeApp("installed", version: "1.0.0"), archive = try zip(makeApp("new", version: "1.1.0")), version = try XCTUnwrap(AppVersion("1.1.0"))
        XCTAssertTrue(AppInstaller.canReplace(installed))
        let new = try AppInstaller.unpack(archive.data, sha256: archive.sha256, version: version, replacing: installed)
        XCTAssertEqual(installedVersion(installed), "1.0.0", "nothing changes before everything is checked")
        try AppInstaller.replace(installed, with: new)
        XCTAssertEqual(installedVersion(installed), "1.1.0")
        XCTAssertNoThrow(try AppInstaller.run("/usr/bin/codesign", ["--verify", "--strict", installed.path]))
        XCTAssertFalse(FileManager.default.fileExists(atPath: new.deletingLastPathComponent().path))
    }

    func testRefusesAnythingThatIsNotRight() throws {
        let installed = try makeApp("installed", version: "1.0.0"), version = try XCTUnwrap(AppVersion("1.1.0"))
        func refuses(_ data: Data, _ sha256: String, _ reason: String) {
            XCTAssertThrowsError(try AppInstaller.unpack(data, sha256: sha256, version: version, replacing: installed), reason)
        }
        let good = try zip(makeApp("good", version: "1.1.0"))
        refuses(good.data, String(repeating: "0", count: 64), "wrong checksum")
        let other = try zip(makeApp("other", version: "1.1.0", id: "com.example.other"))
        refuses(other.data, other.sha256, "another app")
        let old = try zip(makeApp("old", version: "1.0.5"))
        refuses(old.data, old.sha256, "another version than promised")
        let changed = try makeApp("changed", version: "1.1.0")
        try Data("x".utf8).write(to: changed.appending(path: "Contents/MacOS/extra"))
        let tampered = try zip(changed)
        refuses(tampered.data, tampered.sha256, "changed after signing")
        XCTAssertEqual(installedVersion(installed), "1.0.0")
    }

    /// An app signed by a developer is never replaced by one that is not.
    func testKeepsTheSigner() throws {
        let new = try makeApp("new", version: "1.1.0", id: "com.apple.calculator"), version = try XCTUnwrap(AppVersion("1.1.0"))
        XCTAssertThrowsError(try AppInstaller.check(new, version: version, against: URL(filePath: "/System/Applications/Calculator.app"))) { XCTAssertEqual($0 as? UpdateError, .otherSigner) }
    }

    /// Everything needed often is in the menu itself, the rest one level down.
    func testMenu() async throws {
        let menu = NSMenu(), offer = updater(tag: "v2.0.0")
        app.useUpdater(offer)
        defer { app.useUpdater(Updater(app: app, repository: nil)) }
        app.menuBar.menuNeedsUpdate(menu)
        let titles = menu.items.map(\.title)
        XCTAssertLessThanOrEqual(menu.items.filter { !$0.isSeparatorItem }.count, 13)
        XCTAssertTrue(titles.contains(String(localized: "Check for Updates…")))
        let more = try XCTUnwrap(menu.items.compactMap(\.submenu).first)
        let commands = Set((menu.items + more.items).compactMap { ($0.representedObject as? String).flatMap(ShortcutAction.init) })
        for action in ShortcutAction.allCases where ![.captureAllScreens, .stopRecording, .pauseRecording, .restartRecording, .discardRecording, .focusCards, .pinLast, .togglePins].contains(action) { XCTAssertTrue(commands.contains(action), action.rawValue) }
        await offer.check()
        app.menuBar.menuNeedsUpdate(menu)
        XCTAssertTrue(menu.items[0].title.contains("2.0.0"), "a new version comes first")
    }

    func testRunsFromADiskImageAreTemporary() {
        XCTAssertTrue(AppLocation.isTemporary(URL(filePath: "/private/var/folders/x/AppTranslocation/1/d/Kadraj.app")))
        XCTAssertFalse(AppLocation.isTemporary(folder))
        XCTAssertFalse(AppInstaller.canReplace(URL(filePath: "/System/Applications/Calculator.app")))
    }
}
