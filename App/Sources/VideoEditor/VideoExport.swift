import AppKit
import KadrajCore
import SwiftUI

/// One trip through the export sheet.
@Observable
final class VideoExportModel: Identifiable {
    enum Phase: Equatable { case options, exporting(Double), done(URL), failed(String) }

    private(set) var phase = Phase.options
    var options: VideoExportOptions {
        didSet {
            guard options != oldValue else { return }
            app.settings.value.videoExport = options
            measure()
        }
    }
    var folder: URL { didSet { checkSpace() } }
    /// Measured by exporting a short piece. `nil` while that runs.
    private(set) var estimate: Int64?
    private(set) var lacksSpace = false

    @ObservationIgnored private let app: AppController
    @ObservationIgnored private let source: VideoSource
    @ObservationIgnored private let document: RecordingDocument
    @ObservationIgnored private let images: ImageStore
    @ObservationIgnored private let name: String
    @ObservationIgnored private var measuring: Task<Void, Never>?
    @ObservationIgnored private var work: Task<Void, Never>?
    /// Replaced by tests to pretend that a disk is full.
    @ObservationIgnored var freeSpace: (URL) -> Int64? = { DiskSpace.available(at: $0) }
    /// Kept free besides the exported file.
    static let reserve: Int64 = 200_000_000

    init(editor: VideoEditorModel) {
        app = editor.app
        source = editor.source
        document = editor.document
        images = editor.images
        name = editor.name
        folder = editor.app.settings.saveFolder
        options = editor.app.settings.value.videoExport
        // More frames than the video has would only make the file larger.
        if let best = frameRates.last, options.framesPerSecond > best { options.framesPerSecond = best }
    }

    var frameRates: [Int] { [24, 30, 60, 120].filter { Double($0) <= max(30, source.document.framesPerSecond) } }
    private var exporter: VideoExporter { VideoExporter(source: source, document: document, options: options) { [images] in images[$0] } }
    var size: CGSize { exporter.outputSize }
    var isRunning: Bool { if case .exporting = phase { true } else { false } }

    func measure() {
        measuring?.cancel()
        estimate = nil
        lacksSpace = false
        let exporter = exporter
        measuring = Task { [weak self] in
            // Waits for the person to finish choosing.
            try? await Task.sleep(for: .milliseconds(350))
            guard !Task.isCancelled, let bytes = try? await exporter.estimatedBytes(in: Brand.workFolder), !Task.isCancelled else { return }
            self?.estimate = bytes
            self?.checkSpace()
        }
    }

    private func checkSpace() {
        guard let estimate, let free = freeSpace(folder) else {
            lacksSpace = false
            return
        }
        lacksSpace = free < Int64(Double(estimate) * 1.2) + Self.reserve
    }

    func start() {
        guard !isRunning else { return }
        checkSpace()
        guard !lacksSpace else { return }
        measuring?.cancel()
        phase = .exporting(0)
        let exporter = exporter, folder = folder, name = name
        work = Task { [weak self] in
            do {
                try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
                let target = FilenameTemplate.uniqueURL(in: folder, name: name, fileExtension: exporter.options.fileExtension)
                try await exporter.export(to: target) { value in
                    Task { @MainActor in if case .exporting(let old)? = self?.phase, value > old { self?.phase = .exporting(value) } }
                }
                self?.phase = .done(target)
                Feedback.play(.done)
            } catch {
                self?.phase = ErrorText.message(error).map(Phase.failed) ?? .options
                if self?.phase == .options { self?.measure() }
            }
        }
    }

    /// Stops the export and leaves nothing behind.
    func cancel() { work?.cancel() }

    func cancelAndWait() async {
        work?.cancel()
        await work?.value
    }

    func close() { measuring?.cancel() }
    func backToOptions() {
        phase = .options
        measure()
    }
}

struct VideoExportSheet: View {
    @Bindable var model: VideoExportModel
    let onClose: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: DS.Space.l) {
            switch model.phase {
            case .options: options
            case .exporting(let progress): exporting(progress)
            case .done(let url): done(url)
            case .failed(let reason): failed(reason)
            }
        }
        .padding(DS.Space.xl)
        .frame(width: 420)
        .onAppear { model.measure() }
        .onDisappear { model.close() }
    }

    private var options: some View {
        Group {
            Text("Export Video").font(.title3.weight(.semibold))
            Picker("Format", selection: $model.options.format) {
                Text("Video (MP4)").tag(RecordingFormat.mp4)
                Text("GIF").tag(RecordingFormat.gif)
            }.pickerStyle(.segmented).labelsHidden()
            Grid(alignment: .leading, horizontalSpacing: DS.Space.l, verticalSpacing: 10) {
                if model.options.format == .mp4 {
                    row("Resolution") { Picker("Resolution", selection: $model.options.resolution) { ForEach(ResolutionLimit.allCases, id: \.self) { Text($0.title).tag($0) } } }
                    row("Quality") { Picker("Quality", selection: $model.options.quality) { ForEach(VideoQuality.allCases, id: \.self) { Text($0.title).tag($0) } } }
                    row("Frame rate") { Picker("Frame rate", selection: $model.options.framesPerSecond) { ForEach(model.frameRates, id: \.self) { Text("\($0) fps").tag($0) } } }
                    row("Codec") {
                        Picker("Codec", selection: $model.options.codec) {
                            Text("HEVC, smaller files").tag(VideoCodecChoice.hevc)
                            Text("H.264, plays everywhere").tag(VideoCodecChoice.h264)
                        }
                    }
                } else {
                    row("GIF width") { Picker("GIF width", selection: $model.options.gifMaxWidth) { ForEach([480, 720, 960, 1280], id: \.self) { Text("\($0) pixels").tag($0) } } }
                    row("GIF frame rate") { Picker("GIF frame rate", selection: $model.options.gifFramesPerSecond) { ForEach([10, 15, 20, 25], id: \.self) { Text("\($0) fps").tag($0) } } }
                }
                row("Save to") {
                    HStack {
                        Text(verbatim: model.folder.lastPathComponent).lineLimit(1).truncationMode(.middle).help(model.folder.path(percentEncoded: false))
                        Spacer()
                        Button("Change…", action: chooseFolder).controlSize(.small)
                    }
                }
            }
            HStack(spacing: DS.Space.s) {
                Text(verbatim: "\(Int(model.size.width)) × \(Int(model.size.height))").monospacedDigit()
                Text(verbatim: "·")
                if let bytes = model.estimate { Text("about \(bytes.formatted(.byteCount(style: .file)))") } else {
                    ProgressView().controlSize(.mini)
                    Text("Measuring the size…")
                }
            }
            .font(.callout).foregroundStyle(.secondary).frame(height: 18)
            if model.lacksSpace {
                Label("There is not enough free space for this. Choose another folder or a smaller size.", systemImage: "externaldrive.badge.exclamationmark").foregroundStyle(.orange).font(.callout).fixedSize(horizontal: false, vertical: true)
            }
            HStack {
                Spacer()
                Button("Cancel", action: onClose).keyboardShortcut(.cancelAction)
                Button("Export") { model.start() }.buttonStyle(PrimaryButtonStyle()).keyboardShortcut(.defaultAction).disabled(model.lacksSpace)
            }
        }
    }

    private func row(_ title: LocalizedStringKey, @ViewBuilder _ content: () -> some View) -> some View {
        GridRow {
            Text(title).foregroundStyle(.secondary).gridColumnAlignment(.trailing)
            content().labelsHidden().frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private func exporting(_ progress: Double) -> some View {
        Group {
            Text("Exporting…").font(.title3.weight(.semibold))
            ProgressView(value: progress).progressViewStyle(.linear)
            HStack {
                Text(progress, format: .percent.precision(.fractionLength(0))).monospacedDigit().foregroundStyle(.secondary)
                Spacer()
                Button("Cancel") { model.cancel() }.keyboardShortcut(.cancelAction)
            }
        }
    }

    private func done(_ url: URL) -> some View {
        Group {
            HStack(spacing: DS.Space.m) {
                Image(systemName: "checkmark.circle.fill").font(.system(size: 28)).foregroundStyle(.green).accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 2) {
                    Text("Export finished").font(.title3.weight(.semibold))
                    Text(verbatim: "\(url.lastPathComponent) · \(DiskSpace.size(of: url).formatted(.byteCount(style: .file)))").font(.callout).foregroundStyle(.secondary).lineLimit(2).truncationMode(.middle)
                }
            }
            HStack {
                Button("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting([url]) }
                Button("Copy") {
                    Brand.pasteboard.clearContents()
                    Brand.pasteboard.writeObjects([url as NSURL])
                    Feedback.show(String(localized: "Copied"), symbol: "doc.on.doc.fill")
                }
                Spacer()
                Button("Done", action: onClose).buttonStyle(PrimaryButtonStyle()).keyboardShortcut(.defaultAction)
            }
        }
    }

    private func failed(_ reason: String) -> some View {
        Group {
            HStack(alignment: .top, spacing: DS.Space.m) {
                Image(systemName: "exclamationmark.triangle.fill").font(.system(size: 26)).foregroundStyle(.orange).accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 4) {
                    Text("The video was not exported").font(.title3.weight(.semibold))
                    Text(verbatim: reason).font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                }
            }
            HStack {
                Spacer()
                Button("Close", action: onClose).keyboardShortcut(.cancelAction)
                Button("Try Again") { model.backToOptions() }.buttonStyle(PrimaryButtonStyle()).keyboardShortcut(.defaultAction)
            }
        }
    }

    private func chooseFolder() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.canCreateDirectories = true
        panel.directoryURL = model.folder
        if panel.runModal() == .OK, let url = panel.url { model.folder = url }
    }
}
