import AVFoundation
import CoreGraphics
import Foundation

public struct VideoExportOptions: Codable, Equatable, Sendable {
    public var format = RecordingFormat.mp4
    public var codec = VideoCodecChoice.hevc
    public var quality = VideoQuality.high
    public var resolution = ResolutionLimit.native
    public var framesPerSecond = 60
    public var gifFramesPerSecond = 15
    public var gifMaxWidth = 960
    public init() {}

    public var fileExtension: String { format == .gif ? "gif" : "mp4" }
}

/// Renders an edit into a file. The source is only read.
public struct VideoExporter: Sendable {
    public let source: VideoSource
    public let document: RecordingDocument
    public let options: VideoExportOptions
    private let images: @Sendable (UUID) -> CGImage?

    public init(source: VideoSource, document: RecordingDocument, options: VideoExportOptions, images: @escaping @Sendable (UUID) -> CGImage? = { _ in nil }) {
        self.source = source
        self.document = document
        self.options = options
        self.images = images
    }

    /// Pixel size of the result.
    public var outputSize: CGSize { geometry.outputPixels }

    private var geometry: RecordingGeometry { Self.geometry(document, resolution: options.format == .gif ? .native : options.resolution, codec: options.format == .gif ? .hevc : options.codec, maxWidth: options.format == .gif ? options.gifMaxWidth : nil) }

    public static func geometry(_ document: RecordingDocument, resolution: ResolutionLimit, codec: VideoCodecChoice = .hevc, maxWidth: Int? = nil) -> RecordingGeometry {
        func build(_ factor: Double) -> RecordingGeometry {
            RecordingGeometry(sourceSize: document.sourceSize, displayScale: document.pixelScale * factor, resolution: resolution, codec: codec, framing: document.style.framing, crop: document.edits.crop)
        }
        let full = build(1)
        guard let maxWidth, full.outputPixels.width > CGFloat(maxWidth) else { return full }
        return build(Double(maxWidth) / full.outputPixels.width)
    }

    public func composition() throws -> EditComposition {
        let renderer = try EditRenderer(document: document, geometry: geometry, cursors: source.cursors.mapValues(\.cgImage), turns: source.turns, images: images)
        return try EditComposition(source: source, renderer: renderer, framesPerSecond: Double(options.format == .gif ? options.gifFramesPerSecond : options.framesPerSecond))
    }

    /// Cancelling the task stops at once and removes the partial file.
    /// `range` limits the export to a part of the output, in seconds.
    public func export(to target: URL, range: ClosedRange<Double>? = nil, progress: @escaping @Sendable (Double) -> Void = { _ in }) async throws {
        try await Task.detached(priority: .userInitiated) { [self] in
            // A folder of its own on the same disk: the system writer keeps side files there that a cancelled export would leave behind.
            let folder = try FileManager.default.url(for: .itemReplacementDirectory, in: .userDomainMask, appropriateFor: target, create: true)
            defer { try? FileManager.default.removeItem(at: folder) }
            let work = folder.appending(path: "export.\(options.fileExtension)")
            do {
                let composition = try composition(), part = range ?? 0...composition.duration
                if options.format == .gif {
                    try await GIFConverter.convert(composition, range: part, to: work, framesPerSecond: Double(options.gifFramesPerSecond), progress: progress)
                } else {
                    try await writeMovie(composition, range: part, to: work, progress: progress)
                }
                try Task.checkCancellation()
                // Only a complete file ever appears under the chosen name.
                if FileManager.default.fileExists(atPath: target.path) { _ = try FileManager.default.replaceItemAt(target, withItemAt: work) } else { try FileManager.default.moveItem(at: work, to: target) }
                progress(1)
            } catch {
                if error is CancellationError || Task.isCancelled { throw KadrajError.cancelled }
                throw DiskSpace.isOutOfSpace(error) ? KadrajError.diskFull : error
            }
        }.cancellable()
    }

    private func writeMovie(_ edit: EditComposition, range: ClosedRange<Double>, to file: URL, progress: @escaping @Sendable (Double) -> Void) async throws {
        let reader = try AVAssetReader(asset: edit.composition), rate = Double(options.framesPerSecond), length = range.upperBound - range.lowerBound
        reader.timeRange = CMTimeRange(start: EditComposition.time(range.lowerBound), end: EditComposition.time(range.upperBound))
        let video = AVAssetReaderVideoCompositionOutput(videoTracks: edit.composition.tracks(withMediaType: .video), videoSettings: [kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA])
        video.videoComposition = edit.videoComposition
        video.alwaysCopiesSampleData = false
        reader.add(video)
        let tracks = edit.composition.tracks(withMediaType: .audio)
        var audio: AVAssetReaderAudioMixOutput?
        if !tracks.isEmpty {
            let output = AVAssetReaderAudioMixOutput(audioTracks: tracks, audioSettings: AudioMixer.readerSettings)
            output.audioMix = edit.audioMix
            output.audioTimePitchAlgorithm = .spectral
            output.alwaysCopiesSampleData = false
            reader.add(output)
            audio = output
        }
        guard reader.startReading() else { throw MovieWriter.translate(reader.error) }
        defer { if reader.status == .reading { reader.cancelReading() } }
        let size = edit.renderer.geometry.outputPixels
        let writer = try MovieWriter(url: file, configuration: MovieConfiguration(
            size: size, framesPerSecond: rate, codec: options.codec, bitRate: RecordingGeometry.bitRate(size: size, framesPerSecond: rate, codec: options.codec, quality: options.quality),
            audioTracks: audio == nil ? 0 : 1, isLive: false
        ))
        do {
            let limiter = PeakLimiter()
            var sound = 0.0, hasSound = audio != nil
            // Sound runs a little ahead of the picture, so the file is interleaved well and neither side waits for the other.
            func pumpSound(until time: Double) throws {
                while hasSound, sound < time { try nextSound() }
                if !hasSound { try writer.endSound() }
            }
            func nextSound() throws {
                while hasSound {
                    guard let sample = audio?.copyNextSampleBuffer() else {
                        hasSound = false
                        return
                    }
                    guard var chunk = AudioMixer.chunk(sample, offset: range.lowerBound) else { continue }
                    chunk.samples = limiter.process(chunk.samples)
                    try writer.append(AudioMixer.sampleBuffer(chunk), track: 0)
                    sound = Double(chunk.start + chunk.frames) / AudioMixer.sampleRate
                    return
                }
            }
            while let sample = video.copyNextSampleBuffer() {
                try Task.checkCancellation()
                guard let buffer = CMSampleBufferGetImageBuffer(sample) else { continue }
                let time = max(0, CMSampleBufferGetPresentationTimeStamp(sample).seconds - range.lowerBound)
                try pumpSound(until: time + 0.5)
                guard try writer.append(PixelBuffer(buffer), at: time, patience: 30, moreSound: { try pumpSound(until: sound + 0.01) }) || time == 0 else { throw KadrajError.encodingFailed }
                progress(min(0.99, time / max(length, 0.01)))
            }
            try pumpSound(until: .infinity)
            if reader.status == .failed { throw MovieWriter.translate(reader.error) }
            try await writer.finish(at: length, frameDuration: 1 / rate)
        } catch {
            writer.cancel()
            throw error
        }
    }

    /// Size of the finished file, measured by exporting pieces from all over the video with the same settings. Screen
    /// recordings stand still for a while and then change completely, so one piece alone says little.
    public func estimatedBytes(in folder: URL) async throws -> Int64 {
        let total = document.edits.duration, count = 12, length = 0.5, isShort = total <= Double(count) * length * 1.5
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let file = folder.appending(path: "estimate-\(UUID().uuidString).\(options.fileExtension)")
        defer { try? FileManager.default.removeItem(at: file) }
        func size() -> Double { Double((try? file.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0) }
        if isShort {
            try await export(to: file)
            return Int64(size())
        }
        // Joined into one video, because the encoder needs a few seconds to settle on a quality.
        var sample = document, joins = [0.0]
        sample.edits.segments = (0..<count).flatMap { index -> [EditSegment] in
            var piece = document.edits
            let start = (total - length) * Double(index) / Double(count - 1)
            piece.removeAll(after: start + length)
            piece.removeAll(before: start)
            joins.append((joins.last ?? 0) + piece.duration)
            return piece.segments.map { EditSegment(sourceStart: $0.sourceStart, sourceDuration: $0.sourceDuration, speed: $0.speed, volume: $0.volume, isMuted: $0.isMuted) }
        }
        let exporter = VideoExporter(source: source, document: sample, options: options, images: images)
        try await exporter.export(to: file)
        let simple = size() * total / max(0.1, sample.edits.duration)
        guard options.format == .mp4 else { return Int64(simple) }
        let parts = try await MovieParts(file, joins: joins, warmUp: 1.5)
        guard parts.keyFrames > 0, parts.otherFrames > 0 else { return Int64(simple) }
        let keys = (total / MovieWriter.keyFrameInterval).rounded(.up), others = max(0, total * Double(options.framesPerSecond) - keys)
        return Int64(parts.keyBytes / parts.keyFrames * keys + parts.otherBytes / parts.otherFrames * others + parts.soundBytes * total / max(0.1, sample.edits.duration))
    }
}

/// What the frames of a sample movie weigh. Pictures right after a join are left out: the real video has no jump there.
private struct MovieParts {
    var keyFrames = 0.0, keyBytes = 0.0, otherFrames = 0.0, otherBytes = 0.0, soundBytes = 0.0

    init(_ file: URL, joins: [Double], warmUp: Double) async throws {
        let asset = AVURLAsset(url: file)
        for track in try await asset.load(.tracks) {
            let reader = try AVAssetReader(asset: asset), output = AVAssetReaderTrackOutput(track: track, outputSettings: nil)
            reader.add(output)
            guard reader.startReading() else { continue }
            while let sample = output.copyNextSampleBuffer() {
                let size = Double(CMSampleBufferGetTotalSampleSize(sample)), time = CMSampleBufferGetPresentationTimeStamp(sample).seconds
                guard size > 0 else { continue }
                if track.mediaType == .audio {
                    soundBytes += size
                    continue
                }
                guard time >= warmUp else { continue }
                let notes = CMSampleBufferGetSampleAttachmentsArray(sample, createIfNecessary: false) as? [[CFString: Any]]
                if notes?.first?[kCMSampleAttachmentKey_NotSync] as? Bool != true {
                    keyFrames += 1
                    keyBytes += size
                } else if !joins.contains(where: { time > $0 - 0.03 && time < $0 + 0.07 }) {
                    otherFrames += 1
                    otherBytes += size
                }
            }
        }
    }
}
