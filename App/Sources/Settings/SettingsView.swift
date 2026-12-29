import KadrajCore
import SwiftUI

enum SettingsTab: String, CaseIterable, Identifiable {
    case general, capture, afterCapture, recording, shortcuts, text, history, permissions, about
    var id: String { rawValue }

    var title: String {
        switch self {
        case .general: String(localized: "General")
        case .capture: String(localized: "Screenshots")
        case .afterCapture: String(localized: "After Capture")
        case .recording: String(localized: "Recording")
        case .shortcuts: String(localized: "Shortcuts")
        case .text: String(localized: "Text Recognition")
        case .history: String(localized: "History")
        case .permissions: String(localized: "Permissions")
        case .about: String(localized: "About")
        }
    }

    var symbol: String {
        switch self {
        case .general: "gearshape"
        case .capture: "camera.viewfinder"
        case .afterCapture: "rectangle.stack"
        case .recording: "record.circle"
        case .shortcuts: "command"
        case .text: "text.viewfinder"
        case .history: "clock"
        case .permissions: "hand.raised"
        case .about: "info.circle"
        }
    }
}

@Observable final class SettingsRoute { var tab = SettingsTab.general }

struct SettingsView: View {
    let app: AppController
    @Bindable var store: SettingsStore
    @Bindable var route: SettingsRoute
    @State private var isScrolled = false

    var body: some View {
        HStack(spacing: 0) {
            SettingsSidebar(route: route)
            // The title has its own place above the page, so rows never scroll through it.
            VStack(spacing: 0) {
                if route.tab != .about {
                    Text(route.tab.title).font(.system(size: 22, weight: .bold)).frame(maxWidth: .infinity, alignment: .leading).padding(.horizontal, 28).padding(.bottom, DS.Space.s)
                    Divider().opacity(isScrolled ? 1 : 0)
                }
                page
                    .formStyle(.grouped)
                    .scrollContentBackground(.hidden)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                    .onScrollGeometryChange(for: Bool.self) { $0.contentOffset.y + $0.contentInsets.top > 4 } action: { isScrolled = $1 }
                    .clipped()
            }
            .withoutTopScrollEffect()
            .onChange(of: route.tab) { isScrolled = false }
            .background(Color.chrome.ignoresSafeArea())
        }
    }

    @ViewBuilder private var page: some View {
        switch route.tab {
        case .general: GeneralSettingsView(app: app, store: store)
        case .capture: CaptureSettingsView(store: store)
        case .afterCapture: AfterCaptureSettingsView(store: store)
        case .recording: RecordingSettingsView(app: app, store: store)
        case .shortcuts: ShortcutSettingsView(app: app, store: store)
        case .text: TextSettingsView(store: store)
        case .history: HistorySettingsView(app: app, store: store)
        case .permissions: PermissionSettingsView(permissions: app.permissions)
        case .about: AboutView(app: app, store: store)
        }
    }
}

/// The sections. The mark slides to the chosen one, and the arrow keys move it.
private struct SettingsSidebar: View {
    @Bindable var route: SettingsRoute
    @Namespace private var selection
    @State private var hovered: SettingsTab?
    private let shape = RoundedRectangle(cornerRadius: 8, style: .continuous)

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            ForEach(SettingsTab.allCases) { tab in
                let isSelected = route.tab == tab
                Button { route.tab = tab } label: {
                    HStack(spacing: 9) {
                        Image(systemName: tab.symbol).font(.system(size: 14, weight: .medium)).symbolVariant(isSelected && tab != .shortcuts ? .fill : .none).frame(width: 22)
                        Text(tab.title).font(.system(size: 13, weight: isSelected ? .semibold : .medium)).lineLimit(1)
                        Spacer(minLength: 0)
                    }
                    .foregroundStyle(isSelected ? Color.white : .primary)
                    .padding(.horizontal, 8).frame(height: 32)
                    .background { if isSelected { SelectionPlate(shape: shape, group: selection) } else if hovered == tab { shape.fill(Color.primary.opacity(0.07)) } }
                    .contentShape(shape)
                }
                .buttonStyle(.plain)
                .onHover { hovered = $0 ? tab : hovered == tab ? nil : hovered }
                .accessibilityAddTraits(isSelected ? .isSelected : [])
            }
            Spacer(minLength: 0)
        }
        .animation(DS.Motion.slide, value: route.tab)
        .animation(DS.Motion.fade, value: hovered)
        .padding(.horizontal, 10).padding(.top, DS.Space.s)
        // Fixed, so the longest Turkish label always fits.
        .frame(width: 212)
        .frame(maxHeight: .infinity)
        .background(Color.stage.opacity(0.55).ignoresSafeArea())
        .focusable().focusEffectDisabled()
        .onMoveCommand { direction in
            let tabs = SettingsTab.allCases, index = tabs.firstIndex(of: route.tab) ?? 0
            if direction == .up, index > 0 { route.tab = tabs[index - 1] }
            if direction == .down, index < tabs.count - 1 { route.tab = tabs[index + 1] }
        }
    }
}

// MARK: - General

struct GeneralSettingsView: View {
    let app: AppController
    @Bindable var store: SettingsStore
    @State private var loginItem = LoginItem.isEnabled
    @State private var loginError: String?
    @State private var confirmsReset = false
    @State private var isCrowdedOut = false
    @State private var importError: String?

    var body: some View {
        Form {
            Section {
                Toggle("Open at login", isOn: Binding { loginItem } set: { value in
                    loginError = LoginItem.set(value)
                    loginItem = LoginItem.isEnabled
                })
                if LoginItem.needsApproval { note("Approve \(Brand.name) in System Settings under General, Login Items.", symbol: "exclamationmark.triangle") }
                if let loginError { note(verbatim: loginError, symbol: "exclamationmark.triangle") }
                Toggle("Show in the menu bar", isOn: $store.value.general.showMenuBarIcon)
                if !store.value.general.showMenuBarIcon { note("Open \(Brand.name) again from Finder or Spotlight to get back here.", symbol: "info.circle") }
                if store.value.general.showMenuBarIcon, isCrowdedOut {
                    HStack {
                        note("The menu bar is full, so the icon is hidden.", symbol: "exclamationmark.triangle")
                        Spacer()
                        Button("Bring It Back") {
                            app.menuBar.bringIntoView()
                            Task {
                                try? await Task.sleep(for: .seconds(1))
                                isCrowdedOut = app.menuBar.isCrowdedOut
                            }
                        }
                    }
                }
                Toggle("Always show in the Dock", isOn: $store.value.general.showDockIcon)
                Toggle("Play sounds", isOn: $store.value.general.playSounds)
                Picker("Language", selection: $store.value.general.language) {
                    Text("Same as macOS").tag("")
                    Text(verbatim: "English").tag("en")
                    Text(verbatim: "Türkçe").tag("tr")
                }
                if store.value.general.language != Self.languageAtLaunch {
                    HStack {
                        note("The language changes after a restart.", symbol: "globe")
                        Spacer()
                        Button("Restart Now") {
                            store.save()
                            AppRestart.now()
                        }
                    }
                }
            }
            Section("Files") {
                LabeledContent("Save to") {
                    HStack {
                        Text(verbatim: store.saveFolder.path(percentEncoded: false).replacingOccurrences(of: NSHomeDirectory(), with: "~")).lineLimit(1).truncationMode(.middle).foregroundStyle(.secondary)
                        Button("Choose…", action: chooseFolder)
                    }
                }
                FilenameTemplateField(store: store)
            }
            Section("Settings File") {
                LabeledContent("Move your settings to another Mac") {
                    HStack {
                        Button("Import…", action: importSettings)
                        Button("Export…", action: exportSettings)
                    }
                }
                if let importError { note(verbatim: importError, symbol: "exclamationmark.triangle") }
                Button("Reset All Settings…", role: .destructive) { confirmsReset = true }
                    .confirmationDialog("Reset all settings?", isPresented: $confirmsReset) {
                        Button("Reset", role: .destructive) { store.reset() }
                    } message: { Text("Shortcuts, styles and presets return to their defaults. Your captures stay.") }
            }
        }
        .onAppear {
            loginItem = LoginItem.isEnabled
            isCrowdedOut = app.menuBar.isCrowdedOut
        }
    }

    static let languageAtLaunch = AppController.shared.settings.value.general.language

    private func chooseFolder() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.canCreateDirectories = true
        panel.directoryURL = store.saveFolder
        if panel.runModal() == .OK, let url = panel.url { store.value.general.saveFolderPath = url.path(percentEncoded: false) }
    }

    private func exportSettings() {
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.json]
        panel.nameFieldStringValue = "\(Brand.name) Settings.json"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do {
            try store.value.forExport().encoded().write(to: url, options: .atomic)
            importError = nil
        } catch { importError = ErrorText.message(error) }
    }

    private func importSettings() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.json]
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do {
            try store.importSettings(Data(contentsOf: url))
            importError = nil
            Feedback.show(String(localized: "Settings imported"))
        } catch { importError = ErrorText.message(error) }
    }
}

@MainActor func note(_ text: LocalizedStringKey, symbol: String = "info.circle") -> some View {
    Label { Text(text).fixedSize(horizontal: false, vertical: true) } icon: { Image(systemName: symbol) }.font(.callout).foregroundStyle(.secondary)
}

@MainActor func note(verbatim text: String, symbol: String) -> some View {
    Label { Text(verbatim: text).fixedSize(horizontal: false, vertical: true) } icon: { Image(systemName: symbol) }.font(.callout).foregroundStyle(.secondary)
}

struct FilenameTemplateField: View {
    @Bindable var store: SettingsStore

    private var preview: String {
        FilenameTemplate.render(store.value.general.filenameTemplate, context: FilenameContext(
            kind: String(localized: "Screenshot"), app: "Safari", title: String(localized: "Start Page"), width: 1440, height: 900, counter: store.value.general.nextCounter
        )) + "." + store.value.capture.format.fileExtension
    }

    var body: some View {
        let unknown = FilenameTemplate.unknownTokens(in: store.value.general.filenameTemplate)
        VStack(alignment: .leading, spacing: 6) {
            LabeledContent("File name") {
                HStack {
                    TextField("File name", text: $store.value.general.filenameTemplate, prompt: Text(verbatim: FilenameTemplate.default)).labelsHidden().textFieldStyle(.roundedBorder).frame(minWidth: 200)
                    Menu("Insert") {
                        ForEach(FilenameTemplate.tokens, id: \.self) { token in Button(Self.title(token)) { store.value.general.filenameTemplate += "{\(token)}" } }
                        Divider()
                        Button("Restore Default") { store.value.general.filenameTemplate = FilenameTemplate.default }
                    }.fixedSize()
                }
            }
            if let bad = unknown.first {
                note("{\(bad)} is not a known placeholder.", symbol: "exclamationmark.triangle")
            } else {
                Text(verbatim: preview).font(.callout).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
            }
        }
    }

    static func title(_ token: String) -> String {
        switch token {
        case "type": String(localized: "Capture Type")
        case "date": String(localized: "Date")
        case "time": String(localized: "Time")
        case "year": String(localized: "Year")
        case "month": String(localized: "Month")
        case "day": String(localized: "Day")
        case "hour": String(localized: "Hour")
        case "minute": String(localized: "Minute")
        case "second": String(localized: "Second")
        case "app": String(localized: "App Name")
        case "title": String(localized: "Window Title")
        case "width": String(localized: "Width")
        case "height": String(localized: "Height")
        case "counter": String(localized: "Counter")
        default: token
        }
    }
}

// MARK: - Screenshots

struct CaptureSettingsView: View {
    @Bindable var store: SettingsStore

    var body: some View {
        Form {
            Section("Selecting") {
                Toggle("Freeze the screen while selecting", isOn: $store.value.capture.freezeScreen)
                Toggle("Show the magnifier", isOn: $store.value.capture.showLoupe)
                Toggle("Show crosshair lines", isOn: $store.value.capture.showCrosshair)
                Picker("Color format", selection: $store.value.capture.colorFormat) { ForEach(ColorFormat.allCases, id: \.self) { Text($0.title).tag($0) } }
                LabeledContent("Timer") {
                    HStack {
                        Text("\(store.value.capture.timerSeconds) seconds").monospacedDigit()
                        Stepper("Timer", value: $store.value.capture.timerSeconds, in: 1...600).labelsHidden()
                    }
                }
            }
            Section {
                Toggle("Include the pointer", isOn: $store.value.capture.includeCursor)
                Toggle("Hide desktop icons", isOn: $store.value.capture.hideDesktopIcons)
                Toggle("Hide widgets", isOn: $store.value.capture.hideWidgets)
            } header: { Text("In the Picture") } footer: { Text("Icons and widgets are only left out of the picture. Your desktop does not change.") }
            Section("Windows") {
                Picker("Behind the window", selection: $store.value.capture.windowBackdrop) { ForEach(WindowBackdrop.allCases, id: \.self) { Text($0.title).tag($0) } }
                if store.value.capture.windowBackdrop == .color { LabeledContent("Color") { SwatchPicker(selection: $store.value.capture.windowBackdropColor) } }
                if store.value.capture.windowBackdrop == .gradient {
                    Picker("Gradient", selection: $store.value.capture.windowBackdropGradient) { ForEach(GradientSpec.library) { Text($0.title).tag($0.id) } }
                }
                if store.value.capture.windowBackdrop != .transparent {
                    LabeledContent("Padding") {
                        HStack {
                            Slider(value: $store.value.capture.windowPadding, in: 0...160).frame(width: 180)
                            Text(verbatim: "\(Int(store.value.capture.windowPadding))").monospacedDigit().frame(width: 34, alignment: .trailing)
                        }
                    }
                }
                Toggle("Add a shadow", isOn: $store.value.capture.windowShadow)
            }
            Section("File") {
                Picker("Format", selection: $store.value.capture.format) { ForEach(ImageFormat.available, id: \.self) { Text($0.title).tag($0) } }
                if store.value.capture.format.isLossy {
                    LabeledContent("Quality") {
                        HStack {
                            Slider(value: $store.value.capture.quality, in: 0.3...1).frame(width: 180)
                            Text(store.value.capture.quality, format: .percent.precision(.fractionLength(0))).monospacedDigit().frame(width: 44, alignment: .trailing)
                        }
                    }
                }
                Toggle("Reduce Retina pictures to half size", isOn: $store.value.capture.downscaleTo1x)
                Toggle("Convert colors to sRGB", isOn: $store.value.capture.convertToSRGB)
            }
        }
    }
}

// MARK: - After capture

struct AfterCaptureSettingsView: View {
    @Bindable var store: SettingsStore

    private func toggle(_ action: AfterCaptureAction, _ path: WritableKeyPath<AfterCaptureSettings, Set<AfterCaptureAction>>) -> some View {
        Toggle(action.title, isOn: Binding { store.value.afterCapture[keyPath: path].contains(action) } set: { on in
            if on { store.value.afterCapture[keyPath: path].insert(action) } else { store.value.afterCapture[keyPath: path].remove(action) }
        })
    }

    var body: some View {
        Form {
            Section("After a Screenshot") { ForEach(AfterCaptureAction.allCases, id: \.self) { toggle($0, \.actions) } }
            Section("Editor") { Toggle("Close the editor after copying", isOn: $store.value.editor.closeAfterCopy) }
            Section("After a Recording") { ForEach([AfterCaptureAction.showCard, .copy, .save], id: \.self) { toggle($0, \.recordingActions) } }
            Section("Cards") {
                Picker("Corner", selection: $store.value.afterCapture.corner) { ForEach(ScreenCorner.allCases, id: \.self) { Text($0.title).tag($0) } }
                Picker("Display", selection: $store.value.afterCapture.display) { ForEach(CardDisplay.allCases, id: \.self) { Text($0.title).tag($0) } }
                Picker("Close automatically", selection: $store.value.afterCapture.autoClose) {
                    Text("Never").tag(0.0)
                    ForEach([5.0, 10, 20, 30, 60], id: \.self) { Text("After \(Int($0)) seconds").tag($0) }
                }
                Picker("Size", selection: $store.value.afterCapture.cardScale) {
                    Text("Small").tag(0.85)
                    Text("Medium").tag(1.0)
                    Text("Large").tag(1.25)
                }
                note("Pointing at a card pauses the timer. Swipe a card sideways to put it away.")
            }
        }
    }
}

// MARK: - Recording

struct RecordingSettingsView: View {
    let app: AppController
    @Bindable var store: SettingsStore

    private var value: RecordingSettings { store.value.recording }

    var body: some View {
        Form {
            Section("Video") {
                Picker("Format", selection: $store.value.recording.format) {
                    Text("Video (MP4)").tag(RecordingFormat.mp4)
                    Text("GIF").tag(RecordingFormat.gif)
                }
                Picker("Codec", selection: $store.value.recording.codec) {
                    Text("HEVC, smaller files").tag(VideoCodecChoice.hevc)
                    Text("H.264, plays everywhere").tag(VideoCodecChoice.h264)
                }
                Picker("Quality", selection: $store.value.recording.quality) { ForEach(VideoQuality.allCases, id: \.self) { Text($0.title).tag($0) } }
                Picker("Frame rate", selection: $store.value.recording.framesPerSecond) { ForEach([24, 30, 60, 120], id: \.self) { Text("\($0) fps").tag($0) } }
                Picker("Resolution", selection: $store.value.recording.resolution) { ForEach(ResolutionLimit.allCases, id: \.self) { Text($0.title).tag($0) } }
                if value.format == .gif {
                    Picker("GIF frame rate", selection: $store.value.recording.gifFramesPerSecond) { ForEach([10, 15, 20, 25], id: \.self) { Text("\($0) fps").tag($0) } }
                    Picker("GIF width", selection: $store.value.recording.gifMaxWidth) { ForEach([480, 720, 960, 1280], id: \.self) { Text("\($0) pixels").tag($0) } }
                }
                Picker("Countdown", selection: $store.value.recording.countdown) {
                    Text("Off").tag(0)
                    ForEach([3, 5, 10], id: \.self) { Text("\($0) seconds").tag($0) }
                }
            }
            Section("Sound") {
                Toggle("Record the Mac's sound", isOn: $store.value.recording.systemAudio)
                Toggle("Record the microphone", isOn: $store.value.recording.microphone)
                Toggle("Save sound as separate tracks", isOn: $store.value.recording.separateTracks)
            }
            Section("Pointer and Clicks") {
                Picker("Pointer", selection: $store.value.recording.pointer) { ForEach(PointerLook.allCases, id: \.self) { Text($0.title).tag($0) } }
                if value.pointer != .hidden {
                    LabeledContent("Size") {
                        HStack {
                            Slider(value: $store.value.recording.pointerSize, in: 0.75...3).frame(width: 180)
                            Text(value.pointerSize, format: .number.precision(.fractionLength(2))).monospacedDigit().frame(width: 40, alignment: .trailing)
                        }
                    }
                    Toggle("Smooth movement", isOn: $store.value.recording.smoothPointer)
                    Toggle("Hide when idle", isOn: $store.value.recording.hideIdlePointer)
                    Toggle("Press effect on click", isOn: $store.value.recording.clickPress)
                }
                Toggle("Ripple on click", isOn: $store.value.recording.clickRipple)
                LabeledContent("Color") { SwatchPicker(selection: $store.value.recording.clickColor) }
            }
            Section {
                Picker("Show keys", selection: $store.value.recording.keystrokes) { ForEach(KeystrokeMode.allCases, id: \.self) { Text($0.title).tag($0) } }
                if value.keystrokes != .off, app.permissions[.inputMonitoring] != .granted {
                    HStack {
                        note("Needs Input Monitoring access.", symbol: "exclamationmark.triangle")
                        Spacer()
                        Button("Allow…") { Task { await app.permissions.request(.inputMonitoring) } }
                    }
                }
            } header: { Text("Keys") } footer: { Text("Keys are drawn into the video. They are stored separately only when recordings are kept editable. Nothing is read while a password field is active.") }
            Section("Frame") {
                Toggle("Place areas and windows on a background", isOn: $store.value.recording.framing)
                if value.framing { FramingSettings(store: store) }
            }
            Section {
                Toggle("Keep recordings editable", isOn: $store.value.recording.keepEditable).disabled(!store.value.history.enabled)
                if !store.value.history.enabled { note("Needs the history, because the extra data is kept there.", symbol: "clock") }
            } header: { Text("Editing") } footer: {
                Text("Also stores the plain picture, pointer, clicks, sound and camera separately, so you can change how they look later. Takes about 140 MB more per minute of a full Retina screen. Without it you can still cut, zoom, crop and frame every recording.")
            }
            Section {
                HStack {
                    note("Turn on Do Not Disturb so notifications stay out of your recording.", symbol: "moon")
                    Spacer()
                    Button("Focus Settings…") { if let url = URL(string: "x-apple.systempreferences:com.apple.Focus-Settings.extension") { NSWorkspace.shared.open(url) } }
                }
            }
        }
        .onAppear { app.permissions.refresh() }
    }
}

private struct FramingSettings: View {
    @Bindable var store: SettingsStore
    private var fill: Binding<BackgroundFill> { $store.value.recording.framingBackground.fill }

    var body: some View {
        LabeledContent("Background") {
            LazyVGrid(columns: Array(repeating: GridItem(.fixed(38), spacing: 6), count: 7), alignment: .trailing, spacing: 6) {
                ForEach(GradientSpec.library) { spec in
                    let selected = fill.wrappedValue == .gradient(spec.id)
                    Button { fill.wrappedValue = .gradient(spec.id) } label: {
                        GradientSwatch(id: spec.id).frame(width: 34, height: 26).clipShape(RoundedRectangle(cornerRadius: 6))
                            .padding(2).overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(Color.accent, lineWidth: 2).opacity(selected ? 1 : 0))
                    }.buttonStyle(.plain).help(spec.title).accessibilityLabel(spec.title).accessibilityAddTraits(selected ? .isSelected : [])
                }
            }.fixedSize()
        }
        LabeledContent("Other") {
            HStack {
                ColorPicker("Solid color", selection: Binding {
                    if case .solid(let color) = fill.wrappedValue { Color(color) } else { .gray }
                } set: { fill.wrappedValue = .solid(RGBAColor(NSColor($0).usingColorSpace(.sRGB)?.cgColor ?? .black)) }).labelsHidden()
                Button("Choose Image…") {
                    let panel = NSOpenPanel()
                    panel.allowedContentTypes = [.image]
                    if panel.runModal() == .OK, let url = panel.url {
                        store.value.recording.framingImagePath = url.path(percentEncoded: false)
                        fill.wrappedValue = .image(UUID())
                    }
                }
            }
        }
        if case .image = fill.wrappedValue { Text(verbatim: URL(fileURLWithPath: store.value.recording.framingImagePath).lastPathComponent).foregroundStyle(.secondary) }
        slider("Padding", $store.value.recording.framingBackground.padding, 0...160)
        slider("Corners", $store.value.recording.framingBackground.cornerRadius, 0...40)
        slider("Shadow", $store.value.recording.framingBackground.shadow, 0...1)
    }

    private func slider(_ title: LocalizedStringKey, _ value: Binding<CGFloat>, _ range: ClosedRange<CGFloat>) -> some View {
        LabeledContent(title) { Slider(value: value, in: range).frame(width: 220) }
    }
}

// MARK: - Text

struct TextSettingsView: View {
    @Bindable var store: SettingsStore
    private let languages = TextRecognizer.supportedLanguages()

    var body: some View {
        Form {
            Section {
                Toggle("Keep line breaks", isOn: $store.value.text.keepLineBreaks)
                Toggle("Read QR codes and barcodes", isOn: $store.value.text.detectCodes)
            }
            Section {
                Toggle("Detect the language", isOn: Binding { store.value.text.languages.isEmpty } set: { store.value.text.languages = $0 ? [] : ["tr-TR", "en-US"].filter(languages.contains) })
                if !store.value.text.languages.isEmpty {
                    ForEach(languages, id: \.self) { code in
                        Toggle(Locale.current.localizedString(forIdentifier: code) ?? code, isOn: Binding { store.value.text.languages.contains(code) } set: { on in
                            if on { store.value.text.languages.append(code) } else if store.value.text.languages.count > 1 { store.value.text.languages.removeAll { $0 == code } }
                        })
                    }
                }
            } header: { Text("Languages") } footer: { Text("Text is recognized on this Mac. Pictures are never sent anywhere.") }
        }
    }
}

// MARK: - History

struct HistorySettingsView: View {
    let app: AppController
    @Bindable var store: SettingsStore
    @State private var usage: (count: Int, bytes: Int64) = (0, 0)
    @State private var confirmsClear = false

    var body: some View {
        Form {
            Section {
                Toggle("Keep a history", isOn: $store.value.history.enabled)
                if !store.value.history.enabled { note("New captures are only kept while their card is open. Earlier ones stay until you clear them.", symbol: "eye.slash") }
                Toggle("Make text in pictures searchable", isOn: $store.value.history.indexText).disabled(!store.value.history.enabled)
            } footer: { Text("The history stays on this Mac.") }
            Section("Limits") {
                Picker("Keep for", selection: $store.value.history.retention.days) {
                    ForEach([1, 7, 30, 90, 365], id: \.self) { Text("\($0) days").tag($0) }
                    Text("Forever").tag(0)
                }
                Picker("Use at most", selection: $store.value.history.retention.megabytes) {
                    ForEach([512, 1024, 2048, 5120, 10_240, 51_200], id: \.self) { Text(Int64($0) << 20, format: .byteCount(style: .memory)).tag($0) }
                    Text("No limit").tag(0)
                }
            }
            Section {
                LabeledContent("Stored now") { Text("\(usage.count) items, \(usage.bytes.formatted(.byteCount(style: .file)))") }
                HStack {
                    Button("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting([Brand.historyFolder]) }
                    Spacer()
                    Button("Clear History…", role: .destructive) { confirmsClear = true }.disabled(usage.count == 0)
                }
                .confirmationDialog("Delete the whole history?", isPresented: $confirmsClear) {
                    Button("Delete All", role: .destructive) {
                        Task {
                            do { try await app.library.deleteAll() } catch { Feedback.showError(error) }
                            app.library.onChange()
                            await refresh()
                        }
                    }
                } message: { Text("This cannot be undone. Files you saved elsewhere stay.") }
            }
        }
        .task { await refresh() }
    }

    private func refresh() async { usage = (try? await app.library.store?.usage()) ?? (0, 0) }
}

// MARK: - Permissions

struct PermissionSettingsView: View {
    let permissions: Permissions

    var body: some View {
        Form {
            Section { ForEach(Permissions.Kind.allCases) { PermissionRow(permissions: permissions, kind: $0) } } footer: {
                Text("\(Brand.name) asks for each permission only when you use the feature that needs it.")
            }
        }
        .task {
            while !Task.isCancelled {
                permissions.refresh()
                try? await Task.sleep(for: .seconds(1))
            }
        }
    }
}

struct PermissionRow: View {
    let permissions: Permissions
    let kind: Permissions.Kind

    var body: some View {
        let status = permissions[kind]
        HStack(spacing: DS.Space.m) {
            Image(systemName: kind.symbol).font(.system(size: 17)).foregroundStyle(Color.accent).frame(width: 28)
            VStack(alignment: .leading, spacing: 2) {
                Text(kind.title).fontWeight(.medium)
                Text(kind.reason).font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            Spacer()
            if status == .granted {
                Label("Allowed", systemImage: "checkmark.circle.fill").foregroundStyle(.green).labelStyle(.titleAndIcon).fixedSize()
            } else {
                Button(status == .denied ? "Open Settings…" : "Allow…") { Task { await permissions.request(kind) } }.fixedSize()
            }
        }
        .padding(.vertical, 2)
        .accessibilityElement(children: .combine)
    }
}

// MARK: - About

struct AboutView: View {
    let app: AppController
    @Bindable var store: SettingsStore

    var body: some View {
        VStack(spacing: DS.Space.m) {
            FramedIcon().padding(.bottom, DS.Space.s)
            Text(verbatim: Brand.name).font(.system(size: 30, weight: .bold))
            Text("Version \(Brand.version)").foregroundStyle(.secondary).monospacedDigit().help("Build \(Brand.build)")
            Text("Your captures never leave this Mac. No account and no tracking.").multilineTextAlignment(.center).foregroundStyle(.secondary).frame(maxWidth: 380).fixedSize(horizontal: false, vertical: true)
            if app.updater.isSupported { UpdateSection(updater: app.updater, store: store).padding(.top, DS.Space.s) }
            HStack(spacing: DS.Space.l) {
                if let url = Brand.repository { Link("Source Code", destination: url) }
                Button("Show Introduction") { app.windows.showOnboarding() }.buttonStyle(.link)
            }
            .padding(.top, DS.Space.s)
            Text("Free and open source under the MIT License.").font(.callout).foregroundStyle(.secondary)
        }
        .padding(DS.Space.xl)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

/// The icon, being framed: the corners lock around it when the page opens.
private struct FramedIcon: View {
    @State private var isLocked = false

    var body: some View {
        let gap: CGFloat = isLocked ? 0 : 26
        Image(nsImage: NSApp.applicationIconImage).resizable().frame(width: 88, height: 88)
            .shadow(color: .accent.opacity(0.35), radius: 26, y: 8)
            .padding(14)
            .overlay {
                ZStack {
                    FrameCorners(arm: 20, radius: 6).stroke(Color.primary.opacity(0.75), style: StrokeStyle(lineWidth: 3.5, lineCap: .round, lineJoin: .round))
                    FrameCorners(arm: 20, radius: 6, isSecond: true).stroke(DS.signature, style: StrokeStyle(lineWidth: 3.5, lineCap: .round, lineJoin: .round))
                }
                .padding(-gap).opacity(isLocked ? 1 : 0)
            }
            .onAppear { withAnimation(DS.Motion.reduced ? nil : .spring(response: 0.42, dampingFraction: 0.58).delay(0.12)) { isLocked = true } }
            .accessibilityHidden(true)
    }
}

private struct UpdateSection: View {
    let updater: Updater
    @Bindable var store: SettingsStore

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: DS.Space.m) {
                status
                Spacer(minLength: DS.Space.m)
                action
            }
            .frame(minHeight: 34).padding(.vertical, DS.Space.s)
            Divider()
            Toggle("Check once a day", isOn: $store.value.general.checksForUpdates).toggleStyle(SwitchRowStyle()).padding(.vertical, DS.Space.m)
        }
        .padding(.horizontal, DS.Space.l)
        .raisedSurface()
        .frame(maxWidth: 420)
    }

    @ViewBuilder private var status: some View {
        switch updater.state {
        case .idle: Text("Updates come from GitHub.")
        case .checking: Text("Checking…")
        case .upToDate: Label { Text("This is the newest version.") } icon: { Image(systemName: "checkmark.circle.fill").foregroundStyle(.green) }
        case .available(let release): Text("Version \(release.version.description) is available.").fontWeight(.medium)
        case .installing: Text("Installing…")
        case .failed(let message): Label { Text(verbatim: message).fixedSize(horizontal: false, vertical: true) } icon: { Image(systemName: "exclamationmark.triangle").foregroundStyle(.orange) }
        }
    }

    @ViewBuilder private var action: some View {
        switch updater.state {
        case .checking, .installing: ProgressView().controlSize(.small)
        case .available:
            Button("What’s New") { updater.openPage() }.buttonStyle(.link)
            Button("Update") { Task { await updater.install() } }.buttonStyle(PrimaryButtonStyle(height: 26))
        case .failed: Button("Release Page") { updater.openPage() }
        case .idle, .upToDate: Button("Check Now") { Task { await updater.check() } }
        }
    }
}

/// Label on the left, switch on the right, as in the forms.
struct SwitchRowStyle: ToggleStyle {
    func makeBody(configuration: Configuration) -> some View {
        HStack {
            configuration.label
            Spacer()
            Toggle(isOn: configuration.$isOn) { configuration.label }.labelsHidden().toggleStyle(.switch).controlSize(.small)
        }
    }
}
