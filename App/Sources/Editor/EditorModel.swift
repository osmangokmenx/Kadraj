import AppKit
import SwiftUI
import KadrajCore
import Observation
import UniformTypeIdentifiers

/// State and commands of one editor window. The canvas draws it, the bars change it.
@Observable
final class EditorModel {
    static let itemsType = NSPasteboard.PasteboardType("io.github.kadraj.annotations")

    private(set) var history: DocumentHistory
    let images: ImageStore
    var name: String
    var projectURL: URL?
    var tool = EditorTool.arrow { didSet { if tool != oldValue { toolChanged(from: oldValue) } } }
    var selection: Set<UUID> = [] { didSet { if selection != oldValue { onChange() } } }
    var showsBackground = false
    var zoom: CGFloat = 1
    var cropPixels = CGSize.zero
    var cropAspect: AspectRatio? { didSet { if cropAspect != oldValue { onCropAspect() } } }
    private(set) var isExporting = false

    @ObservationIgnored let app: AppController
    @ObservationIgnored let renderer: DocumentRenderer
    /// The canvas redraws what changed.
    @ObservationIgnored var onChange: () -> Void = {}
    @ObservationIgnored var onCropAspect: () -> Void = {}
    @ObservationIgnored var applyCrop: () -> Void = {}
    @ObservationIgnored var zoomCommand: (ZoomCommand) -> Void = { _ in }
    @ObservationIgnored private(set) var textLines: [CGRect] = []
    @ObservationIgnored private var lineTask: Task<Void, Never>?
    /// The state that was last copied, saved or dragged out.
    private var exported: AnnotationDocument?
    /// Copying ends the work on a picture, so its window closes.
    @ObservationIgnored var onCopied: () -> Void = {}

    enum ZoomCommand { case zoomIn, zoomOut, fit, actual }

    init(document: AnnotationDocument, images: ImageStore, name: String, url: URL?, app: AppController) {
        history = DocumentHistory(document)
        self.images = images
        self.name = name
        projectURL = url
        self.app = app
        renderer = DocumentRenderer(images: images)
        showsBackground = document.background != nil
    }

    var document: AnnotationDocument { history.current }
    var selectedItems: [Annotation] { document.items.filter { selection.contains($0.id) } }
    var hasUnsavedChanges: Bool { history.hasUnsavedChanges && exported != document }
    var hasRedactions: Bool { document.items.contains { if case .redaction = $0.shape { true } else { false } } }

    // MARK: Changes

    func perform(_ change: (inout AnnotationDocument) -> Void) {
        history.perform(change)
        onChange()
    }

    func beginGesture() { history.beginGesture() }
    func endGesture() {
        history.endGesture()
        onChange()
    }
    func cancelGesture() {
        history.cancelGesture()
        onChange()
    }

    func undo() {
        history.undo()
        afterHistoryStep()
    }

    func redo() {
        history.redo()
        afterHistoryStep()
    }

    private func afterHistoryStep() {
        selection.formIntersection(document.items.map(\.id))
        showsBackground = showsBackground || document.background != nil
        onChange()
    }

    private func toolChanged(from old: EditorTool) {
        if tool != .select { selection = [] }
        if tool == .highlighter { findLines() }
        onChange()
    }

    /// Text lines of the picture, so the highlighter can snap to them.
    private func findLines() {
        guard app.settings.value.editor.snapHighlighter, lineTask == nil, let base = images[document.baseImage] else { return }
        let image = SendableImage(base)
        lineTask = Task { [weak self] in
            let lines = await TextRecognizer.lineBoxes(image)
            self?.textLines = lines
        }
    }

    // MARK: Styles

    private var styleKey: EditorTool? {
        if let first = selectedItems.first { return EditorTool(first) }
        return tool == .select || tool == .crop ? nil : tool
    }

    /// Tools whose options are shown.
    var optionTools: Set<EditorTool> {
        let kinds = Set(selectedItems.filter { if case .image = $0.shape { false } else { true } }.map(EditorTool.init))
        return kinds.isEmpty ? (tool == .select || tool == .crop ? [] : [tool]) : kinds
    }

    func defaultStyle(_ tool: EditorTool) -> AnnotationStyle { app.settings.value.editor.styles[tool.rawValue] ?? tool.defaultStyle }

    /// Current style in points.
    var style: AnnotationStyle {
        if let first = selectedItems.first { return first.style.scaled(by: 1 / document.scale) }
        return styleKey.map(defaultStyle) ?? AnnotationStyle()
    }

    func newStyle(_ tool: EditorTool) -> AnnotationStyle { defaultStyle(tool).scaled(by: document.scale) }

    /// Changes the selection and remembers the choice for new items of the same kind.
    func setStyle(_ change: @escaping (inout AnnotationStyle) -> Void) {
        let scale = document.scale, ids = selection
        for tool in optionTools {
            var style = defaultStyle(tool)
            change(&style)
            app.settings.value.editor.styles[tool.rawValue] = style
        }
        guard !ids.isEmpty else {
            onChange()
            return
        }
        perform { document in
            for id in ids {
                document.update(id) { item in
                    var style = item.style.scaled(by: 1 / scale)
                    change(&style)
                    item.style = style.scaled(by: scale)
                    TextLayout.fit(&item)
                }
            }
        }
    }

    func addCustomColor(_ color: RGBAColor) {
        var colors = app.settings.value.editor.customColors.filter { $0 != color }
        colors.append(color)
        app.settings.value.editor.customColors = Array(colors.suffix(6))
    }

    func setRedaction(_ method: RedactionMethod) {
        let ids = selection
        perform { document in
            for id in ids { document.update(id) { if case .redaction(let rect, _) = $0.shape { $0.shape = .redaction(rect, method) } } }
        }
    }

    // MARK: Items

    func deleteSelection() {
        let ids = selection
        guard !ids.isEmpty else { return }
        perform { $0.remove(ids) }
        selection = []
    }

    func duplicateSelection() {
        let items = selectedItems, step = 12 * document.scale
        guard !items.isEmpty else { return }
        insert(items, offset: CGVector(dx: step, dy: step))
    }

    func insert(_ items: [Annotation], offset: CGVector) {
        var ids: [UUID] = []
        perform { ids = $0.insertCopies(of: items, offset: offset) }
        tool = .select
        selection = Set(ids)
    }

    func nudge(_ dx: CGFloat, _ dy: CGFloat) {
        let ids = selection
        perform { document in for id in ids { document.update(id) { $0.translate(by: CGVector(dx: dx, dy: dy)) } } }
    }

    func reorder(_ move: AnnotationDocument.ZMove) {
        let ids = selection
        perform { $0.reorder(ids, move) }
    }

    func copySelection() {
        guard !selection.isEmpty, let data = try? JSONEncoder().encode(selectedItems) else { return }
        Brand.pasteboard.clearContents()
        Brand.pasteboard.setData(data, forType: Self.itemsType)
    }

    func paste() {
        let board = Brand.pasteboard
        if let data = board.data(forType: Self.itemsType), let items = try? JSONDecoder().decode([Annotation].self, from: data) {
            // Pictures from another window are not available here.
            let usable = items.filter { if case .image(_, let id) = $0.shape { images[id] != nil } else { true } }
            let step = 12 * document.scale
            insert(usable, offset: CGVector(dx: step, dy: step))
        } else if let (image, _) = AppController.clipboardImage(board) {
            addImage(image, at: document.canvas.center)
        } else if let text = board.string(forType: .string), !text.isEmpty {
            var item = Annotation(shape: .text(TextContent(rect: CGRect(origin: document.canvas.center, size: .zero), string: text)), style: newStyle(.text))
            TextLayout.fit(&item)
            perform { $0.append(item) }
            tool = .select
            selection = [item.id]
        } else { NSSound.beep() }
    }

    /// `nil` places the picture beside the current content and grows the canvas.
    func addImage(_ image: CGImage, at point: CGPoint?) {
        let id = images.add(image)
        var item: UUID?
        perform { item = $0.addImage(id, size: CGSize(width: image.width, height: image.height), at: point) }
        tool = .select
        if let item { selection = [item] }
        zoomCommand(.fit)
    }

    // MARK: Background

    func setBackground(_ change: (inout BackgroundStyle) -> Void) {
        perform { document in
            var style = document.background ?? BackgroundStyle()
            change(&style)
            document.background = style
        }
    }

    func toggleBackgroundPanel() {
        showsBackground.toggle()
        if showsBackground, document.background == nil {
            perform { $0.background = BackgroundStyle() }
            zoomCommand(.fit)
        }
    }

    func removeBackground() {
        perform { $0.background = nil }
        showsBackground = false
        zoomCommand(.fit)
    }

    // MARK: Output

    private func flatten() async throws -> SendableImage {
        isExporting = true
        defer { isExporting = false }
        let document = document, renderer = renderer
        return try await Task.detached(priority: .userInitiated) { SendableImage(try renderer.render(document)) }.value
    }

    private func attempt(_ work: @escaping () async throws -> Void, then: @escaping () -> Void = {}) {
        Task {
            do {
                let state = document
                try await work()
                exported = state
                then()
            } catch { Feedback.showError(error) }
        }
    }

    /// A project with changes that are not in its file stays open.
    private var closesAfterCopy: Bool { app.settings.value.editor.closeAfterCopy && (projectURL == nil || !history.hasUnsavedChanges) }

    func copyImage() {
        let closes = closesAfterCopy
        attempt { [self] in
            let image = try await flatten(), scale = document.scale
            let data = try await Task.detached(priority: .userInitiated) { try ImageExporter.encode(image.cgImage, options: .init(format: .png, scale: scale)) }.value
            Brand.pasteboard.clearContents()
            Brand.pasteboard.setData(data, forType: .png)
            Feedback.play(.done)
            Feedback.show(String(localized: "Copied"), symbol: "doc.on.doc.fill")
            // The window is about to go, and the clipboard forgets. The finished picture stays in the history.
            if closes, history.canUndo { _ = await app.library.add(image, scale: scale, title: name) }
        } then: { [self] in if closes { onCopied() } }
    }

    private var options: ImageExportOptions {
        let c = app.settings.value.capture
        return ImageExportOptions(format: c.format, quality: c.quality, scale: document.scale, downscaleTo1x: c.downscaleTo1x, convertToSRGB: c.convertToSRGB)
    }

    /// Writes the finished picture into the save folder.
    func save() {
        if projectURL != nil {
            saveProject()
            return
        }
        attempt { [self] in
            let image = try await flatten(), options = options
            let data = try await Task.detached(priority: .userInitiated) { try ImageExporter.encode(image.cgImage, options: options) }.value
            let url = try await app.library.save(data, name: name, fileExtension: options.format.fileExtension)
            Feedback.play(.done)
            Feedback.show(String(localized: "Saved to \(url.deletingLastPathComponent().lastPathComponent)"), symbol: "square.and.arrow.down.fill")
        }
    }

    func exportAs(from window: NSWindow?) {
        let panel = NSSavePanel(), accessory = ExportAccessory(options: options)
        panel.nameFieldStringValue = name
        panel.accessoryView = accessory.view
        panel.directoryURL = app.settings.saveFolder
        accessory.onFormat = { [weak panel] in panel?.allowedContentTypes = [$0.type] }
        panel.allowedContentTypes = [accessory.options.format.type]
        let finish: (NSApplication.ModalResponse) -> Void = { [self] response in
            guard response == .OK, let url = panel.url else { return }
            let options = accessory.options
            attempt { [self] in
                let image = try await flatten()
                try await Task.detached(priority: .userInitiated) { try ImageExporter.write(image.cgImage, options: options, to: url) }.value
                Feedback.show(String(localized: "Exported"), symbol: "square.and.arrow.up.fill")
            }
        }
        if let window { panel.beginSheetModal(for: window, completionHandler: finish) } else { finish(panel.runModal()) }
    }

    func saveProject(as newLocation: Bool = false) {
        if let projectURL, !newLocation {
            Task { await writeProject(to: projectURL) }
            return
        }
        let panel = NSSavePanel()
        panel.allowedContentTypes = [UTType("io.github.kadraj.project") ?? .package]
        panel.nameFieldStringValue = name
        panel.directoryURL = app.settings.saveFolder
        // The project keeps the original pixels, which matters when something was hidden.
        if hasRedactions { panel.message = String(localized: "The project keeps the original picture, including what is hidden. Share an exported image instead.") }
        if panel.runModal() == .OK, let url = panel.url { Task { await writeProject(to: url) } }
    }

    @discardableResult
    func writeProject(to url: URL) async -> Bool {
        let document = document, images = images
        do {
            try await Task.detached(priority: .userInitiated) { try ProjectFile.write(document, images: images, to: url, generator: "\(Brand.name) \(Brand.version)") }.value
            projectURL = url
            name = url.deletingPathExtension().lastPathComponent
            history.markSaved()
            Feedback.show(String(localized: "Project saved"), symbol: "square.and.arrow.down.fill")
            return true
        } catch {
            Feedback.showError(error)
            return false
        }
    }

    func pin() {
        attempt { [self] in
            let image = try await flatten()
            app.pins.add(image, item: await app.library.add(image, scale: document.scale))
        }
    }

    /// Finished file for dragging out of the window.
    func dragFile() async throws -> URL {
        let state = document, image = try await flatten(), options = options, folder = Brand.sessionFolder.appending(path: "Drag-\(UUID().uuidString)"), name = FilenameTemplate.sanitize(name)
        let url = try await Task.detached(priority: .userInitiated) {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            let url = folder.appending(path: "\(name).\(options.format.fileExtension)")
            try ImageExporter.write(image.cgImage, options: options, to: url)
            return url
        }.value
        exported = state
        return url
    }
}

/// Format, quality and size controls inside the save panel.
final class ExportAccessory {
    @Observable final class Model {
        var options: ImageExportOptions
        init(_ options: ImageExportOptions) { self.options = options }
    }
    private let model: Model
    var onFormat: (ImageFormat) -> Void = { _ in }
    var options: ImageExportOptions { model.options }
    private(set) lazy var view: NSView = {
        let view = NSHostingView(rootView: ExportAccessoryView(model: model) { [weak self] in self?.onFormat($0) })
        view.frame.size = view.fittingSize
        return view
    }()
    init(options: ImageExportOptions) { model = Model(options) }
}
