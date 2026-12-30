// Audio sources: local players through their AppleScript, and browsers through their public JavaScript hook.
// Everything uses documented automation; the system asks for permission once.

import AppKit
import OSLog

/// What the sources need to run AppleScript — a protocol so tests can stand in for the real applications.
protocol ScriptRunning: AnyObject {
    /// Reads can be cached. User controls take precedence over queued reads.
    func run(_ source: String, cached: Bool, completion: @escaping (NSAppleEventDescriptor?, Int?) -> Void)
    func control(_ source: String, seek: Bool, completion: @escaping (NSAppleEventDescriptor?, Int?) -> Void)
}

extension ScriptRunning {
    func control(_ source: String, seek: Bool, completion: @escaping (NSAppleEventDescriptor?, Int?) -> Void) {
        run(source, cached: false, completion: completion)
    }

    func run(_ source: String, completion: @escaping (NSAppleEventDescriptor?, Int?) -> Void) {
        run(source, cached: true, completion: completion)
    }
}

/// Runs AppleScript off the main thread and returns the result on the main thread.
/// It works on a single dedicated thread with a live run loop: on a plain GCD queue the app's replies
/// sometimes don't arrive and the call hangs (that was why the island froze on a command to the player).
final class AppleScriptRunner: ScriptRunning {
    private static let log = Logger(subsystem: "local.dynamicisland", category: "Playback")
    private var compiled: [String: NSAppleScript] = [:]

    // AppleScript limits each Apple Event, not the entire scan. Do not wrap
    // user commands: a timeout cannot tell us whether a button took effect.
    static func boundedRead(_ source: String) -> String {
        "with timeout of 2 seconds\n" + source + "\nend timeout"
    }

    /// `code` is the AppleScript error number (nil if there's no error). −1743 = Automation not permitted.
    func run(_ source: String, cached: Bool, completion: @escaping (NSAppleEventDescriptor?, Int?) -> Void) {
        submit(source, kind: cached ? .read : .control, completion: completion)
    }

    func control(_ source: String, seek: Bool, completion: @escaping (NSAppleEventDescriptor?, Int?) -> Void) {
        submit(source, kind: seek ? .seek(ObjectIdentifier(self)) : .control, completion: completion)
    }

    private var lastControl: (source: String, script: NSAppleScript)?
    private func submit(_ source: String, kind: ScriptJobs.Kind,
                        completion: @escaping (NSAppleEventDescriptor?, Int?) -> Void) {
        let queued = ProcessInfo.processInfo.systemUptime
        ScriptThread.shared.async(kind) { [weak self] in
            guard let self else { return }
            let started = ProcessInfo.processInfo.systemUptime
            let script: NSAppleScript?
            if kind == .read {
                script = self.compiled[source] ?? NSAppleScript(source: Self.boundedRead(source))
                // A buffering probe includes its current window and tab indices.
                if self.compiled.count >= 8, self.compiled[source] == nil { self.compiled.removeAll() }
                self.compiled[source] = script
            } else if kind == .control, self.lastControl?.source == source {
                script = self.lastControl?.script
            } else {
                script = NSAppleScript(source: source)
                if kind == .control, let script { self.lastControl = (source, script) }
            }
            var error: NSDictionary?
            let result = script?.executeAndReturnError(&error)
            let code = error?[NSAppleScript.errorNumber] as? Int
            let elapsed = ProcessInfo.processInfo.systemUptime - started
            let wait = started - queued
            if wait + elapsed >= 0.25 {
                // No scripts, tab addresses, track names or Apple Event payloads.
                let operation = kind == .read ? "read" : kind == .control ? "control" : "seek"
                Self.log.debug("\(operation, privacy: .public) queue_ms=\(Int(wait * 1000)) run_ms=\(Int(elapsed * 1000))")
            }
            DispatchQueue.main.async { completion(error == nil ? result : nil, code) }
        }
    }
}

/// Preserve command order. Only a consecutive, not-yet-started seek to the same player
/// can be superseded. Its callback is obsolete too, as the source tracks the newest request.
struct ScriptJobs {
    enum Kind: Equatable { case read, control, seek(ObjectIdentifier) }
    private var jobs: [(Kind, () -> Void)] = []

    mutating func append(_ kind: Kind, _ work: @escaping () -> Void) {
        if case .seek = kind, let i = jobs.lastIndex(where: { $0.0 != .read }), jobs[i].0 == kind {
            jobs[i] = (kind, work)
        } else {
            jobs.append((kind, work))
        }
    }

    mutating func next() -> (() -> Void)? {
        guard !jobs.isEmpty else { return nil }
        return jobs.remove(at: jobs.firstIndex { $0.0 != .read } ?? 0).1
    }
}

/// A thread shared by all sources, with a permanent RunLoop — Apple Events run on it and only on it.
private final class ScriptThread: NSObject {
    static let shared = ScriptThread()
    private var thread: Thread!

    override init() {
        super.init()
        thread = Thread(target: self, selector: #selector(main), object: nil)
        thread.name = "island.applescript"
        thread.start()
    }

    @objc private func main() {
        let loop = RunLoop.current
        // A source is required, otherwise run(mode:before:) doesn't block and the loop spins at 100% of a core.
        loop.add(NSMachPort(), forMode: .default)
        while !Thread.current.isCancelled {
            loop.run(mode: .default, before: .distantFuture)
        }
    }

    private let lock = NSLock()
    private var jobs = ScriptJobs()
    private var scheduled = false

    func async(_ kind: ScriptJobs.Kind, _ block: @escaping () -> Void) {
        lock.lock()
        jobs.append(kind, block)
        let wake = !scheduled
        scheduled = true
        lock.unlock()
        if wake {
            perform(#selector(drain), on: thread, with: nil, waitUntilDone: false,
                    modes: [RunLoop.Mode.default.rawValue])
        }
    }

    @objc private func drain() {
        // Avoid nested script execution if an Apple Event spins the run loop for its reply.
        while true {
            lock.lock()
            let next = jobs.next()
            if next == nil { scheduled = false }
            lock.unlock()
            guard let next else { return }
            autoreleasepool { next() }
        }
    }
}

// MARK: - Local players (Music, Spotify)

/// A player with its own AppleScript interface: it posts a notification on track change and gives position and
/// artwork on request.
final class ScriptablePlayer: MediaSource {
    let group = MediaGroup.local

    struct Kind {
        var bundleID: String
        var displayName: String
        var notification: String
        /// Duration multiplier: Music reports seconds, Spotify milliseconds.
        var durationScale: Double
        var previousCommand: String
        var artworkIsURL: Bool

        static let music = Kind(bundleID: "com.apple.Music", displayName: "Music",
                                notification: "com.apple.Music.playerInfo", durationScale: 1,
                                previousCommand: "back track", artworkIsURL: false)
        static let spotify = Kind(bundleID: "com.spotify.client", displayName: "Spotify",
                                  notification: "com.spotify.client.PlaybackStateChanged", durationScale: 0.001,
                                  previousCommand: "previous track", artworkIsURL: true)
    }

    let id: String
    let displayName: String
    let icon: NSImage?
    let canSkip = true
    private(set) var track: Track?
    /// A change is published like a track change: the island shows the explanation right away.
    private(set) var hint: PlaybackHint? { didSet { if hint != oldValue { onChange?() } } }
    var onChange: (() -> Void)?

    private let kind: Kind
    private let runner: ScriptRunning
    private let runningOverride: (() -> Bool)?
    private var enabled = false
    private var teardown: [() -> Void] = []
    private var revision = 0
    private var pendingControl = false

    private var stateTimer: Timer?
    private var currentRead: UUID?

    /// `runner` and `isRunning` are replaced only in tests.
    init(_ kind: Kind, runner: ScriptRunning = AppleScriptRunner(), isRunning: (() -> Bool)? = nil) {
        self.kind = kind
        self.runner = runner
        runningOverride = isRunning
        id = kind.bundleID
        displayName = kind.displayName
        icon = NSWorkspace.shared.urlForApplication(withBundleIdentifier: kind.bundleID)
            .map { NSWorkspace.shared.icon(forFile: $0.path) }
    }

    func setRunning(_ on: Bool) {
        guard on != enabled else { return }
        enabled = on
        on ? start() : stop()
    }

    func start() {
        let distributed = DistributedNotificationCenter.default()
        let token = distributed.addObserver(forName: Notification.Name(kind.notification), object: nil, queue: .main) {
            [weak self] note in self?.notified(note.userInfo ?? [:])
        }
        let workspace = NSWorkspace.shared.notificationCenter
        let quit = workspace.addObserver(forName: NSWorkspace.didTerminateApplicationNotification,
                                         object: nil, queue: .main) { [weak self] note in
            let app = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication
            if app?.bundleIdentifier == self?.kind.bundleID { self?.update(nil) }
        }
        teardown = [{ distributed.removeObserver(token) }, { workspace.removeObserver(quit) }]
        sync()
    }

    func stop() {
        revision &+= 1
        pendingControl = false
        teardown.forEach { $0() }
        teardown = []
        hint = nil
        update(nil)
    }

    private var isRunning: Bool {
        runningOverride?() ?? !NSRunningApplication.runningApplications(withBundleIdentifier: kind.bundleID).isEmpty
    }

    deinit { stateTimer?.invalidate() }

    private func update(_ new: Track?) {
        // A quit or stop must also retire a state read queued before it.
        if new == nil { currentRead = nil }
        guard new != track else { return }
        track = new
        if new?.isPlaying != true {
            stateTimer?.invalidate()
            stateTimer = nil
        } else if stateTimer == nil {
            // Spotify may miss a pause notification. Only check while the
            // player claims to be playing. An unchanged poll reads one field.
            let timer = Timer(timeInterval: 1.5, repeats: true) { [weak self] _ in self?.verifyPlayback() }
            timer.tolerance = 0.2
            RunLoop.main.add(timer, forMode: .common)
            stateTimer = timer
        }
        onChange?()
    }

    func verifyPlayback() {
        guard enabled, track?.isPlaying == true, !pendingControl, currentRead == nil else { return }
        guard isRunning else { return update(nil) }
        sync(verifyPlaying: true)
    }

    private func notified(_ info: [AnyHashable: Any]) {
        let state = info["Player State"] as? String
        guard state == "Playing" || state == "Paused", let title = info["Name"] as? String else {
            update(nil)
            return
        }
        // A queued seek or toggle will request fresh state when it completes.
        if pendingControl, track?.title == title { return }
        // Show the title from the notification instantly, then refine position and artwork from the player.
        update(Self.quickTrack(title: title, artist: info["Artist"] as? String ?? "",
                               album: info["Album"] as? String ?? "", isPlaying: state == "Playing", previous: track))
        sync()
    }

    /// The track as far as a notification tells it. For the same track, what's already known is kept.
    static func quickTrack(title: String, artist: String, album: String, isPlaying: Bool, previous: Track?) -> Track {
        var quick = Track(title: title, artist: artist, album: album,
                          duration: 0, elapsed: 0, stamp: Date(), isPlaying: isPlaying)
        if let previous, previous.id == quick.id {
            quick.duration = previous.duration
            quick.elapsed = previous.position()
            quick.artworkURL = previous.artworkURL
            quick.elementKey = previous.elementKey
        }
        return quick
    }

    private func sync(afterControl: Bool = false, verifyPlaying: Bool = false) {
        guard enabled, isRunning else { return }
        let request = revision
        let read = UUID()
        currentRead = read
        runner.run(stateScript(verifyPlaying: verifyPlaying)) { [weak self] result, code in
            guard let self, self.enabled, self.currentRead == read else { return }
            self.currentRead = nil
            guard self.revision == request else { return }
            if code == -1743 { self.hint = .automation(self.kind.displayName) }
            guard let result else {
                if verifyPlaying || code == -1743 { self.update(nil) }
                if afterControl { self.onChange?() }
                return
            }
            if verifyPlaying, result.numberOfItems == 1, result.atIndex(1)?.booleanValue == true { return }
            guard result.numberOfItems >= 6 else { return self.update(nil) }
            self.hint = nil
            var new = Track(title: result.atIndex(1)?.stringValue ?? "",
                            artist: result.atIndex(2)?.stringValue ?? "",
                            album: result.atIndex(3)?.stringValue ?? "",
                            duration: (result.atIndex(4)?.doubleValue ?? 0) * self.kind.durationScale,
                            elapsed: result.atIndex(5)?.doubleValue ?? 0, stamp: Date(),
                            isPlaying: result.atIndex(6)?.booleanValue ?? false)
            new.elementKey = result.atIndex(7)?.stringValue ?? ""
            if self.kind.artworkIsURL { new.artworkURL = result.atIndex(8)?.stringValue ?? "" }
            self.update(new)
        }
    }

    // MARK: Control

    func togglePlayPause() { send("playpause") }
    func next() { send("next track") }
    func previous() { send(kind.previousCommand) }
    func seek(to position: TimeInterval) {
        guard position.isFinite, let key = track?.elementKey, !key.isEmpty else { return sync(afterControl: true) }
        // The command may have waited in the queue across a track boundary.
        let escaped = key.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\"")
        let seconds = String(format: "%.2f", position)
        send("""
            considering case
                if (id of current track as text) is "\(escaped)" then set player position to \(seconds)
            end considering
            """, seek: true)
    }
    func activate() { NSRunningApplication.runningApplications(withBundleIdentifier: kind.bundleID).first?.activate() }

    func loadArtwork(for track: Track, completion: @escaping (NSImage?) -> Void) {
        // The island loads URL artwork itself; here it's only the image kind (Music).
        guard !kind.artworkIsURL, enabled, isRunning else { return completion(nil) }
        runner.run(artworkScript) { [weak self] result, _ in
            let image = result.flatMap { $0.descriptorType == typeUnicodeText ? nil : NSImage(data: $0.data) }
            completion(image)
            // Artwork for a catalog track doesn't load right away — try once more.
            guard image == nil, let self else { return }
            DispatchQueue.main.asyncAfter(deadline: .now() + 2) { [weak self] in
                guard let self, self.track?.id == track.id else { return }
                self.runner.run(self.artworkScript) { retry, _ in
                    completion(retry.flatMap { $0.descriptorType == typeUnicodeText ? nil : NSImage(data: $0.data) })
                }
            }
        }
    }

    private func send(_ command: String, seek: Bool = false) {
        guard enabled, isRunning else { return }
        revision &+= 1
        let request = revision
        pendingControl = true
        let script = "tell application id \"\(kind.bundleID)\"\n\(command)\nend tell"
        runner.control(script, seek: seek) { [weak self] _, code in
            guard let self, self.enabled, self.revision == request else { return }
            self.pendingControl = false
            // An earlier control in the same burst may have succeeded. Read back
            // the real state even on error before falling back to cached data.
            if code == -1743 { self.hint = .automation(self.kind.displayName) }
            self.sync(afterControl: true)
        }
    }

    private func stateScript(verifyPlaying: Bool) -> String {
        let fields = "name of t, artist of t, album of t, duration of t, player position, (currentState is playing), (id of t as text)"
            + (kind.artworkIsURL ? ", artwork url of t" : "")
        return """
            if application id "\(kind.bundleID)" is not running then return {}
            tell application id "\(kind.bundleID)"
                set currentState to player state
                \(verifyPlaying ? "if currentState is playing then return {true}" : "")
                if currentState is stopped then return {}
                try
                    set t to current track
                    return {\(fields)}
                end try
                return {}
            end tell
            """
    }

    private var artworkScript: String {
        """
        tell application id "\(kind.bundleID)"
            try
                return raw data of artwork 1 of current track
            end try
            return ""
        end tell
        """
    }

    static func automationHint(_ name: String) -> String {
        String(format: L("Let the island control %@: System Settings → Privacy & Security → Automation"), name)
    }
}

// MARK: - Web (Safari and Chromium browsers)

/// A browser the island can read from. Safari has `do JavaScript`; Chromium browsers have `execute javascript`.
enum Browser: CaseIterable {
    case safari, chrome, brave, edge, arc

    var bundleID: String {
        switch self {
        case .safari: return "com.apple.Safari"
        case .chrome: return "com.google.Chrome"
        case .brave: return "com.brave.Browser"
        case .edge: return "com.microsoft.edgemac"
        case .arc: return "company.thebrowser.Browser"
        }
    }

    var name: String {
        switch self {
        case .safari: return "Safari"
        case .chrome: return "Chrome"
        case .brave: return "Brave"
        case .edge: return "Edge"
        case .arc: return "Arc"
        }
    }

    /// AppleScript that runs `js` (no double quotes inside) in the tab variable `tb`.
    func run(_ js: String) -> String {
        switch self {
        case .safari: return "do JavaScript \"\(js)\" in tb"
        default: return "execute tb javascript \"\(js)\""
        }
    }

    var javaScriptHint: String {
        switch self {
        case .safari:
            return L("For web players, enable in Safari: Develop → Allow JavaScript from Apple Events "
                + "(the Develop menu is turned on in Safari → Settings → Advanced → Show features for web developers)")
        default:
            return String(format: L("For web players, enable in %@: View → Developer → Allow JavaScript from Apple Events"), name)
        }
    }
}

/// Reads "now playing" from browser tabs through the public JavaScript hook: what the page itself exposes in
/// navigator.mediaSession, plus the state of <video>/<audio> tags. This is how YouTube and other audio are seen.
final class BrowserSource: MediaSource {
    let group = MediaGroup.web
    let waitsForSeek = true

    let browser: Browser
    let id: String
    let displayName: String
    let icon: NSImage?

    init(_ browser: Browser, runner: ScriptRunning = AppleScriptRunner(), isRunning: (() -> Bool)? = nil) {
        self.browser = browser
        self.runner = runner
        runningOverride = isRunning
        id = browser.bundleID
        displayName = browser.name
        icon = NSWorkspace.shared.urlForApplication(withBundleIdentifier: browser.bundleID)
            .map { NSWorkspace.shared.icon(forFile: $0.path) }
    }
    let canSkip = true
    private(set) var track: Track?
    /// A change is published like a track change: the island shows the explanation right away.
    private(set) var hint: PlaybackHint? { didSet { if hint != oldValue { onChange?() } } }
    var onChange: (() -> Void)?

    // Polling adapts to the situation: very often while playing, often while paused (in case it resumes),
    // rarely when there's nothing, and very rarely when access is blocked.
    private enum Pace: TimeInterval {
        case buffering = 0.3, longWait = 0.9, playing = 2, paused = 3, idle = 8, blocked = 20
    }

    private let runner: ScriptRunning
    private let runningOverride: (() -> Bool)?
    /// Set when a command finishes: the next reading is published as it is, even if nothing seems to have changed,
    /// because the island has already shown the expected outcome.
    private var needsPublish = false
    private var revision = 0
    private var pendingControl = false
    private var polling = false
    private var readTimedOut = false
    private var refresh: DispatchWorkItem?
    private var skippedTrack: String?
    // A hint from AppleScript's own enumeration, never from page-provided text.
    private(set) var location: (window: Int, tab: Int)?

    func webAddress(for key: String) -> WebPlayerAddress? {
        guard let location, !key.isEmpty, Self.validKey(key) == key, track?.elementKey == key else { return nil }
        return (browser, location.window, location.tab, key)
    }

    private var timer: Timer?
    private var enabled = false
    private var pace: Pace = .idle
    /// Once we've confirmed that do JavaScript works, we no longer run the probe on every empty poll.
    private var jsConfirmed = false
    private var lastDiscovery = Date.distantPast
    private var lastAnalysisSetting: Bool?
    private var idlePolls = 0
    private var launchObserver: NSObjectProtocol?
    private var spaceObserver: NSObjectProtocol?
    private var spaceRefresh: DispatchWorkItem?
    private var scanAfterPoll = false
    private(set) var fullscreenVideo: FullscreenVideo?

    func setRunning(_ on: Bool) {
        guard on != enabled else { return }
        enabled = on
        on ? start() : stop()
    }

    func start() {
        jsConfirmed = false
        if runningOverride == nil {
            launchObserver = NSWorkspace.shared.notificationCenter.addObserver(
                forName: NSWorkspace.didLaunchApplicationNotification, object: nil, queue: .main
            ) { [weak self] note in
                guard let self, let app = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication,
                      app.bundleIdentifier == self.id else { return }
                self.poll()
            }
            spaceObserver = NSWorkspace.shared.notificationCenter.addObserver(
                forName: NSWorkspace.activeSpaceDidChangeNotification, object: nil, queue: .main
            ) { [weak self] _ in
                guard let self else { return }
                self.spaceRefresh?.cancel()
                let work = DispatchWorkItem { [weak self] in
                    guard let self, NSWorkspace.shared.frontmostApplication?.bundleIdentifier == self.id else { return }
                    self.refreshVideoSpace()
                }
                self.spaceRefresh = work
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.12, execute: work)
            }
        }
        poll()
    }

    /// Browser fullscreen on macOS moves to a new Space. Refresh across
    /// tabs once, even if ordinary polling currently targets just one tab.
    func refreshVideoSpace() {
        guard enabled, pace != .blocked else { return }
        scanAfterPoll = true
        poll()
    }

    func stop() {
        if let spaceObserver { NSWorkspace.shared.notificationCenter.removeObserver(spaceObserver) }
        spaceObserver = nil
        spaceRefresh?.cancel()
        spaceRefresh = nil
        scanAfterPoll = false
        if let launchObserver { NSWorkspace.shared.notificationCenter.removeObserver(launchObserver) }
        launchObserver = nil
        revision &+= 1
        pendingControl = false
        refresh?.cancel()
        refresh = nil
        polling = false
        readTimedOut = false
        location = nil
        skippedTrack = nil
        timer?.invalidate()
        timer = nil
        needsPublish = false
        hint = nil
        update(nil)
    }

    /// Changes the polling rate, recreating the timer only when the pace actually changes.
    private func setPace(_ new: Pace) {
        guard new != pace || timer == nil else { return }
        pace = new
        timer?.invalidate()
        let timer = Timer(timeInterval: new.rawValue, repeats: true) { [weak self] _ in self?.poll() }
        timer.tolerance = new.rawValue * 0.25
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
    }

    private var isRunning: Bool {
        runningOverride?() ?? !NSRunningApplication.runningApplications(withBundleIdentifier: id).isEmpty
    }

    func poll(verifySeek: Bool = false) {
        guard enabled, !polling, !pendingControl else { return }
        guard isRunning else {
            hint = nil
            update(nil)
            // A closed browser has no timer. The workspace wakes us on launch.
            timer?.invalidate()
            timer = nil
            return
        }
        if timer == nil { setPace(.idle) }
        let request = revision
        polling = true
        // During a stall, check only the selected tab. A moved tab or a
        // different media element needs rediscovery via the normal scan.
        // A playing element already wins selection. Look for new players
        // periodically and immediately if this one moves, stops or is replaced.
        let stable = WebSpectrum.enabled == true && WebSpectrum.supports(browser)
            && track?.isAdvancing == true && !needsPublish && !verifySeek
            && lastAnalysisSetting == WebSpectrum.enabled && Date().timeIntervalSince(lastDiscovery) < 7
        let otherVideo = fullscreenVideo != nil && track?.fullscreenVideo == nil
        let targeted = verifySeek || stable || (track?.isBuffering == true && !needsPublish)
        let probe = targeted && !otherVideo && !scanAfterPoll ? location : nil
        scanAfterPoll = false
        if probe == nil {
            lastAnalysisSetting = WebSpectrum.enabled
            lastDiscovery = Date()
        }
        let script = probe.map { tabScript(window: $0.window, tab: $0.tab) } ?? queryScript
        runner.run(script) { [weak self] result, error in
            guard let self, self.enabled, self.revision == request else { return }
            self.polling = false
            if self.scanAfterPoll { return self.poll() }
            if error == -1712 {
                // Stop using this tab immediately. Keep the last track for
                // one ordinary poll, then allow a responsive player to win.
                self.location = nil
                if self.readTimedOut { self.update(nil) }
                self.setPace(self.readTimedOut ? .idle : .playing)
                self.readTimedOut = true
                return
            }
            self.readTimedOut = false
            let best: Track?
            var video: FullscreenVideo?
            if probe != nil {
                guard let json = result?.stringValue, let tab = Self.parse(json),
                      tab.elementKey == self.track?.elementKey, !stable || tab.isPlaying else {
                    self.location = nil
                    return self.poll()
                }
                best = tab
                video = tab.fullscreenVideo
            } else {
                (best, video) = self.pickTrack(from: result)
            }
            defer {
                // A web player can acknowledge Next before loading its new title.
                if let old = self.skippedTrack {
                    self.skippedTrack = nil
                    if self.track == nil || self.track?.id == old {
                        self.scheduleRefresh(after: 0.75, revision: request, skipped: old)
                    }
                }
            }
            video?.browserID = self.id
            if let best {
                self.hint = nil
                self.jsConfirmed = true
                self.update(self.needsPublish ? best : Self.merged(old: self.track, new: best), video: video)
                if best.isBuffering && self.location != nil {
                    let waitingSince = self.track?.stamp ?? best.stamp
                    self.setPace(best.stamp.timeIntervalSince(waitingSince) >= 6 ? .longWait : .buffering)
                } else {
                    self.setPace(best.isPlaying ? .playing : .paused)
                }
            } else {
                self.update(nil)
                // Access is already confirmed — an empty reply means "nothing is playing"; run the probe only
                // occasionally, in case the user turned the permission off.
                if self.jsConfirmed {
                    self.hint = nil
                    self.setPace(.idle)
                    self.idlePolls += 1
                    if self.idlePolls >= 8 { self.idlePolls = 0; self.classifyEmpty() }
                } else {
                    self.classifyEmpty()
                }
            }
        }
    }

    private func pickTrack(from result: NSAppleEventDescriptor?) -> (Track?, FullscreenVideo?) {
        location = nil
        guard let result, result.numberOfItems > 0 else { return (nil, nil) }
        var candidates: [Track] = []
        var positions: [String: (Int, Int)] = [:]
        for i in 1...result.numberOfItems {
            guard let item = result.atIndex(i) else { continue }
            let row = item.descriptorType == typeAEList
            guard let json = (row ? item.atIndex(3) : item)?.stringValue, let entry = Self.parse(json) else { continue }
            candidates.append(entry)
            if row, !entry.elementKey.isEmpty, let w = item.atIndex(1)?.int32Value, w > 0,
               let t = item.atIndex(2)?.int32Value, t > 0 {
                positions[entry.elementKey] = (Int(w), Int(t))
            }
        }
        let best = Self.choose(candidates, current: track?.elementKey ?? "")
        if let best { location = positions[best.elementKey] }
        // The fullscreen tab and the tab receiving transport commands may differ.
        return (best, candidates.lazy.compactMap(\.fullscreenVideo).first)
    }

    /// One tab's reply (the JSON made by `readJS`).
    static func parse(_ json: String) -> Track? {
        guard let data = json.data(using: .utf8),
              let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return nil }
        let title = object["t"] as? String ?? ""
        guard !title.isEmpty else { return nil }
        var track = Track(title: title, artist: object["a"] as? String ?? "", album: object["al"] as? String ?? "",
                          duration: object["dur"] as? Double ?? 0, elapsed: object["cur"] as? Double ?? 0,
                          stamp: Date(), isPlaying: object["playing"] as? Bool ?? false,
                          artworkURL: object["art"] as? String ?? "")
        track.isBuffering = track.isPlaying && object["buffering"] as? Bool == true
        track.rate = min(max(object["rate"] as? Double ?? 1, 0), 16)
        track.elementKey = validKey(object["k"] as? String ?? "")
        if object["full"] as? Bool == true {
            var center: CGPoint?
            if let x = object["cx"] as? Double, let y = object["cy"] as? Double, x.isFinite, y.isFinite {
                center = CGPoint(x: x, y: y)
            }
            track.fullscreenVideo = FullscreenVideo(center: center)
        }
        return track
    }

    /// The key comes from the page, and it ends up inside a script: only a short run of [a-z0-9] is accepted.
    static func validKey(_ key: String) -> String {
        let allowed = "abcdefghijklmnopqrstuvwxyz0123456789"
        return key.count <= 32 && key.allSatisfy(allowed.contains) ? key : ""
    }

    /// Picks a playing tab (or the first active one if none play), staying with the element already shown when it
    /// is just as good — so the island and its buttons don't wander between tabs.
    static func choose(_ candidates: [Track], current: String) -> Track? {
        let shown = current.isEmpty ? nil : candidates.first { $0.elementKey == current }
        if let shown, shown.isPlaying { return shown }
        return candidates.first { $0.isPlaying } ?? shown ?? candidates.first
    }

    /// Keeps the previous position reference while nothing but the clock moved — otherwise the scrubber would jump
    /// each poll. A seek, a change of speed or of state takes the new reading.
    static func merged(old: Track?, new: Track) -> Track {
        guard let old, old.id == new.id, old.elementKey == new.elementKey,
              old.isPlaying == new.isPlaying, old.isBuffering == new.isBuffering,
              old.rate == new.rate else { return new }
        var merged = new
        let drift = abs(old.position(at: new.stamp) - new.elapsed)
        // Keep a stable anchor for clock jitter, but never hide a stall inside
        // the tolerance or discard a new target while the clock is stopped.
        if drift <= (new.isAdvancing ? 0.5 : 0) {
            merged.elapsed = old.elapsed
            merged.stamp = old.stamp
        }
        return merged
    }

    private func update(_ new: Track?, video: FullscreenVideo? = nil) {
        // After `merged`, an unchanged page gives an equal track: position alone doesn't notify.
        let publish = new != track || needsPublish || video != fullscreenVideo
        needsPublish = false
        fullscreenVideo = video
        track = new
        if publish { onChange?() }
    }

    /// Empty reply: either nothing really plays, or a permission is missing. Per-tab errors in the main query are
    /// swallowed by `try`, so a separate probe without `try` finds out the reason.
    private func classifyEmpty() {
        let request = revision
        runner.run(probeScript) { [weak self] _, code in
            guard let self, self.enabled, self.revision == request, self.track == nil else { return }
            if code == -1712 {
                self.setPace(.idle)
            } else if code == -1743 {
                self.hint = .automation(browser.name)
                self.setPace(.blocked)      // access blocked — poll rarely
            } else if code != nil {
                // The browser works, Automation is allowed, but do JavaScript is disabled.
                self.hint = .javaScript(self.browser)
                self.setPace(.blocked)
            } else {
                self.jsConfirmed = true     // JavaScript works, there's just nothing playing
                self.hint = nil
                self.setPace(.idle)
            }
        }
    }

    // MARK: Control

    func togglePlayPause() { command(Self.toggleJS) }
    func next() { command(Self.clickJS(Self.nextSelectors), skip: true) }
    func previous() { command(Self.clickJS(Self.prevSelectors), skip: true) }
    func seek(to position: TimeInterval) { command(Self.seekJS(position), seek: true) }
    func activate() { NSRunningApplication.runningApplications(withBundleIdentifier: id).first?.activate() }
    func loadArtwork(for track: Track, completion: @escaping (NSImage?) -> Void) { completion(nil) }

    /// Sends an action to the element the island is showing, and to nothing else.
    private func command(_ action: String, seek: Bool = false, skip: Bool = false) {
        guard enabled, isRunning else { return poll() }
        guard let key = track?.elementKey, !key.isEmpty else {
            needsPublish = true
            return poll()
        }
        revision &+= 1
        let request = revision
        polling = false
        refresh?.cancel()
        refresh = nil
        skippedTrack = skip ? track?.id : nil
        pendingControl = true
        runner.control(controlScript(Self.controlJS(action, key: key)), seek: seek) { [weak self] reply, _ in
            guard let self, self.enabled, self.revision == request else { return }
            self.pendingControl = false
            self.needsPublish = true
            // A burst of scrub events gets one reconciliation, after the last command.
            guard reply?.stringValue == "1" else { return self.poll() }
            self.scheduleRefresh(after: 0.18, revision: request, verifySeek: seek)
        }
    }

    private func scheduleRefresh(after delay: TimeInterval, revision request: Int, skipped: String? = nil, verifySeek: Bool = false) {
        let work = DispatchWorkItem { [weak self] in
            guard let self, self.revision == request else { return }
            if let skipped {
                guard self.track == nil || self.track?.id == skipped else { return }
            } else if !self.needsPublish { return }
            self.poll(verifySeek: verifySeek)
        }
        refresh = work
        DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: work)
    }

    // MARK: Scripts

    static func seekJS(_ position: TimeInterval) -> String {
        "v.currentTime=\(String(format: "%.2f", position));v.__islandStart=v.paused&&v.currentTime===0;"
    }

    /// Picks the page's main media element among the active ones (playing or already started): first one that is
    /// audibly playing, then a started and paused one, then a muted playing one (previews, background loops), then
    /// a finished one; the longest wins within a group, so a short ad or stray clip doesn't pose as the track.
    private static let pickBest = "var L=Array.from(document.querySelectorAll('video,audio')),extra=globalThis.__dynamicIslandWeb29?.media?.();if(extra&&!L.includes(extra))L.push(extra);var v=null,bs=-1,br=-1;"
        + "for(var i=0;i<L.length;i++){var m=L[i],on=!m.paused&&!m.ended;"
        + "if(!(on||m.currentTime>0||m.__islandStart))continue;"
        + "var r=on?(m.muted||m.volume===0?1:3):(m.ended?0:2);"
        + "var d=m.duration;if(!d||!isFinite(d))d=0.001;if(r>br||(r===br&&d>bs)){v=m;br=r;bs=d;}}"

    /// Reads the page state. No double quotes — so it nests inside an AppleScript string.
    /// The chosen element is tagged with a random key (`k`), so that commands find exactly it again.
    static let readJS = "(function(){" + pickBest
        + "var ms=navigator.mediaSession,md=ms&&ms.metadata;if(!v&&!md)return '';"
        + "var playing=v?(!v.paused&&!v.ended):(ms&&ms.playbackState==='playing');"
        // During a seek WebKit may still report HAVE_ENOUGH_DATA for the old range.
        + "var buffering=!!(v&&playing&&(v.seeking||v.readyState<3));"
        + "var cur=v?v.currentTime:0,dur=v&&isFinite(v.duration)?v.duration:0;if(!playing&&!(cur>0)&&!(v&&v.__islandStart))return '';"
        + "if(v&&!v.__island)v.__island=Math.random().toString(36).slice(2,12);"
        + "var art='';if(md&&md.artwork&&md.artwork.length)art=md.artwork[md.artwork.length-1].src;"
        + "var t=md&&md.title?md.title:document.title;"
        + "var f=document.fullscreenElement||document.webkitFullscreenElement;"
        // YouTube can mark its own player fullscreen before WebKit updates
        // the document API. Require the player itself to cover the viewport.
        + "function fullVideo(e){if(e.tagName!=='VIDEO'||e.ended||e.webkitPresentationMode==='picture-in-picture')return false;"
        + "if(e.webkitDisplayingFullscreen||e.webkitPresentationMode==='fullscreen'||f&&(f===e||f.contains?.(e)))return true;"
        + "if(!['youtube.com','www.youtube.com','m.youtube.com'].includes(globalThis.location?.hostname))return false;"
        + "var p=e.closest?.('.html5-video-player.ytp-fullscreen');if(!p)return false;"
        + "var b=p.getBoundingClientRect();return innerWidth>0&&innerHeight>0&&b.width>=innerWidth*0.96&&b.height>=innerHeight*0.96;}"
        + "var full=!document.hidden&&L.some(fullVideo);"
        + "var box=full&&Number.isFinite(globalThis.screenX)&&Number.isFinite(globalThis.screenY)&&globalThis.outerWidth>0&&globalThis.outerHeight>0;"
        + "return JSON.stringify({t:t,a:md&&md.artist?md.artist:'',al:md&&md.album?md.album:'',"
        + "full:full,cx:box?screenX+outerWidth/2:null,cy:box?screenY+outerHeight/2:null,"
        + "art:art,cur:cur,dur:dur,playing:playing,buffering:buffering,rate:v?v.playbackRate:1,k:v?v.__island:''});})()"

    /// Runs `action` on the tagged element `v`; returns '' in every tab that doesn't hold it.
    static func controlJS(_ action: String, key: String) -> String {
        "(function(){var L=Array.from(document.querySelectorAll('video,audio')),extra=globalThis.__dynamicIslandWeb29?.media?.();if(extra&&!L.includes(extra))L.push(extra);var v=null;"
            + "for(var i=0;i<L.length;i++){if(L[i].__island==='\(key)'){v=L[i];break;}}"
            + "if(!v)return '';\(action)return '1';})()"
    }

    /// Toggles playback only on a tab that has running or already-started media.
    static let toggleJS = "if(v.paused&&!v.__islandStart&&!(v.currentTime>0&&!v.ended))return '';"
        + "if(v.paused){v.play();}else{v.pause();}v.__islandStart=v.paused&&!v.ended&&v.currentTime===0;"

    // Forward/back buttons in the players of popular sites (YouTube, YouTube Music, SoundCloud, Spotify, etc.).
    private static let nextSelectors = [".ytp-next-button", "ytmusic-player-bar .next-button", ".next-button",
                                        "[data-testid=control-button-skip-forward]", ".skipControl__next",
                                        ".playControls__next", ".player-controls__btn_next"]
    private static let prevSelectors = [".ytp-prev-button", "ytmusic-player-bar .previous-button", ".previous-button",
                                        "[data-testid=control-button-skip-back]", ".skipControl__previous",
                                        ".playControls__prev", ".player-controls__btn_prev"]

    /// Clicks the first visible button from the list — but only on a tab with active media.
    private static func clickJS(_ selectors: [String]) -> String {
        let list = selectors.map { "'\($0)'" }.joined(separator: ",")
        return "if(!(v.currentTime>0))return '';var S=[\(list)];"
            + "for(var i=0;i<S.length;i++){var e=document.querySelector(S[i]);"
            + "if(e){var r=e.getBoundingClientRect();if(r.width>0&&r.height>0){e.click();return '1';}}}return '';"
    }

    private func tabScript(window: Int, tab: Int) -> String {
        """
        tell application id "\(id)"
            set tb to tab \(tab) of window \(window)
            return (\(browser.run(Self.readJS))) as text
        end tell
        """
    }

    private var queryScript: String {
        """
        set out to {}
        set wi to 0
        tell application id "\(id)"
            repeat with w in windows
                set wi to wi + 1
                set ti to 0
                repeat with tb in tabs of w
                    set ti to ti + 1
                    try
                        \(WebSpectrum.discovery(browser, read: Self.readJS))
                        if r is not "" and r is not missing value then set end of out to {wi, ti, r as text}
                    on error number errNum
                        if errNum is -1712 then error number errNum
                    end try
                end repeat
            end repeat
        end tell
        return out
        """
    }

    /// Try the last known address first. A tab may have moved, so both paths still
    /// require the random element key before touching any media.
    private func controlScript(_ js: String) -> String {
        let run = browser.run(js)
        let direct = location.map { address in
            """
            try
                set tb to tab \(address.tab) of window \(address.window)
                if (\(run)) is "1" then return "1"
            end try
            """
        } ?? ""
        return """
            tell application id "\(id)"
                \(direct)
                repeat with w in windows
                    repeat with tb in tabs of w
                        try
                            if (\(run)) is "1" then return "1"
                        end try
                    end repeat
                end repeat
            end tell
            return ""
            """
    }

    private var probeScript: String {
        """
        tell application id "\(id)"
            if (count of windows) is 0 then return "nowin"
            set tb to \(browser == .safari ? "current tab" : "active tab") of front window
            return (\(browser.run("1"))) as text
        end tell
        """
    }
}
