import Foundation
import XCTest
@testable import Kadraj

/// Both languages have to be complete, with the same placeholders.
final class LocalizationTests: XCTestCase {
    private func table(_ name: String, _ language: String) throws -> [String: Any] {
        let path = try XCTUnwrap(Bundle.main.path(forResource: name, ofType: "strings", inDirectory: nil, forLocalization: language), "\(name) \(language)")
        return try XCTUnwrap(NSDictionary(contentsOfFile: path) as? [String: Any])
    }

    private func catalog(_ name: String) throws -> [String: Any] {
        let url = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().appending(path: "Resources/\(name).xcstrings")
        let json = try JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [String: Any]
        return try XCTUnwrap(json?["strings"] as? [String: Any])
    }

    private func placeholders(_ text: String) -> [String] {
        let pattern = /%(?:\d+\$)?(lld|@|d|f)/
        return text.matches(of: pattern).map { String($0.1) }.sorted()
    }

    func testCatalogsAreComplete() throws {
        for name in ["Localizable", "InfoPlist", "ServicesMenu"] {
            let strings = try catalog(name)
            XCTAssertFalse(strings.isEmpty)
            for (key, value) in strings {
                let entry = value as? [String: Any]
                XCTAssertNotEqual(entry?["extractionState"] as? String, "stale", "unused: \(key)")
                let turkish = ((entry?["localizations"] as? [String: Any])?["tr"] as? [String: Any])?["stringUnit"] as? [String: String]
                XCTAssertEqual(turkish?["state"], "translated", "missing Turkish: \(key)")
                XCTAssertFalse((turkish?["value"] ?? "").isEmpty, key)
                if name == "Localizable" { XCTAssertEqual(placeholders(key), placeholders(turkish?["value"] ?? ""), key) }
            }
        }
    }

    func testBuiltAppContainsBothLanguages() throws {
        XCTAssertEqual(Set(Bundle.main.localizations).intersection(["en", "tr"]), ["en", "tr"])
        XCTAssertEqual(try table("Localizable", "tr")["Settings…"] as? String, "Ayarlar…")
        XCTAssertNotNil(try table("InfoPlist", "tr")["NSCameraUsageDescription"])
        XCTAssertNotNil(try table("ServicesMenu", "tr")["Annotate in Kadraj"])
    }

    /// No text reaches the screen without going through the catalog.
    func testNoHardcodedText() throws {
        let sources = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().appending(path: "Sources")
        let files = try XCTUnwrap(FileManager.default.enumerator(at: sources, includingPropertiesForKeys: nil)).compactMap { $0 as? URL }.filter { $0.pathExtension == "swift" && !$0.path.contains("/Debug/") }
        XCTAssertGreaterThan(files.count, 30)
        let pattern = /(?:Text\(verbatim: |messageText = |informativeText = |withTitle: |toolTip = )"([^"\\]*[A-Za-z]{3,}[^"\\]*)"/
        for file in files {
            let text = try String(contentsOf: file, encoding: .utf8)
            // Languages are listed under their own names.
            for match in text.matches(of: pattern) where match.1 != "English" { XCTFail("\(file.lastPathComponent): \(match.1)") }
        }
    }

    /// Every phrase in the code has to be a key of the catalog. The catalog alone cannot tell: a text it was never given
    /// looks complete and then appears in English.
    func testEveryPhraseInTheCodeIsInTheCatalog() throws {
        func shape(_ text: String) -> String { text.replacing(/%(?:\d+\$)?(?:lld|@|d|f)/, with: "\u{1}").replacingOccurrences(of: "%%", with: "%") }
        let known = Set(try catalog("Localizable").keys.map(shape))
        let sources = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().appending(path: "Sources")
        let files = try XCTUnwrap(FileManager.default.enumerator(at: sources, includingPropertiesForKeys: nil)).compactMap { $0 as? URL }.filter { $0.pathExtension == "swift" && !$0.path.contains("/Debug/") }
        var phrases = 0
        for file in files {
            for line in try String(contentsOf: file, encoding: .utf8).split(separator: "\n") {
                let code = line.drop { $0 == " " }
                // Technical texts: comments, queue names and messages for developers.
                if code.hasPrefix("//") || code.contains("fatalError(") || code.contains("precondition") || code.contains("logger.") || code.contains("NSPredicate") || code.contains("@available") || code.hasSuffix("// technical") { continue }
                for literal in Self.literals(String(code)) where literal.contains(/\p{L}{2,} \p{L}/) {
                    phrases += 1
                    XCTAssertTrue(known.contains(literal), "\(file.lastPathComponent): \(literal)")
                }
            }
        }
        XCTAssertGreaterThan(phrases, 200)
        XCTAssertEqual(Self.literals(#"Text(a ? "One \(b("x", 2)) two" : "Three four")"#), ["One \u{1} two", "x", "Three four"].sorted())
    }

    /// The string literals of a line, with every interpolation replaced by one placeholder.
    private static func literals(_ line: String) -> [String] {
        var result: [String] = [], open: [(text: String, depth: Int)] = [], depth = 0, index = line.startIndex, inText = false
        while index < line.endIndex {
            let c = line[index], next = line.index(after: index)
            if inText {
                if c == "\\", next < line.endIndex {
                    if line[next] == "(" {
                        open[open.count - 1].text += "\u{1}"
                        open[open.count - 1].depth = depth
                        depth += 1
                        inText = false
                    } else { open[open.count - 1].text += line[next] == "n" ? "\n" : String(line[next]) }
                    index = line.index(after: next)
                    continue
                }
                if c == "\"" {
                    result.append(open.removeLast().text)
                    inText = false
                } else { open[open.count - 1].text.append(c) }
            } else if c == "\"" {
                open.append(("", 0))
                inText = true
            } else if c == "(" { depth += 1 } else if c == ")" {
                depth -= 1
                if let last = open.last, last.depth == depth { inText = true }
            } else if c == "/", next < line.endIndex, line[next] == "/" { break }
            index = next
        }
        return result.sorted()
    }
}
