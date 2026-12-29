import KadrajCore
import SwiftUI

/// Floating controls during a recording. Never part of the output.
struct RecordingBar: View {
    @Bindable var recorder: RecorderController
    /// Fixed for the whole recording, so the buttons never move under the pointer.
    let width: CGFloat

    /// Room for hours and the longest labels, and for the level meter when there is a microphone.
    static func width(hasMicrophone: Bool) -> CGFloat { hasMicrophone ? 372 : 336 }

    var body: some View {
        HStack(spacing: DS.Space.s) {
            if recorder.confirmsDiscard { discardQuestion } else {
                switch recorder.phase {
                case .converting(let value): converting(value)
                case .finishing: busy(String(localized: "Saving…"))
                case .preparing, .idle: busy(String(localized: "Getting ready…"))
                case .recording, .paused: controls
                }
            }
        }
        .padding(.horizontal, DS.Space.m)
        .frame(width: width, height: 46)
        .panelSurface(radius: 23)
        .animation(DS.Motion.fade, value: recorder.phase)
        .animation(DS.Motion.fade, value: recorder.confirmsDiscard)
    }

    @ViewBuilder private var controls: some View {
        let paused = recorder.phase == .paused
        HStack(spacing: 7) {
            Circle().fill(paused ? Color.yellow : Color.red).frame(width: 9, height: 9)
                .background { if !paused, !DS.Motion.reduced { Pulse() } }
            Text(verbatim: CardView.time(recorder.elapsed)).font(.system(size: 14, weight: .semibold, design: .rounded).monospacedDigit()).lineLimit(1).fixedSize()
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(paused ? "Paused" : "Recording")
        .accessibilityValue(CardView.time(recorder.elapsed))
        if recorder.hasMicrophone { LevelMeter(level: recorder.microphoneLevel).frame(width: 26, height: 14) }
        Spacer(minLength: 0)
        IconButton(title: paused ? String(localized: "Resume") : String(localized: "Pause"), symbol: paused ? "play.fill" : "pause.fill", shortcut: label(.pauseRecording)) { recorder.togglePause() }
        IconButton(title: String(localized: "Start Over"), symbol: "arrow.counterclockwise", shortcut: label(.restartRecording)) { recorder.restart() }
        IconButton(title: String(localized: "Discard"), symbol: "trash", shortcut: label(.discardRecording)) { recorder.requestDiscard() }
        Button { recorder.stop() } label: { Label("Stop", systemImage: "stop.fill").labelStyle(.titleAndIcon) }
            .buttonStyle(PrimaryButtonStyle(color: .red))
            .help(label(.stopRecording).map { String(localized: "Stop and save (\($0))") } ?? String(localized: "Stop and save"))
    }

    private func label(_ action: ShortcutAction) -> String? { AppController.shared.settings.value.shortcuts[action].map(KeyNames.label) }

    @ViewBuilder private var discardQuestion: some View {
        Text("Discard recording?").font(.system(size: 13, weight: .medium)).lineLimit(1).minimumScaleFactor(0.8)
        Spacer(minLength: 0)
        Button("Keep") { recorder.confirmsDiscard = false }
        Button("Discard", role: .destructive) { recorder.discard() }.buttonStyle(PrimaryButtonStyle(color: .red))
    }

    private func busy(_ text: String) -> some View {
        HStack(spacing: DS.Space.s) {
            ProgressView().controlSize(.small)
            Text(text).font(.system(size: 13, weight: .medium))
        }.frame(maxWidth: .infinity)
    }

    @ViewBuilder private func converting(_ value: Double) -> some View {
        Text("Creating GIF").font(.system(size: 13, weight: .medium)).fixedSize()
        ProgressView(value: value).tint(.accent)
        IconButton(title: String(localized: "Cancel and keep the video"), symbol: "xmark") { recorder.cancelConversion() }
    }
}

struct LevelMeter: View {
    var level: Float
    var bars = 5

    var body: some View {
        HStack(alignment: .center, spacing: 2) {
            ForEach(0..<bars, id: \.self) { index in
                let threshold = Float(index) / Float(bars)
                Capsule().fill(level > threshold ? Color.accent : Color.primary.opacity(0.18)).frame(height: 5 + CGFloat(index) * 2)
            }
        }
        .animation(DS.Motion.reduced ? nil : .linear(duration: 0.08), value: level)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Microphone level")
        .accessibilityValue(Text(Double(level), format: .percent.precision(.fractionLength(0))))
    }
}

/// A calm ring around the recording light, once every two seconds.
private struct Pulse: View {
    var body: some View {
        Circle().stroke(Color.red, lineWidth: 1.5)
            .keyframeAnimator(initialValue: 0.0, repeating: true) { ring, time in ring.scaleEffect(1 + time * 1.3).opacity((1 - time) * 0.7) } keyframes: { _ in
                CubicKeyframe(1, duration: 1.1)
                LinearKeyframe(1, duration: 0.9)
            }
            .accessibilityHidden(true)
    }
}
