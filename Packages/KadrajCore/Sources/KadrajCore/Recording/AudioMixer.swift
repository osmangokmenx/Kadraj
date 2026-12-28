import AVFoundation
import CoreMedia
import Foundation

public enum AudioSource: Int, CaseIterable, Sendable { case system, microphone }

/// Interleaved 48 kHz stereo floats at a fixed position of the media timeline.
struct AudioChunk: Sendable, Equatable {
    var start: Int
    var samples: [Float]
    var frames: Int { samples.count / 2 }
}

/// Places every source on one sample timeline, then mixes. Sources may use any format, change it on the way, start late,
/// have gaps, or run on a slightly different clock.
/// Not thread safe by itself: each owner keeps it on one serial queue.
final class AudioMixer: @unchecked Sendable {
    static let sampleRate = 48_000.0

    private struct Lane {
        var converter: AVAudioConverter?
        var inputFormat: AVAudioFormat?
        var samples: [Float] = []
        /// Timeline position of `samples[0]`.
        var start = 0
        var active = false
        var end: Int { start + samples.count / 2 }
    }

    private let output: AVAudioFormat
    private var lanes: [AudioSource: Lane] = [:]
    /// Everything before this position has been handed out.
    private(set) var emitted = 0
    /// One per output track, so the gain carries on smoothly from block to block.
    private let limiters: [PeakLimiter]
    let separate: Bool
    /// Hard re-alignments after a gap or a device change.
    private(set) var realignments = 0

    init(sources: Set<AudioSource>, separate: Bool) throws {
        guard let output = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: Self.sampleRate, channels: 2, interleaved: true) else {
            throw KadrajError.recordingFailed("audio format")
        }
        self.output = output
        self.separate = separate && sources.count > 1
        for source in sources { lanes[source] = Lane() }
        limiters = (0..<max(1, sources.count)).map { _ in PeakLimiter() }
    }

    var trackCount: Int { lanes.isEmpty ? 0 : separate ? lanes.count : 1 }

    /// Adds a buffer whose first sample belongs to `mediaTime` seconds.
    func add(_ buffer: AVAudioPCMBuffer, from source: AudioSource, mediaTime: Double) throws {
        guard var lane = lanes[source], buffer.frameLength > 0 else { return }
        if lane.inputFormat != buffer.format {
            // A new device or rate: finish with the old converter and continue at the new buffer's own time.
            lane.converter = AVAudioConverter(from: buffer.format, to: output)
            lane.converter?.primeMethod = .none
            lane.inputFormat = buffer.format
            if buffer.format.channelCount == 1 { lane.converter?.channelMap = [0, 0] }
        }
        guard let converter = lane.converter else { throw KadrajError.recordingFailed("audio converter") }
        let capacity = AVAudioFrameCount(Double(buffer.frameLength) * Self.sampleRate / buffer.format.sampleRate) + 64
        guard let converted = AVAudioPCMBuffer(pcmFormat: output, frameCapacity: capacity) else { return }
        nonisolated(unsafe) var pending: AVAudioPCMBuffer? = buffer
        var failure: NSError?
        let status = converter.convert(to: converted, error: &failure) { _, state in
            guard let next = pending else {
                state.pointee = .noDataNow
                return nil
            }
            pending = nil
            state.pointee = .haveData
            return next
        }
        if status == .error { throw failure ?? KadrajError.recordingFailed("audio conversion") }
        guard converted.frameLength > 0, let data = converted.floatChannelData?[0] else {
            lanes[source] = lane
            return
        }
        var samples = Array(UnsafeBufferPointer(start: data, count: Int(converted.frameLength) * 2))
        let expected = Int((mediaTime * Self.sampleRate).rounded())

        if !lane.active || lane.samples.isEmpty && lane.start < emitted {
            lane.active = true
            lane.start = max(expected, emitted)
            lane.samples.removeAll(keepingCapacity: true)
            if expected < lane.start { samples = Array(samples.dropFirst((lane.start - expected) * 2)) }
            lane.samples = samples
        } else {
            let error = expected - lane.end
            if abs(error) > 2400 {
                // More than 50 ms off: a real gap or overlap.
                realignments += 1
                if error > 0 {
                    lane.samples += [Float](repeating: 0, count: error * 2)
                } else {
                    samples = Array(samples.dropFirst(-error * 2))
                }
            } else if abs(error) > 192 {
                // Clock drift: stretch by at most 0.2 %, far below what can be heard.
                let frames = samples.count / 2, limit = max(1, frames / 500)
                samples = Self.stretched(samples, to: frames + error.clamped(to: -limit...limit))
            }
            lane.samples += samples
        }
        lanes[source] = lane
    }

    static func stretched(_ samples: [Float], to frames: Int) -> [Float] {
        let count = samples.count / 2
        guard frames > 1, count > 1, frames != count else { return samples }
        var result = [Float](repeating: 0, count: frames * 2)
        let step = Double(count - 1) / Double(frames - 1)
        for i in 0..<frames {
            let position = Double(i) * step, low = min(Int(position), count - 2), t = Float(position - Double(low))
            for c in 0..<2 { result[i * 2 + c] = samples[low * 2 + c] * (1 - t) + samples[(low + 1) * 2 + c] * t }
        }
        return result
    }

    /// Hands out finished audio. Waits for the slowest source, but never holds back anything older than `deadline`.
    func drain(deadline: Double, finalEnd: Double? = nil) -> [(track: Int, chunk: AudioChunk)] {
        guard !lanes.isEmpty else { return [] }
        var end: Int
        if let finalEnd {
            end = Int((finalEnd * Self.sampleRate).rounded())
        } else {
            let slowest = lanes.values.map { $0.active ? $0.end : 0 }.min() ?? 0
            end = max(slowest, Int(deadline * Self.sampleRate))
            // Steady block sizes keep the encoder efficient.
            end = emitted + max(0, end - emitted) / 1024 * 1024
        }
        guard end > emitted else { return [] }
        let count = (end - emitted) * 2
        var parts: [(AudioSource, [Float])] = []
        for source in AudioSource.allCases {
            guard var lane = lanes[source] else { continue }
            var block = [Float](repeating: 0, count: count)
            let low = max(emitted, lane.start), high = min(end, lane.end)
            if high > low {
                block.replaceSubrange(((low - emitted) * 2)..<((high - emitted) * 2), with: lane.samples[((low - lane.start) * 2)..<((high - lane.start) * 2)])
            }
            if lane.active, end > lane.start {
                lane.samples.removeFirst(min(lane.samples.count, (end - lane.start) * 2))
                lane.start = end
            }
            lanes[source] = lane
            parts.append((source, block))
        }
        let start = emitted
        emitted = end
        if separate { return parts.enumerated().map { ($0.offset, AudioChunk(start: start, samples: limiters[$0.offset].process($0.element.1))) } }
        var mix = parts[0].1
        for part in parts.dropFirst() { for i in 0..<count { mix[i] += part.1[i] } }
        return [(0, AudioChunk(start: start, samples: limiters[0].process(mix)))]
    }

    // MARK: Conversion

    static func pcm(_ sample: CMSampleBuffer) -> AVAudioPCMBuffer? {
        guard let description = CMSampleBufferGetFormatDescription(sample) else { return nil }
        let format = AVAudioFormat(cmAudioFormatDescription: description), frames = AVAudioFrameCount(CMSampleBufferGetNumSamples(sample))
        guard frames > 0, let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: frames) else { return nil }
        buffer.frameLength = frames
        guard CMSampleBufferCopyPCMDataIntoAudioBufferList(sample, at: 0, frameCount: Int32(frames), into: buffer.mutableAudioBufferList) == noErr else { return nil }
        return buffer
    }

    /// Part of a buffer, for the edges of a pause.
    static func slice(_ buffer: AVAudioPCMBuffer, from: Int, count: Int) -> AVAudioPCMBuffer? {
        guard from >= 0, count > 0, from + count <= Int(buffer.frameLength),
              let part = AVAudioPCMBuffer(pcmFormat: buffer.format, frameCapacity: AVAudioFrameCount(count)) else { return nil }
        part.frameLength = AVAudioFrameCount(count)
        let source = UnsafeMutableAudioBufferListPointer(UnsafeMutablePointer(mutating: buffer.audioBufferList)), target = UnsafeMutableAudioBufferListPointer(part.mutableAudioBufferList)
        let stride = Int(buffer.format.streamDescription.pointee.mBytesPerFrame)
        for (a, b) in zip(source, target) {
            guard let from8 = a.mData, let to = b.mData else { return nil }
            memcpy(to, from8 + from * stride, count * stride)
        }
        return part
    }

    /// What an asset reader has to deliver so that `chunk` can read it.
    static let readerSettings: [String: any Sendable] = [
        AVFormatIDKey: kAudioFormatLinearPCM, AVSampleRateKey: sampleRate, AVNumberOfChannelsKey: 2, AVLinearPCMBitDepthKey: 32,
        AVLinearPCMIsFloatKey: true, AVLinearPCMIsBigEndianKey: false, AVLinearPCMIsNonInterleaved: false
    ]

    static func chunk(_ sample: CMSampleBuffer, offset: Double) -> AudioChunk? {
        guard let block = CMSampleBufferGetDataBuffer(sample) else { return nil }
        let bytes = CMBlockBufferGetDataLength(block)
        guard bytes >= 8 else { return nil }
        var samples = [Float](repeating: 0, count: bytes / 4)
        let status = samples.withUnsafeMutableBytes { raw in raw.baseAddress.map { CMBlockBufferCopyDataBytes(block, atOffset: 0, dataLength: bytes / 4 * 4, destination: $0) } }
        guard status == noErr else { return nil }
        let start = Int(((CMSampleBufferGetPresentationTimeStamp(sample).seconds - offset) * sampleRate).rounded())
        return AudioChunk(start: max(0, start), samples: samples)
    }

    static func sampleBuffer(_ chunk: AudioChunk) throws -> CMSampleBuffer {
        var description = AudioStreamBasicDescription(
            mSampleRate: sampleRate, mFormatID: kAudioFormatLinearPCM, mFormatFlags: kAudioFormatFlagIsFloat | kAudioFormatFlagIsPacked,
            mBytesPerPacket: 8, mFramesPerPacket: 1, mBytesPerFrame: 8, mChannelsPerFrame: 2, mBitsPerChannel: 32, mReserved: 0
        )
        var format: CMAudioFormatDescription?
        CMAudioFormatDescriptionCreate(allocator: nil, asbd: &description, layoutSize: 0, layout: nil, magicCookieSize: 0, magicCookie: nil, extensions: nil, formatDescriptionOut: &format)
        let bytes = chunk.samples.count * 4
        var block: CMBlockBuffer?
        CMBlockBufferCreateWithMemoryBlock(allocator: nil, memoryBlock: nil, blockLength: bytes, blockAllocator: nil, customBlockSource: nil, offsetToData: 0, dataLength: bytes, flags: 0, blockBufferOut: &block)
        guard let format, let block else { throw KadrajError.recordingFailed("audio buffer") }
        _ = chunk.samples.withUnsafeBytes { raw in raw.baseAddress.map { CMBlockBufferReplaceDataBytes(with: $0, blockBuffer: block, offsetIntoDestination: 0, dataLength: bytes) } }
        var sample: CMSampleBuffer?
        CMAudioSampleBufferCreateReadyWithPacketDescriptions(
            allocator: nil, dataBuffer: block, formatDescription: format, sampleCount: chunk.frames,
            presentationTimeStamp: CMTime(value: Int64(chunk.start), timescale: Int32(sampleRate)), packetDescriptions: nil, sampleBufferOut: &sample
        )
        guard let sample else { throw KadrajError.recordingFailed("audio sample") }
        return sample
    }
}

/// Turns loud passages down smoothly instead of cutting their tops off. Works on interleaved stereo.
final class PeakLimiter {
    static let ceiling: Float = 0.97
    private var gain: Float = 1

    func process(_ input: [Float]) -> [Float] {
        let ceiling = Self.ceiling, block = 64 * 2
        var output = input
        for start in stride(from: 0, to: input.count, by: block) {
            let end = min(start + block, input.count)
            // Look one block ahead so the gain is already down when the peak arrives.
            var peak: Float = 0
            for i in start..<min(end + block, input.count) { peak = max(peak, abs(input[i])) }
            let wanted = peak > ceiling ? ceiling / peak : 1
            let target = wanted < gain ? wanted : min(1, gain + (wanted - gain) * 0.012)
            let frames = Float((end - start) / 2)
            for i in start..<end {
                let t = Float((i - start) / 2 + 1) / frames
                output[i] = (input[i] * (gain + (target - gain) * t)).clamped(to: -ceiling...ceiling)
            }
            gain = target
        }
        return output
    }
}

public enum AudioLevel {
    /// Loudest sample of a buffer mapped to 0...1 on a -54 dB scale.
    public static func level(_ sample: CMSampleBuffer) -> Float {
        guard let buffer = AudioMixer.pcm(sample),
              let format = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: buffer.format.sampleRate, channels: buffer.format.channelCount, interleaved: false) else { return 0 }
        let floats: AVAudioPCMBuffer
        if buffer.format == format {
            floats = buffer
        } else {
            guard let converter = AVAudioConverter(from: buffer.format, to: format), let target = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: buffer.frameLength),
                  (try? converter.convert(to: target, from: buffer)) != nil else { return 0 }
            floats = target
        }
        var peak: Float = 0
        for channel in 0..<Int(format.channelCount) {
            guard let data = floats.floatChannelData?[channel] else { continue }
            for i in 0..<Int(floats.frameLength) { peak = max(peak, abs(data[i])) }
        }
        return level(peak: peak)
    }

    public static func level(peak: Float) -> Float { peak <= 0.000_01 ? 0 : ((20 * log10(peak) + 54) / 54).clamped(to: 0...1) }
}
