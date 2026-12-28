import Foundation

public struct FilenameContext: Sendable {
    public var date: Date
    public var kind: String
    public var app: String?
    public var title: String?
    public var width: Int
    public var height: Int
    public var counter: Int

    public init(date: Date = Date(), kind: String, app: String? = nil, title: String? = nil, width: Int = 0, height: Int = 0, counter: Int = 1) {
        self.date = date
        self.kind = kind
        self.app = app
        self.title = title
        self.width = width
        self.height = height
        self.counter = counter
    }
}

public enum FilenameTemplate {
    public static let `default` = "{type} {date} {time}"
    public static let tokens = ["type", "date", "time", "year", "month", "day", "hour", "minute", "second", "app", "title", "width", "height", "counter"]

    public static func render(_ template: String, context: FilenameContext, calendar: Calendar = .current) -> String {
        let c = calendar.dateComponents([.year, .month, .day, .hour, .minute, .second], from: context.date)
        func two(_ value: Int?) -> String { String(format: "%02d", value ?? 0) }
        let values: [String: String] = [
            "type": context.kind,
            "date": String(format: "%04d-%02d-%02d", c.year ?? 0, c.month ?? 0, c.day ?? 0),
            "time": "\(two(c.hour)).\(two(c.minute)).\(two(c.second))",
            "year": String(format: "%04d", c.year ?? 0), "month": two(c.month), "day": two(c.day),
            "hour": two(c.hour), "minute": two(c.minute), "second": two(c.second),
            "app": context.app ?? "", "title": context.title ?? "",
            "width": String(context.width), "height": String(context.height), "counter": String(context.counter)
        ]
        // A single pass, so braces inside a window title are never expanded.
        var output = "", rest = Substring(template)
        while let open = rest.firstIndex(of: "{") {
            output += rest[..<open]
            guard let close = rest[open...].firstIndex(of: "}") else {
                rest = rest[open...]
                break
            }
            let name = rest[rest.index(after: open)..<close].lowercased()
            output += values[name] ?? String(rest[open...close])
            rest = rest[rest.index(after: close)...]
        }
        output += rest
        let clean = sanitize(output)
        return clean.isEmpty ? sanitize(context.kind.isEmpty ? "Kadraj" : context.kind) : clean
    }

    /// Unknown `{tokens}` in a template, for validation in the settings window.
    public static func unknownTokens(in template: String) -> [String] {
        template.matches(of: /\{([^{}]*)\}/).map { String($0.1) }.filter { !tokens.contains($0.lowercased()) }
    }

    public static func sanitize(_ name: String) -> String {
        var text = String(name.map { character -> Character in
            if "/:\\".contains(character) { return "-" }
            return character.unicodeScalars.contains { CharacterSet.controlCharacters.contains($0) || CharacterSet.newlines.contains($0) } ? " " : character
        })
        while text.contains("  ") { text = text.replacingOccurrences(of: "  ", with: " ") }
        text = text.trimmingCharacters(in: .whitespaces)
        while text.hasPrefix(".") { text.removeFirst() }
        // APFS allows 255 UTF-8 bytes; leave room for a suffix and an extension.
        while text.utf8.count > 200 { text.removeLast() }
        return text.trimmingCharacters(in: .whitespaces)
    }

    /// Adds " 2", " 3"… until the name is free.
    public static func uniqueURL(in folder: URL, name: String, fileExtension: String, exists: (URL) -> Bool = { FileManager.default.fileExists(atPath: $0.path) }) -> URL {
        var url = folder.appending(path: "\(name).\(fileExtension)")
        var index = 2
        while exists(url) {
            url = folder.appending(path: "\(name) \(index).\(fileExtension)")
            index += 1
        }
        return url
    }
}
