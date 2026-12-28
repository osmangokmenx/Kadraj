import AVFoundation
import KadrajCore
import SwiftUI

/// What a recording contains. Everything here is remembered.
struct RecordSetupView: View {
    let app: AppController
    @Bindable var store: SettingsStore
    let overlay: SelectionOverlay
    @State private var cameras: [AVCaptureDevice] = []
    @State private var microphones: [AVCaptureDevice] = []

    private var recording: Binding<RecordingSettings> { $store.value.recording }
    private var value: RecordingSettings { store.value.recording }

    var body: some View {
        HStack(spacing: 2) {
            RecordSwitch(title: String(localized: "Mac Audio"), symbol: "speaker.wave.2", isOn: recording.systemAudio) { EmptyView() }
            RecordSwitch(title: String(localized: "Microphone"), symbol: "mic", isOn: recording.microphone, level: value.microphone ? app.recorder.microphoneLevel : nil) { microphoneMenu }
            RecordSwitch(title: String(localized: "Camera"), symbol: "web.camera", isOn: recording.webcam.enabled) { cameraMenu }
            RecordSwitch(title: String(localized: "Keys"), symbol: "keyboard", isOn: keys) { keysMenu }
            RecordSwitch(title: String(localized: "Pointer"), symbol: "cursorarrow", isOn: pointer) { pointerMenu }
            RecordSwitch(title: String(localized: "Frame"), symbol: "photo", isOn: recording.framing) { frameMenu }.disabled(overlay.model.recordSource == .screen)
            BarDivider()
            options
        }
        .onAppear {
            cameras = WebcamSource.devices
            microphones = MicrophoneSource.devices
        }
        .onChange(of: value.microphone) { changed(.microphone, value.microphone) }
        .onChange(of: value.webcam.enabled) { changed(.camera, value.webcam.enabled) }
        .onChange(of: value.microphoneID) { app.recorder.restartDevices() }
        .onChange(of: value.webcam.deviceID) { app.recorder.restartDevices() }
        .onChange(of: value) { overlay.refreshRecordLayout() }
    }

    /// Turning something on that is not allowed leads to the right place instead of failing later.
    private func changed(_ kind: Permissions.Kind, _ isOn: Bool) {
        app.permissions.refresh()
        if isOn, app.permissions[kind] == .denied {
            overlay.cancel()
            Task { await app.permissions.request(kind) }
        } else { app.recorder.refreshDevices() }
    }

    private var keys: Binding<Bool> {
        Binding { value.keystrokes != .off } set: { on in
            store.value.recording.keystrokes = on ? .shortcuts : .off
            guard on else { return }
            app.permissions.refresh()
            if app.permissions[.inputMonitoring] != .granted {
                overlay.cancel()
                Task { await app.permissions.request(.inputMonitoring) }
                Feedback.show(String(localized: "Allow Input Monitoring for \(Brand.name) to show keys, then start again."), symbol: "keyboard")
            }
        }
    }

    private var pointer: Binding<Bool> { Binding { value.pointer != .hidden } set: { store.value.recording.pointer = $0 ? .system : .hidden } }

    /// Everything that is set once and then left alone.
    private var options: some View {
        Menu {
            choice(String(localized: "Frame rate"), recording.framesPerSecond, [24, 30, 60, 120]) { String(localized: "\($0) fps") }
            choice(String(localized: "Resolution"), recording.resolution, ResolutionLimit.allCases) { $0.title }
            choice(String(localized: "Countdown"), recording.countdown, [0, 3, 5, 10]) { $0 == 0 ? String(localized: "No countdown") : String(localized: "\($0) seconds") }
            Divider()
            Menu("Microphone") { microphoneMenu }
            Menu("Camera") { cameraMenu }
            Menu("Keys") { keysMenu }
            Menu("Pointer") { pointerMenu }
            Menu("Frame") { frameMenu }
            Divider()
            Button("All Recording Settings") {
                overlay.cancel()
                app.openSettings(.recording)
            }
        } label: { TileLabel(title: String(localized: "Options"), symbol: "slider.horizontal.3") }
            .menuStyle(.button).buttonStyle(TileStyle()).menuIndicator(.hidden).fixedSize().help("Options")
    }

    private func choice<T: Hashable>(_ title: String, _ selection: Binding<T>, _ options: [T], label: @escaping (T) -> String) -> some View {
        Picker(title, selection: selection) { ForEach(options, id: \.self) { Text(label($0)).tag($0) } }.pickerStyle(.menu)
    }

    @ViewBuilder private var microphoneMenu: some View {
        Picker("Microphone", selection: recording.microphoneID) {
            Text("System Default").tag("")
            ForEach(microphones, id: \.uniqueID) { Text($0.localizedName).tag($0.uniqueID) }
        }.pickerStyle(.inline)
        Toggle("Save as Separate Tracks", isOn: recording.separateTracks)
    }

    @ViewBuilder private var cameraMenu: some View {
        Picker("Camera", selection: recording.webcam.deviceID) {
            Text("System Default").tag("")
            ForEach(cameras, id: \.uniqueID) { Text($0.localizedName).tag($0.uniqueID) }
        }.pickerStyle(.inline)
        Picker("Shape", selection: recording.webcam.shape) { ForEach(WebcamShape.allCases, id: \.self) { Text($0.title).tag($0) } }.pickerStyle(.inline)
        Picker("Size", selection: recording.webcam.size) {
            Text("Small").tag(0.16)
            Text("Medium").tag(0.24)
            Text("Large").tag(0.34)
        }.pickerStyle(.inline)
        Toggle("Mirror", isOn: recording.webcam.mirrored)
        Text("Drag the picture to move it")
    }

    @ViewBuilder private var keysMenu: some View {
        Picker("Keys", selection: recording.keystrokes) { ForEach(KeystrokeMode.allCases, id: \.self) { Text($0.title).tag($0) } }.pickerStyle(.inline)
        Text("Drag the badge to move it")
    }

    @ViewBuilder private var pointerMenu: some View {
        Picker("Pointer", selection: recording.pointer) { ForEach(PointerLook.allCases, id: \.self) { Text($0.title).tag($0) } }.pickerStyle(.inline)
        Picker("Size", selection: recording.pointerSize) {
            Text("Normal").tag(1.0)
            Text("Larger").tag(1.25)
            Text("Large").tag(1.75)
            Text("Huge").tag(2.5)
        }.pickerStyle(.inline)
        Divider()
        Toggle("Smooth Movement", isOn: recording.smoothPointer)
        Toggle("Hide When Idle", isOn: recording.hideIdlePointer)
        Toggle("Ripple on Click", isOn: recording.clickRipple)
        Toggle("Press Effect on Click", isOn: recording.clickPress)
    }

    @ViewBuilder private var frameMenu: some View {
        Picker("Background", selection: recording.framingBackground.fill) {
            ForEach(GradientSpec.library) { Text($0.title).tag(BackgroundFill.gradient($0.id)) }
        }.pickerStyle(.inline)
        Picker("Padding", selection: recording.framingBackground.padding) {
            Text("Small").tag(CGFloat(24))
            Text("Medium").tag(CGFloat(40))
            Text("Large").tag(CGFloat(72))
        }.pickerStyle(.inline)
    }
}

/// One thing that is part of the recording or not. Details are in its context menu and under Options.
struct RecordSwitch<Options: View>: View {
    let title: String
    let symbol: String
    @Binding var isOn: Bool
    var level: Float?
    @ViewBuilder var options: Options

    var body: some View {
        Button { isOn.toggle() } label: { TileLabel(title: title, symbol: symbol, isLit: isOn) }
            .buttonStyle(TileStyle(isOn: isOn))
            .overlay(alignment: .topTrailing) { if let level { LevelMeter(level: level, bars: 3).frame(width: 12, height: 9).padding(6).allowsHitTesting(false) } }
            .contextMenu { options }
            .help(isOn ? "\(title): on" : "\(title): off")
            .accessibilityLabel(title)
            .accessibilityValue(isOn ? "On" : "Off")
            .accessibilityAddTraits(.isToggle)
    }
}
