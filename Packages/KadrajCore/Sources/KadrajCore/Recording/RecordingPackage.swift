import AVFoundation
import CoreMedia
import Foundation
import ImageIO

/// Folder format for a recording whose sources stay separate: `recording.json`, clean media tracks and cursor images.
/// Written next to the finished movie when recordings are kept editable.
public enum RecordingPackage {
    public static let fileExtension = "kadrajrec"
    static let documentName = "recording.json"
    static let screenName = "screen.mov"
    static let webcamName = "webcam.mov"
    static func audioName(_ source: AudioSource) -> String { source == .system ? "system.caf" : "microphone.caf" }
    static func cursorName(_ index: Int) -> String { "cursor-\(index).png" }
}

/// Writes a package while recording. Attach it to `RecordingEngine` as a sink.
public final class RecordingPackageWriter: RecordingSink, @unchecked Sendable {
    private struct Audio: @unchecked Sendable { let buffer: AVAudioPCMBuffer }

    public let url: URL
    private let framesPerSecond: Double
    private let queue = DispatchQueue(label: "io.github.kadraj.package", qos: .userInitiated)
    // Only touched on `queue`.
    private var movies: [String: MovieWriter] = [:]
    private var audioFiles: [AudioSource: AVAudioFile] = [:]
    private var mixers: [AudioSource: AudioMixer] = [:]
    private var failure: (any Error)?
    private var cancelled = false

    public init(url: URL, framesPerSecond: Double) throws {
        self.url = url
        self.framesPerSecond = framesPerSecond
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
    }

    private func enqueue(_ work: @escaping @Sendable (RecordingPackageWriter) throws -> Void) {
        queue.async { [self] in
            guard failure == nil, !cancelled else { return }
            do { try work(self) } catch { failure = error }
        }
    }

    private func movie(_ name: String, for frame: PixelBuffer) throws -> MovieWriter {
        if let existing = movies[name] { return existing }
        let size = CGSize(width: frame.width, height: frame.height)
        let writer = try MovieWriter(url: url.appending(path: name), configuration: MovieConfiguration(
            size: size, framesPerSecond: framesPerSecond, codec: .hevc,
            bitRate: RecordingGeometry.bitRate(size: size, framesPerSecond: framesPerSecond, codec: .hevc, quality: .high), audioTracks: 0
        ))
        movies[name] = writer
        return writer
    }

    public func screen(_ frame: PixelBuffer, at time: Double) {
        enqueue { _ = try $0.movie(RecordingPackage.screenName, for: frame).append(frame, at: time, patience: 0.1) }
    }

    public func webcam(_ frame: PixelBuffer, at time: Double) {
        enqueue { _ = try $0.movie(RecordingPackage.webcamName, for: frame).append(frame, at: time, patience: 0.1) }
    }

    public func cursor(_ index: Int, image: SendableImage) {
        enqueue { try ImageExporter.write(image.cgImage, options: .init(format: .png), to: $0.url.appending(path: RecordingPackage.cursorName(index))) }
    }

    public func audio(_ buffer: AVAudioPCMBuffer, source: AudioSource, at time: Double) {
        let box = Audio(buffer: buffer)
        enqueue { writer in
            // One lane per file keeps gaps and drift handling identical to the finished recording.
            let mixer = try writer.mixers[source] ?? AudioMixer(sources: [source], separate: false)
            writer.mixers[source] = mixer
            try mixer.add(box.buffer, from: source, mediaTime: time)
            try writer.write(mixer.drain(deadline: time - 1), source: source)
        }
    }

    private func write(_ chunks: [(track: Int, chunk: AudioChunk)], source: AudioSource) throws {
        for (_, chunk) in chunks {
            let settings: [String: Any] = [
                AVFormatIDKey: kAudioFormatLinearPCM, AVSampleRateKey: AudioMixer.sampleRate, AVNumberOfChannelsKey: 2,
                AVLinearPCMBitDepthKey: 16, AVLinearPCMIsFloatKey: false, AVLinearPCMIsBigEndianKey: false
            ]
            let file = try audioFiles[source] ?? AVAudioFile(forWriting: url.appending(path: RecordingPackage.audioName(source)), settings: settings, commonFormat: .pcmFormatFloat32, interleaved: true)
            audioFiles[source] = file
            guard let buffer = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: AVAudioFrameCount(chunk.frames)), let data = buffer.floatChannelData?[0] else { continue }
            buffer.frameLength = AVAudioFrameCount(chunk.frames)
            chunk.samples.withUnsafeBufferPointer { if let base = $0.baseAddress { data.update(from: base, count: chunk.samples.count) } }
            try file.write(from: buffer)
        }
    }

    public func finish(_ document: RecordingDocument) async throws {
        let (writers, sources) = try queue.sync { () throws -> ([String: MovieWriter], [AudioSource]) in
            if let failure { throw failure }
            for (source, mixer) in mixers { try write(mixer.drain(deadline: 0, finalEnd: document.duration), source: source) }
            defer { audioFiles.removeAll() }
            return (movies, Array(audioFiles.keys))
        }
        for writer in writers.values { try await writer.finish(at: document.duration, frameDuration: 1 / framesPerSecond) }
        var document = document
        document.media = writers.keys.sorted().map { MediaReference(role: $0 == RecordingPackage.screenName ? .screen : .webcam, file: $0) }
            + sources.sorted { $0.rawValue < $1.rawValue }.map { MediaReference(role: $0 == .system ? .systemAudio : .microphone, file: RecordingPackage.audioName($0)) }
        try ImageExporter.writeFile(document.encoded(), to: url.appending(path: RecordingPackage.documentName))
    }

    public func cancel() {
        queue.sync {
            cancelled = true
            movies.values.forEach { $0.cancel() }
            audioFiles.removeAll()
        }
        try? FileManager.default.removeItem(at: url)
    }
}

/// Opens a package and gives access to its sources by time.
public struct RecordingPackageReader: Sendable {
    public let url: URL
    public let document: RecordingDocument

    public init(url: URL) throws {
        self.url = url
        guard let data = try? Data(contentsOf: url.appending(path: RecordingPackage.documentName)) else { throw KadrajError.fileNotReadable }
        document = try RecordingDocument(data: data)
        for media in document.media {
            guard !media.file.contains("/"), !media.file.hasPrefix("."), FileManager.default.fileExists(atPath: url.appending(path: media.file).path) else {
                throw KadrajError.projectCorrupt
            }
        }
    }

    public func file(_ role: MediaReference.Role) -> URL? { document.media.first { $0.role == role }.map { url.appending(path: $0.file) } }

    public func cursorImages() -> [Int: CGImage] {
        var images: [Int: CGImage] = [:]
        for index in document.events.cursors.indices { images[index] = try? ImageLoader.load(url.appending(path: RecordingPackage.cursorName(index))).image }
        return images
    }

    /// The frame visible at a source time.
    public func frame(_ role: MediaReference.Role, at time: Double) async throws -> PixelBuffer? {
        guard let file = file(role) else { return nil }
        let asset = AVURLAsset(url: file)
        guard let track = try await asset.loadTracks(withMediaType: .video).first else { return nil }
        let reader = try AVAssetReader(asset: asset)
        let output = AVAssetReaderTrackOutput(track: track, outputSettings: [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA, kCVPixelBufferMetalCompatibilityKey as String: true
        ])
        reader.add(output)
        // Start early: with variable frame rates the visible frame can be up to one heartbeat old.
        reader.timeRange = CMTimeRange(start: CMTime(seconds: max(0, time - 1.2), preferredTimescale: 60_000), end: CMTime(seconds: time + 0.001, preferredTimescale: 60_000))
        guard reader.startReading() else { throw KadrajError.fileNotReadable }
        var result: PixelBuffer?
        while let sample = output.copyNextSampleBuffer() {
            if let buffer = CMSampleBufferGetImageBuffer(sample) { result = PixelBuffer(buffer) }
        }
        return result
    }
}
