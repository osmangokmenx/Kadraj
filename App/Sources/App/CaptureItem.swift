import AppKit
import KadrajCore
import Observation

/// One finished screenshot or recording, as shown by cards, pins and the history.
@Observable
final class CaptureItem: Identifiable {
    let id: UUID
    let kind: CaptureKind
    let date: Date
    /// File name without extension.
    var name: String
    let pixelSize: CGSize
    let scale: CGFloat
    var appName: String?
    var windowTitle: String?
    let duration: Double?
    var thumbnail: SendableImage?
    /// Original file in the history or session folder.
    private(set) var file: URL?
    /// Copy with a proper name in the chosen format, ready to drag or paste.
    private(set) var shareFile: URL?
    /// Where the person's copy was saved.
    var savedFile: URL?
    /// Whether the video editor can open it. A GIF only when its layers were kept.
    var isEditableVideo = false
    /// Decoded pixels, only until the file exists.
    @ObservationIgnored private var pixels: SendableImage?
    @ObservationIgnored private var writing: Task<Void, any Error>?

    init(kind: CaptureKind, name: String, pixelSize: CGSize, scale: CGFloat, duration: Double? = nil, thumbnail: SendableImage?, pixels: SendableImage? = nil, id: UUID = UUID(), date: Date = Date()) {
        self.kind = kind
        self.name = name
        self.pixelSize = pixelSize
        self.scale = scale
        self.duration = duration
        self.thumbnail = thumbnail
        self.pixels = pixels
        self.id = id
        self.date = date
    }

    var isVideo: Bool { kind == .recording || kind == .gif }
    var isPicture: Bool { !isVideo }
    var pointSize: CGSize { CGSize(width: pixelSize.width / max(scale, 1), height: pixelSize.height / max(scale, 1)) }

    func startWriting(_ work: Task<(file: URL, share: URL), any Error>) {
        writing = Task {
            let result = try await work.value
            file = result.file
            shareFile = result.share
            pixels = nil
        }
    }

    func finish(file: URL, share: URL) {
        self.file = file
        shareFile = share
    }

    /// Waits until the files are on disk.
    func ready() async throws -> (file: URL, share: URL) {
        try await writing?.value
        guard let file, let shareFile else { throw KadrajError.fileNotReadable }
        return (file, shareFile)
    }

    func image() async throws -> SendableImage {
        if let pixels { return pixels }
        let url = try await ready().file
        return try await Task.detached(priority: .userInitiated) { SendableImage(try ImageLoader.load(url).image) }.value
    }
}
