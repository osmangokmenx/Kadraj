import AVFoundation
import CoreGraphics
import CryptoKit
import Foundation

/// A movie or an editable recording, opened for editing. Never written to.
public struct VideoSource: @unchecked Sendable {
    public struct Track: @unchecked Sendable {
        public let track: AVAssetTrack
        public let range: CMTimeRange
    }

    /// Describes the untouched source: its size, events and the look it was recorded with.
    public let document: RecordingDocument
    public let screen: Track
    public let webcam: Track?
    public let audio: [Track]
    public let cursors: [Int: SendableImage]
    /// Pointer, clicks, keys and camera are separate from the picture and can still be restyled.
    public let isLayered: Bool
    /// Quarter turns clockwise that bring the picture upright.
    public let turns: Int
    /// File shown to the person.
    public let url: URL

    public var duration: Double { document.duration }
    public var pixelSize: CGSize { CGSize(width: document.sourceSize.width * document.pixelScale, height: document.sourceSize.height * document.pixelScale) }
    /// The moving picture alone, for thumbnails.
    public var screenAsset: AVAsset? { screen.track.asset }
    public var hasKeys: Bool { !document.events.keys.isEmpty }

    /// The assets own their tracks only weakly, so they are kept here.
    private let assets: [AVURLAsset]

    /// Opens any movie macOS can decode.
    public init(movie url: URL, scale: Double = 1) async throws {
        let asset = AVURLAsset(url: url, options: [AVURLAssetPreferPreciseDurationAndTimingKey: true])
        guard let video = try? await asset.loadTracks(withMediaType: .video).first, let loaded = try? await Self.track(video) else { throw KadrajError.fileNotReadable }
        let (size, transform, rate) = try await video.load(.naturalSize, .preferredTransform, .nominalFrameRate)
        let duration = loaded.range.end.seconds
        guard duration.isFinite, duration > 0.05, size.width >= 16, size.height >= 16 else { throw KadrajError.fileNotReadable }
        turns = Self.turns(transform)
        let upright = turns % 2 == 0 ? size : CGSize(width: size.height, height: size.width)
        var style = RecordingStyle()
        style.pointer = .hidden
        style.clickRipple = false
        style.clickPress = false
        document = RecordingDocument(
            sourceSize: CGSize(width: upright.width / scale, height: upright.height / scale), pixelScale: scale, framesPerSecond: Self.frameRate(rate),
            duration: duration, events: EventTimeline(), style: style, media: [MediaReference(role: .screen, file: url.lastPathComponent)]
        )
        screen = loaded
        webcam = nil
        var sounds: [Track] = []
        for track in try await asset.loadTracks(withMediaType: .audio) { if let sound = try? await Self.track(track) { sounds.append(sound) } }
        audio = sounds
        cursors = [:]
        isLayered = false
        self.url = url
        assets = [asset]
    }

    /// Opens the separate layers of an editable recording. `url` is the finished movie that belongs to it.
    public init(package folder: URL, url: URL) async throws {
        let package = try RecordingPackageReader(url: folder)
        guard let file = package.file(.screen) else { throw KadrajError.projectCorrupt }
        var opened: [AVURLAsset] = []
        func load(_ file: URL, _ type: AVMediaType) async throws -> Track {
            let asset = AVURLAsset(url: file, options: [AVURLAssetPreferPreciseDurationAndTimingKey: true])
            guard let track = try? await asset.loadTracks(withMediaType: type).first else { throw KadrajError.projectCorrupt }
            opened.append(asset)
            return try await Self.track(track)
        }
        screen = try await load(file, .video)
        webcam = if let camera = package.file(.webcam) { try? await load(camera, .video) } else { nil }
        var sounds: [Track] = []
        for role in [MediaReference.Role.systemAudio, .microphone] { if let sound = package.file(role) { sounds.append(try await load(sound, .audio)) } }
        audio = sounds
        document = package.document
        cursors = package.cursorImages().mapValues(SendableImage.init)
        isLayered = true
        turns = 0
        self.url = url
        assets = opened
    }

    private static func track(_ track: AVAssetTrack) async throws -> Track { Track(track: track, range: try await track.load(.timeRange)) }

    static func turns(_ transform: CGAffineTransform) -> Int { ((Int((atan2(transform.b, transform.a) / (.pi / 2)).rounded()) % 4) + 4) % 4 }

    /// Common rates are stored slightly off, and recordings with still passages report a low average.
    static func frameRate(_ nominal: Float) -> Double {
        let rate = Double(nominal)
        guard rate.isFinite, rate > 1 else { return 30 }
        return [24, 25, 30, 50, 60].first { $0 >= rate - 0.5 } ?? 60
    }

    /// Names the project folder of a file outside the history. A changed file gets a new project.
    public static func projectKey(for url: URL) -> String {
        let values = try? url.resourceValues(forKeys: [.fileSizeKey, .contentModificationDateKey])
        let text = "\(url.standardizedFileURL.path)|\(values?.fileSize ?? 0)|\(Int(values?.contentModificationDate?.timeIntervalSince1970 ?? 0))"
        return SHA256.hash(data: Data(text.utf8)).prefix(16).map { String(format: "%02x", $0) }.joined()
    }
}

/// The saved edits of one video: a folder with the document and the images it uses.
public struct VideoProjectStore: Sendable {
    public static let documentName = "edit.json"
    public let folder: URL
    public init(folder: URL) { self.folder = folder }

    private var file: URL { folder.appending(path: Self.documentName) }

    /// The stored document, or `nil` when there is none yet. Edits that no longer fit the video are ignored.
    public func load(for source: VideoSource) throws -> RecordingDocument? {
        guard FileManager.default.fileExists(atPath: file.path) else { return nil }
        guard let data = try? Data(contentsOf: file) else { throw KadrajError.fileNotReadable }
        var document = try RecordingDocument(data: data)
        guard abs(document.duration - source.duration) < 0.1, let edits = document.edits.validated(sourceDuration: source.duration) else { return nil }
        document.edits = edits
        return document
    }

    public func save(_ document: RecordingDocument) throws {
        do {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            var copy = document
            // Events live in the recording itself; typed keys are not written a second time.
            copy.events = EventTimeline()
            try ImageExporter.writeFile(copy.encoded(), to: file)
        } catch { throw DiskSpace.isOutOfSpace(error) ? KadrajError.diskFull : error }
    }

    public func saveImage(_ image: CGImage, id: UUID) throws {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try ImageExporter.write(image, options: .init(format: .png), to: folder.appending(path: "image-\(id.uuidString).png"))
    }

    public func image(_ id: UUID) -> CGImage? { try? ImageLoader.load(folder.appending(path: "image-\(id.uuidString).png")).image }

    /// Forgets the edits. The video itself is not affected.
    public func reset() throws { if FileManager.default.fileExists(atPath: file.path) { try FileManager.default.removeItem(at: file) } }

    /// Removes projects nobody opened for a long time.
    public static func removeUnused(in root: URL, olderThan days: Int, now: Date = Date()) {
        for folder in (try? FileManager.default.contentsOfDirectory(at: root, includingPropertiesForKeys: nil)) ?? [] {
            let date = (try? folder.appending(path: documentName).resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate ?? .distantPast
            if now.timeIntervalSince(date) > Double(days) * 86_400 { try? FileManager.default.removeItem(at: folder) }
        }
    }
}
