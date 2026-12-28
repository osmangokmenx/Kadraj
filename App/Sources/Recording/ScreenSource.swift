import AppKit
import KadrajCore
@preconcurrency import ScreenCaptureKit

nonisolated struct ScreenSourceRequest: Sendable {
    enum Target: Sendable {
        /// Display-local points.
        case region(display: CGDirectDisplayID, CGRect)
        case window(CGWindowID)
    }
    var target: Target
    var pixels: CGSize
    var framesPerSecond: Int
    var showsCursor: Bool
    var systemAudio: Bool
    var options: CaptureOptions
    /// Kadraj windows that may appear in the recording, such as pins and the editor.
    var ownWindows: Set<CGWindowID>
}

/// Delivers screen frames and system audio into a hub. Tests use a synthetic one.
nonisolated protocol ScreenSource: AnyObject, Sendable {
    func start(_ request: ScreenSourceRequest, into hub: RecordingHub) async throws
    func stop() async
}

nonisolated final class SystemScreenSource: NSObject, ScreenSource, SCStreamOutput, SCStreamDelegate, @unchecked Sendable {
    private let video = DispatchQueue(label: "io.github.kadraj.screen", qos: .userInteractive)
    private let audio = DispatchQueue(label: "io.github.kadraj.system-audio", qos: .userInitiated)
    private let lock = NSLock()
    private var stream: SCStream?
    private var hub: RecordingHub?

    func start(_ request: ScreenSourceRequest, into hub: RecordingHub) async throws {
        let content = try await SystemCapturer.content(onScreenOnly: false)
        let filter: SCContentFilter
        let configuration = SCStreamConfiguration()
        switch request.target {
        case .region(let id, let rect):
            guard let display = content.displays.first(where: { $0.displayID == id }) else { throw CaptureError.sourceGone }
            let own = content.applications.filter { $0.processID == ProcessInfo.processInfo.processIdentifier }
            // With applications excluded, "except" adds windows of ours back and takes windows of others out.
            let icons = SystemCapturer.excluded(content, options: request.options).filter { $0.owningApplication?.processID != ProcessInfo.processInfo.processIdentifier }
            let visible = content.windows.filter { request.ownWindows.contains($0.windowID) }
            filter = own.isEmpty
                ? SCContentFilter(display: display, excludingWindows: SystemCapturer.excluded(content, options: request.options))
                : SCContentFilter(display: display, excludingApplications: own, exceptingWindows: icons + visible)
            configuration.sourceRect = rect
        case .window(let id):
            guard let window = content.windows.first(where: { $0.windowID == id }) else { throw CaptureError.sourceGone }
            filter = SCContentFilter(desktopIndependentWindow: window)
            configuration.ignoreShadowsSingleWindow = true
            configuration.scalesToFit = true
        }
        Self.configure(configuration, request)
        try await start(filter, configuration, audio: request.systemAudio, hub: hub)
    }

    static func configure(_ configuration: SCStreamConfiguration, _ request: ScreenSourceRequest) {
        configuration.width = Int(request.pixels.width)
        configuration.height = Int(request.pixels.height)
        configuration.minimumFrameInterval = CMTime(value: 1, timescale: CMTimeScale(request.framesPerSecond))
        configuration.pixelFormat = kCVPixelFormatType_32BGRA
        configuration.colorSpaceName = CGColorSpace.sRGB
        configuration.showsCursor = request.showsCursor
        // The compositor looks a few frames ahead, so it needs a deep queue.
        configuration.queueDepth = 8
        configuration.captureResolution = .best
        configuration.capturesAudio = request.systemAudio
        configuration.sampleRate = 48_000
        configuration.channelCount = 2
        configuration.excludesCurrentProcessAudio = true
    }

    func start(_ filter: SCContentFilter, _ configuration: SCStreamConfiguration, audio wantsAudio: Bool, hub: RecordingHub) async throws {
        let stream = SCStream(filter: filter, configuration: configuration, delegate: self)
        try stream.addStreamOutput(self, type: .screen, sampleHandlerQueue: video)
        if wantsAudio { try stream.addStreamOutput(self, type: .audio, sampleHandlerQueue: audio) }
        lock.withLock {
            self.hub = hub
            self.stream = stream
        }
        try await stream.startCapture()
    }

    func stop() async {
        let current = lock.withLock { () -> SCStream? in
            defer { stream = nil; hub = nil }
            return stream
        }
        try? await current?.stopCapture()
    }

    func stream(_ stream: SCStream, didOutputSampleBuffer sample: CMSampleBuffer, of type: SCStreamOutputType) {
        guard let hub = lock.withLock({ hub }) else { return }
        let host = sample.presentationTimeStamp.seconds
        switch type {
        case .screen: if sample.isCompleteScreenFrame, let buffer = sample.imageBuffer { hub.screen(PixelBuffer(buffer), at: host) }
        case .audio: hub.audio(sample, source: .system, at: host)
        default: break
        }
    }

    func stream(_ stream: SCStream, didStopWithError error: any Error) {
        let target = lock.withLock { () -> RecordingHub? in
            defer { self.stream = nil }
            return self.stream == nil ? nil : hub
        }
        target?.streamStopped(error)
    }
}
