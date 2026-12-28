@preconcurrency import AVFoundation
import KadrajCore

/// Microphone input. Follows the default device when the chosen one disappears.
nonisolated final class MicrophoneSource: NSObject, AVCaptureAudioDataOutputSampleBufferDelegate, @unchecked Sendable {
    private let session = AVCaptureSession()
    private let queue = DispatchQueue(label: "io.github.kadraj.microphone", qos: .userInitiated)
    private let hub: RecordingHub
    private var observer: (any NSObjectProtocol)?
    /// Called when the device was unplugged; the argument is the replacement's name.
    private let onSwitch: @Sendable (String?) -> Void

    init(hub: RecordingHub, onSwitch: @escaping @Sendable (String?) -> Void = { _ in }) {
        self.hub = hub
        self.onSwitch = onSwitch
    }

    static var devices: [AVCaptureDevice] {
        AVCaptureDevice.DiscoverySession(deviceTypes: [.microphone, .external], mediaType: .audio, position: .unspecified).devices
    }

    static func device(_ id: String) -> AVCaptureDevice? { (id.isEmpty ? nil : AVCaptureDevice(uniqueID: id)) ?? AVCaptureDevice.default(for: .audio) }

    func start(deviceID: String) throws {
        guard let device = Self.device(deviceID) else { throw KadrajError.recordingFailed(String(localized: "No microphone was found.")) }
        let output = AVCaptureAudioDataOutput()
        output.setSampleBufferDelegate(self, queue: queue)
        session.beginConfiguration()
        let input = try AVCaptureDeviceInput(device: device)
        guard session.canAddInput(input), session.canAddOutput(output) else {
            session.commitConfiguration()
            throw KadrajError.recordingFailed(device.localizedName)
        }
        session.addInput(input)
        session.addOutput(output)
        session.commitConfiguration()
        observer = NotificationCenter.default.addObserver(forName: AVCaptureDevice.wasDisconnectedNotification, object: nil, queue: nil) { [weak self] note in
            guard let id = (note.object as? AVCaptureDevice)?.uniqueID else { return }
            guard let self else { return }
            queue.async { self.replace(id) }
        }
        queue.async { [self] in session.startRunning() }
    }

    private func replace(_ gone: String) {
        guard let input = session.inputs.first as? AVCaptureDeviceInput, input.device.uniqueID == gone else { return }
        session.beginConfiguration()
        session.removeInput(input)
        let next = AVCaptureDevice.default(for: .audio)
        if let next, let replacement = try? AVCaptureDeviceInput(device: next), session.canAddInput(replacement) { session.addInput(replacement) }
        session.commitConfiguration()
        if !session.isRunning { session.startRunning() }
        onSwitch(next?.localizedName)
    }

    func stop() {
        if let observer { NotificationCenter.default.removeObserver(observer) }
        observer = nil
        queue.async { [self] in if session.isRunning { session.stopRunning() } }
    }

    func captureOutput(_ output: AVCaptureOutput, didOutput sample: CMSampleBuffer, from connection: AVCaptureConnection) {
        var time = sample.presentationTimeStamp
        if let clock = session.synchronizationClock { time = CMSyncConvertTime(time, from: clock, to: CMClockGetHostTimeClock()) }
        hub.audio(sample, source: .microphone, at: time.seconds)
    }
}

/// Camera input for the overlay. The same session feeds the on-screen preview.
nonisolated final class WebcamSource: NSObject, AVCaptureVideoDataOutputSampleBufferDelegate, @unchecked Sendable {
    let session = AVCaptureSession()
    private let queue = DispatchQueue(label: "io.github.kadraj.webcam", qos: .userInitiated)
    private let hub: RecordingHub

    init(hub: RecordingHub) { self.hub = hub }

    static var devices: [AVCaptureDevice] {
        AVCaptureDevice.DiscoverySession(deviceTypes: [.builtInWideAngleCamera, .external, .continuityCamera], mediaType: .video, position: .unspecified).devices
    }

    func start(deviceID: String) throws {
        guard let device = (deviceID.isEmpty ? nil : AVCaptureDevice(uniqueID: deviceID)) ?? AVCaptureDevice.default(for: .video) else {
            throw KadrajError.recordingFailed(String(localized: "No camera was found."))
        }
        let output = AVCaptureVideoDataOutput()
        output.videoSettings = [kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA, kCVPixelBufferMetalCompatibilityKey as String: true]
        output.alwaysDiscardsLateVideoFrames = true
        output.setSampleBufferDelegate(self, queue: queue)
        session.beginConfiguration()
        defer { session.commitConfiguration() }
        if session.canSetSessionPreset(.hd1280x720) { session.sessionPreset = .hd1280x720 }
        let input = try AVCaptureDeviceInput(device: device)
        guard session.canAddInput(input), session.canAddOutput(output) else { throw KadrajError.recordingFailed(device.localizedName) }
        session.addInput(input)
        session.addOutput(output)
        queue.async { [self] in session.startRunning() }
    }

    func stop() { queue.async { [self] in if session.isRunning { session.stopRunning() } } }

    func captureOutput(_ output: AVCaptureOutput, didOutput sample: CMSampleBuffer, from connection: AVCaptureConnection) {
        guard let buffer = sample.imageBuffer else { return }
        var time = sample.presentationTimeStamp
        if let clock = session.synchronizationClock { time = CMSyncConvertTime(time, from: clock, to: CMClockGetHostTimeClock()) }
        hub.webcam(PixelBuffer(buffer), at: time.seconds)
    }
}
