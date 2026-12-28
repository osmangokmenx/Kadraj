import CoreGraphics
import Foundation

public enum AfterCaptureAction: String, Codable, CaseIterable, Sendable { case showCard, copy, save, annotate, pin }
public enum ScreenCorner: String, Codable, CaseIterable, Sendable { case topLeft, topRight, bottomLeft, bottomRight }
public enum CardDisplay: String, Codable, CaseIterable, Sendable { case captured, pointer, primary }
public enum WindowBackdrop: String, Codable, CaseIterable, Sendable { case transparent, wallpaper, color, gradient }
public enum RecordingFormat: String, Codable, CaseIterable, Sendable { case mp4, gif }
public enum VideoCodecChoice: String, Codable, CaseIterable, Sendable { case hevc, h264 }
public enum ResolutionLimit: String, Codable, CaseIterable, Sendable {
    case native, uhd, qhd, fullHD, hd
    public var maxHeight: Int? {
        switch self {
        case .native: nil
        case .uhd: 2160
        case .qhd: 1440
        case .fullHD: 1080
        case .hd: 720
        }
    }
}
public enum VideoQuality: String, Codable, CaseIterable, Sendable { case compact, standard, high }
public enum KeystrokeMode: String, Codable, CaseIterable, Sendable { case off, shortcuts, all }
public enum PointerLook: String, Codable, CaseIterable, Sendable { case system, dot, hidden }
public enum WebcamShape: String, Codable, CaseIterable, Sendable { case circle, rounded, rectangle }

public struct GeneralSettings: Codable, Equatable, Sendable {
    public var showDockIcon = false
    public var showMenuBarIcon = true
    public var playSounds = true
    /// Asks the release page once a day.
    public var checksForUpdates = true
    /// Empty follows the system.
    public var language = ""
    public var saveFolderPath = ""
    public var filenameTemplate = FilenameTemplate.default
    public var nextCounter = 1
    public init() {}
}

public struct CaptureSettings: Codable, Equatable, Sendable {
    public var freezeScreen = true
    /// Off by default: it covers what is being selected. A new name, so the earlier default does not linger.
    public var showLoupe = false
    public var showCrosshair = true
    public var includeCursor = false
    public var hideDesktopIcons = false
    public var hideWidgets = false
    public var timerSeconds = 3
    public var windowShadow = true
    public var windowBackdrop = WindowBackdrop.transparent
    public var windowBackdropColor = RGBAColor(hex: 0xEDEFF3)
    public var windowBackdropGradient = "salt"
    public var windowPadding: Double = 32
    public var format = ImageFormat.png
    public var quality: Double = 0.9
    public var downscaleTo1x = false
    public var convertToSRGB = false
    public var colorFormat = ColorFormat.hex
    public var lastArea: RememberedArea?
    public init() {}
}

public struct RememberedArea: Codable, Equatable, Sendable {
    public var displayID: UInt32
    /// Display-local points.
    public var rect: CGRect
    public init(displayID: UInt32, rect: CGRect) {
        self.displayID = displayID
        self.rect = rect
    }
}

public struct AfterCaptureSettings: Codable, Equatable, Sendable {
    public var actions: Set<AfterCaptureAction> = [.showCard]
    public var recordingActions: Set<AfterCaptureAction> = [.showCard, .save]
    public var corner = ScreenCorner.bottomLeft
    public var display = CardDisplay.captured
    /// Seconds; 0 keeps cards open.
    public var autoClose: Double = 0
    public var cardScale: Double = 1
    public init() {}
}

public struct TextSettings: Codable, Equatable, Sendable {
    public var keepLineBreaks = true
    /// Empty detects the language.
    public var languages: [String] = []
    public var detectCodes = true
    public init() {}
}

public struct HistorySettings: Codable, Equatable, Sendable {
    public var enabled = true
    public var indexText = true
    public var retention = RetentionPolicy()
    public init() {}
}

public struct WebcamSettings: Codable, Equatable, Sendable {
    public var enabled = false
    public var deviceID = ""
    public var shape = WebcamShape.circle
    /// Fraction of the shorter output side.
    public var size: Double = 0.24
    /// Unit position of the centre.
    public var x: Double = 0.88
    public var y: Double = 0.84
    public var mirrored = true
    public init() {}
}

public struct RecordingSettings: Codable, Equatable, Sendable {
    public var format = RecordingFormat.mp4
    public var codec = VideoCodecChoice.hevc
    public var quality = VideoQuality.high
    public var framesPerSecond = 60
    public var resolution = ResolutionLimit.native
    public var countdown = 3
    public var systemAudio = true
    public var microphone = false
    public var microphoneID = ""
    public var separateTracks = false
    public var pointer = PointerLook.system
    public var pointerSize: Double = 1.25
    public var smoothPointer = true
    public var hideIdlePointer = false
    public var clickRipple = true
    public var clickPress = true
    public var clickColor = RGBAColor(hex: 0xF0482E)
    public var keystrokes = KeystrokeMode.off
    /// Unit position of the keystroke badge's centre.
    public var keystrokeX: Double = 0.5
    public var keystrokeY: Double = 0.92
    public var webcam = WebcamSettings()
    public var framing = false
    public var framingBackground = BackgroundStyle(fill: .gradient("strait"), padding: 40, cornerRadius: 12, shadow: 0.6)
    public var framingImagePath = ""
    public var gifFramesPerSecond = 15
    public var gifMaxWidth = 960
    /// Also stores the layers of a recording, so the pointer, clicks and camera can be changed later. More than doubles
    /// the disk use, which is why it is off at first.
    public var keepEditable = false
    public init() {}
}

public struct MeasureSettings: Codable, Equatable, Sendable {
    public var displayUnit = MeasureUnit.pixels
    /// Direction of the free space that is measured around the pointer.
    public var axis = MeasureAxis.horizontal
    /// Colour difference, out of 255, that counts as an edge.
    public var tolerance = 14
    public var snapsToEdges = true
    public init() {}
}

public struct EditorSettings: Codable, Equatable, Sendable {
    /// Styles are stored per tool, in points; the editor multiplies them by the picture's scale.
    public var styles: [String: AnnotationStyle] = [:]
    public var customColors: [RGBAColor] = []
    public var backgroundPresets: [BackgroundPreset] = []
    public var snapHighlighter = true
    public var showGuides = true
    /// Copying the finished picture also closes its window.
    public var closeAfterCopy = true
    public init() {}
}

public struct BackgroundPreset: Codable, Equatable, Sendable, Identifiable {
    public var id: UUID
    public var name: String
    public var style: BackgroundStyle
    public init(id: UUID = UUID(), name: String, style: BackgroundStyle) {
        self.id = id
        self.name = name
        self.style = style
    }
}

public struct AppSettings: Codable, Equatable, Sendable {
    public static let currentSchema = 2

    public var schemaVersion = AppSettings.currentSchema
    public var general = GeneralSettings()
    public var capture = CaptureSettings()
    public var afterCapture = AfterCaptureSettings()
    public var text = TextSettings()
    public var history = HistorySettings()
    public var recording = RecordingSettings()
    public var editor = EditorSettings()
    public var measure = MeasureSettings()
    public var videoExport = VideoExportOptions()
    public var shortcuts = ShortcutMap.defaults
    public var onboardingDone = false

    public init() {}

    public func encoded() throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        return try encoder.encode(self)
    }

    /// Copy for sharing: no folder paths, device IDs, screen positions or other machine-specific values.
    public func forExport() -> AppSettings {
        var copy = self
        copy.general.saveFolderPath = ""
        copy.capture.lastArea = nil
        copy.recording.microphoneID = ""
        copy.recording.webcam.deviceID = ""
        copy.recording.framingImagePath = ""
        if case .image = copy.recording.framingBackground.fill { copy.recording.framingBackground.fill = .gradient("strait") }
        copy.editor.backgroundPresets.removeAll { if case .image = $0.style.fill { true } else { false } }
        return copy
    }

    /// Reads any earlier version. Missing or damaged values fall back to defaults one by one.
    public static func decode(_ data: Data) throws -> AppSettings {
        guard var stored = try? JSONSerialization.jsonObject(with: data) as? [String: Any], stored["schemaVersion"] is Int || stored["general"] != nil else {
            throw KadrajError.settingsInvalid
        }
        let version = stored["schemaVersion"] as? Int ?? 1
        guard version <= currentSchema else { throw KadrajError.settingsTooNew(version: version) }
        if version < 2 { stored = migrateToV2(stored) }
        stored["schemaVersion"] = currentSchema

        let defaults = AppSettings()
        guard let base = try JSONSerialization.jsonObject(with: defaults.encoded()) as? [String: Any] else { throw KadrajError.settingsInvalid }
        func decode(_ object: [String: Any]) -> AppSettings? {
            guard let data = try? JSONSerialization.data(withJSONObject: object) else { return nil }
            return try? JSONDecoder().decode(AppSettings.self, from: data)
        }
        // Apply values one at a time so a single bad one only loses itself.
        var merged = base
        for (section, value) in stored {
            if let values = value as? [String: Any], section != "shortcuts", let original = merged[section] as? [String: Any] {
                var whole = merged
                whole[section] = original.merging(values) { $1 }
                if decode(whole) != nil {
                    merged = whole
                    continue
                }
                var current = original
                for (key, item) in values {
                    var attempt = current
                    attempt[key] = item
                    var trial = merged
                    trial[section] = attempt
                    if decode(trial) != nil { current = attempt }
                }
                merged[section] = current
            } else {
                var trial = merged
                trial[section] = value
                if decode(trial) != nil { merged = trial }
            }
        }
        guard var result = decode(merged) else { throw KadrajError.settingsInvalid }
        result.normalize()
        return result
    }

    /// Version 1 stored the after-capture choice as one string and the countdown under another name.
    private static func migrateToV2(_ old: [String: Any]) -> [String: Any] {
        var new = old
        if var after = new["afterCapture"] as? [String: Any], let single = after.removeValue(forKey: "action") as? String {
            after["actions"] = [single]
            new["afterCapture"] = after
        }
        if var recording = new["recording"] as? [String: Any], let seconds = recording.removeValue(forKey: "countdownSeconds") {
            recording["countdown"] = seconds
            new["recording"] = recording
        }
        return new
    }

    /// Brings values from hand-edited or imported files back into range.
    public mutating func normalize() {
        capture.timerSeconds = capture.timerSeconds.clamped(to: 1...600)
        capture.quality = capture.quality.clamped(to: 0.1...1)
        capture.windowPadding = capture.windowPadding.clamped(to: 0...400)
        if !ImageFormat.available.contains(capture.format) { capture.format = .png }
        afterCapture.autoClose = afterCapture.autoClose.clamped(to: 0...600)
        afterCapture.cardScale = afterCapture.cardScale.clamped(to: 0.75...1.5)
        history.retention.days = max(0, history.retention.days)
        history.retention.megabytes = max(0, history.retention.megabytes)
        if ![24, 30, 60, 120].contains(recording.framesPerSecond) { recording.framesPerSecond = 60 }
        recording.countdown = recording.countdown.clamped(to: 0...10)
        recording.pointerSize = recording.pointerSize.clamped(to: 0.75...3)
        recording.gifFramesPerSecond = recording.gifFramesPerSecond.clamped(to: 5...30)
        recording.gifMaxWidth = recording.gifMaxWidth.clamped(to: 240...1920)
        recording.webcam.size = recording.webcam.size.clamped(to: 0.1...0.5)
        recording.webcam.x = recording.webcam.x.clamped(to: 0...1)
        recording.webcam.y = recording.webcam.y.clamped(to: 0...1)
        recording.keystrokeX = recording.keystrokeX.clamped(to: 0...1)
        recording.keystrokeY = recording.keystrokeY.clamped(to: 0...1)
        measure.tolerance = measure.tolerance.clamped(to: EdgeDetector.tolerances)
        if ![24, 30, 60, 120].contains(videoExport.framesPerSecond) { videoExport.framesPerSecond = 60 }
        videoExport.gifFramesPerSecond = videoExport.gifFramesPerSecond.clamped(to: 5...30)
        videoExport.gifMaxWidth = videoExport.gifMaxWidth.clamped(to: 240...1920)
        general.nextCounter = max(1, general.nextCounter)
        if FilenameTemplate.sanitize(general.filenameTemplate).isEmpty { general.filenameTemplate = FilenameTemplate.default }
        // An import may bring clashes; the first action keeps the keys.
        for (_, actions) in shortcuts.duplicates { for action in actions.dropFirst() { shortcuts[action] = nil } }
    }
}
