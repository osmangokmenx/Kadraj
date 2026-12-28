import AppKit
import KadrajCore
import UniformTypeIdentifiers

/// Turns captured pixels and finished recordings into files, history entries and pasteboard content.
final class Library {
    let store: HistoryStore?
    private let settings: SettingsStore
    private var indexing: Task<Void, Never>?
    /// Called after the history changed.
    var onChange: () -> Void = {}
    /// Videos open in the editor; tidying up leaves them alone.
    var openVideos: () -> Set<UUID> = { [] }
    /// Called before entries are deleted, so their editors can close.
    var onDelete: (Set<UUID>) -> Void = { _ in }

    init(settings: SettingsStore) {
        self.settings = settings
        store = try? HistoryStore(folder: Brand.historyFolder)
        // Files of cards from the previous run.
        try? FileManager.default.removeItem(at: Brand.sessionFolder)
        settings.observe { [weak self] old, new in
            if new.history.indexText, !old.history.indexText { self?.indexSoon() }
            if new.history.retention != old.history.retention { self?.pruneSoon() }
        }
    }

    // MARK: Adding

    private func makeName(_ kind: CaptureKind, size: CGSize, app: String?, title: String?, date: Date) -> String {
        let template = settings.value.general.filenameTemplate
        let context = FilenameContext(date: date, kind: kind.name, app: app, title: title, width: Int(size.width), height: Int(size.height), counter: settings.value.general.nextCounter)
        if template.contains("{counter}") { settings.value.general.nextCounter += 1 }
        return FilenameTemplate.render(template, context: context)
    }

    private func exportOptions(scale: CGFloat) -> ImageExportOptions {
        let capture = settings.value.capture
        return ImageExportOptions(format: capture.format, quality: capture.quality, scale: scale, downscaleTo1x: capture.downscaleTo1x, convertToSRGB: capture.convertToSRGB)
    }

    /// Returns as soon as the thumbnail exists; files are written in the background.
    func add(_ image: SendableImage, kind: CaptureKind = .screenshot, scale: CGFloat, app: String? = nil, title: String? = nil) async -> CaptureItem {
        let thumbnail = await Task.detached(priority: .userInitiated) { Self.thumbnail(image) }.value
        let date = Date(), name = makeName(kind, size: image.size, app: app, title: title, date: date)
        let item = CaptureItem(kind: kind, name: name, pixelSize: image.size, scale: scale, thumbnail: thumbnail, pixels: image, date: date)
        item.appName = app
        item.windowTitle = title
        var options = exportOptions(scale: scale)
        // Very long captures do not fit every format.
        if max(image.width, image.height) > options.format.maxDimension { options.format = .png }
        let id = item.id, history = settings.value.history.enabled ? store : nil
        let entry = HistoryEntry(id: id, kind: kind, date: date, fileName: "", displayName: name, width: image.width, height: image.height, scale: scale, appName: app, windowTitle: title)
        item.startWriting(Task.detached(priority: .userInitiated) { [options] in
            let folder = Brand.sessionFolder.appending(path: id.uuidString)
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            var file = folder.appending(path: "original.png")
            try ImageExporter.write(image.cgImage, options: ImageExportOptions(format: .png, scale: scale), to: file)
            let share = folder.appending(path: "\(name).\(options.format.fileExtension)")
            if options == ImageExportOptions(format: .png, quality: options.quality, scale: scale) {
                try FileManager.default.copyItem(at: file, to: share)
            } else {
                try ImageExporter.write(image.cgImage, options: options, to: share)
            }
            if let history {
                let saved = try await history.add(entry, from: file, thumbnail: thumbnail.flatMap { try? ImageExporter.encode($0.cgImage, options: .init(format: .jpeg, quality: 0.8)) }, moving: true)
                file = history.fileURL(saved)
            }
            return (file, share)
        })
        Task {
            do {
                _ = try await item.ready()
                historyChanged()
            } catch { Feedback.showError(error) }
        }
        return item
    }

    /// Takes over a finished recording from the working folder.
    /// `layers` is the package with the separate parts of an editable recording.
    func addRecording(_ source: URL, kind: CaptureKind, scale: CGFloat, app: String? = nil, layers: URL? = nil) async throws -> CaptureItem {
        let isGIF = kind == .gif
        let info = isGIF ? nil : await MovieFinalizer.info(source)
        let picture: CGImage? = if isGIF { ImageLoader.thumbnail(source, maxPixel: 640) } else { await MovieFinalizer.thumbnail(source, maxPixel: 640, at: min(0.5, (info?.duration ?? 0) / 2)) }
        guard let picture else { throw KadrajError.nothingRecorded }
        var size = info?.size ?? CGSize(width: picture.width, height: picture.height), duration = info?.duration
        if isGIF, let image = CGImageSourceCreateWithURL(source as CFURL, nil) {
            let p = CGImageSourceCopyPropertiesAtIndex(image, 0, nil) as? [CFString: Any]
            size = CGSize(width: p?[kCGImagePropertyPixelWidth] as? Int ?? picture.width, height: p?[kCGImagePropertyPixelHeight] as? Int ?? picture.height)
            duration = Self.gifDuration(image)
        }
        let date = Date(), name = makeName(kind, size: size, app: app, title: nil, date: date), thumbnail = SendableImage(picture)
        let item = CaptureItem(kind: kind, name: name, pixelSize: size, scale: scale, duration: duration, thumbnail: thumbnail, date: date)
        item.appName = app
        let folder = Brand.sessionFolder.appending(path: item.id.uuidString), share = folder.appending(path: "\(name).\(isGIF ? "gif" : "mp4")")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try FileManager.default.moveItem(at: source, to: share)
        var file = share
        if settings.value.history.enabled, let store {
            let entry = HistoryEntry(id: item.id, kind: kind, date: date, fileName: "", displayName: name, width: Int(size.width), height: Int(size.height), scale: scale, appName: app, duration: duration)
            // An APFS clone, so the copy costs no space.
            let saved = try await store.add(entry, from: share, thumbnail: try? ImageExporter.encode(picture, options: .init(format: .jpeg, quality: 0.8)))
            file = store.fileURL(saved)
            // The finished video is safe already, so a problem here only costs the layers.
            if let layers { try? await store.adoptPackage(layers, for: item.id) }
            historyChanged()
        }
        if let layers { try? FileManager.default.removeItem(at: layers) }
        item.finish(file: file, share: share)
        item.isEditableVideo = kind == .recording || package(for: item) != nil
        return item
    }

    // MARK: Editing videos

    /// Whether a file belongs to the history.
    func owns(_ file: URL) -> Bool { store.map { file.standardizedFileURL.path.hasPrefix($0.folder.standardizedFileURL.path) } ?? false }
    func package(for item: CaptureItem) -> URL? { store.flatMap { $0.hasPackage(item.id) ? $0.packageURL(item.id) : nil } }

    /// Where the edits of a video are kept.
    func editingFolder(for item: CaptureItem, file: URL) -> URL {
        if let store, owns(file) { return store.editingFolder(item.id) }
        return Brand.videoProjectsFolder.appending(path: VideoSource.projectKey(for: file))
    }

    /// An item for an entry that is already in the history.
    func item(for entry: HistoryEntry) throws -> CaptureItem {
        guard let store else { throw KadrajError.databaseFailed("closed") }
        let file = store.fileURL(entry)
        guard FileManager.default.fileExists(atPath: file.path) else { throw KadrajError.fileNotReadable }
        let thumbnail = ImageLoader.thumbnail(store.thumbnailURL(entry.id), maxPixel: 640).map(SendableImage.init)
        let item = CaptureItem(
            kind: entry.kind, name: entry.displayName, pixelSize: CGSize(width: entry.width, height: entry.height), scale: entry.scale, duration: entry.duration,
            thumbnail: thumbnail, id: entry.id, date: entry.date
        )
        item.appName = entry.appName
        item.windowTitle = entry.windowTitle
        let folder = Brand.sessionFolder.appending(path: entry.id.uuidString), share = folder.appending(path: "\(FilenameTemplate.sanitize(entry.displayName)).\(file.pathExtension)")
        if !FileManager.default.fileExists(atPath: share.path) {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            try FileManager.default.copyItem(at: file, to: share)
        }
        item.finish(file: file, share: share)
        item.isEditableVideo = entry.kind == .recording || store.hasPackage(entry.id)
        return item
    }

    nonisolated static func thumbnail(_ image: SendableImage, side: CGFloat = 640) -> SendableImage? {
        // Long captures show their beginning instead of a thin strip.
        var source = image.cgImage
        let ratio = CGFloat(source.height) / CGFloat(max(source.width, 1))
        if ratio > 2.2 { source = source.croppedClamped(to: CGRect(x: 0, y: 0, width: source.width, height: source.width * 2)) ?? source }
        if ratio < 1 / 3.5 { source = source.croppedClamped(to: CGRect(x: 0, y: 0, width: source.height * 3, height: source.height)) ?? source }
        let factor = min(1, side / CGFloat(max(source.width, source.height)))
        let size = CGSize(width: max(1, (CGFloat(source.width) * factor).rounded()), height: max(1, (CGFloat(source.height) * factor).rounded()))
        return (try? source.resized(to: size)).map(SendableImage.init)
    }

    nonisolated static func gifDuration(_ source: CGImageSource) -> Double {
        (0..<CGImageSourceGetCount(source)).reduce(0) { total, index in
            let properties = CGImageSourceCopyPropertiesAtIndex(source, index, nil) as? [CFString: Any], gif = properties?[kCGImagePropertyGIFDictionary] as? [CFString: Any]
            return total + (gif?[kCGImagePropertyGIFUnclampedDelayTime] as? Double ?? 0.1)
        }
    }

    // MARK: Using

    func copy(_ item: CaptureItem) async throws {
        let share = try await item.ready().share
        let entry = NSPasteboardItem()
        entry.setString(share.absoluteString, forType: .fileURL)
        if item.isPicture {
            let data = try await Task.detached(priority: .userInitiated) { () -> Data in
                if share.pathExtension == "png" { return try Data(contentsOf: share) }
                return try ImageExporter.encode(ImageLoader.load(share).image, options: .init(format: .png, scale: 2))
            }.value
            entry.setData(data, forType: .png)
        }
        Brand.pasteboard.clearContents()
        Brand.pasteboard.writeObjects([entry])
    }

    /// Saves into the chosen folder and returns the new file.
    @discardableResult
    func save(_ item: CaptureItem) async throws -> URL {
        if let saved = item.savedFile, FileManager.default.fileExists(atPath: saved.path) { return saved }
        let share = try await item.ready().share, folder = settings.saveFolder, name = item.name
        let target = try await Task.detached(priority: .userInitiated) {
            do {
                try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
                let target = FilenameTemplate.uniqueURL(in: folder, name: name, fileExtension: share.pathExtension)
                try FileManager.default.copyItem(at: share, to: target)
                return target
            } catch { throw DiskSpace.isOutOfSpace(error) ? KadrajError.diskFull : error }
        }.value
        item.savedFile = target
        return target
    }

    func save(_ data: Data, name: String, fileExtension: String) async throws -> URL {
        let folder = settings.saveFolder
        return try await Task.detached(priority: .userInitiated) {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            let target = FilenameTemplate.uniqueURL(in: folder, name: name, fileExtension: fileExtension)
            try ImageExporter.writeFile(data, to: target)
            return target
        }.value
    }

    /// Removes the capture from the history and its temporary copies. A copy the person saved is never touched.
    func delete(_ item: CaptureItem) async {
        _ = try? await item.ready()
        onDelete([item.id])
        try? await store?.delete([item.id])
        try? FileManager.default.removeItem(at: Brand.sessionFolder.appending(path: item.id.uuidString))
        onChange()
    }

    func delete(_ entries: [HistoryEntry]) async throws {
        onDelete(Set(entries.map(\.id)))
        try await store?.delete(entries.map(\.id))
    }

    func deleteAll() async throws {
        onDelete(openVideos())
        try await store?.deleteAll()
    }

    // MARK: Upkeep

    private func historyChanged() {
        onChange()
        pruneSoon()
        indexSoon()
    }

    func pruneSoon() {
        guard let store else { return }
        let policy = settings.value.history.retention
        Task {
            if let removed = try? await store.prune(policy, keeping: openVideos()), !removed.isEmpty { onChange() }
        }
    }

    /// Reads text in stored pictures one after another at low priority, so searching finds it.
    func indexSoon() {
        guard let store, settings.value.history.enabled, settings.value.history.indexText, indexing == nil else { return }
        let languages = settings.value.text.languages
        indexing = Task { [weak self] in
            await Task.detached(priority: .background) {
                try? await Task.sleep(for: .seconds(1.5))
                while !Task.isCancelled, let entry = try? await store.unindexed(limit: 1).first {
                    var text = ""
                    if let image = try? ImageLoader.load(store.fileURL(entry)).image {
                        text = (try? await TextRecognizer.recognize(SendableImage(image), languages: languages))?.text(keepLineBreaks: false) ?? ""
                    }
                    // Stored even when empty, so a picture without text is not read again.
                    do { try await store.setRecognizedText(text, for: entry.id) } catch { return }
                }
            }.value
            self?.indexing = nil
            self?.onChange()
        }
    }
}

extension CaptureKind {
    /// One capture of this kind, as used in file names.
    var name: String {
        switch self {
        case .screenshot: String(localized: "Screenshot")
        case .scrolling: String(localized: "Scrolling Capture")
        case .recording, .gif: String(localized: "Recording")
        }
    }
}
