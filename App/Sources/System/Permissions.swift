import AppKit
import AVFoundation
import Observation

@Observable
final class Permissions {
    enum Kind: String, CaseIterable, Identifiable {
        case screen, microphone, camera, accessibility, inputMonitoring
        var id: String { rawValue }
    }

    enum Status { case granted, notAsked, denied }

    private(set) var statuses: [Kind: Status] = [:]
    /// Screen Recording was requested in this run. macOS applies the choice after a relaunch.
    private(set) var screenRequested = false

    init() { refresh() }

    subscript(kind: Kind) -> Status { statuses[kind] ?? .notAsked }

    func refresh() {
        func media(_ type: AVMediaType) -> Status {
            switch AVCaptureDevice.authorizationStatus(for: type) {
            case .authorized: .granted
            case .notDetermined: .notAsked
            default: .denied
            }
        }
        let fresh: [Kind: Status] = [
            .screen: CGPreflightScreenCaptureAccess() ? .granted : UserDefaults.standard.bool(forKey: "askedScreen") ? .denied : .notAsked,
            .microphone: media(.audio), .camera: media(.video),
            .accessibility: CGPreflightPostEventAccess() ? .granted : UserDefaults.standard.bool(forKey: "askedPost") ? .denied : .notAsked,
            .inputMonitoring: CGPreflightListenEventAccess() ? .granted : UserDefaults.standard.bool(forKey: "askedListen") ? .denied : .notAsked
        ]
        if fresh != statuses { statuses = fresh }
    }

    /// Shows the system prompt the first time, System Settings afterwards.
    func request(_ kind: Kind) async {
        if self[kind] == .denied {
            openSettings(kind)
            return
        }
        switch kind {
        case .screen:
            UserDefaults.standard.set(true, forKey: "askedScreen")
            screenRequested = true
            _ = CGRequestScreenCaptureAccess()
        case .microphone: _ = await AVCaptureDevice.requestAccess(for: .audio)
        case .camera: _ = await AVCaptureDevice.requestAccess(for: .video)
        case .accessibility:
            UserDefaults.standard.set(true, forKey: "askedPost")
            _ = CGRequestPostEventAccess()
        case .inputMonitoring:
            UserDefaults.standard.set(true, forKey: "askedListen")
            _ = CGRequestListenEventAccess()
        }
        refresh()
    }

    func openSettings(_ kind: Kind) {
        let pane = switch kind {
        case .screen: "Privacy_ScreenCapture"
        case .microphone: "Privacy_Microphone"
        case .camera: "Privacy_Camera"
        case .accessibility: "Privacy_Accessibility"
        case .inputMonitoring: "Privacy_ListenEvent"
        }
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?\(pane)") { NSWorkspace.shared.open(url) }
    }
}

extension Permissions.Kind {
    var title: String {
        switch self {
        case .screen: String(localized: "Screen Recording")
        case .microphone: String(localized: "Microphone")
        case .camera: String(localized: "Camera")
        case .accessibility: String(localized: "Accessibility")
        case .inputMonitoring: String(localized: "Input Monitoring")
        }
    }

    var reason: String {
        switch self {
        case .screen: String(localized: "Required. Lets \(Brand.name) see the screen so it can capture and record it.")
        case .microphone: String(localized: "Only for recordings with your voice.")
        case .camera: String(localized: "Only for recordings that show your camera.")
        case .accessibility: String(localized: "Only for automatic scrolling in scrolling captures.")
        case .inputMonitoring: String(localized: "Only for showing the keys you press in recordings.")
        }
    }

    var symbol: String {
        switch self {
        case .screen: "rectangle.dashed.badge.record"
        case .microphone: "mic"
        case .camera: "web.camera"
        case .accessibility: "accessibility"
        case .inputMonitoring: "keyboard"
        }
    }
}
