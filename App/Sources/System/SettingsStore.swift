import AppKit
import KadrajCore
import Observation

/// The one place that reads and writes settings.
@Observable
final class SettingsStore {
    static let key = "settings"

    var value: AppSettings {
        didSet {
            guard value != oldValue else { return }
            scheduleSave()
            for observer in observers { observer(oldValue, value) }
        }
    }

    @ObservationIgnored private let defaults: UserDefaults
    @ObservationIgnored private var observers: [(AppSettings, AppSettings) -> Void] = []
    @ObservationIgnored private var pendingSave: Task<Void, Never>?

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        value = defaults.data(forKey: Self.key).flatMap { try? AppSettings.decode($0) } ?? AppSettings()
    }

    func observe(_ change: @escaping (AppSettings, AppSettings) -> Void) { observers.append(change) }

    /// Sliders change settings many times a second, so writes are gathered.
    private func scheduleSave() {
        pendingSave?.cancel()
        pendingSave = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(300))
            guard !Task.isCancelled else { return }
            self?.save()
        }
    }

    func save() {
        pendingSave?.cancel()
        if let data = try? value.encoded() { defaults.set(data, forKey: Self.key) }
    }

    func reset() {
        var fresh = AppSettings()
        fresh.onboardingDone = value.onboardingDone
        value = fresh
    }

    /// Keeps values that only make sense on this Mac.
    func importSettings(_ data: Data) throws {
        var imported = try AppSettings.decode(data)
        imported.general.saveFolderPath = value.general.saveFolderPath
        imported.general.nextCounter = value.general.nextCounter
        imported.capture.lastArea = value.capture.lastArea
        imported.recording.microphoneID = value.recording.microphoneID
        imported.recording.webcam.deviceID = value.recording.webcam.deviceID
        imported.recording.framingImagePath = value.recording.framingImagePath
        imported.onboardingDone = value.onboardingDone
        value = imported
    }

    var saveFolder: URL {
        let path = value.general.saveFolderPath
        return path.isEmpty ? URL.picturesDirectory.appending(path: Brand.name) : URL(fileURLWithPath: path)
    }
}
