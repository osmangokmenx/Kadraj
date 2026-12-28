import ImageIO
import SQLite3
import XCTest
@testable import KadrajCore

final class ProjectTests: TemporaryFolderTestCase {
    func sample() throws -> (AnnotationDocument, ImageStore) {
        let store = ImageStore(), base = store.add(try Synthetic.page(width: 200, height: 120)), extra = store.add(try Synthetic.solid(20, 10, RGBAColor(hex: 0x112233)))
        var d = AnnotationDocument(baseImage: base, baseSize: CGSize(width: 200, height: 120), scale: 2)
        d.addImage(extra, size: CGSize(width: 20, height: 10), at: nil)
        d.append(Annotation(shape: .text(TextContent(rect: CGRect(x: 1, y: 2, width: 30, height: 10), string: "ığüşöçİ")), rotation: 0.3))
        d.append(Annotation(shape: .arrow(Segment(start: .zero, end: CGPoint(x: 9, y: 9), bend: CGPoint(x: 2, y: 7)))))
        d.append(Annotation(shape: .redaction(CGRect(x: 1, y: 1, width: 5, height: 5), .blur)))
        d.background = BackgroundStyle(fill: .gradient("tile"), aspect: .square)
        return (d, store)
    }

    func testRoundTrip() throws {
        let (document, store) = try sample(), url = folder.appending(path: "a.kadraj")
        try ProjectFile.write(document, images: store, to: url)
        let loaded = try ProjectFile.read(url)
        XCTAssertEqual(loaded.document, document)
        XCTAssertEqual(try difference(DocumentRenderer(images: loaded.images).render(loaded.document), DocumentRenderer(images: store).render(document)), 0)
        try ProjectFile.write(document, images: store, to: url)
        XCTAssertNoThrow(try ProjectFile.read(url), "Overwriting works")
    }

    func edit(_ url: URL, _ change: (inout [String: Any]) -> Void) throws {
        let file = url.appending(path: "project.json")
        var json = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(contentsOf: file)) as? [String: Any])
        change(&json)
        try JSONSerialization.data(withJSONObject: json).write(to: file)
    }

    func testVersionsAndDamage() throws {
        let (document, store) = try sample(), url = folder.appending(path: "a.kadraj")
        func fresh() throws { try? FileManager.default.removeItem(at: url); try ProjectFile.write(document, images: store, to: url) }
        func expect(_ error: KadrajError, line: UInt = #line) { XCTAssertThrowsError(try ProjectFile.read(url), line: line) { XCTAssertEqual($0 as? KadrajError, error, line: line) } }
        try fresh()
        try edit(url) { $0["formatVersion"] = 99 }
        expect(.projectTooNew(version: 99))
        try fresh()
        try edit(url) { $0["document"] = "?" }
        expect(.projectCorrupt)
        try fresh()
        try edit(url) { $0["images"] = ($0["images"] as? [String: String])?.mapValues { _ in "../../secret.png" } }
        expect(.projectCorrupt)
        try fresh()
        try FileManager.default.removeItem(at: url.appending(path: "images"))
        expect(.projectCorrupt)
        try Data("nope".utf8).write(to: url.appending(path: "project.json"))
        expect(.projectCorrupt)
        try FileManager.default.removeItem(at: url)
        expect(.fileNotReadable)
    }
}

final class ExportTests: TemporaryFolderTestCase {
    func properties(_ data: Data) throws -> [CFString: Any] {
        let source = try XCTUnwrap(CGImageSourceCreateWithData(data as CFData, nil))
        return try XCTUnwrap(CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any])
    }

    func testEveryFormatWithSizeAndDPI() throws {
        let image = try Synthetic.page(width: 240, height: 160)
        for format in ImageFormat.available {
            let data = try ImageExporter.encode(image, options: .init(format: format, scale: 2))
            let p = try properties(data)
            XCTAssertEqual(p[kCGImagePropertyPixelWidth] as? Int, 240, format.rawValue)
            XCTAssertEqual(p[kCGImagePropertyDPIWidth] as? Double ?? 0, 144, accuracy: 0.6, format.rawValue)
            let decoded = try ImageLoader.load(data)
            XCTAssertEqual(decoded.scale, 2, format.rawValue)
            XCTAssertLessThan(try difference(decoded.image, image), format.isLossy ? 4 : 0.0001, format.rawValue)
        }
    }

    func testUnavailableFormatThrows() throws {
        guard let missing = ImageFormat.allCases.first(where: { !ImageFormat.available.contains($0) }) else { throw XCTSkip("Every format is available") }
        XCTAssertThrowsError(try ImageExporter.encode(Synthetic.solid(4, 4, .white), options: .init(format: missing)))
    }

    func testDownscaleTo1x() throws {
        let data = try ImageExporter.encode(Synthetic.page(width: 241, height: 160), options: .init(format: .png, scale: 2, downscaleTo1x: true))
        let p = try properties(data)
        XCTAssertEqual(p[kCGImagePropertyPixelHeight] as? Int, 80)
        XCTAssertEqual(p[kCGImagePropertyDPIWidth] as? Double ?? 0, 72, accuracy: 0.6)
    }

    func testColourProfileIsKeptOrConverted() throws {
        let p3 = try XCTUnwrap(CGColorSpace(name: CGColorSpace.displayP3))
        let image = try Synthetic.image(20, 20, space: p3) { $0.setFillColor(CGColor(srgbRed: 1, green: 0, blue: 0, alpha: 1)); $0.fill(CGRect(x: 0, y: 0, width: 20, height: 20)) }
        XCTAssertEqual(try properties(ImageExporter.encode(image, options: .init()))[kCGImagePropertyProfileName] as? String, "Display P3")
        let converted = try ImageExporter.encode(image, options: .init(convertToSRGB: true))
        XCTAssertTrue((try properties(converted)[kCGImagePropertyProfileName] as? String ?? "").contains("sRGB"))
        XCTAssertEqual(try Bitmap(image: ImageLoader.load(converted).image).color(x: 5, y: 5).hexString, "#FF0000")
    }

    func testTransparentJPEGIsFlattenedOnWhite() throws {
        let data = try ImageExporter.encode(Synthetic.image(16, 16) { _ in }, options: .init(format: .jpeg, quality: 1))
        XCTAssertEqual(try Bitmap(image: ImageLoader.load(data).image).color(x: 8, y: 8).luminance, 1, accuracy: 0.02)
    }

    func testTooLargeIsATypedError() throws {
        XCTAssertThrowsError(try ImageExporter.encode(Synthetic.solid(1, 17_000, .white), options: .init(format: .heic))) { XCTAssertEqual($0 as? KadrajError, .imageTooLarge(maxDimension: 16_384)) }
    }

    func testTemplate() {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC") ?? .current
        let context = FilenameContext(date: Date(timeIntervalSince1970: 1_700_000_000), kind: "Ekran", app: "Metin/Düzenleyici", title: "a:b {date}", width: 10, height: 20, counter: 7)
        func render(_ t: String) -> String { FilenameTemplate.render(t, context: context, calendar: calendar) }
        XCTAssertEqual(render(FilenameTemplate.default), "Ekran 2023-11-14 22.13.20")
        XCTAssertEqual(render("{app} {title}"), "Metin-Düzenleyici a-b {date}", "Tokens inside a title are not expanded")
        XCTAssertEqual(render("{width}x{height} #{counter} {nope} {"), "10x20 #7 {nope} {")
        XCTAssertEqual(render("../../etc"), "-..-etc")
        XCTAssertEqual(render("   "), "Ekran")
        XCTAssertLessThanOrEqual(render(String(repeating: "ş", count: 400)).utf8.count, 200)
        XCTAssertEqual(FilenameTemplate.unknownTokens(in: "{date} {foo}"), ["foo"])
    }

    func testUniqueName() {
        let taken: Set = ["a.png", "a 2.png"]
        XCTAssertEqual(FilenameTemplate.uniqueURL(in: folder, name: "a", fileExtension: "png") { taken.contains($0.lastPathComponent) }.lastPathComponent, "a 3.png")
    }
}

final class HistoryTests: TemporaryFolderTestCase {
    func add(_ store: HistoryStore, _ name: String, kind: CaptureKind = .screenshot, age: Double = 0, size: Int = 1000, text: String? = nil) async throws -> HistoryEntry {
        let file = folder.appending(path: "\(UUID().uuidString).png")
        try Data(count: size).write(to: file)
        return try await store.add(HistoryEntry(kind: kind, date: Date().addingTimeInterval(-age * 86_400), fileName: "", displayName: name, width: 10, height: 10, recognizedText: text), from: file, thumbnail: Data([1]), moving: true)
    }

    func testAddSearchAndFilter() async throws {
        let store = try HistoryStore(folder: folder.appending(path: "h"))
        let a = try await add(store, "Fatura", age: 1, text: "IŞIK faturası İstanbul"), b = try await add(store, "Clip", kind: .recording)
        let all = try await store.entries()
        XCTAssertEqual(all.map(\.id), [b.id, a.id])
        for query in ["ışık", "isik", "ISTANBUL", "istanbul fatura", "faturasi"] {
            let found = try await store.entries(matching: query)
            XCTAssertEqual(found.map(\.id), [a.id], query)
        }
        let none = try await store.entries(matching: "100%_"), recordings = try await store.entries(kinds: [.recording])
        XCTAssertTrue(none.isEmpty)
        XCTAssertEqual(recordings.map(\.id), [b.id])
    }

    func testIndexingAndPersistence() async throws {
        let path = folder.appending(path: "h")
        let store = try HistoryStore(folder: path)
        let entry = try await add(store, "x")
        let pending = try await store.unindexed()
        XCTAssertEqual(pending.count, 1)
        try await store.setRecognizedText("merhaba", for: entry.id)
        let reopened = try HistoryStore(folder: path)
        let found = try await reopened.entries(matching: "merhaba"), left = try await reopened.unindexed()
        XCTAssertEqual(found.first?.fileName, entry.fileName)
        XCTAssertTrue(left.isEmpty)
    }

    func testRetentionByAgeAndSize() async throws {
        let store = try HistoryStore(folder: folder.appending(path: "h"))
        let old = try await add(store, "old", age: 40), big = try await add(store, "big", age: 3, size: 900_000), new = try await add(store, "new", age: 0, size: 600_000)
        let removed = try await store.prune(RetentionPolicy(days: 30, megabytes: 1))
        XCTAssertEqual(Set(removed), [old.id, big.id])
        XCTAssertFalse(FileManager.default.fileExists(atPath: store.fileURL(big).path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: store.thumbnailURL(old.id).path))
        let left = try await store.entries()
        XCTAssertEqual(left.map(\.id), [new.id])
        let untouched = try await store.prune(RetentionPolicy(days: 0, megabytes: 0))
        XCTAssertTrue(untouched.isEmpty)
    }

    func testNewestSurvivesATinyLimit() async throws {
        let store = try HistoryStore(folder: folder.appending(path: "h"))
        _ = try await add(store, "only", size: 3_000_000)
        let removed = try await store.prune(RetentionPolicy(days: 0, megabytes: 1))
        XCTAssertTrue(removed.isEmpty)
    }

    func testLayersAndEditsBelongToTheirEntry() async throws {
        let store = try HistoryStore(folder: folder.appending(path: "h"))
        let entry = try await add(store, "one"), other = try await add(store, "two")
        XCTAssertFalse(store.hasPackage(entry.id))
        let package = folder.appending(path: "new.\(RecordingPackage.fileExtension)")
        try FileManager.default.createDirectory(at: package, withIntermediateDirectories: true)
        try Data(count: 40_000).write(to: package.appending(path: "screen.mov"))
        try Data("{}".utf8).write(to: package.appending(path: RecordingPackage.documentName))
        try await store.adoptPackage(package, for: entry.id)
        XCTAssertTrue(store.hasPackage(entry.id))
        XCTAssertFalse(FileManager.default.fileExists(atPath: package.path), "Moved, not copied")
        let grown = try await store.entry(entry.id)
        XCTAssertGreaterThanOrEqual(try XCTUnwrap(grown).byteCount, 40_000, "Layers count towards the size limit")
        // Whatever is open in an editor stays.
        let later = Date(timeIntervalSinceNow: 40 * 86_400)
        let removed = try await store.prune(RetentionPolicy(days: 30), keeping: [entry.id], now: later)
        XCTAssertEqual(removed, [other.id])
        try await store.delete([entry.id])
        XCTAssertFalse(FileManager.default.fileExists(atPath: store.editingFolder(entry.id).path))
    }

    func testDeleteAll() async throws {
        let store = try HistoryStore(folder: folder.appending(path: "h"))
        for i in 0..<5 { _ = try await add(store, "\(i)") }
        try await store.deleteAll()
        let usage = try await store.usage()
        XCTAssertEqual(usage.count, 0)
    }

    func testDamagedIndexIsReplaced() async throws {
        let path = folder.appending(path: "h")
        try FileManager.default.createDirectory(at: path, withIntermediateDirectories: true)
        try Data(repeating: 0x41, count: 8192).write(to: path.appending(path: "index.sqlite"))
        let store = try HistoryStore(folder: path)
        _ = try await add(store, "works")
        let count = try await store.usage().count
        XCTAssertEqual(count, 1)
        XCTAssertTrue(try FileManager.default.contentsOfDirectory(atPath: path.path).contains { $0.hasPrefix("index-damaged") })
    }
}

final class SettingsTests: XCTestCase {
    func testRoundTrip() throws {
        var s = AppSettings()
        s.recording.webcam.enabled = true
        s.capture.lastArea = RememberedArea(displayID: 3, rect: CGRect(x: 1, y: 2, width: 3, height: 4))
        s.editor.styles["arrow"] = AnnotationStyle(lineWidth: 3)
        s.shortcuts[.captureArea] = nil
        XCTAssertEqual(try AppSettings.decode(s.encoded()), s)
    }

    func testMigrationFromVersion1() throws {
        let old = #"{"schemaVersion":1,"general":{"showDockIcon":true},"afterCapture":{"action":"copy","corner":"topRight"},"recording":{"countdownSeconds":5}}"#
        let s = try AppSettings.decode(Data(old.utf8))
        XCTAssertEqual(s.schemaVersion, AppSettings.currentSchema)
        XCTAssertTrue(s.general.showDockIcon)
        XCTAssertEqual(s.afterCapture.actions, [.copy])
        XCTAssertEqual(s.afterCapture.corner, .topRight)
        XCTAssertEqual(s.recording.countdown, 5)
        XCTAssertEqual(s.shortcuts, .defaults)
    }

    func testBadValuesOnlyLoseThemselves() throws {
        let text = #"{"schemaVersion":2,"general":{"playSounds":false,"nextCounter":"x"},"capture":{"timerSeconds":5,"format":"gifv"},"unknown":1,"recording":{"framesPerSecond":999,"webcam":{"size":9}}}"#
        let s = try AppSettings.decode(Data(text.utf8))
        XCTAssertFalse(s.general.playSounds)
        XCTAssertEqual(s.general.nextCounter, 1)
        XCTAssertEqual(s.capture.timerSeconds, 5)
        XCTAssertEqual(s.capture.format, .png)
        XCTAssertEqual(s.recording.framesPerSecond, 60)
    }

    func testRejects() {
        XCTAssertThrowsError(try AppSettings.decode(Data("[]".utf8)))
        XCTAssertThrowsError(try AppSettings.decode(Data(#"{"schemaVersion":77}"#.utf8))) { XCTAssertEqual($0 as? KadrajError, .settingsTooNew(version: 77)) }
    }

    func testExportHasNoPersonalValues() throws {
        var s = AppSettings()
        s.general.saveFolderPath = "/Users/somebody/Pictures"
        s.recording.microphoneID = "mic-123"
        s.recording.webcam.deviceID = "cam-123"
        let text = try XCTUnwrap(String(data: s.forExport().encoded(), encoding: .utf8))
        for secret in ["somebody", "mic-123", "cam-123"] { XCTAssertFalse(text.contains(secret)) }
    }

    func testShortcutConflicts() {
        let map = ShortcutMap.defaults
        XCTAssertTrue(map.duplicates.isEmpty)
        XCTAssertTrue(map.all.allSatisfy { $0.1.isValidGlobal })
        let area = map[.captureArea] ?? KeyCombo(keyCode: 0, modifiers: [])
        XCTAssertEqual(map.conflict(for: area, assigning: .openHistory), .usedBy(.captureArea))
        XCTAssertNil(map.conflict(for: area, assigning: .captureArea))
        XCTAssertEqual(map.conflict(for: KeyCombo(keyCode: 0, modifiers: .shift), assigning: .captureArea), .invalid)
        XCTAssertNil(map.conflict(for: KeyCombo(keyCode: 122, modifiers: []), assigning: .captureArea), "F1 alone is fine")
        let system = KeyCombo(keyCode: 21, modifiers: [.command, .shift])
        XCTAssertEqual(map.conflict(for: system, assigning: .captureArea, system: [system]), .system)
    }

    func testImportedDuplicatesAreResolved() throws {
        var s = AppSettings()
        s.shortcuts[.openHistory] = s.shortcuts[.captureArea]
        XCTAssertTrue(try AppSettings.decode(s.encoded()).shortcuts.duplicates.isEmpty)
    }

    func testModifierSymbols() { XCTAssertEqual(KeyModifiers([.command, .shift, .option, .control]).symbols, "⌃⌥⇧⌘") }
}

final class URLCommandTests: XCTestCase {
    func parse(_ text: String) -> URLCommand? { URL(string: text).flatMap(URLCommand.init) }

    func testValid() {
        XCTAssertEqual(parse("kadraj://capture/area"), .capture(.area, delay: 0, action: nil))
        XCTAssertEqual(parse("KADRAJ://capture/all-in-one?delay=5&action=copy"), .capture(.allInOne, delay: 5, action: .copy))
        XCTAssertEqual(parse("kadraj://capture/screen?action=showcard"), .capture(.screen, delay: 0, action: .showCard))
        XCTAssertEqual(parse("kadraj://record/stop"), .record(.stop))
        XCTAssertEqual(parse("kadraj://open/history"), .open(.history))
    }

    func testRejected() {
        for bad in [
            "https://capture/area", "kadraj://capture", "kadraj://capture/area/extra", "kadraj://capture/area?delay=-1", "kadraj://capture/area?delay=9999",
            "kadraj://capture/area?path=/etc/passwd", "kadraj://capture/area?action=delete", "kadraj://capture/area?delay=1&delay=2", "kadraj://delete/history",
            "kadraj://open/history?x=1", "kadraj://user@capture/area", "kadraj://record/discard"
        ] { XCTAssertNil(parse(bad), bad) }
    }
}

final class RecognitionTests: TemporaryFolderTestCase {
    func line(_ text: String, _ x: CGFloat, _ y: CGFloat, _ w: CGFloat = 200, _ h: CGFloat = 20) -> RecognizedLine { RecognizedLine(text: text, box: CGRect(x: x, y: y, width: w, height: h)) }

    func testAssembly() {
        let lines = [line("satır", 0, 24), line("ilk", 0, 0), line("sağ", 300, 1), line("Yeni paragraf böl-", 0, 90), line("ünmüş", 0, 114)]
        XCTAssertEqual(TextAssembler.join(lines, keepLineBreaks: true), "ilk sağ\nsatır\nYeni paragraf böl-\nünmüş")
        XCTAssertEqual(TextAssembler.join(lines, keepLineBreaks: false), "ilk sağ satır\n\nYeni paragraf bölünmüş")
    }

    func testVisionReadsTurkishAndQR() async throws {
        let filter = try XCTUnwrap(CIFilter(name: "CIQRCodeGenerator"))
        filter.setValue(Data("https://example.com/kadraj".utf8), forKey: "inputMessage")
        let code = try XCTUnwrap(CIContext().createCGImage(XCTUnwrap(filter.outputImage), from: XCTUnwrap(filter.outputImage).extent))
        let image = try Synthetic.image(1000, 500) { context in
            context.setFillColor(CGColor(gray: 1, alpha: 1))
            context.fill(CGRect(x: 0, y: 0, width: 1000, height: 500))
            Synthetic.text("Güneşli bir öğleden sonra çalışıyoruz", at: CGPoint(x: 30, y: 30), size: 40, in: context)
            Synthetic.text("The quick brown fox jumps", at: CGPoint(x: 30, y: 110), size: 40, in: context)
            context.interpolationQuality = .none
            context.draw(code, in: CGRect(x: 40, y: 200, width: 260, height: 260))
        }
        let result = try await TextRecognizer.recognize(SendableImage(image))
        let text = result.text(keepLineBreaks: true)
        XCTAssertTrue(text.contains("quick brown fox"), text)
        XCTAssertTrue(text.contains("öğleden sonra çalışıyoruz"), text)
        XCTAssertEqual(result.codes, [RecognizedCode(payload: "https://example.com/kadraj", isQR: true)])
        let box = try XCTUnwrap(result.lines.first?.box)
        XCTAssertEqual(box.minX, 30, accuracy: 15)
        XCTAssertEqual(box.midY, 55, accuracy: 15)
    }
}
