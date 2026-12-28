import KadrajCore
import SwiftUI

@Observable
final class HistoryModel {
    enum Phase { case loading, ready, failed }

    var query = ""
    var kinds: Set<CaptureKind> = []
    var selection: Set<UUID> = []
    private(set) var entries: [HistoryEntry] = []
    private(set) var phase = Phase.loading
    private(set) var hasMore = false
    @ObservationIgnored private(set) var thumbnails = NSCache<NSUUID, CGImage>()
    @ObservationIgnored private let app: AppController
    /// The strip goes away once a capture went somewhere else.
    @ObservationIgnored var onDone: () -> Void = {}
    @ObservationIgnored private var loading: Task<Void, Never>?
    private static let page = 120

    init(app: AppController) {
        self.app = app
        thumbnails.countLimit = 400
        app.library.onChange = { [weak self] in self?.reload() }
    }

    var isEnabled: Bool { app.settings.value.history.enabled }
    var isFiltered: Bool { !query.isEmpty || !kinds.isEmpty }

    /// `delay` gathers fast typing into one search.
    func reload(delay: Duration = .zero) {
        loading?.cancel()
        loading = Task {
            if delay > .zero { try? await Task.sleep(for: delay) }
            guard !Task.isCancelled else { return }
            await load(limit: max(Self.page, entries.count))
        }
    }

    func loadMore() {
        guard hasMore, loading == nil else { return }
        loading = Task { await load(limit: entries.count + Self.page) }
    }

    private func load(limit: Int) async {
        guard let store = app.library.store else {
            phase = .failed
            return
        }
        do {
            let found = try await store.entries(matching: query, kinds: kinds, limit: limit + 1)
            guard !Task.isCancelled else { return }
            hasMore = found.count > limit
            entries = Array(found.prefix(limit))
            selection.formIntersection(entries.map(\.id))
            // Something is always chosen, so the actions are there and Return works.
            if selection.isEmpty, let first = entries.first { selection = [first.id] }
            phase = .ready
        } catch { phase = .failed }
        loading = nil
    }

    func thumbnail(_ entry: HistoryEntry) async -> CGImage? {
        if let hit = thumbnails.object(forKey: entry.id as NSUUID) { return hit }
        guard let url = app.library.store?.thumbnailURL(entry.id) else { return nil }
        let image = await Task.detached(priority: .userInitiated) { ImageLoader.thumbnail(url, maxPixel: 480).map(SendableImage.init) }.value
        if let image { thumbnails.setObject(image.cgImage, forKey: entry.id as NSUUID) }
        return image?.cgImage
    }

    // MARK: Actions

    func selected(_ id: UUID? = nil) -> [HistoryEntry] {
        // A context menu on an unselected item means that item only.
        if let id, !selection.contains(id) { return entries.filter { $0.id == id } }
        return entries.filter { selection.contains($0.id) }
    }

    private func with(_ entry: HistoryEntry, closes: Bool = true, _ work: @escaping (CaptureItem) async throws -> Void) {
        Task {
            do {
                try await work(app.library.item(for: entry))
                if closes { onDone() }
            } catch { Feedback.showError(error) }
        }
    }

    func open(_ entry: HistoryEntry) { with(entry) { [app] in if $0.isPicture { app.openEditor($0) } else { app.preview($0) } } }
    func edit(_ entry: HistoryEntry) { with(entry) { [app] in if $0.isPicture { app.openEditor($0) } else { app.editVideo($0) } } }
    func canEdit(_ entry: HistoryEntry) -> Bool { entry.kind != .gif || app.library.store?.hasPackage(entry.id) == true }
    func preview(_ entry: HistoryEntry) { with(entry, closes: false) { [app] in app.preview($0) } }
    func pin(_ entry: HistoryEntry) { with(entry) { [app] in try await app.pins.pin($0) } }
    func showCard(_ entry: HistoryEntry) { with(entry) { [app] in app.cards.show($0, displayID: nil) } }

    func copy(_ items: [HistoryEntry]) {
        guard items.count > 1 else {
            if let entry = items.first {
                with(entry) { [app] in
                    try await app.library.copy($0)
                    Feedback.show(String(localized: "Copied"), symbol: "doc.on.doc.fill")
                }
            }
            return
        }
        let files = items.compactMap { try? app.library.item(for: $0).shareFile }
        Brand.pasteboard.clearContents()
        Brand.pasteboard.writeObjects(files as [NSURL])
        Feedback.show(String(localized: "Copied \(files.count) files"), symbol: "doc.on.doc.fill")
        onDone()
    }

    func copyText(_ entry: HistoryEntry) {
        guard let text = entry.recognizedText, !text.isEmpty else { return }
        Brand.pasteboard.clearContents()
        Brand.pasteboard.setString(text, forType: .string)
        Feedback.show(String(localized: "Text copied"), symbol: "text.viewfinder")
    }

    func save(_ items: [HistoryEntry]) {
        Task {
            do {
                var last: URL?
                for entry in items { last = try await app.library.save(app.library.item(for: entry)) }
                if let last { Feedback.show(String(localized: "Saved to \(last.deletingLastPathComponent().lastPathComponent)"), symbol: "square.and.arrow.down.fill") }
            } catch { Feedback.showError(error) }
        }
    }

    func delete(_ items: [HistoryEntry]) {
        Task {
            do { try await app.library.delete(items) } catch { Feedback.showError(error) }
            reload()
        }
    }

    func dragFile(_ entry: HistoryEntry) -> CaptureItem? { try? app.library.item(for: entry) }
}

/// A strip along the bottom of the screen: newest first, found by looking, by type or by the text in the picture.
struct HistoryView: View {
    static let height: CGFloat = 292
    let app: AppController
    @State var model: HistoryModel
    @State private var toDelete: [HistoryEntry] = []
    @State private var stripWidth: CGFloat = 0
    @FocusState private var focus: Field?

    private enum Field { case strip, search }

    var body: some View {
        VStack(spacing: 0) {
            header.padding(.horizontal, DS.Space.l).frame(height: 56)
            content.frame(maxWidth: .infinity, maxHeight: .infinity)
            footer.padding(.horizontal, DS.Space.l).frame(height: 54)
        }
        .frame(height: Self.height)
        .panelSurface(radius: 24)
        .onChange(of: model.query) { model.reload(delay: .milliseconds(150)) }
        .onChange(of: model.kinds) { model.reload() }
        .onChange(of: model.selection) { toDelete = [] }
        .task {
            model.reload()
            focus = .strip
        }
    }

    // MARK: Header

    private var header: some View {
        ZStack {
            HStack(spacing: DS.Space.s) {
                filter(String(localized: "All"), nil)
                ForEach(CaptureKind.allCases, id: \.self) { filter($0.title, $0) }
            }
            HStack {
                Spacer()
                HStack(spacing: 6) {
                    Image(systemName: "magnifyingglass").font(.system(size: 12, weight: .medium)).foregroundStyle(.secondary).accessibilityHidden(true)
                    TextField("Name, app or text in the picture", text: $model.query, prompt: Text("Search")).textFieldStyle(.plain).font(.system(size: 13)).focused($focus, equals: .search)
                        .onSubmit { focus = .strip }
                        .onKeyPress(.escape) {
                            model.query = ""
                            focus = .strip
                            return .handled
                        }
                }
                .padding(.horizontal, 10).frame(width: 190, height: 28).background(Color.primary.opacity(0.1), in: Capsule())
                .help("Name, app or text in the picture")
                IconButton(title: String(localized: "Close"), symbol: "xmark", size: 28, tint: .secondary, shortcut: "⎋") { model.onDone() }
            }
        }
    }

    private func filter(_ title: String, _ kind: CaptureKind?) -> some View {
        let selected = kind.map { model.kinds == [$0] } ?? model.kinds.isEmpty
        return Button { model.kinds = kind.map { [$0] } ?? [] } label: {
            Text(title).font(.system(size: 13, weight: .medium)).lineLimit(1).fixedSize().foregroundStyle(selected ? .white : .primary)
                .padding(.horizontal, 13).frame(height: 28)
                .background(selected ? Color.accent : Color.primary.opacity(0.1), in: Capsule()).contentShape(Capsule())
        }
        .buttonStyle(.plain).accessibilityAddTraits(selected ? .isSelected : [])
    }

    // MARK: Pictures

    @ViewBuilder private var content: some View {
        switch model.phase {
        case .loading: ProgressView()
        case .failed:
            message("externaldrive.badge.exclamationmark", String(localized: "The history cannot be read"), String(localized: "Restart \(Brand.name). Your saved files are not affected."), String(localized: "Try Again")) { model.reload() }
        case .ready:
            if model.entries.isEmpty { empty } else { strip }
        }
    }

    @ViewBuilder private var empty: some View {
        if model.isFiltered {
            message("magnifyingglass", String(localized: "Nothing found"), String(localized: "Try another word or show all types."), String(localized: "Show Everything")) { model.query = ""; model.kinds = [] }
        } else if !model.isEnabled {
            message("eye.slash", String(localized: "The history is off"), String(localized: "New captures are not kept here."), String(localized: "Turn On")) { app.settings.value.history.enabled = true }
        } else {
            message("clock", String(localized: "No captures yet"), String(localized: "Your screenshots and recordings appear here."), String(localized: "Capture Area")) {
                model.onDone()
                app.run(.captureArea)
            }
        }
    }

    private func message(_ symbol: String, _ title: String, _ text: String, _ button: String, action: @escaping () -> Void) -> some View {
        VStack(spacing: 6) {
            Image(systemName: symbol).font(.system(size: 26, weight: .light)).foregroundStyle(.secondary).accessibilityHidden(true)
            Text(title).font(.system(size: 15, weight: .semibold))
            Text(text).font(.system(size: 12)).foregroundStyle(.secondary)
            Button(button, action: action).buttonStyle(SecondaryButtonStyle(height: 28)).padding(.top, 6)
        }
    }

    private var strip: some View {
        ScrollViewReader { reader in
            ScrollView(.horizontal, showsIndicators: false) {
                LazyHStack(alignment: .top, spacing: 14) {
                    ForEach(model.entries) { entry in
                        HistoryCell(entry: entry, model: model, isSelected: model.selection.contains(entry.id))
                            .contextMenu { menu(entry) }
                            .onAppear { if entry.id == model.entries.last?.id { model.loadMore() } }
                    }
                }
                .padding(.horizontal, DS.Space.xl).padding(.vertical, 4)
                // A few pictures sit in the middle, many start at the left.
                .frame(minWidth: stripWidth)
            }
            .onGeometryChange(for: CGFloat.self, of: \.size.width) { stripWidth = $0 }
            // Pictures fade out towards the ends instead of being cut off.
            .mask {
                HStack(spacing: 0) {
                    LinearGradient(colors: [.clear, .black], startPoint: .leading, endPoint: .trailing).frame(width: 24)
                    Color.black
                    LinearGradient(colors: [.black, .clear], startPoint: .leading, endPoint: .trailing).frame(width: 24)
                }
            }
            .onChange(of: model.selection) { old, new in
                if old != new, new.count == 1, let id = new.first { withAnimation(DS.Motion.spring) { reader.scrollTo(id) } }
            }
        }
        .focusable().focused($focus, equals: .strip).focusEffectDisabled()
        .onKeyPress(phases: [.down, .repeat]) { handle($0) }
    }

    private func handle(_ press: KeyPress) -> KeyPress.Result {
        let selected = model.selected()
        switch press.key {
        case .leftArrow, .rightArrow:
            let index = selected.first.flatMap { first in model.entries.firstIndex { $0.id == first.id } }
            let next = index.map { $0 + (press.key == .leftArrow ? -1 : 1) } ?? 0
            if model.entries.indices.contains(next) { model.selection = [model.entries[next].id] }
        case .return: if toDelete.isEmpty { selected.first.map(model.open) } else { deleteNow() }
        case .space: selected.first.map(model.preview)
        case .delete, .deleteForward: toDelete = selected
        case .escape:
            guard !toDelete.isEmpty else { return .ignored }
            toDelete = []
        default:
            switch press.characters.lowercased() {
            case "c": if !selected.isEmpty { model.copy(selected) }
            case "s": if !selected.isEmpty { model.save(selected) }
            case "f": focus = .search
            default: return .ignored
            }
        }
        return .handled
    }

    private func deleteNow() {
        model.delete(toDelete)
        toDelete = []
    }

    // MARK: Actions

    private var footer: some View {
        let items = model.selected(), first = items.count == 1 ? items.first : nil
        return HStack(spacing: DS.Space.s) {
            if !toDelete.isEmpty {
                Text("Delete \(toDelete.count) items?").font(.system(size: 13, weight: .semibold))
                Text("This cannot be undone. Files you saved elsewhere stay.").font(.system(size: 12)).foregroundStyle(.secondary).lineLimit(1)
                Button("Keep") { toDelete = [] }.buttonStyle(SecondaryButtonStyle())
                Button("Delete", role: .destructive) { deleteNow() }.buttonStyle(PrimaryButtonStyle(color: .red))
            } else if !items.isEmpty, model.phase == .ready {
                if let first {
                    IconButton(title: String(localized: "Preview"), symbol: "eye", shortcut: String(localized: "Space")) { model.preview(first) }
                    if first.isPicture { IconButton(title: String(localized: "Pin to Screen"), symbol: "pin") { model.pin(first) } }
                }
                IconButton(title: String(localized: "Save"), symbol: "square.and.arrow.down", shortcut: "S") { model.save(items) }
                if let first { Button(first.isPicture || model.canEdit(first) ? "Edit" : "Play") { if first.isPicture || model.canEdit(first) { model.edit(first) } else { model.open(first) } }.buttonStyle(SecondaryButtonStyle()) }
                Button("Copy") { model.copy(items) }.buttonStyle(PrimaryButtonStyle()).help("Copy (C)")
                IconButton(title: String(localized: "Delete"), symbol: "trash", shortcut: "⌫") { toDelete = items }
            }
        }
        .frame(maxWidth: .infinity)
    }

    @ViewBuilder private func menu(_ entry: HistoryEntry) -> some View {
        let items = model.selected(entry.id), single = items.count == 1
        if single {
            if !entry.isPicture { Button("Play") { model.open(entry) } }
            if model.canEdit(entry) { Button("Edit") { model.edit(entry) } }
            Button("Preview") { model.preview(entry) }
            Button("Show as Card") { model.showCard(entry) }
            if entry.isPicture { Button("Pin to Screen") { model.pin(entry) } }
            Divider()
        }
        Button("Copy") { model.copy(items) }
        if single, let text = entry.recognizedText, !text.isEmpty { Button("Copy Text in Picture") { model.copyText(entry) } }
        Button("Save") { model.save(items) }
        Divider()
        Button("Delete…", role: .destructive) {
            model.selection = Set(items.map(\.id))
            DispatchQueue.main.async { toDelete = items }
        }
    }
}

private extension HistoryEntry { var isPicture: Bool { kind == .screenshot || kind == .scrolling } }

struct HistoryCell: View {
    let entry: HistoryEntry
    let model: HistoryModel
    let isSelected: Bool
    @State private var thumbnail: CGImage?
    @State private var isHovering = false

    private static let height: CGFloat = 154
    private var width: CGFloat { (Self.height * CGFloat(entry.width) / CGFloat(max(entry.height, 1))).clamped(to: 120...260) }

    /// Says what is in the picture. The file name, which is mostly a date, is in the tooltip.
    private var title: String { [entry.windowTitle, entry.appName].compactMap(\.self).first { !$0.isEmpty } ?? entry.kind.name }

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 12, style: .continuous)
        VStack(spacing: 7) {
            ZStack {
                Color.primary.opacity(0.08)
                if let thumbnail {
                    Image(decorative: thumbnail, scale: 2).resizable().interpolation(.high).aspectRatio(contentMode: .fill)
                        .frame(width: width, height: Self.height, alignment: entry.kind == .scrolling ? .top : .center)
                }
            }
            .frame(width: width, height: Self.height)
            .clipShape(shape)
            .overlay(alignment: .bottomTrailing) {
                if entry.kind != .screenshot {
                    HStack(spacing: 4) {
                        Image(systemName: entry.kind == .scrolling ? "arrow.down.to.line" : "play.fill")
                        if let duration = entry.duration { Text(verbatim: CardView.time(duration)) }
                    }
                    .font(.system(size: 11, weight: .semibold).monospacedDigit()).foregroundStyle(.white).padding(.horizontal, 7).padding(.vertical, 3)
                    .background(.black.opacity(0.6), in: Capsule()).padding(7)
                }
            }
            .overlay(shape.strokeBorder(Color.primary.opacity(isHovering ? 0.4 : 0.14)))
            .overlay(RoundedRectangle(cornerRadius: 15, style: .continuous).strokeBorder(Color.accent, lineWidth: 3).padding(-4).opacity(isSelected ? 1 : 0))
            HStack(spacing: 5) {
                Text(verbatim: title).font(.system(size: 12, weight: .medium)).layoutPriority(1)
                Text(entry.date, format: .dateTime.day().month(.abbreviated).hour().minute()).font(.system(size: 11).monospacedDigit()).foregroundStyle(.secondary)
            }
            .lineLimit(1).frame(width: width)
        }
        .onHover { isHovering = $0 }
        .overlay {
            HistoryDragView(entry: entry, model: model)
                .accessibilityElement()
                .help("\(entry.displayName), \(entry.width) × \(entry.height)")
                .accessibilityLabel(title)
                .accessibilityValue(Text(verbatim: "\(entry.kind.name), \(entry.date.formatted(date: .abbreviated, time: .shortened))"))
                .accessibilityAddTraits(isSelected ? [.isButton, .isSelected] : .isButton)
                .accessibilityAction { model.open(entry) }
        }
        .task(id: entry.id) { thumbnail = await model.thumbnail(entry) }
    }
}

/// Click, double-click and file drags for one cell.
private struct HistoryDragView: NSViewRepresentable {
    let entry: HistoryEntry
    let model: HistoryModel

    func makeNSView(context: Context) -> Source { Source() }
    func updateNSView(_ view: Source, context: Context) {
        view.entry = entry
        view.model = model
    }

    final class Source: NSView, NSDraggingSource {
        var entry: HistoryEntry?
        var model: HistoryModel?
        private var start: CGPoint?

        override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }

        override func mouseDown(with event: NSEvent) {
            guard let entry, let model else { return }
            start = event.locationInWindow
            if event.modifierFlags.contains(.command) {
                if model.selection.remove(entry.id) == nil { model.selection.insert(entry.id) }
            } else if event.modifierFlags.contains(.shift), let anchor = model.entries.firstIndex(where: { model.selection.contains($0.id) }), let index = model.entries.firstIndex(where: { $0.id == entry.id }) {
                model.selection = Set(model.entries[min(anchor, index)...max(anchor, index)].map(\.id))
            } else if !model.selection.contains(entry.id) { model.selection = [entry.id] }
            if event.clickCount == 2 { model.open(entry) }
        }

        override func mouseUp(with event: NSEvent) {
            if start != nil, let entry, event.modifierFlags.isDisjoint(with: [.command, .shift]) { model?.selection = [entry.id] }
            start = nil
        }

        override func mouseDragged(with event: NSEvent) {
            guard let start, start.distance(to: event.locationInWindow) > 4, let entry, let model else { return }
            self.start = nil
            let items = model.selected(entry.id).compactMap(model.dragFile), point = convert(event.locationInWindow, from: nil)
            let dragging = items.enumerated().compactMap { index, item -> NSDraggingItem? in
                guard let file = item.shareFile else { return nil }
                let entry = NSDraggingItem(pasteboardWriter: file as NSURL), picture = item.thumbnail.map { NSImage(cgImage: $0.cgImage, size: .zero) } ?? NSWorkspace.shared.icon(forFile: file.path)
                let factor = min(1, 130 / max(picture.size.width, picture.size.height, 1)), offset = CGFloat(min(index, 5)) * 5
                entry.setDraggingFrame(CGRect(center: CGPoint(x: point.x + offset, y: point.y + offset), size: CGSize(width: picture.size.width * factor, height: picture.size.height * factor)), contents: picture)
                return entry
            }
            if !dragging.isEmpty { beginDraggingSession(with: dragging, event: event, source: self) }
        }

        func draggingSession(_ session: NSDraggingSession, sourceOperationMaskFor context: NSDraggingContext) -> NSDragOperation { .copy }
    }
}
