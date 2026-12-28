import AppKit

/// Product identity, read from the bundle. `Config/Brand.xcconfig` is the only place that defines it.
nonisolated enum Brand {
    static let name = Bundle.main.object(forInfoDictionaryKey: "CFBundleDisplayName") as? String ?? "Kadraj"
    static let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "1.0"
    static let build = Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "1"
    static let bundleID = Bundle.main.bundleIdentifier ?? "io.github.kadraj.Kadraj"
    static let repository = (Bundle.main.object(forInfoDictionaryKey: "KDRepositoryURL") as? String).flatMap { $0.isEmpty ? nil : URL(string: $0) }

    /// Tests run inside the app, so they get their own folder, settings and pasteboard.
    static let isTesting = ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] != nil
    static let settingsSuite = isTesting ? "io.github.kadraj.tests" : UserDefaults.standard.string(forKey: "SettingsSuite")
    @MainActor static let pasteboard = isTesting ? NSPasteboard(name: .init("io.github.kadraj.tests")) : .general

    static let supportFolder: URL = {
        if isTesting { return FileManager.default.temporaryDirectory.appending(path: "KadrajTests-\(ProcessInfo.processInfo.processIdentifier)") }
        if let path = UserDefaults.standard.string(forKey: "SupportFolder") { return URL(fileURLWithPath: path) }
        return URL.applicationSupportDirectory.appending(path: "Kadraj")
    }()
    static var historyFolder: URL { supportFolder.appending(path: "History") }
    /// Edits of videos that are not in the history.
    static var videoProjectsFolder: URL { supportFolder.appending(path: "VideoProjects") }
    static var workFolder: URL { supportFolder.appending(path: "InProgress") }
    /// Files behind cards that are not kept in the history. Emptied on launch.
    static var sessionFolder: URL { supportFolder.appending(path: "Session") }
}
