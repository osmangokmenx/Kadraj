import AVFoundation
import CoreGraphics
import Foundation

/// Draws the frames of an edit with the same compositor and scene evaluation as the recorder.
public final class EditRenderer: Sendable {
    public let document: RecordingDocument
    public let geometry: RecordingGeometry
    private let compositor: FrameCompositor
    private let reach: Double

    public init(document: RecordingDocument, geometry: RecordingGeometry, cursors: [Int: CGImage], turns: Int = 0, images: (UUID) -> CGImage? = { _ in nil }) throws {
        self.document = document
        self.geometry = geometry
        compositor = try FrameCompositor(geometry: geometry, style: document.style, sourceTurns: turns, images: images)
        for (index, image) in cursors where document.events.cursors.indices.contains(index) { compositor.setCursor(index, image: image, info: document.events.cursors[index]) }
        // The recorder may see less of the future than an edit could; using the same amount keeps both identical.
        let look = SceneEvaluator.lookAhead(document.style, framesPerSecond: document.framesPerSecond)
        reach = max(0, min(SceneEvaluator.smoothingReach, look - 0.01))
    }

    /// Same pictures, other times or zooms: keeps the prepared background and pointer images.
    private init(_ other: EditRenderer, edits: EditList) {
        var document = other.document
        document.edits = edits
        self.document = document
        geometry = other.geometry
        compositor = other.compositor
        reach = other.reach
    }

    public func with(edits: EditList) -> EditRenderer { EditRenderer(self, edits: edits) }

    /// `source` and `webcam` are the pictures visible at that moment. `nil` outside the edit.
    public func frame(at output: Double, source: PixelBuffer, webcam: PixelBuffer? = nil) throws -> PixelBuffer? {
        guard let position = document.edits.resolve(output) else { return nil }
        let scene = SceneEvaluator.evaluate(document.events, style: document.style, time: position.source, viewport: position.viewport, reach: reach)
        return try compositor.render(source: source, webcam: webcam, scene: scene)
    }
}

/// The edit as AVFoundation objects. The preview plays them and the export reads them, so both show the same frames and
/// play the same sound.
public struct EditComposition: @unchecked Sendable {
    public let composition: AVComposition
    public let audioMix: AVAudioMix?
    public let videoComposition: AVVideoComposition
    public let renderer: EditRenderer
    public let duration: Double
    private let screenID: CMPersistentTrackID
    private let webcamID: CMPersistentTrackID?

    static let timescale: CMTimeScale = 60_000
    static func time(_ seconds: Double) -> CMTime { CMTime(value: CMTimeValue((seconds * Double(timescale)).rounded()), timescale: timescale) }

    /// Lays the segments of all tracks one after another.
    public init(source: VideoSource, renderer: EditRenderer, framesPerSecond: Double) throws {
        let edits = renderer.document.edits, composition = AVMutableComposition()
        guard let screen = composition.addMutableTrack(withMediaType: .video, preferredTrackID: kCMPersistentTrackID_Invalid) else { throw KadrajError.encodingFailed }
        var lanes = [(screen, source.screen)], webcamID: CMPersistentTrackID?
        if let webcam = source.webcam, renderer.document.style.webcam != nil, let lane = composition.addMutableTrack(withMediaType: .video, preferredTrackID: kCMPersistentTrackID_Invalid) {
            lanes.append((lane, webcam))
            webcamID = lane.trackID
        }
        var sounds: [AVMutableCompositionTrack] = []
        for audio in source.audio {
            guard let lane = composition.addMutableTrack(withMediaType: .audio, preferredTrackID: kCMPersistentTrackID_Invalid) else { continue }
            lanes.append((lane, audio))
            sounds.append(lane)
        }
        var output = 0.0, cursor = CMTime.zero
        var gains: [(time: CMTime, gain: Double)] = []
        for segment in edits.segments {
            let range = CMTimeRange(start: Self.time(segment.sourceStart), end: Self.time(segment.sourceEnd))
            for (lane, track) in lanes {
                let available = range.intersection(track.range)
                guard available.duration > .zero else { continue }
                try lane.insertTimeRange(available, of: track.track, at: cursor + (available.start - range.start))
            }
            gains.append((cursor, segment.gain))
            output += segment.outputDuration
            // Ends come from the running total, so rounding never adds up.
            let end = Self.time(output)
            if end - cursor != range.duration { composition.scaleTimeRange(CMTimeRange(start: cursor, duration: range.duration), toDuration: end - cursor) }
            cursor = end
        }
        if sounds.isEmpty || gains.allSatisfy({ $0.gain == 1 }) {
            audioMix = nil
        } else {
            let mix = AVMutableAudioMix()
            mix.inputParameters = sounds.map { lane in
                let parameters = AVMutableAudioMixInputParameters(track: lane)
                for gain in gains { parameters.setVolume(Float(gain.gain), at: gain.time) }
                return parameters
            }
            audioMix = mix
        }
        self.composition = composition
        self.renderer = renderer
        duration = output
        screenID = screen.trackID
        self.webcamID = webcamID
        videoComposition = Self.videoComposition(renderer, screen: screen.trackID, webcam: webcamID, duration: output, framesPerSecond: framesPerSecond)
    }

    private init(_ other: EditComposition, renderer: EditRenderer) {
        composition = other.composition
        audioMix = other.audioMix
        duration = other.duration
        screenID = other.screenID
        webcamID = other.webcamID
        self.renderer = renderer
        videoComposition = Self.videoComposition(renderer, screen: screenID, webcam: webcamID, duration: duration, framesPerSecond: 1 / other.videoComposition.frameDuration.seconds)
    }

    /// For changes that keep the cuts, such as a zoom or a new background: the player can go on without reloading.
    public func with(renderer: EditRenderer) -> EditComposition { EditComposition(self, renderer: renderer) }

    private static func videoComposition(_ renderer: EditRenderer, screen: CMPersistentTrackID, webcam: CMPersistentTrackID?, duration: Double, framesPerSecond: Double) -> AVVideoComposition {
        let result = AVMutableVideoComposition()
        result.customVideoCompositorClass = EditVideoCompositor.self
        result.renderSize = renderer.geometry.outputPixels
        result.frameDuration = CMTime(value: 1000, timescale: CMTimeScale((framesPerSecond * 1000).rounded()))
        result.colorPrimaries = AVVideoColorPrimaries_ITU_R_709_2
        result.colorTransferFunction = AVVideoTransferFunction_IEC_sRGB
        result.colorYCbCrMatrix = AVVideoYCbCrMatrix_ITU_R_709_2
        result.instructions = [EditInstruction(renderer: renderer, screen: screen, webcam: webcam, range: CMTimeRange(start: .zero, duration: time(duration)))]
        return result
    }
}

/// Carries the renderer to the compositor that AVFoundation creates.
final class EditInstruction: NSObject, AVVideoCompositionInstructionProtocol, @unchecked Sendable {
    let timeRange: CMTimeRange
    let enablePostProcessing = false
    let containsTweening = true
    let requiredSourceTrackIDs: [NSValue]?
    let passthroughTrackID = kCMPersistentTrackID_Invalid
    let renderer: EditRenderer
    let screen: CMPersistentTrackID
    let webcam: CMPersistentTrackID?

    init(renderer: EditRenderer, screen: CMPersistentTrackID, webcam: CMPersistentTrackID?, range: CMTimeRange) {
        self.renderer = renderer
        self.screen = screen
        self.webcam = webcam
        timeRange = range
        requiredSourceTrackIDs = ([screen] + (webcam.map { [$0] } ?? [])).map { NSNumber(value: $0) }
    }
}

final class EditVideoCompositor: NSObject, AVVideoCompositing, @unchecked Sendable {
    private let queue = DispatchQueue(label: "io.github.kadraj.edit", qos: .userInteractive)
    private let lock = NSLock()
    /// Requests from before the last cancellation are answered without drawing.
    private var generation = 0
    /// Shown while the source has no picture yet, for example before the first camera frame.
    private var lastSource: PixelBuffer?

    private static let attributes: [String: any Sendable] = [
        kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA, kCVPixelBufferMetalCompatibilityKey as String: true
    ]
    var sourcePixelBufferAttributes: [String: any Sendable]? { Self.attributes }
    var requiredPixelBufferAttributesForRenderContext: [String: any Sendable] { Self.attributes }

    func renderContextChanged(_ newRenderContext: AVVideoCompositionRenderContext) {}

    func startRequest(_ request: AVAsynchronousVideoCompositionRequest) {
        let expected = lock.withLock { generation }
        queue.async { [self] in
            guard lock.withLock({ generation }) == expected else {
                request.finishCancelledRequest()
                return
            }
            guard let instruction = request.videoCompositionInstruction as? EditInstruction else {
                request.finish(with: KadrajError.encodingFailed)
                return
            }
            do {
                try autoreleasepool {
                    let picture = request.sourceFrame(byTrackID: instruction.screen).map(PixelBuffer.init) ?? lastSource
                    guard let picture else { throw KadrajError.fileNotReadable }
                    lastSource = picture
                    let camera = instruction.webcam.flatMap { request.sourceFrame(byTrackID: $0) }.map(PixelBuffer.init)
                    let time = min(request.compositionTime.seconds, instruction.renderer.document.edits.duration)
                    guard let frame = try instruction.renderer.frame(at: time, source: picture, webcam: camera) else { throw KadrajError.encodingFailed }
                    request.finish(withComposedVideoFrame: frame.buffer)
                }
            } catch { request.finish(with: error) }
        }
    }

    func cancelAllPendingVideoCompositionRequests() { lock.withLock { generation += 1 } }
}
