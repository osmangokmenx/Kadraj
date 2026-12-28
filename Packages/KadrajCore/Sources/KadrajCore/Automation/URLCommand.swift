import Foundation

/// Actions reachable through `kadraj://`.
///
/// URLs can come from any web page, so they can only start what the user could start from the menu. No command takes a
/// path, deletes anything, or begins recording without the on-screen controls.
public enum URLCommand: Equatable, Sendable {
    public enum CaptureMode: String, CaseIterable, Sendable {
        case area, window, screen, allScreens = "all-screens", allInOne = "all-in-one", scrolling, text, color, measure, last = "repeat"
    }
    public enum RecordAction: String, CaseIterable, Sendable { case start, stop, pause, resume }
    public enum Destination: String, CaseIterable, Sendable { case history, settings, clipboard }

    case capture(CaptureMode, delay: Int, action: AfterCaptureAction?)
    case record(RecordAction)
    case open(Destination)

    public static let scheme = "kadraj"

    public init?(_ url: URL) {
        guard url.scheme?.lowercased() == Self.scheme, let components = URLComponents(url: url, resolvingAgainstBaseURL: false) else { return nil }
        let host = components.host?.lowercased() ?? ""
        let path = components.path.split(separator: "/").map { $0.lowercased() }
        guard path.count == 1, components.user == nil, components.port == nil else { return nil }
        var query: [String: String] = [:]
        for item in components.queryItems ?? [] {
            guard query.updateValue(item.value ?? "", forKey: item.name.lowercased()) == nil else { return nil }
        }
        switch host {
        case "capture":
            guard let mode = CaptureMode(rawValue: path[0]), Set(query.keys).isSubset(of: ["delay", "action"]) else { return nil }
            var delay = 0
            if let text = query["delay"] {
                guard let value = Int(text), (0...60).contains(value) else { return nil }
                delay = value
            }
            var action: AfterCaptureAction?
            if let text = query["action"] {
                guard let value = AfterCaptureAction.allCases.first(where: { $0.rawValue.lowercased() == text.lowercased() }) else { return nil }
                action = value
            }
            self = .capture(mode, delay: delay, action: action)
        case "record":
            guard let action = RecordAction(rawValue: path[0]), query.isEmpty else { return nil }
            self = .record(action)
        case "open":
            guard let destination = Destination(rawValue: path[0]), query.isEmpty else { return nil }
            self = .open(destination)
        default: return nil
        }
    }
}
