import KadrajCore
import SwiftUI

struct OnboardingView: View {
    enum Page: Int, CaseIterable { case welcome, permissions, shortcuts }

    let app: AppController
    @State private var page: Page
    let close: () -> Void
    @State private var opensAtLogin: Bool
    @State private var forward = true

    private func go(_ next: Page) {
        forward = next.rawValue > page.rawValue
        withAnimation(DS.Motion.spring) { page = next }
    }

    init(app: AppController, start: Page, close: @escaping () -> Void) {
        self.app = app
        _page = State(initialValue: start)
        self.close = close
        // Suggested the first time, afterwards what was chosen.
        _opensAtLogin = State(initialValue: LoginItem.isEnabled || !app.settings.value.onboardingDone)
    }

    private var permissions: Permissions { app.permissions }

    var body: some View {
        VStack(spacing: 0) {
            Group {
                switch page {
                case .welcome: welcome
                case .permissions: permission
                case .shortcuts: shortcuts
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .id(page)
            .transition(DS.Motion.reduced ? .opacity : .asymmetric(insertion: .offset(x: forward ? 36 : -36).combined(with: .opacity), removal: .opacity))
            footer
        }
        .frame(minWidth: 600, maxWidth: .infinity, minHeight: 540, maxHeight: .infinity)
        .background(Color.chrome)
        // The scene reaches up behind the window buttons.
        .ignoresSafeArea()
        .task {
            while !Task.isCancelled {
                permissions.refresh()
                try? await Task.sleep(for: .seconds(1))
            }
        }
    }

    private func headline(_ title: LocalizedStringKey, _ text: LocalizedStringKey) -> some View {
        VStack(spacing: DS.Space.s) {
            Text(title).font(.system(size: 28, weight: .bold)).multilineTextAlignment(.center)
            Text(text).font(.system(size: 14)).foregroundStyle(.secondary).multilineTextAlignment(.center).frame(maxWidth: 380).fixedSize(horizontal: false, vertical: true)
        }
    }

    private var welcome: some View {
        VStack(spacing: 0) {
            CaptureScene()
            Spacer(minLength: 0)
            headline("Frame what matters", "Take screenshots, mark them up and record your screen. Everything stays on this Mac.")
            Spacer(minLength: 0)
        }
    }

    private var permission: some View {
        let status = permissions[.screen]
        return VStack(spacing: DS.Space.xl) {
            Image(systemName: status == .granted ? "checkmark.circle.fill" : "rectangle.dashed.badge.record")
                .font(.system(size: 52, weight: .light)).foregroundStyle(status == .granted ? Color.green : .accent).frame(height: 64).accessibilityHidden(true)
            if status == .granted {
                headline("Ready to capture", "\(Brand.name) can see your screen. You can change this anytime in System Settings.")
            } else {
                headline("One permission to start", "macOS asks before an app can see your screen. \(Brand.name) looks only when you capture or record.")
                VStack(alignment: .leading, spacing: DS.Space.m) {
                    step(1, status == .denied ? "Open System Settings and find “Screen & System Audio Recording”." : "Press Allow and confirm in System Settings.")
                    step(2, "Turn on the switch next to \(Brand.name).")
                    step(3, "Restart \(Brand.name) so macOS applies the change.")
                }
                .padding(DS.Space.l)
                .raisedSurface()
                HStack {
                    Button(status == .denied ? "Open System Settings" : "Allow…") { Task { await permissions.request(.screen) } }.buttonStyle(PrimaryButtonStyle())
                    Button("Restart \(Brand.name)") {
                        app.settings.save()
                        AppRestart.now()
                    }.buttonStyle(SecondaryButtonStyle())
                }
            }
            Text("Microphone, camera and other permissions are optional. You are asked when you first use them.").font(.callout).foregroundStyle(.secondary).multilineTextAlignment(.center).frame(maxWidth: 400)
        }
        .padding(.top, 40).padding(.horizontal, 48)
    }

    private func step(_ number: Int, _ text: LocalizedStringKey) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: DS.Space.m) {
            Text(verbatim: "\(number)").font(.system(size: 12, weight: .bold)).foregroundStyle(.white).frame(width: 20, height: 20).background(DS.signature, in: Circle())
            Text(text).fixedSize(horizontal: false, vertical: true)
        }
    }

    private var shortcuts: some View {
        VStack(spacing: DS.Space.xl) {
            Image(nsImage: MenuBarController.icon).resizable().renderingMode(.template).foregroundStyle(Color.accent).frame(width: 56, height: 56).accessibilityHidden(true)
            headline("Always in the menu bar", "Click the icon or press a shortcut in any app. You can change them in Settings.")
            VStack(spacing: 0) {
                ForEach([ShortcutAction.allInOne, .captureArea, .captureWindow, .startRecording], id: \.self) { action in
                    HStack {
                        Label { Text(action.title) } icon: { Image(systemName: action.symbol).frame(width: 24) }
                        Spacer()
                        KeyCaps(text: app.settings.value.shortcuts[action].map(KeyNames.label))
                    }
                    .padding(.vertical, 9)
                    if action != .startRecording { Divider() }
                }
            }
            .padding(.horizontal, DS.Space.l)
            .raisedSurface()
            .frame(width: 400)
            VStack(spacing: DS.Space.m) {
                Toggle("Open at login", isOn: $opensAtLogin)
                if app.updater.isSupported { Toggle("Check for updates once a day", isOn: Bindable(app.settings).value.general.checksForUpdates) }
            }
            .toggleStyle(SwitchRowStyle())
            .padding(.horizontal, DS.Space.l).frame(width: 400)
        }
        .padding(.top, 40).padding(.horizontal, 48)
    }

    private var footer: some View {
        ZStack {
            HStack(spacing: 7) {
                ForEach(Page.allCases, id: \.self) { item in Capsule().fill(item == page ? AnyShapeStyle(DS.signature) : AnyShapeStyle(Color.primary.opacity(0.18))).frame(width: item == page ? 18 : 7, height: 7) }
            }
            .animation(DS.Motion.spring, value: page)
            .accessibilityHidden(true)
            HStack {
                if let previous = Page(rawValue: page.rawValue - 1) { Button("Back") { go(previous) }.buttonStyle(SecondaryButtonStyle()) }
                Spacer()
                if let next = Page(rawValue: page.rawValue + 1) {
                    Button("Continue") { go(next) }.buttonStyle(PrimaryButtonStyle()).keyboardShortcut(.defaultAction)
                } else {
                    Button("Done") {
                        if opensAtLogin != LoginItem.isEnabled, let problem = LoginItem.set(opensAtLogin) { Feedback.show(problem, symbol: "exclamationmark.triangle", isError: true) }
                        app.settings.value.onboardingDone = true
                        close()
                    }.buttonStyle(PrimaryButtonStyle()).keyboardShortcut(.defaultAction)
                }
            }
        }
        .padding(DS.Space.xl)
    }
}
