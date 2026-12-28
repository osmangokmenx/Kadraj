import AVFoundation
import CoreMedia
import Foundation
import VideoToolbox

public struct MovieConfiguration: Sendable, Equatable {
    public var size: CGSize
    public var framesPerSecond: Double
    public var codec: VideoCodecChoice
    public var bitRate: Int
    public var audioTracks: Int
    /// Live writers must keep up and survive a crash. An export may take its time and writes a finished MP4 directly.
    public var isLive: Bool

    public init(size: CGSize, framesPerSecond: Double, codec: VideoCodecChoice, bitRate: Int, audioTracks: Int, isLive: Bool = true) {
        self.size = size
        self.framesPerSecond = framesPerSecond
        self.codec = codec
        self.bitRate = bitRate
        self.audioTracks = audioTracks
        self.isLive = isLive
    }
}

/// Writes a movie. Live recordings use fragmented QuickTime, which stays playable if the process dies.
/// Video and audio may be appended from different queues; each of them from one queue at a time.
final class MovieWriter: @unchecked Sendable {
    /// Seconds between frames that can be shown without the ones before.
    static let keyFrameInterval = 2.0
    private var soundEnded = false

    let url: URL
    private let writer: AVAssetWriter
    private let video: AVAssetWriterInput
    private let adaptor: AVAssetWriterInputPixelBufferAdaptor
    private let audio: [AVAssetWriterInput]
    private var waiting: [[CMSampleBuffer]]
    private let isLive: Bool
    private var lastVideo: Double?
    private var lastBuffer: PixelBuffer?

    init(url: URL, configuration: MovieConfiguration) throws {
        self.url = url
        self.isLive = configuration.isLive
        let isLive = configuration.isLive
        writer = try AVAssetWriter(outputURL: url, fileType: isLive ? .mov : .mp4)
        if isLive {
            writer.movieFragmentInterval = CMTime(seconds: 2, preferredTimescale: 600)
            writer.initialMovieFragmentInterval = CMTime(seconds: 0.5, preferredTimescale: 600)
        } else {
            writer.shouldOptimizeForNetworkUse = true
        }
        var compression: [String: Any] = [
            AVVideoAverageBitRateKey: configuration.bitRate,
            AVVideoExpectedSourceFrameRateKey: configuration.framesPerSecond,
            AVVideoMaxKeyFrameIntervalDurationKey: Self.keyFrameInterval,
            AVVideoAllowFrameReorderingKey: !isLive,
            kVTCompressionPropertyKey_RealTime as String: isLive
        ]
        if configuration.codec == .h264 {
            compression[AVVideoProfileLevelKey] = AVVideoProfileLevelH264HighAutoLevel
            compression[AVVideoH264EntropyModeKey] = AVVideoH264EntropyModeCABAC
        }
        video = AVAssetWriterInput(mediaType: .video, outputSettings: [
            AVVideoCodecKey: configuration.codec == .hevc ? AVVideoCodecType.hevc : .h264,
            AVVideoWidthKey: Int(configuration.size.width), AVVideoHeightKey: Int(configuration.size.height),
            AVVideoColorPropertiesKey: [
                AVVideoColorPrimariesKey: AVVideoColorPrimaries_ITU_R_709_2,
                AVVideoTransferFunctionKey: AVVideoTransferFunction_IEC_sRGB,
                AVVideoYCbCrMatrixKey: AVVideoYCbCrMatrix_ITU_R_709_2
            ],
            AVVideoCompressionPropertiesKey: compression
        ])
        video.expectsMediaDataInRealTime = isLive
        video.mediaTimeScale = 60_000
        adaptor = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: video, sourcePixelBufferAttributes: nil)
        audio = (0..<configuration.audioTracks).map { _ in
            let input = AVAssetWriterInput(mediaType: .audio, outputSettings: [
                AVFormatIDKey: kAudioFormatMPEG4AAC, AVSampleRateKey: AudioMixer.sampleRate, AVNumberOfChannelsKey: 2, AVEncoderBitRateKey: 192_000
            ])
            input.expectsMediaDataInRealTime = isLive
            return input
        }
        waiting = Array(repeating: [], count: configuration.audioTracks)
        for input in [video] + audio {
            guard writer.canAdd(input) else { throw KadrajError.recordingFailed("track") }
            writer.add(input)
        }
        guard writer.startWriting() else { throw Self.translate(writer.error) }
        writer.startSession(atSourceTime: .zero)
    }

    static func translate(_ error: (any Error)?) -> any Error {
        guard let error else { return KadrajError.recordingFailed("writer") }
        let code = (error as NSError).code
        return code == AVError.diskFull.rawValue || DiskSpace.isOutOfSpace(error) ? KadrajError.diskFull : KadrajError.recordingFailed((error as NSError).localizedDescription)
    }

    var failure: (any Error)? { writer.status == .failed ? Self.translate(writer.error) : nil }

    /// Returns `false` when the encoder is behind and the frame had to be given up. `moreSound` is asked for the next piece of
    /// sound while the writer takes that but no picture: it may hold the pictures back until the sound has caught up.
    func append(_ frame: PixelBuffer, at time: Double, patience: Double, moreSound: () throws -> Void = {}) throws -> Bool {
        if let failure { throw failure }
        if let lastVideo, time <= lastVideo { return false }
        let deadline = ProcessInfo.processInfo.systemUptime + patience
        while !video.isReadyForMoreMediaData {
            guard ProcessInfo.processInfo.systemUptime < deadline, writer.status == .writing else { return false }
            if !isLive {
                try flushAudio()
                if !soundEnded, waiting.allSatisfy(\.isEmpty), audio.contains(where: \.isReadyForMoreMediaData) { try moreSound() }
            }
            Thread.sleep(forTimeInterval: 0.001)
        }
        guard adaptor.append(frame.buffer, withPresentationTime: CMTime(seconds: time, preferredTimescale: 60_000)) else { throw Self.translate(writer.error) }
        lastVideo = time
        lastBuffer = frame
        return true
    }

    /// Sound is never dropped: whatever the writer cannot take yet waits here.
    func append(_ sample: CMSampleBuffer, track: Int) throws {
        guard waiting.indices.contains(track) else { return }
        waiting[track].append(sample)
        try flushAudio()
    }

    /// No more sound will come, so the pictures need not wait for any.
    func endSound() throws {
        try flushAudio()
        guard !soundEnded, waiting.allSatisfy(\.isEmpty) else { return }
        soundEnded = true
        audio.forEach { $0.markAsFinished() }
    }

    func flushAudio() throws {
        if let failure { throw failure }
        for (track, input) in audio.enumerated() {
            var sent = 0
            while sent < waiting[track].count, input.isReadyForMoreMediaData {
                guard input.append(waiting[track][sent]) else { throw Self.translate(writer.error) }
                sent += 1
            }
            waiting[track].removeFirst(sent)
        }
    }

    /// Holds the last picture until `end`, waits for pending sound and closes the file.
    func finish(at end: Double, frameDuration: Double) async throws {
        guard let lastVideo, let lastBuffer else {
            writer.cancelWriting()
            throw KadrajError.nothingRecorded
        }
        if end - lastVideo > frameDuration * 1.5 { _ = try append(lastBuffer, at: end - frameDuration, patience: 1) }
        self.lastBuffer = nil
        video.markAsFinished()
        let deadline = ProcessInfo.processInfo.systemUptime + 10
        while waiting.contains(where: { !$0.isEmpty }), ProcessInfo.processInfo.systemUptime < deadline {
            try flushAudio()
            try await Task.sleep(for: .milliseconds(5))
        }
        if !soundEnded { audio.forEach { $0.markAsFinished() } }
        writer.endSession(atSourceTime: CMTime(seconds: max(end, lastVideo + frameDuration / 2), preferredTimescale: 60_000))
        await writer.finishWriting()
        if writer.status != .completed { throw Self.translate(writer.error) }
    }

    func cancel() { if writer.status == .writing { writer.cancelWriting() } }
}

public enum MovieFinalizer {
    /// Repackages a working movie as MP4 without touching the encoded media.
    public static func remux(_ source: URL, to target: URL) async throws {
        let asset = AVURLAsset(url: source)
        guard let session = AVAssetExportSession(asset: asset, presetName: AVAssetExportPresetPassthrough) else { throw KadrajError.encodingFailed }
        session.shouldOptimizeForNetworkUse = true
        try? FileManager.default.removeItem(at: target)
        do {
            try await session.export(to: target, as: .mp4)
        } catch {
            try? FileManager.default.removeItem(at: target)
            throw MovieWriter.translate(error)
        }
    }

    public static func info(_ url: URL) async -> (duration: Double, size: CGSize)? {
        let asset = AVURLAsset(url: url)
        guard let duration = try? await asset.load(.duration).seconds, duration.isFinite, duration > 0,
              let track = try? await asset.loadTracks(withMediaType: .video).first, let size = try? await track.load(.naturalSize) else { return nil }
        return (duration, size)
    }

    public static func thumbnail(_ url: URL, maxPixel: CGFloat, at time: Double = 0) async -> CGImage? {
        let generator = AVAssetImageGenerator(asset: AVURLAsset(url: url))
        generator.appliesPreferredTrackTransform = true
        generator.maximumSize = CGSize(width: maxPixel, height: maxPixel)
        return try? await generator.image(at: CMTime(seconds: time, preferredTimescale: 600)).image
    }
}

/// Working files of recordings that never finished.
public struct RecordingRecovery: Sendable {
    public let folder: URL
    public init(folder: URL) { self.folder = folder }

    public func newWorkingFile() throws -> URL {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        return folder.appending(path: "recording-\(UUID().uuidString).mov")
    }

    /// Leftovers with something playable in them. Empty or unreadable files are removed. Only files from before `launch`
    /// count: anything newer belongs to a recording that is just starting.
    public func leftovers(before launch: Date = .distantFuture) async -> [URL] {
        let files = ((try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: [.creationDateKey])) ?? []).filter {
            ((try? $0.resourceValues(forKeys: [.creationDateKey]))?.creationDate ?? .distantPast) < launch
        }
        var usable: [URL] = []
        // Layers of an interrupted recording were never closed properly. The recording itself survives without them.
        for layers in files where layers.pathExtension == RecordingPackage.fileExtension {
            try? FileManager.default.removeItem(at: layers)
        }
        for file in files where file.pathExtension == "mov" {
            if let info = await MovieFinalizer.info(file), info.duration >= 0.3 { usable.append(file) } else { try? FileManager.default.removeItem(at: file) }
        }
        return usable.sorted { $0.lastPathComponent < $1.lastPathComponent }
    }
}
