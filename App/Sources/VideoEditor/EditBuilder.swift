import AVFoundation
import KadrajCore

/// Prepares the preview away from the main thread. Only ever used by one worker at a time.
nonisolated final class EditBuilder: @unchecked Sendable {
    private let source: VideoSource
    private let images: ImageStore
    private var last: EditRenderer?

    init(source: VideoSource, images: ImageStore) {
        self.source = source
        self.images = images
    }

    static let limit = ResolutionLimit.qhd

    func build(_ document: RecordingDocument) throws -> EditComposition {
        let geometry = VideoExporter.geometry(document, resolution: Self.limit), renderer: EditRenderer
        if let last, last.geometry == geometry, last.document.style == document.style {
            renderer = last.with(edits: document.edits)
        } else {
            renderer = try EditRenderer(document: document, geometry: geometry, cursors: source.cursors.mapValues(\.cgImage), turns: source.turns) { [images] in images[$0] }
        }
        last = renderer
        return try EditComposition(source: source, renderer: renderer, framesPerSecond: min(60, source.document.framesPerSecond))
    }
}

/// Single pictures of any source moment in the current look, including material that was cut out.
nonisolated final class StillMaker: @unchecked Sendable {
    private let builder: EditBuilder
    private let lock = NSLock()
    private var generator: AVAssetImageGenerator?
    private var document: RecordingDocument?

    init(source: VideoSource, images: ImageStore) { builder = EditBuilder(source: source, images: images) }

    /// `document` decides the look; cuts and zooms are ignored.
    func image(at time: Double, document: RecordingDocument, size: CGFloat, exact: Bool = false) async -> CGImage? {
        var plain = document
        plain.edits = EditList.full(duration: document.duration)
        plain.edits.crop = document.edits.crop
        guard let generator = lock.withLock({ generator(for: plain) }) else { return nil }
        generator.maximumSize = CGSize(width: size, height: size)
        let slack = exact ? CMTime.zero : EditTime.media(0.1)
        generator.requestedTimeToleranceBefore = slack
        generator.requestedTimeToleranceAfter = slack
        return try? await generator.image(at: EditTime.media(time.clamped(to: 0...max(0, document.duration - 0.001)))).image
    }

    private func generator(for plain: RecordingDocument) -> AVAssetImageGenerator? {
        if let generator, let document, document.style == plain.style, document.edits.crop == plain.edits.crop { return generator }
        guard let composition = try? builder.build(plain) else { return nil }
        let new = AVAssetImageGenerator(asset: composition.composition)
        new.videoComposition = composition.videoComposition
        generator = new
        document = plain
        return new
    }
}

/// Makes one picture after another from a movie.
nonisolated final class ThumbnailMaker: @unchecked Sendable {
    private let generator: AVAssetImageGenerator

    init(_ asset: AVAsset, height: CGFloat) {
        generator = AVAssetImageGenerator(asset: asset)
        generator.appliesPreferredTrackTransform = true
        generator.maximumSize = CGSize(width: 0, height: height)
    }

    func image(at time: Double, tolerance: Double) async -> CGImage? {
        generator.requestedTimeToleranceBefore = EditTime.media(tolerance)
        generator.requestedTimeToleranceAfter = EditTime.media(tolerance)
        return try? await generator.image(at: EditTime.media(time)).image
    }
}

/// Small pictures for the timeline. Loads what is visible, newest request first, and keeps a limited number.
final class Filmstrip {
    static let height: CGFloat = 50
    private static let limit = 400

    let aspect: CGFloat
    private(set) var images: [Int: CGImage] = [:]
    private var sorted: [Int] = []
    private var wanted: [Int] = []
    private var tolerance = 0.05
    private var loading: Task<Void, Never>?
    private let maker: ThumbnailMaker?
    var onImage: () -> Void = {}

    init(source: VideoSource) {
        aspect = source.pixelSize.width / max(1, source.pixelSize.height)
        maker = source.screenAsset.map { ThumbnailMaker($0, height: Self.height * 2) }
    }

    /// Width of one picture on the timeline.
    var tileWidth: CGFloat { (Self.height * aspect).clamped(to: 28...180) }

    private static func key(_ time: Double) -> Int { Int((time * 1000).rounded()) }

    /// The picture of that moment, or the closest one there is until it has loaded.
    func image(at time: Double) -> CGImage? {
        let key = Self.key(time)
        if let hit = images[key] { return hit }
        guard !sorted.isEmpty else { return nil }
        var low = 0, high = sorted.count
        while low < high {
            let middle = (low + high) / 2
            if sorted[middle] < key { low = middle + 1 } else { high = middle }
        }
        let near = [low - 1, low].filter(sorted.indices.contains).min { abs(sorted[$0] - key) < abs(sorted[$1] - key) }
        return near.flatMap { images[sorted[$0]] }
    }

    func want(_ times: [Double], span: Double) {
        wanted = times.map(Self.key).filter { images[$0] == nil }
        tolerance = max(0.02, span / 2)
        guard loading == nil, !wanted.isEmpty, let maker else { return }
        loading = Task { [weak self] in
            while let self, let key = self.next(), !Task.isCancelled {
                let image = await maker.image(at: Double(key) / 1000, tolerance: self.tolerance)
                guard !Task.isCancelled else { return }
                self.store(image, key)
            }
            self?.loading = nil
        }
    }

    private func next() -> Int? { wanted.isEmpty ? nil : wanted.removeFirst() }

    private func store(_ image: CGImage?, _ key: Int) {
        guard let image, images[key] == nil else { return }
        images[key] = image
        sorted.insert(key, at: sorted.firstIndex { $0 > key } ?? sorted.count)
        if sorted.count > Self.limit {
            // The one farthest from what is being looked at goes first.
            let far = abs(sorted[0] - key) > abs(sorted[sorted.count - 1] - key) ? 0 : sorted.count - 1
            images[sorted.remove(at: far)] = nil
        }
        onImage()
    }

    func cancel() {
        loading?.cancel()
        loading = nil
        wanted = []
    }
}
