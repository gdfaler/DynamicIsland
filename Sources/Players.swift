// Audio sources: local players through their AppleScript, and browsers through their public JavaScript hook.
// Everything uses documented automation; the system asks for permission once.

import AppKit

/// What the sources need to run AppleScript — a protocol so tests can stand in for the real applications.
protocol ScriptRunning: AnyObject {
    /// `cached: false` for one-off scripts (commands carrying a position or an element key).
    func run(_ source: String, cached: Bool, completion: @escaping (NSAppleEventDescriptor?, Int?) -> Void)
}

extension ScriptRunning {
    func run(_ source: String, completion: @escaping (NSAppleEventDescriptor?, Int?) -> Void) {
        run(source, cached: true, completion: completion)
    }
}

/// Runs AppleScript off the main thread and returns the result on the main thread.
/// It works on a single dedicated thread with a live run loop: on a plain GCD queue the app's replies
/// sometimes don't arrive and the call hangs (that was why the island froze on a command to the player).
final class AppleScriptRunner: ScriptRunning {
    private var compiled: [String: NSAppleScript] = [:]

    /// `code` is the AppleScript error number (nil if there's no error). −1743 = Automation not permitted.
    func run(_ source: String, cached: Bool, completion: @escaping (NSAppleEventDescriptor?, Int?) -> Void) {
        ScriptThread.shared.async { [weak self] in
            guard let self else { return }
            let script = self.compiled[source] ?? NSAppleScript(source: source)
            if cached { self.compiled[source] = script }
            var error: NSDictionary?
            let result = script?.executeAndReturnError(&error)
            let code = error?[NSAppleScript.errorNumber] as? Int
            DispatchQueue.main.async { completion(error == nil ? result : nil, code) }
        }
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

    func async(_ block: @escaping () -> Void) {
        perform(#selector(execute(_:)), on: thread, with: Holder(block), waitUntilDone: false,
                modes: [RunLoop.Mode.default.rawValue])
    }

    @objc private func execute(_ holder: Holder) { holder.block() }

    private final class Holder: NSObject {
        let block: () -> Void
        init(_ block: @escaping () -> Void) { self.block = block }
    }
}

// MARK: - Local players (Music, Spotify)

/// A player with its own AppleScript interface: it posts a notification on track change and gives position and
/// artwork on request.
final class ScriptablePlayer: MediaSource {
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
    private(set) var hint: String? { didSet { if hint != oldValue { onChange?() } } }
    var onChange: (() -> Void)?

    private let kind: Kind
    private let runner: ScriptRunning
    private let runningOverride: (() -> Bool)?
    private var enabled = false
    private var teardown: [() -> Void] = []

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
        teardown.forEach { $0() }
        teardown = []
        hint = nil
        update(nil)
    }

    private var isRunning: Bool {
        runningOverride?() ?? !NSRunningApplication.runningApplications(withBundleIdentifier: kind.bundleID).isEmpty
    }

    private func update(_ new: Track?) {
        guard new != track else { return }
        track = new
        onChange?()
    }

    private func notified(_ info: [AnyHashable: Any]) {
        let state = info["Player State"] as? String
        guard state == "Playing" || state == "Paused", let title = info["Name"] as? String else {
            update(nil)
            return
        }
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
        }
        return quick
    }

    private func sync() {
        guard enabled, isRunning else { return }
        runner.run(stateScript) { [weak self] result, code in
            guard let self, self.enabled else { return }
            if code == -1743 { self.hint = Self.automationHint(self.kind.displayName) }
            guard let result else { return }
            guard result.numberOfItems >= 6 else { return self.update(nil) }
            self.hint = nil
            var new = Track(title: result.atIndex(1)?.stringValue ?? "",
                            artist: result.atIndex(2)?.stringValue ?? "",
                            album: result.atIndex(3)?.stringValue ?? "",
                            duration: (result.atIndex(4)?.doubleValue ?? 0) * self.kind.durationScale,
                            elapsed: result.atIndex(5)?.doubleValue ?? 0, stamp: Date(),
                            isPlaying: result.atIndex(6)?.booleanValue ?? false)
            if self.kind.artworkIsURL { new.artworkURL = result.atIndex(7)?.stringValue ?? "" }
            self.update(new)
        }
    }

    // MARK: Control

    func togglePlayPause() { send("playpause") }
    func next() { send("next track") }
    func previous() { send(kind.previousCommand) }
    func seek(to position: TimeInterval) { send("set player position to " + String(format: "%.2f", position)) }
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

    private func send(_ command: String) {
        guard isRunning else { return }
        runner.run("tell application id \"\(kind.bundleID)\" to \(command)", cached: false) { [weak self] _, code in
            guard let self, self.enabled else { return }
            guard let code else { return self.sync() }
            // The command failed: publish the real state again, so the island takes back its optimistic update.
            if code == -1743 { self.hint = Self.automationHint(self.kind.displayName) }
            self.onChange?()
        }
    }

    private var stateScript: String {
        let fields = "name of t, artist of t, album of t, duration of t, player position, (player state is playing)"
            + (kind.artworkIsURL ? ", artwork url of t" : "")
        return """
            tell application id "\(kind.bundleID)"
                if player state is stopped then return {}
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
    private(set) var hint: String? { didSet { if hint != oldValue { onChange?() } } }
    var onChange: (() -> Void)?

    // Polling adapts to the situation: very often while playing, often while paused (in case it resumes),
    // rarely when there's nothing, and very rarely when access is blocked.
    private enum Pace: TimeInterval { case playing = 2, paused = 3, idle = 8, blocked = 20 }

    private let runner: ScriptRunning
    private let runningOverride: (() -> Bool)?
    /// Set when a command finishes: the next reading is published as it is, even if nothing seems to have changed,
    /// because the island has already shown the expected outcome.
    private var needsPublish = false
    private var timer: Timer?
    private var enabled = false
    private var pace: Pace = .idle
    /// Once we've confirmed that do JavaScript works, we no longer run the probe on every empty poll.
    private var jsConfirmed = false
    private var idlePolls = 0

    func setRunning(_ on: Bool) {
        guard on != enabled else { return }
        enabled = on
        on ? start() : stop()
    }

    func start() {
        jsConfirmed = false
        setPace(.idle)
        poll()
    }

    func stop() {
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

    func poll() {
        guard enabled else { return }
        guard isRunning else {
            hint = nil
            update(nil)
            setPace(.idle)
            return
        }
        runner.run(queryScript) { [weak self] result, _ in
            guard let self, self.enabled else { return }
            if let best = self.pickTrack(from: result) {
                self.hint = nil
                self.jsConfirmed = true
                self.update(self.needsPublish ? best : Self.merged(old: self.track, new: best))
                // While paused keep polling often — otherwise a resume in the browser wouldn't be noticed right away.
                self.setPace(best.isPlaying ? .playing : .paused)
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

    private func pickTrack(from result: NSAppleEventDescriptor?) -> Track? {
        guard let result, result.numberOfItems > 0 else { return nil }
        let candidates = (1...result.numberOfItems).compactMap { index in
            result.atIndex(index)?.stringValue.flatMap(Self.parse)
        }
        return Self.choose(candidates, current: track?.elementKey ?? "")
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
        track.rate = min(max(object["rate"] as? Double ?? 1, 0), 16)
        track.elementKey = validKey(object["k"] as? String ?? "")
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
              old.isPlaying == new.isPlaying, old.rate == new.rate else { return new }
        var merged = new
        let drift = abs(old.position(at: new.stamp) - new.elapsed)
        // While paused the position doesn't move on its own, so even a small difference is a seek.
        if drift <= (new.isPlaying ? 3 : 0.5) {
            merged.elapsed = old.elapsed
            merged.stamp = old.stamp
        }
        return merged
    }

    private func update(_ new: Track?) {
        // After `merged`, an unchanged page gives an equal track: position alone doesn't notify.
        let publish = new != track || needsPublish
        needsPublish = false
        track = new
        if publish { onChange?() }
    }

    /// Empty reply: either nothing really plays, or a permission is missing. Per-tab errors in the main query are
    /// swallowed by `try`, so a separate probe without `try` finds out the reason.
    private func classifyEmpty() {
        runner.run(probeScript) { [weak self] _, code in
            guard let self, self.enabled else { return }
            if code == -1743 {
                self.hint = ScriptablePlayer.automationHint(browser.name)
                self.setPace(.blocked)      // access blocked — poll rarely
            } else if code != nil {
                // The browser works, Automation is allowed, but do JavaScript is disabled.
                self.hint = self.browser.javaScriptHint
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
    func next() { command(Self.clickJS(Self.nextSelectors)) }
    func previous() { command(Self.clickJS(Self.prevSelectors)) }
    func seek(to position: TimeInterval) { command("v.currentTime=\(String(format: "%.2f", position));") }
    func activate() { NSRunningApplication.runningApplications(withBundleIdentifier: id).first?.activate() }
    func loadArtwork(for track: Track, completion: @escaping (NSImage?) -> Void) { completion(nil) }

    /// Sends an action to the element the island is showing, and to nothing else.
    private func command(_ action: String) {
        guard let key = track?.elementKey, !key.isEmpty else {
            // Nothing addressable (e.g. a page with only mediaSession): take back the optimistic update.
            needsPublish = true
            return poll()
        }
        runner.run(controlScript(Self.controlJS(action, key: key)), cached: false) { [weak self] _, _ in
            guard let self, self.enabled else { return }
            self.needsPublish = true
            // The command took effect on the page — re-read quickly instead of waiting for the next poll.
            for delay in [0.4, 1.2] {
                DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak self] in self?.poll() }
            }
        }
    }

    // MARK: Scripts

    /// Picks the page's main media element among the active ones (playing or already started): first one that is
    /// audibly playing, then a started and paused one, then a muted playing one (previews, background loops), then
    /// a finished one; the longest wins within a group, so a short ad or stray clip doesn't pose as the track.
    private static let pickBest = "var L=document.querySelectorAll('video,audio'),v=null,bs=-1,br=-1;"
        + "for(var i=0;i<L.length;i++){var m=L[i],on=!m.paused&&!m.ended;"
        + "if(!(on||m.currentTime>0))continue;"
        + "var r=on?(m.muted||m.volume===0?1:3):(m.ended?0:2);"
        + "var d=m.duration;if(!d||!isFinite(d))d=0.001;if(r>br||(r===br&&d>bs)){v=m;br=r;bs=d;}}"

    /// Reads the page state. No double quotes — so it nests inside an AppleScript string.
    /// The chosen element is tagged with a random key (`k`), so that commands find exactly it again.
    static let readJS = "(function(){" + pickBest
        + "var ms=navigator.mediaSession,md=ms&&ms.metadata;if(!v&&!md)return '';"
        + "var playing=v?(!v.paused&&!v.ended):(ms&&ms.playbackState==='playing');"
        + "var cur=v?v.currentTime:0,dur=v&&isFinite(v.duration)?v.duration:0;if(!playing&&!(cur>0))return '';"
        + "if(v&&!v.__island)v.__island=Math.random().toString(36).slice(2,12);"
        + "var art='';if(md&&md.artwork&&md.artwork.length)art=md.artwork[md.artwork.length-1].src;"
        + "var t=md&&md.title?md.title:document.title;"
        + "return JSON.stringify({t:t,a:md&&md.artist?md.artist:'',al:md&&md.album?md.album:'',"
        + "art:art,cur:cur,dur:dur,playing:playing,rate:v?v.playbackRate:1,k:v?v.__island:''});})()"

    /// Runs `action` on the tagged element `v`; returns '' in every tab that doesn't hold it.
    static func controlJS(_ action: String, key: String) -> String {
        "(function(){var L=document.querySelectorAll('video,audio'),v=null;"
            + "for(var i=0;i<L.length;i++){if(L[i].__island==='\(key)'){v=L[i];break;}}"
            + "if(!v)return '';\(action)return '1';})()"
    }

    /// Toggles playback only on a tab that has running or already-started media.
    static let toggleJS = "if(v.paused&&!(v.currentTime>0&&!v.ended))return '';"
        + "if(v.paused){v.play();}else{v.pause();}"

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

    private var queryScript: String {
        """
        set out to {}
        tell application id "\(id)"
            repeat with w in windows
                repeat with tb in tabs of w
                    try
                        set r to (\(browser.run(Self.readJS)))
                        if r is not "" and r is not missing value then set end of out to (r as text)
                    end try
                end repeat
            end repeat
        end tell
        return out
        """
    }

    /// Offers the script to every tab until the one holding the element answers.
    private func controlScript(_ js: String) -> String {
        """
            tell application id "\(id)"
                repeat with w in windows
                    repeat with tb in tabs of w
                        try
                            if (\(browser.run(js))) is "1" then return
                        end try
                    end repeat
                end repeat
            end tell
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
