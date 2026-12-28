import AppKit
import CryptoKit
import KadrajCore

/// Looks for a newer version on the project's release page and installs it when asked. This is the app's only network use:
/// one request to GitHub without anything about the person or the Mac, and the download itself.
@Observable
final class Updater {
    enum State: Equatable { case idle, checking, upToDate, available(Release), installing(Release), failed(String) }

    private(set) var state = State.idle
    @ObservationIgnored private unowned let app: AppController
    @ObservationIgnored private var timer: Timer?
    @ObservationIgnored private let repository: URL?
    @ObservationIgnored private let fetch: @Sendable (URL) async throws -> Data
    @ObservationIgnored private let current: AppVersion?
    @ObservationIgnored private let defaults: UserDefaults
    private static let checkedKey = "UpdateCheckedAt", announcedKey = "UpdateAnnounced", failedKey = "UpdateNotInstalled"

    init(app: AppController, repository: URL? = Brand.repository, version: String = Brand.version, defaults: UserDefaults = Brand.settingsSuite.flatMap(UserDefaults.init) ?? .standard, fetch: @escaping @Sendable (URL) async throws -> Data = Updater.request) {
        self.app = app
        self.repository = repository
        self.defaults = defaults
        self.fetch = fetch
        current = AppVersion(version)
    }

    /// Copies built without a public address, such as development builds, have nothing to ask.
    var isSupported: Bool { repository.flatMap(Release.address) != nil }
    var available: Release? {
        switch state {
        case .available(let release), .installing(let release): release
        default: nil
        }
    }

    // MARK: Checking

    /// Once a day at most, and only after the introduction, where it can be turned off.
    func start() {
        guard isSupported else { return }
        if defaults.bool(forKey: Self.failedKey) {
            defaults.removeObject(forKey: Self.failedKey)
            state = .failed(String(localized: "macOS did not let the update replace the app. Download it from the release page."))
            app.openSettings(.about)
        }
        timer = Timer.scheduledTimer(withTimeInterval: 3600, repeats: true) { [weak self] _ in MainActor.assumeIsolated { self?.checkIfDue() } }
        timer?.tolerance = 600
        checkIfDue()
    }

    func checkIfDue(now: Date = Date()) {
        let settings = app.settings.value, last = defaults.object(forKey: Self.checkedKey) as? Date ?? .distantPast
        guard settings.general.checksForUpdates, settings.onboardingDone, abs(now.timeIntervalSince(last)) > 86_400 else { return }
        Task { await check(quietly: true) }
    }

    /// A quiet check says nothing about failures and leaves what is shown as it is.
    func check(quietly: Bool = false) async {
        guard let repository, let address = Release.address(repository: repository), let current else { return }
        switch state {
        case .checking, .installing: return
        default: break
        }
        let before = state
        state = .checking
        do {
            let data = try await fetch(address)
            defaults.set(Date(), forKey: Self.checkedKey)
            guard let release = Release(json: data, repository: repository), release.version > current else {
                state = .upToDate
                return
            }
            state = .available(release)
            if quietly { announce(release) }
        } catch UpdateError.nothingPublished { state = .upToDate } catch {
            state = quietly ? before : ErrorText.message(error).map(State.failed) ?? .idle
        }
    }

    /// Mentioned once for every version. The menu keeps offering it.
    private func announce(_ release: Release) {
        guard defaults.string(forKey: Self.announcedKey) != release.version.description, !app.recorder.isActive else { return }
        defaults.set(release.version.description, forKey: Self.announcedKey)
        Feedback.show(String(localized: "\(Brand.name) \(release.version.description) is available"), symbol: "arrow.down.circle.fill")
    }

    nonisolated static func request(_ url: URL) async throws -> Data {
        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 20)
        request.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
        request.setValue("Kadraj", forHTTPHeaderField: "User-Agent")
        let session = URLSession(configuration: .ephemeral)
        defer { session.finishTasksAndInvalidate() }
        let (data, response) = try await session.data(for: request)
        switch (response as? HTTPURLResponse)?.statusCode {
        case 200: return data
        case 404: throw UpdateError.nothingPublished
        default: throw UpdateError.serverAnswer
        }
    }

    // MARK: Installing

    func install() async {
        guard case .available(let release) = state else { return }
        let bundle = Bundle.main.bundleURL
        guard let download = release.download, AppInstaller.canReplace(bundle) else {
            // Without a checksum or without write access it is downloaded by hand.
            NSWorkspace.shared.open(release.page)
            return
        }
        guard !app.recorder.isActive else {
            Feedback.show(String(localized: "Stop the recording before updating."), symbol: "record.circle", isError: true)
            return
        }
        state = .installing(release)
        do {
            let data = try await fetch(download.url)
            let new = try await Task.detached(priority: .userInitiated) { try AppInstaller.unpack(data, sha256: download.sha256, version: release.version, replacing: bundle) }.value
            // Quitting asks about open work as usual. Only then is the app replaced.
            AppRestart.now(lastStep: { [defaults] in
                do { try AppInstaller.replace(bundle, with: new) } catch { defaults.set(true, forKey: Self.failedKey) }
            }, stayed: { [weak self] in
                try? FileManager.default.removeItem(at: new.deletingLastPathComponent())
                self?.state = .available(release)
            })
        } catch { state = ErrorText.message(error).map(State.failed) ?? .idle }
    }

    func openPage() { if let page = available?.page ?? repository?.appending(path: "releases/latest") { NSWorkspace.shared.open(page) } }
}

enum UpdateError: LocalizedError {
    case nothingPublished, serverAnswer, damaged, otherSigner

    var errorDescription: String? {
        switch self {
        case .nothingPublished: String(localized: "No version has been published yet.")
        case .serverAnswer: String(localized: "GitHub did not answer as expected. Try again later.")
        case .damaged: String(localized: "The download is damaged and was not installed.")
        case .otherSigner: String(localized: "The new version is signed by someone else, so it was not installed. Download it from the release page.")
        }
    }
}

/// Checks a downloaded copy of the app and puts it in place of the running one.
nonisolated enum AppInstaller {
    static func canReplace(_ bundle: URL) -> Bool {
        bundle.pathExtension == "app" && !AppLocation.isTemporary(bundle) && FileManager.default.isWritableFile(atPath: bundle.path) && FileManager.default.isWritableFile(atPath: bundle.deletingLastPathComponent().path)
    }

    /// Unpacks next to the installed app and returns the new one once everything about it is right.
    static func unpack(_ data: Data, sha256: String, version: AppVersion, replacing bundle: URL) throws -> URL {
        guard SHA256.hash(data: data).map({ String(format: "%02x", $0) }).joined() == sha256 else { throw UpdateError.damaged }
        let folder = try FileManager.default.url(for: .itemReplacementDirectory, in: .userDomainMask, appropriateFor: bundle, create: true)
        do {
            let archive = folder.appending(path: "update.zip"), content = folder.appending(path: "content")
            try data.write(to: archive)
            try run("/usr/bin/ditto", ["-x", "-k", archive.path, content.path])
            let apps = try FileManager.default.contentsOfDirectory(at: content, includingPropertiesForKeys: nil).filter { $0.pathExtension == "app" }
            guard apps.count == 1, let found = apps.first else { throw UpdateError.damaged }
            try check(found, version: version, against: bundle)
            let new = folder.appending(path: found.lastPathComponent)
            try FileManager.default.moveItem(at: found, to: new)
            return new
        } catch {
            try? FileManager.default.removeItem(at: folder)
            throw error
        }
    }

    /// Same app, the promised version, an intact signature, and the same signer when the installed copy has one.
    static func check(_ new: URL, version: AppVersion, against installed: URL) throws {
        let info = NSDictionary(contentsOf: new.appending(path: "Contents/Info.plist")), mine = NSDictionary(contentsOf: installed.appending(path: "Contents/Info.plist"))
        guard let id = info?["CFBundleIdentifier"] as? String, id == mine?["CFBundleIdentifier"] as? String,
              (info?["CFBundleShortVersionString"] as? String).flatMap(AppVersion.init) == version else { throw UpdateError.damaged }
        let flags = SecCSFlags(rawValue: kSecCSCheckAllArchitectures | kSecCSStrictValidate | kSecCSCheckNestedCode)
        guard let code = staticCode(new), SecStaticCodeCheckValidity(code, flags, nil) == errSecSuccess else { throw UpdateError.damaged }
        guard let old = staticCode(installed), !isAdHoc(old) else { return }
        var requirement: SecRequirement?
        guard SecCodeCopyDesignatedRequirement(old, [], &requirement) == errSecSuccess, let requirement,
              SecStaticCodeCheckValidity(code, flags, requirement) == errSecSuccess else { throw UpdateError.otherSigner }
    }

    static func replace(_ bundle: URL, with new: URL) throws {
        _ = try FileManager.default.replaceItemAt(bundle, withItemAt: new)
        try? FileManager.default.removeItem(at: new.deletingLastPathComponent())
    }

    private static func staticCode(_ url: URL) -> SecStaticCode? {
        var code: SecStaticCode?
        return SecStaticCodeCreateWithPath(url as CFURL, [], &code) == errSecSuccess ? code : nil
    }

    private static func isAdHoc(_ code: SecStaticCode) -> Bool {
        var info: CFDictionary?
        guard SecCodeCopySigningInformation(code, SecCSFlags(rawValue: kSecCSSigningInformation), &info) == errSecSuccess, let info = info as? [String: Any] else { return false }
        let flags = (info[kSecCodeInfoFlags as String] as? NSNumber)?.uint32Value ?? 0
        return SecCodeSignatureFlags(rawValue: flags).contains(.adhoc)
    }

    static func run(_ tool: String, _ arguments: [String]) throws {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: tool)
        process.arguments = arguments
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        try process.run()
        process.waitUntilExit()
        guard process.terminationStatus == 0 else { throw UpdateError.damaged }
    }
}
