import AVFoundation
import Foundation

/// Loudness over source time, detailed enough to draw at any timeline zoom.
public struct Waveform: Equatable, Sendable {
    public static let rate = 100.0
    /// Loudest sample of each hundredth of a second, 0...1.
    public let peaks: [Float]

    public init(peaks: [Float]) { self.peaks = peaks }

    public var isSilent: Bool { !peaks.contains { $0 > 0.001 } }

    /// Loudest value in a stretch of source time.
    public func peak(from start: Double, to end: Double) -> Float {
        let first = max(0, Int((start * Self.rate).rounded(.down))), last = min(peaks.count, max(first + 1, Int((end * Self.rate).rounded(.up))))
        guard first < last else { return 0 }
        return peaks[first..<last].max() ?? 0
    }

    /// Reads all sound of a video once. `nil` when it has none.
    public static func load(_ source: VideoSource) async throws -> Waveform? {
        guard !source.audio.isEmpty else { return nil }
        return try await Task.detached(priority: .utility) {
            var peaks = [Float](repeating: 0, count: Int((source.duration * rate).rounded(.up)))
            let bucket = Int(AudioMixer.sampleRate / rate)
            for sound in source.audio {
                guard let asset = sound.track.asset else { continue }
                let reader = try AVAssetReader(asset: asset), output = AVAssetReaderTrackOutput(track: sound.track, outputSettings: AudioMixer.readerSettings)
                output.alwaysCopiesSampleData = false
                reader.add(output)
                guard reader.startReading() else { throw KadrajError.fileNotReadable }
                while let sample = output.copyNextSampleBuffer() {
                    if Task.isCancelled {
                        reader.cancelReading()
                        throw CancellationError()
                    }
                    guard let chunk = AudioMixer.chunk(sample, offset: 0) else { continue }
                    for frame in 0..<chunk.frames {
                        let index = (chunk.start + frame) / bucket
                        guard peaks.indices.contains(index) else { continue }
                        peaks[index] = max(peaks[index], abs(chunk.samples[frame * 2]), abs(chunk.samples[frame * 2 + 1]))
                    }
                }
            }
            return Waveform(peaks: peaks.map { min(1, $0) })
        }.cancellable()
    }
}
