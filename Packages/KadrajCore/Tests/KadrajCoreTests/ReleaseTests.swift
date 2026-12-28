import KadrajCore
import XCTest

final class ReleaseTests: XCTestCase {
    private let repository = URL(string: "https://github.com/someone/Kadraj")!

    private func answer(tag: String = "v1.2.0", page: String = "https://github.com/someone/Kadraj/releases/tag/v1.2.0", file: String = "https://github.com/someone/Kadraj/releases/download/v1.2.0/Kadraj-1.2.0.zip", digest: String? = "sha256:" + String(repeating: "aB", count: 32), extra: String = "") -> Data {
        let checksum = digest.map { "\"digest\": \"\($0)\"," } ?? ""
        return Data("""
        {"tag_name": "\(tag)", "html_url": "\(page)", \(extra) "assets": [
          {"name": "Kadraj-1.2.0.dmg", "browser_download_url": "https://github.com/someone/Kadraj/releases/download/v1.2.0/Kadraj-1.2.0.dmg"},
          {"name": "Kadraj-1.2.0.zip", \(checksum) "browser_download_url": "\(file)"}]}
        """.utf8)
    }

    func testVersionsCompareByNumber() throws {
        let sorted = try ["1.0.0", "v1.0.1", "1.2", "1.10.0", "2"].map { try XCTUnwrap(AppVersion($0)) }
        XCTAssertEqual(sorted, sorted.shuffled().sorted())
        XCTAssertEqual(AppVersion("1.2"), AppVersion("v1.2.0"))
        for bad in ["", "v", "1..2", "1.2.0-beta", "-1.0", "1.٢", "99999999999999999999"] { XCTAssertNil(AppVersion(bad), bad) }
    }

    func testAddress() {
        XCTAssertEqual(Release.address(repository: repository)?.absoluteString, "https://api.github.com/repos/someone/Kadraj/releases/latest")
        XCTAssertEqual(URL(string: "https://github.com/someone/Kadraj.git").flatMap(Release.address)?.absoluteString, "https://api.github.com/repos/someone/Kadraj/releases/latest")
        for bad in ["http://github.com/a/b", "https://example.com/a/b", "https://github.com/a"] { XCTAssertNil(URL(string: bad).flatMap(Release.address), bad) }
    }

    func testReadsTheAnswer() throws {
        let release = try XCTUnwrap(Release(json: answer(), repository: repository))
        XCTAssertEqual(release.version.description, "1.2.0")
        XCTAssertEqual(release.download?.url.lastPathComponent, "Kadraj-1.2.0.zip")
        XCTAssertEqual(release.download?.sha256, String(repeating: "ab", count: 32))
    }

    func testRefusesWhatDoesNotBelong() throws {
        XCTAssertNil(Release(json: Data("{}".utf8), repository: repository))
        XCTAssertNil(Release(json: answer(tag: "nightly"), repository: repository))
        XCTAssertNil(Release(json: answer(page: "https://example.com/someone/Kadraj/releases/x"), repository: repository))
        XCTAssertNil(Release(json: answer(extra: "\"prerelease\": true,"), repository: repository))
        XCTAssertNil(try XCTUnwrap(Release(json: answer(digest: nil), repository: repository)).download, "nothing is installed without a checksum")
        XCTAssertNil(try XCTUnwrap(Release(json: answer(file: "https://github.com/other/Kadraj/releases/download/v1/x.zip"), repository: repository)).download)
    }
}
