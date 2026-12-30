import AppKit
import Combine

/// Looks for a newer release on GitHub (the public Releases API; nothing is sent but the request itself) and tells
/// the island when there is one. It never downloads or installs anything.
final class UpdateChecker {
    static let repository = "gdfaler/DynamicIsland"
    private static let interval: TimeInterval = 12 * 3600

    struct Release: Equatable {
        var version: String
        /// The release page.
        var url: URL
        /// The app archive (.zip) from this repository's release, and the SHA-256 GitHub publishes for it. An
        /// in-place update needs both; without them the island only offers the release page.
        var archive: URL?
        var sha256: String?
    }

    /// A release newer than the running app, once one has been found.
    private(set) var available: Release?
    /// Called on the main thread when the island should announce a release: the first time, and then once a day
    /// until the user has opened the release page.
    var onNewVersion: ((Release) -> Void)?
    /// Replay the current chip to new windows, without replaying the one-shot alert.
    @Published private(set) var pending: Release?
    private static let reminder: TimeInterval = 24 * 3600

    private let defaults: UserDefaults
    private let session: URLSession
    private var timer: Timer?
    private var automaticTask: URLSessionDataTask?
    private var automaticGeneration = 0
    private var checkingManually = false

    init(defaults: UserDefaults = .standard, session: URLSession = .shared) {
        self.defaults = defaults
        self.session = session
    }

    deinit { stop() }

    /// ISLAND_VERSION_OVERRIDE lets a test pretend to be an older version.
    static var currentVersion: String {
        #if ISLAND_PREVIEW
        if let version = ProcessInfo.processInfo.environment["ISLAND_VERSION_OVERRIDE"] { return version }
        #endif
        return Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "0"
    }

    /// Checks shortly after launch and then twice a day, but never more often than the interval.
    func start(after delay: TimeInterval = 10) {
        guard timer == nil else { return }
        // A single timer owns the delayed first check and the hourly due check.
        let timer = Timer(fire: Date().addingTimeInterval(delay), interval: 3600, repeats: true) { [weak self] timer in
            timer.tolerance = 300
            self?.checkIfDue()
        }
        self.timer = timer
        RunLoop.main.add(timer, forMode: .common)
    }

    func stop() {
        timer?.invalidate()
        timer = nil
        cancelAutomaticCheck()
    }

    private func cancelAutomaticCheck() {
        guard let task = automaticTask else { return }
        automaticGeneration &+= 1
        automaticTask = nil
        task.cancel()
    }

    private func checkIfDue() {
        guard timer != nil, automaticTask == nil, !checkingManually else { return }
        let last = defaults.object(forKey: "updateLastCheck") as? Date ?? .distantPast
        guard Date().timeIntervalSince(last) >= Self.interval else { return }
        check(userInitiated: false) { _ in }
    }

    /// Menu and Settings share one manual check, including its result dialog.
    /// Repeated clicks while it is in flight do not start another request or callback.
    func check(userInitiated: Bool, completion: @escaping (Result<Release?, Error>) -> Void) {
        guard !checkingManually, let url = URL(string: "https://api.github.com/repos/\(Self.repository)/releases/latest") else { return }
        var request = URLRequest(url: url, timeoutInterval: 15)
        request.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
        request.setValue("DynamicIsland/\(Self.currentVersion)", forHTTPHeaderField: "User-Agent")
        if userInitiated {
            cancelAutomaticCheck()
            checkingManually = true
        }
        let generation = automaticGeneration
        let task = session.dataTask(with: request) { [weak self] data, response, error in
            let result = Self.interpret(data: data, response: response, error: error, current: Self.currentVersion)
            DispatchQueue.main.async {
                guard let self else { return }
                defer { if userInitiated { self.checkingManually = false } }
                if !userInitiated {
                    // Cancellation can race a response already queued on main.
                    guard self.automaticGeneration == generation else { return }
                    self.automaticTask = nil
                }
                if case .success(let release) = result {
                    self.defaults.set(Date(), forKey: "updateLastCheck")
                    self.available = release
                    self.pending = release.flatMap { release in
                        self.defaults.string(forKey: "updateAcknowledged") == release.version ? nil : release
                    }
                    if let release {
                        let lastAlert = self.defaults.object(forKey: "updateLastAlert") as? Date ?? .distantPast
                        let due = self.pending != nil && Date().timeIntervalSince(lastAlert) >= Self.reminder
                        if userInitiated || due {
                            self.defaults.set(Date(), forKey: "updateLastAlert")
                            self.onNewVersion?(release)
                        }
                    }
                }
                completion(result)
            }
        }
        if !userInitiated { automaticTask = task }
        task.resume()
    }

    /// Counts the news as seen: the badge and the reminders stop.
    func acknowledge() {
        if let available { defaults.set(available.version, forKey: "updateAcknowledged") }
        pending = nil
    }

    /// Opens the release page (which also counts the news as seen).
    func openReleasePage() {
        acknowledge()
        let fallback = URL(string: "https://github.com/\(Self.repository)/releases/latest")!
        NSWorkspace.shared.open(available?.url ?? fallback)
    }

    // MARK: - Parsing

    struct CheckFailure: LocalizedError, Equatable {
        var errorDescription: String?
    }

    /// "Up to date" is only what a readable release says. A refusal or a garbled answer is a failure: it keeps the
    /// update already found and isn't counted as a check.
    static func interpret(data: Data?, response: URLResponse?, error: Error?,
                          current: String) -> Result<Release?, Error> {
        if let error { return .failure(error) }
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        if status == 403 || status == 429 {
            return .failure(CheckFailure(errorDescription: L("GitHub is limiting requests right now. Try again later.")))
        }
        guard status == 200 else {
            let message = String(format: L("GitHub didn't answer the update check (HTTP %d)."), status)
            return .failure(CheckFailure(errorDescription: message))
        }
        guard let data, let release = parse(data) else {
            return .failure(CheckFailure(errorDescription: L("GitHub's answer to the update check couldn't be read.")))
        }
        return .success(isNewer(release.version, than: current) ? release : nil)
    }

    private static func parse(_ data: Data) -> Release? {
        guard let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let tag = object["tag_name"] as? String,
              object["draft"] as? Bool != true, object["prerelease"] as? Bool != true,
              let page = (object["html_url"] as? String).flatMap(URL.init(string:)) else { return nil }
        // The app archive, only if it really is this repository's release asset, with its published checksum.
        let prefix = "https://github.com/\(repository)/releases/download/"
        var archive: URL?
        var sha256: String?
        for asset in object["assets"] as? [[String: Any]] ?? [] {
            guard let name = asset["name"] as? String, name.hasSuffix(".zip"),
                  let link = asset["browser_download_url"] as? String, link.hasPrefix(prefix),
                  let digest = asset["digest"] as? String, digest.hasPrefix("sha256:") else { continue }
            archive = URL(string: link)
            sha256 = String(digest.dropFirst("sha256:".count)).lowercased()
            break
        }
        return Release(version: tag.hasPrefix("v") ? String(tag.dropFirst()) : tag, url: page,
                       archive: archive, sha256: sha256)
    }

    /// "1.10" is newer than "1.9": compared number by number.
    static func isNewer(_ candidate: String, than current: String) -> Bool {
        func parts(_ version: String) -> [Int] { version.split(separator: ".").map { Int($0) ?? 0 } }
        let a = parts(candidate), b = parts(current)
        for index in 0..<max(a.count, b.count) {
            let x = index < a.count ? a[index] : 0, y = index < b.count ? b[index] : 0
            if x != y { return x > y }
        }
        return false
    }
}
