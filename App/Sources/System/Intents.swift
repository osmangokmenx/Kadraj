import AppIntents
import KadrajCore

enum CaptureModeOption: String, AppEnum {
    case allInOne, area, window, screen, scrolling, text, color, measure
    static let typeDisplayRepresentation: TypeDisplayRepresentation = "Capture Mode"
    static let caseDisplayRepresentations: [CaptureModeOption: DisplayRepresentation] = [
        .allInOne: "All-in-One", .area: "Area", .window: "Window", .screen: "Screen", .scrolling: "Scrolling", .text: "Text", .color: "Color", .measure: "Measure Pixels"
    ]

    var action: ShortcutAction {
        switch self {
        case .allInOne: .allInOne
        case .area: .captureArea
        case .window: .captureWindow
        case .screen: .captureScreen
        case .scrolling: .captureScrolling
        case .text: .recognizeText
        case .color: .pickColor
        case .measure: .measure
        }
    }
}

struct CaptureIntent: AppIntent {
    static let title: LocalizedStringResource = "Take a Screenshot"
    static let description = IntentDescription("Starts a capture in the chosen mode.")
    @Parameter(title: "Mode", default: .area) var mode: CaptureModeOption
    static var parameterSummary: some ParameterSummary { Summary("Capture \(\.$mode)") }

    @MainActor func perform() async throws -> some IntentResult {
        AppController.shared.run(mode.action)
        return .result()
    }
}

struct StartRecordingIntent: AppIntent {
    static let title: LocalizedStringResource = "Record the Screen"
    static let description = IntentDescription("Opens the recording options.")

    @MainActor func perform() async throws -> some IntentResult {
        if !AppController.shared.recorder.isActive { AppController.shared.recorder.begin() }
        return .result()
    }
}

struct StopRecordingIntent: AppIntent {
    static let title: LocalizedStringResource = "Stop the Recording"
    static let description = IntentDescription("Stops and saves the current recording.")

    @MainActor func perform() async throws -> some IntentResult {
        AppController.shared.recorder.stop()
        return .result()
    }
}

struct OpenHistoryIntent: AppIntent {
    static let title: LocalizedStringResource = "Open Capture History"
    static let description = IntentDescription("Shows earlier screenshots and recordings.")

    @MainActor func perform() async throws -> some IntentResult {
        AppController.shared.windows.showHistory()
        return .result()
    }
}
