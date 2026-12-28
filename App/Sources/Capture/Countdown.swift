import AppKit
import KadrajCore
import SwiftUI

/// Large, cancellable countdown. Returns `false` when it was cancelled.
final class Countdown {
    @Observable final class Model { var remaining = 0; var total = 1 }

    private var panel: FloatingPanel?
    private var task: Task<Bool, Never>?

    func cancel() { task?.cancel() }

    func run(seconds: Int, over rect: CGRect, title: String) async -> Bool {
        guard seconds > 0 else { return true }
        let model = Model()
        model.total = seconds
        model.remaining = seconds
        let panel = FloatingPanel(level: .screenSaver)
        panel.setSwiftUI(CountdownView(model: model, title: title) { [weak self] in self?.cancel() })
        let size = panel.contentView?.fittingSize ?? .zero
        panel.setFrame(NSRect(x: rect.midX - size.width / 2, y: rect.midY - size.height / 2, width: size.width, height: size.height), display: true)
        panel.present()
        self.panel = panel
        let escape = HotKeyCenter.shared.register(KeyCombo(keyCode: 53, modifiers: [])) { [weak self] in self?.cancel() }
        let task = Task { () -> Bool in
            for value in stride(from: seconds, through: 1, by: -1) {
                model.remaining = value
                NSAccessibility.post(element: NSApp as Any, notification: .announcementRequested, userInfo: [.announcement: "\(value)", .priority: NSAccessibilityPriorityLevel.high.rawValue])
                try? await Task.sleep(for: .seconds(1))
                if Task.isCancelled { return false }
            }
            return true
        }
        self.task = task
        let finished = await task.value
        if let escape { HotKeyCenter.shared.unregister(escape) }
        // Gone at once, so it cannot end up in the picture.
        panel.close()
        self.panel = nil
        self.task = nil
        return finished
    }
}

struct CountdownView: View {
    let model: Countdown.Model
    let title: String
    let cancel: () -> Void

    var body: some View {
        VStack(spacing: DS.Space.m) {
            ZStack {
                Circle().stroke(Color.primary.opacity(0.12), lineWidth: 6)
                Circle().trim(from: 0, to: CGFloat(model.remaining - 1) / CGFloat(max(model.total, 1)))
                    .stroke(Color.accent, style: StrokeStyle(lineWidth: 6, lineCap: .round))
                    .rotationEffect(.degrees(-90))
                    .animation(DS.Motion.reduced ? nil : .linear(duration: 1), value: model.remaining)
                Text(verbatim: "\(model.remaining)").font(.system(size: 52, weight: .semibold, design: .rounded).monospacedDigit())
                    .contentTransition(.numericText(countsDown: true))
                    .animation(DS.Motion.spring, value: model.remaining)
            }
            .frame(width: 116, height: 116)
            Text(title).font(.system(size: 13, weight: .medium)).foregroundStyle(.secondary)
            Button(action: cancel) { Text("Cancel").frame(minWidth: 72) }.controlSize(.large)
        }
        .padding(DS.Space.xl)
        .panelSurface(radius: 28)
        .padding(4)
    }
}
