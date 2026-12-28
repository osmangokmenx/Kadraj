import AppKit
import KadrajCore
import Observation

/// Proportions offered for cropping a video.
enum VideoCropAspect: String, CaseIterable, Identifiable {
    case free, original, wide16x9, landscape4x3, square, portrait4x5, story9x16
    var id: String { rawValue }

    func value(original: CGFloat) -> CGFloat? {
        switch self {
        case .free: nil
        case .original: original
        case .wide16x9: 16.0 / 9
        case .landscape4x3: 4.0 / 3
        case .square: 1
        case .portrait4x5: 0.8
        case .story9x16: 9.0 / 16
        }
    }
}

/// State of one video editor window. The video itself is only ever read; every change lives in a small project beside it
/// that is saved on its own.
@Observable
final class VideoEditorModel {
    enum Selection: Hashable { case section(UUID), zoom(UUID) }
    enum SaveState: Equatable { case saved, pending, failed(String) }

    @ObservationIgnored let app: AppController
    let source: VideoSource
    let name: String
    /// Set for videos from the history.
    let itemID: UUID?
    @ObservationIgnored let store: VideoProjectStore
    @ObservationIgnored let images = ImageStore()
    @ObservationIgnored let player = PreviewPlayer()
    @ObservationIgnored let film: Filmstrip

    private(set) var history: UndoHistory<RecordingDocument>
    private(set) var waveform: Waveform?
    var selection: Selection? { didSet { if selection != oldValue { onChange() } } }
    /// Playhead position for text on screen. Changes in tenths while playing, so labels are not redrawn for every frame.
    private(set) var clock = 0.0
    private(set) var isPlaying = false
    private(set) var isReady = false
    private(set) var saveState = SaveState.saved
    private(set) var focusStill: SendableImage?
    /// Region being chosen, in source pixels.
    private(set) var cropping: SelectionModel?
    var cropAspect = VideoCropAspect.free { didSet { updateCrop { $0.setAspect(cropAspect.value(original: source.pixelSize.width / source.pixelSize.height)) } } }
    /// 0 shows everything, 1 is the closest view.
    var timelineZoom = 0.0 { didSet { if timelineZoom != oldValue { onChange() } } }
    /// Set while the export sheet is open.
    var export: VideoExportModel?

    /// The timeline draws itself again.
    @ObservationIgnored var onChange: () -> Void = {}
    @ObservationIgnored var onClock: () -> Void = {}
    @ObservationIgnored var onCrop: () -> Void = {}
    @ObservationIgnored private let worker: LatestWorker<RecordingDocument, Result<EditComposition, any Error>>
    @ObservationIgnored private let stills: StillMaker
    @ObservationIgnored private var saving: Task<Void, Never>?
    @ObservationIgnored private var waveTask: Task<Void, Never>?
    @ObservationIgnored private var stillTask: Task<Void, Never>?
    @ObservationIgnored private var focusTask: Task<Void, Never>?
    @ObservationIgnored private var stillWanted: Double?
    @ObservationIgnored private var isTrimming = false
    @ObservationIgnored private var isClosed = false

    init(source: VideoSource, name: String, itemID: UUID?, store: VideoProjectStore, app: AppController) throws {
        self.source = source
        self.name = name
        self.itemID = itemID
        self.store = store
        self.app = app
        film = Filmstrip(source: source)
        var document = source.document
        if let saved = try store.load(for: source) {
            document.style = saved.style
            document.edits = saved.edits
            // A flattened video has no layers, whatever an older project says.
            if !source.isLayered { document.style = source.document.style; document.style.framing = saved.style.framing }
        }
        history = UndoHistory(document)
        let builder = EditBuilder(source: source, images: images)
        worker = LatestWorker("io.github.kadraj.edit-builder") { document in Result { try builder.build(document) } }
        stills = StillMaker(source: source, images: images)
        if case .image(let id)? = document.style.framing?.fill, let image = store.image(id) { images.add(image, id: id) }
        player.onTime = { [weak self] in self?.playerMoved() }
        player.onPlaying = { [weak self] in self?.isPlaying = self?.player.isPlaying ?? false }
        player.onSwap = { [weak self] in self?.previewChanged() }
        player.onFailure = { Feedback.showError($0) }
        film.onImage = { [weak self] in self?.onChange() }
        waveTask = Task { [weak self] in
            guard let wave = try? await Waveform.load(source) else { return }
            self?.waveform = wave
            self?.onChange()
        }
        rebuild()
    }

    var document: RecordingDocument { history.current }
    var edits: EditList { document.edits }
    var style: RecordingStyle { document.style }
    var duration: Double { edits.duration }
    var time: Double { player.time }
    var frameDuration: Double { 1 / max(1, source.document.framesPerSecond) }
    /// Whether anything differs from the video as it was recorded.
    var hasChanges: Bool {
        edits.pieces != source.document.edits.pieces || edits.segments.contains { $0.gain != 1 } || !edits.zooms.isEmpty || edits.crop != nil || style != source.document.style
    }

    var selectedSection: EditSegment? { if case .section(let id)? = selection { edits.segments.first { $0.id == id } } else { nil } }
    var selectedZoom: ZoomSegment? { if case .zoom(let id)? = selection { edits.zooms.first { $0.id == id } } else { nil } }
    var croppedAspect: CGFloat {
        let size = source.pixelSize, crop = edits.crop ?? CGRect(x: 0, y: 0, width: 1, height: 1)
        return size.width * crop.width / max(1, size.height * crop.height)
    }

    // MARK: Changing

    /// What the preview shows. While cropping, all of the plain picture is visible.
    private var shown: RecordingDocument {
        guard cropping != nil else { return document }
        var plain = document
        plain.edits.crop = nil
        plain.edits.zooms = []
        plain.style.framing = nil
        return plain
    }

    private func rebuild() {
        worker.submit(shown) { [weak self] result in
            guard let self, !isClosed else { return }
            switch result {
            case .success(let composition): player.show(composition, at: min(player.time, composition.duration))
            case .failure(let error):
                player.release()
                Feedback.showError(error)
            }
        }
    }

    private func previewChanged() {
        isReady = true
        if !isTrimming { player.showStill(nil) }
        onClock()
    }

    func editTimes(_ change: (inout EditList) -> Void) {
        let before = edits, position = before.source(at: time, leading: true)
        history.perform { change(&$0.edits) }
        guard edits != before else { return }
        changed(from: before, position: position)
    }

    func editStyle(_ change: (inout RecordingStyle) -> Void) {
        let before = style
        history.perform { change(&$0.style) }
        guard style != before else { return }
        changed(from: edits, position: nil)
    }

    private func changed(from before: EditList, position: Double?) {
        if let position, before.pieces != edits.pieces, !isTrimming {
            // The playhead stays on what it was showing, even when its place in the video moved.
            player.hold(at: edits.output(at: position))
        }
        dropStaleSelection()
        if !isTrimming { rebuild() }
        saveSoon()
        updateClock()
        onChange()
    }

    private func dropStaleSelection() {
        switch selection {
        case .section(let id) where !edits.segments.contains { $0.id == id }: selection = nil
        case .zoom(let id) where !edits.zooms.contains { $0.id == id }: selection = nil
        default: break
        }
    }

    func beginGesture() { history.beginGesture() }
    func endGesture() { history.endGesture() }

    func undo() { step { $0.undo() } }
    func redo() { step { $0.redo() } }

    private func step(_ move: (inout UndoHistory<RecordingDocument>) -> Void) {
        guard cropping == nil else { return }
        let before = edits, position = before.source(at: time, leading: true)
        move(&history)
        changed(from: before, position: position)
    }

    /// Back to the untouched video. Can be undone like everything else.
    func startOver() {
        let original = source.document
        let before = edits
        history.perform { $0.edits = original.edits; $0.style = original.style }
        selection = nil
        changed(from: before, position: before.source(at: time, leading: true))
    }

    // MARK: Sections

    func split() {
        var second: UUID?
        editTimes { second = $0.split(at: time) }
        guard let second else {
            NSSound.beep()
            return
        }
        selection = .section(second)
    }

    var canDelete: Bool {
        switch selection {
        case .section: edits.segments.count > 1
        case .zoom: true
        case nil: false
        }
    }

    func deleteSelection() {
        switch selection {
        case .section(let id):
            guard edits.segments.count > 1 else {
                Feedback.show(String(localized: "The last section cannot be deleted."), symbol: "film")
                return
            }
            let start = zip(edits.segments, edits.starts).first { $0.0.id == id }?.1 ?? time
            editTimes { $0.remove(id) }
            player.seek(to: min(start, duration), exact: true)
            playerMoved()
        case .zoom(let id): editTimes { $0.zooms.removeAll { $0.id == id } }
        case nil: NSSound.beep()
        }
    }

    func removeBeforePlayhead() { editTimes { $0.removeAll(before: time) } }
    func removeAfterPlayhead() { editTimes { $0.removeAll(after: time) } }

    func updateSection(_ change: (inout EditSegment) -> Void) {
        guard let id = selectedSection?.id ?? (edits.segments.count == 1 ? edits.segments.first?.id : nil) else { return }
        editTimes { edits in if let index = edits.segments.firstIndex(where: { $0.id == id }) { change(&edits.segments[index]) } }
    }

    func toggleMute() {
        // Without a selection, M means the section under the playhead.
        guard let id = selectedSection?.id ?? edits.segmentIndex(at: time).map({ edits.segments[$0].id }) else { return }
        editTimes { edits in if let index = edits.segments.firstIndex(where: { $0.id == id }) { edits.segments[index].isMuted.toggle() } }
    }

    // MARK: Trimming

    func beginTrim() {
        pause()
        isTrimming = true
        beginGesture()
    }

    func trim(_ id: UUID, start: Double? = nil, end: Double? = nil) {
        editTimes { $0.trim(id, start: start, end: end, sourceDuration: source.duration) }
        guard let section = edits.segments.first(where: { $0.id == id }) else { return }
        showStill(at: start != nil ? section.sourceStart : max(section.sourceStart, section.sourceEnd - frameDuration))
    }

    func endTrim(_ id: UUID, atStart: Bool) {
        isTrimming = false
        stillWanted = nil
        endGesture()
        if let index = edits.segments.firstIndex(where: { $0.id == id }) {
            let start = edits.starts[index]
            player.hold(at: atStart ? start : max(start, start + edits.segments[index].outputDuration - frameDuration / edits.segments[index].speed))
        }
        rebuild()
        playerMoved()
        onChange()
    }

    private func showStill(at time: Double) {
        stillWanted = time
        guard stillTask == nil else { return }
        stillTask = Task { [weak self] in
            while let self, let time = self.stillWanted {
                self.stillWanted = nil
                let image = await self.stills.image(at: time, document: self.document, size: 1400)
                guard self.isTrimming, !self.isClosed else { break }
                if let image { self.player.showStill(image) }
            }
            self?.stillTask = nil
        }
    }

    // MARK: Zooms

    func addZoom() {
        var added: UUID?
        let center = pointerPosition(at: edits.source(at: time, leading: true))
        editTimes { added = $0.addZoom(at: time, center: center) }
        guard let added else {
            if let existing = edits.zoomSpans.first(where: { $0.start <= time && time < $0.end }) { selection = .zoom(existing.zoom.id) } else {
                Feedback.show(String(localized: "There is no room for a zoom here."), symbol: "plus.magnifyingglass")
            }
            return
        }
        selection = .zoom(added)
        showZoomPeak()
    }

    /// Recordings know where the pointer was, which is almost always what a zoom should show.
    private func pointerPosition(at time: Double) -> CGPoint {
        let size = source.document.sourceSize, crop = edits.crop ?? CGRect(x: 0, y: 0, width: 1, height: 1)
        guard let sample = source.document.events.pointer.last(where: { $0.time <= time + 0.6 }), size.width > 0, size.height > 0 else { return CGPoint(x: 0.5, y: 0.5) }
        let x = (sample.x / size.width - crop.minX) / crop.width, y = (sample.y / size.height - crop.minY) / crop.height
        return CGPoint(x: x.clamped(to: 0...1), y: y.clamped(to: 0...1))
    }

    func updateZoom(_ change: (inout ZoomSegment) -> Void) {
        guard let id = selectedZoom?.id else { return }
        editTimes { edits in if let index = edits.zooms.firstIndex(where: { $0.id == id }) { change(&edits.zooms[index]) } }
    }

    /// Moves the playhead to where the selected zoom is fully in, so changes to it can be seen.
    func showZoomPeak() {
        guard let id = selectedZoom?.id, let span = edits.zoomSpans.first(where: { $0.zoom.id == id }) else { return }
        let ramp = min(EditList.zoomRamp, (span.end - span.start) / 2)
        guard time < span.start + ramp || time > span.end - ramp else { return }
        pause()
        seek(to: span.start + ramp, exact: true)
    }

    /// Picture behind the focus picker of the selected zoom.
    func loadFocusStill() {
        focusTask?.cancel()
        guard let zoom = selectedZoom else { return }
        var plain = document
        plain.style.framing = nil
        focusTask = Task { [weak self, stills] in
            let image = await stills.image(at: (zoom.start + zoom.end) / 2, document: plain, size: 560)
            guard !Task.isCancelled else { return }
            self?.focusStill = image.map(SendableImage.init)
        }
    }

    // MARK: Crop

    func beginCrop() {
        guard cropping == nil, isReady else { return }
        pause()
        selection = nil
        let bounds = CGRect(origin: .zero, size: source.pixelSize), crop = edits.crop ?? CGRect(x: 0, y: 0, width: 1, height: 1)
        cropAspect = .free
        cropping = SelectionModel(bounds: bounds, scale: 1, rect: CGRect(x: crop.minX * bounds.width, y: crop.minY * bounds.height, width: crop.width * bounds.width, height: crop.height * bounds.height))
        rebuild()
        onCrop()
    }

    func updateCrop(_ change: (inout SelectionModel) -> Void) {
        guard var crop = cropping else { return }
        change(&crop)
        cropping = crop
        onCrop()
    }

    func resetCrop() {
        cropAspect = .free
        updateCrop { $0 = SelectionModel(bounds: $0.bounds, scale: 1, rect: $0.bounds) }
    }

    func endCrop(keep: Bool) {
        guard let crop = cropping else { return }
        cropping = nil
        let size = source.pixelSize
        if keep, let rect = crop.rect {
            let unit = CGRect(x: rect.minX / size.width, y: rect.minY / size.height, width: rect.width / size.width, height: rect.height / size.height)
            history.perform { $0.edits.crop = RecordingGeometry.alignedCrop(unit, pixels: size) }
            saveSoon()
        }
        rebuild()
        onCrop()
        onChange()
    }

    // MARK: Background

    func setBackground(_ change: (inout BackgroundStyle) -> Void) {
        editStyle { style in
            var framing = style.framing ?? BackgroundStyle()
            change(&framing)
            framing.autoBalance = false
            style.framing = framing
        }
    }

    func useBackgroundImage(_ image: CGImage) {
        let id = images.add(image), picture = SendableImage(image), store = store
        setBackground { $0.fill = .image(id) }
        Task.detached(priority: .userInitiated) {
            do { try store.saveImage(picture.cgImage, id: id) } catch { await Feedback.showError(error) }
        }
    }

    // MARK: Playhead

    func togglePlay() { if player.isPlaying { pause() } else if cropping == nil { player.play() } }
    func pause() { player.pause() }

    func seek(to time: Double, exact: Bool) {
        player.seek(to: time.clamped(to: 0...duration), exact: exact)
        playerMoved()
    }

    func stepFrames(_ count: Int) {
        pause()
        seek(to: ((time / frameDuration).rounded() + Double(count)) * frameDuration, exact: true)
    }

    func skip(_ seconds: Double) { seek(to: time + seconds, exact: true) }

    /// Beginnings and ends of sections, in order.
    var cuts: [Double] { edits.starts + [duration] }

    func jumpToCut(_ direction: Int) {
        pause()
        let target = direction < 0 ? cuts.last { $0 < time - 0.01 } ?? 0 : cuts.first { $0 > time + 0.01 } ?? duration
        seek(to: target, exact: true)
        if let index = edits.segmentIndex(at: min(target, duration)) { selection = .section(edits.segments[index].id) }
    }

    private func playerMoved() {
        updateClock()
        onClock()
    }

    private func updateClock() {
        let value = player.isPlaying ? (time * 10).rounded(.down) / 10 : time
        if value != clock { clock = value }
    }

    // MARK: Saving

    private func saveSoon() {
        saveState = .pending
        saving?.cancel()
        saving = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(700))
            guard !Task.isCancelled else { return }
            await self?.save()
        }
    }

    /// Writes the project now. `false` when that failed; the edits stay in the window.
    @discardableResult
    func save() async -> Bool {
        guard saveState != .saved else { return true }
        let document = document, store = store
        do {
            try await Task.detached(priority: .userInitiated) { try store.save(document) }.value
            if self.document == document { saveState = .saved }
            if let itemID { try? await app.library.store?.refreshSize(itemID) }
            return true
        } catch {
            saveState = .failed(ErrorText.message(error) ?? "")
            return false
        }
    }

    func close() {
        isClosed = true
        saving?.cancel()
        waveTask?.cancel()
        focusTask?.cancel()
        stillWanted = nil
        worker.cancel()
        film.cancel()
        player.tearDown()
    }
}
