import AppKit
import KadrajCore
@preconcurrency import ScreenCaptureKit
import SwiftUI

/// Delivers pictures of a screen region whenever it changes. Slow consumers only see the newest one.
nonisolated protocol RegionStreaming: Sendable {
    func frames(_ rect: CGRect, display: CGDirectDisplayID, options: CaptureOptions) async throws -> AsyncStream<SendableImage>
}

nonisolated extension SystemCapturer {
    func frames(_ rect: CGRect, display id: CGDirectDisplayID, options: CaptureOptions) async throws -> AsyncStream<SendableImage> {
        let content = try await Self.content()
        guard let display = content.displays.first(where: { $0.displayID == id }) else { throw CaptureError.sourceGone }
        let filter = SCContentFilter(display: display, excludingWindows: Self.excluded(content, options: options))
        let scale = CGFloat(filter.pointPixelScale), configuration = SCStreamConfiguration()
        configuration.sourceRect = rect
        configuration.width = Int((rect.width * scale).rounded())
        configuration.height = Int((rect.height * scale).rounded())
        configuration.minimumFrameInterval = CMTime(value: 1, timescale: 30)
        configuration.showsCursor = false
        configuration.queueDepth = 4
        configuration.colorSpaceName = CGColorSpace.sRGB
        let (stream, continuation) = AsyncStream.makeStream(of: SendableImage.self, bufferingPolicy: .bufferingNewest(1))
        let output = RegionOutput(continuation), capture = SCStream(filter: filter, configuration: configuration, delegate: output)
        try capture.addStreamOutput(output, type: .screen, sampleHandlerQueue: DispatchQueue(label: "io.github.kadraj.scroll", qos: .userInitiated))
        try await capture.startCapture()
        continuation.onTermination = { _ in
            // Keeps the output alive until the stream has stopped.
            Task { try? await capture.stopCapture(); withExtendedLifetime(output) {} }
        }
        return stream
    }
}

private nonisolated final class RegionOutput: NSObject, SCStreamOutput, SCStreamDelegate, @unchecked Sendable {
    private let continuation: AsyncStream<SendableImage>.Continuation
    init(_ continuation: AsyncStream<SendableImage>.Continuation) { self.continuation = continuation }

    func stream(_ stream: SCStream, didOutputSampleBuffer sample: CMSampleBuffer, of type: SCStreamOutputType) {
        guard type == .screen, sample.isCompleteScreenFrame, let buffer = sample.imageBuffer, let image = PixelBuffer(buffer).makeImage() else { return }
        continuation.yield(SendableImage(image))
    }

    func stream(_ stream: SCStream, didStopWithError error: any Error) { continuation.finish() }
}

nonisolated extension CMSampleBuffer {
    /// ScreenCaptureKit also sends idle and blank notifications without a new picture.
    var isCompleteScreenFrame: Bool {
        guard isValid, let list = CMSampleBufferGetSampleAttachmentsArray(self, createIfNecessary: false) as? [[SCStreamFrameInfo: Any]],
              let raw = list.first?[.status] as? Int else { return false }
        return SCFrameStatus(rawValue: raw) == .complete
    }
}

/// Captures a region while its content scrolls and joins the pictures.
final class ScrollCaptureSession {
    @Observable
    final class Model {
        enum Phase { case waiting, capturing, lost, full, finishing }
        var phase = Phase.waiting
        var length = 0
        var preview: SendableImage?
        var axis = ScrollAxis.vertical
        var isAutoScrolling = false
    }

    let model = Model()
    private unowned let app: AppController
    private let display: DisplayInfo
    private let rect: CGRect
    private let options: CaptureOptions
    private var completion: ((SendableImage?) -> Void)?
    private var stitcher: ScrollStitcher
    private var capture: Task<Void, Never>?
    private var autoScroll: Task<Void, Never>?
    private var shade: RegionShade?
    private var panel: FloatingPanel?
    private var escape: UInt32?
    private var lastProgress = ContinuousClock.now

    init(app: AppController, display: DisplayInfo, rect: CGRect, options: CaptureOptions, completion: @escaping (SendableImage?) -> Void) {
        self.app = app
        self.display = display
        self.rect = rect.pixelAligned(scale: display.scale)
        self.options = options
        self.completion = completion
        stitcher = ScrollStitcher(directory: Brand.sessionFolder)
    }

    func start() {
        let global = DisplayLayout.current.global(rect, from: display)
        shade = RegionShade(around: global)
        shade?.show()
        let panel = FloatingPanel(level: .statusBar)
        panel.setSwiftUI(ScrollCapturePanel(session: self, model: model))
        let size = panel.contentView?.fittingSize ?? .zero, area = NSScreen.withID(display.id)?.visibleFrame ?? display.frame
        // Beside the region when there is room, otherwise inside its right edge; the panel is never captured.
        var x = global.maxX + 16
        if x + size.width > area.maxX { x = global.minX - 16 - size.width }
        if x < area.minX { x = area.maxX - size.width - 16 }
        let y = (global.midY - size.height / 2).clamped(to: area.minY + 8...max(area.minY + 8, area.maxY - size.height - 8))
        panel.setFrame(NSRect(x: x, y: y, width: size.width, height: size.height), display: true)
        panel.present()
        self.panel = panel
        escape = HotKeyCenter.shared.register(KeyCombo(keyCode: 53, modifiers: [])) { [weak self] in self?.cancel() }
        run()
    }

    private func run() {
        capture?.cancel()
        let stitcher = stitcher, streamer = app.capturer, rect = rect, id = display.id
        var options = options
        options.excludedWindows.formUnion(FloatingPanel.hiddenFromCapture)
        capture = Task { [weak self, options] in
            do {
                for await frame in try await streamer.frames(rect, display: id, options: options) {
                    let update = try await stitcher.add(frame)
                    let preview: SendableImage? = switch update.status {
                    case .extended, .started: await stitcher.previewImage()
                    default: nil
                    }
                    guard !Task.isCancelled, let self else { return }
                    apply(update, preview: preview)
                }
            } catch {
                guard let self, !Task.isCancelled else { return }
                end(nil)
                app.report(error)
            }
        }
    }

    private func apply(_ update: StitchUpdate, preview: SendableImage?) {
        model.length = update.length
        if let preview { model.preview = preview }
        switch update.status {
        case .started, .still: break
        case .extended:
            model.phase = .capturing
            lastProgress = .now
        case .revisiting: model.phase = .capturing
        case .lost: model.phase = .lost
        case .limitReached:
            model.phase = .full
            stopAutoScroll()
        }
    }

    func setAxis(_ axis: ScrollAxis) {
        guard axis != model.axis else { return }
        stopAutoScroll()
        model.axis = axis
        model.phase = .waiting
        model.preview = nil
        model.length = 0
        stitcher = ScrollStitcher(axis: axis, directory: Brand.sessionFolder)
        run()
    }

    // MARK: Auto-scroll

    func toggleAutoScroll() {
        if autoScroll != nil {
            stopAutoScroll()
            return
        }
        app.permissions.refresh()
        guard app.permissions[.accessibility] == .granted else {
            Task {
                await app.permissions.request(.accessibility)
                Feedback.show(String(localized: "Allow Accessibility for \(Brand.name), then press Auto-Scroll again."), symbol: "accessibility")
            }
            return
        }
        let center = DisplayLayout.current.flipped(DisplayLayout.current.global(rect, from: display).center)
        CGWarpMouseCursorPosition(center)
        model.isAutoScrolling = true
        lastProgress = .now
        let vertical = model.axis == .vertical, side = vertical ? rect.height : rect.width
        // Each step stays far below one screenful, so consecutive pictures always overlap.
        let step = Int32((side / 40).clamped(to: 4...24))
        autoScroll = Task { [weak self] in
            while !Task.isCancelled {
                guard let self else { return }
                // Scrolling back a little brings a lost match back.
                let amount = model.phase == .lost ? step : -step
                CGEvent(scrollWheelEvent2Source: nil, units: .pixel, wheelCount: 2, wheel1: vertical ? amount : 0, wheel2: vertical ? 0 : amount, wheel3: 0)?.post(tap: .cghidEventTap)
                // Nothing new for a while means the end was reached.
                if lastProgress.duration(to: .now) > .seconds(1.6) {
                    stopAutoScroll()
                    if model.length > 0, model.phase == .capturing { finish() }
                    return
                }
                try? await Task.sleep(for: .milliseconds(16))
            }
        }
    }

    private func stopAutoScroll() {
        autoScroll?.cancel()
        autoScroll = nil
        model.isAutoScrolling = false
    }

    // MARK: Ending

    func finish() {
        guard model.phase != .finishing else { return }
        stopAutoScroll()
        model.phase = .finishing
        capture?.cancel()
        let stitcher = stitcher
        Task {
            do { end(try await stitcher.result()) } catch {
                end(nil)
                app.report(error)
            }
        }
    }

    func cancel() { end(nil) }

    private func end(_ image: SendableImage?) {
        guard let completion else { return }
        self.completion = nil
        stopAutoScroll()
        capture?.cancel()
        if let escape { HotKeyCenter.shared.unregister(escape) }
        shade?.close()
        panel?.close()
        shade = nil
        panel = nil
        completion(image)
    }
}

struct ScrollCapturePanel: View {
    let session: ScrollCaptureSession
    let model: ScrollCaptureSession.Model

    var body: some View {
        VStack(alignment: .leading, spacing: DS.Space.m) {
            Picker("Direction", selection: Binding { model.axis } set: { session.setAxis($0) }) {
                Label("Down", systemImage: "arrow.down").tag(ScrollAxis.vertical)
                Label("Sideways", systemImage: "arrow.right").tag(ScrollAxis.horizontal)
            }
            .pickerStyle(.segmented).labelsHidden()
            ZStack {
                RoundedRectangle(cornerRadius: DS.Radius.control, style: .continuous).fill(Color.primary.opacity(0.06))
                if let preview = model.preview {
                    Image(decorative: preview.cgImage, scale: 1).resizable().aspectRatio(contentMode: .fit)
                        .clipShape(RoundedRectangle(cornerRadius: 4)).padding(DS.Space.s)
                } else {
                    Image(systemName: "arrow.up.and.down.text.horizontal").font(.system(size: 28, weight: .light)).foregroundStyle(.secondary)
                }
            }
            .frame(width: 208, height: 200)
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    if model.phase == .lost { Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange) }
                    Text(status).font(.system(size: 12, weight: .medium)).fixedSize(horizontal: false, vertical: true)
                }
                Text("\(model.length) pixels").font(.system(size: 11).monospacedDigit()).foregroundStyle(.secondary)
            }
            .frame(width: 208, height: 48, alignment: .topLeading)
            Button { session.toggleAutoScroll() } label: {
                Label(model.isAutoScrolling ? String(localized: "Stop Scrolling") : String(localized: "Auto-Scroll"), systemImage: model.isAutoScrolling ? "pause.fill" : "play.fill").frame(maxWidth: .infinity)
            }
            .controlSize(.large).disabled(model.phase == .finishing)
            HStack {
                Button("Cancel") { session.cancel() }.controlSize(.large)
                Spacer()
                Button(model.phase == .finishing ? "Joining…" : "Done") { session.finish() }.buttonStyle(PrimaryButtonStyle()).disabled(model.length == 0 || model.phase == .finishing)
            }
        }
        .padding(DS.Space.l)
        .frame(width: 240)
        .panelSurface()
    }

    private var status: String {
        switch model.phase {
        case .waiting: String(localized: "Scroll the page at a steady pace.")
        case .capturing: String(localized: "Capturing. Keep scrolling.")
        case .lost: String(localized: "Lost track. Scroll back a little.")
        case .full: String(localized: "Maximum length reached.")
        case .finishing: String(localized: "Joining the pictures…")
        }
    }
}
