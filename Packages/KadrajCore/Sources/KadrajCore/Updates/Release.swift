import Foundation

/// "1.2.0" with any number of parts. Missing parts count as zero.
public struct AppVersion: Comparable, Sendable, CustomStringConvertible {
    public let description: String
    private let parts: [Int]

    /// `nil` for anything but numbers with dots, so test versions such as "1.2.0-beta" are never offered.
    public init?(_ text: String) {
        let plain = text.hasPrefix("v") ? String(text.dropFirst()) : text
        let numbers = plain.split(separator: ".", omittingEmptySubsequences: false).map { $0.allSatisfy(\.isASCII) && $0.allSatisfy(\.isNumber) ? Int($0) : nil }
        guard !numbers.isEmpty, !numbers.contains(nil) else { return nil }
        description = plain
        parts = numbers.compactMap(\.self)
    }

    private func part(_ index: Int) -> Int { parts.indices.contains(index) ? parts[index] : 0 }
    public static func == (a: Self, b: Self) -> Bool { !(a < b) && !(b < a) }
    public static func < (a: Self, b: Self) -> Bool {
        for index in 0..<max(a.parts.count, b.parts.count) where a.part(index) != b.part(index) { return a.part(index) < b.part(index) }
        return false
    }
}

/// The newest published version, as GitHub describes it.
public struct Release: Equatable, Sendable {
    /// The zipped app with the checksum GitHub calculated for it.
    public struct Download: Equatable, Sendable {
        public var url: URL
        public var sha256: String
    }

    public var version: AppVersion
    public var page: URL
    public var download: Download?

    /// Where GitHub answers for a repository page such as https://github.com/owner/name.
    public static func address(repository: URL) -> URL? {
        let parts = repository.path.split(separator: "/")
        guard repository.scheme == "https", repository.host == "github.com", parts.count == 2 else { return nil }
        let name = parts[1].hasSuffix(".git") ? String(parts[1].dropLast(4)) : String(parts[1])
        return URL(string: "https://api.github.com/repos/\(parts[0])/\(name)/releases/latest")
    }

    /// `nil` when the answer has no usable version. Links that lead away from this repository are not accepted.
    public init?(json: Data, repository: URL) {
        struct Answer: Decodable {
            struct Asset: Decodable {
                var name: String
                var browser_download_url: URL
                var digest: String?
            }
            var tag_name: String
            var html_url: URL
            var draft: Bool?
            var prerelease: Bool?
            var assets: [Asset]
        }
        func belongs(_ url: URL) -> Bool {
            url.scheme == "https" && url.host == "github.com" && url.path.lowercased().hasPrefix(repository.path.lowercased() + "/releases/")
        }
        guard let answer = try? JSONDecoder().decode(Answer.self, from: json), answer.draft != true, answer.prerelease != true,
              let version = AppVersion(answer.tag_name), belongs(answer.html_url) else { return nil }
        self.version = version
        page = answer.html_url
        download = answer.assets.first { $0.name.hasSuffix(".zip") && belongs($0.browser_download_url) }.flatMap { asset in
            guard let digest = asset.digest, digest.hasPrefix("sha256:"), digest.count == 71 else { return nil }
            return Download(url: asset.browser_download_url, sha256: String(digest.dropFirst(7)).lowercased())
        }
    }
}
