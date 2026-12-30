// What's playing, and playback control — using documented facilities only, without the system's locked-down
// "Now Playing". The island combines several sources:
//   • Music and Spotify — their own AppleScript interfaces (and they post a notification on track change);
//   • Safari — the public "do JavaScript", reading from the tab whatever the page exposes
//     (navigator.mediaSession and <video>/<audio> tags), which catches YouTube and other web audio.
// Keep the playing app or follow a manual pin. The island never launches an app itself.
// The sources need Automation permission (macOS will ask), and Safari additionally needs
// "Develop → Allow JavaScript from Apple Events".

import AppKit
import Combine

/// Coordinates use the browser's top-left display space. If WebKit withholds
/// screen coordinates, don't guess which of several displays is showing video.
struct FullscreenVideo: Equatable {
    var browserID = ""
    var center: CGPoint?

    func covers(_ display: CGRect, count: Int, foreground: String?) -> Bool {
        guard !browserID.isEmpty, foreground == browserID else { return false }
        if count == 1 { return true }
        return center.map(display.contains) ?? false
    }
}

struct Track: Equatable {
    var title: String
    var artist: String
    var album: String
    var duration: TimeInterval
    /// Position as of `stamp`; from there it is extrapolated from the clock, so the player isn't polled every second.
    var elapsed: TimeInterval
    var stamp: Date
    var isPlaying: Bool
    /// A web player can be playing but waiting for frames. Keep its pause button
    /// and source priority, while holding the playhead at the last reported time.
    var isBuffering = false
    var fullscreenVideo: FullscreenVideo?
    var isAdvancing: Bool { isPlaying && !isBuffering && rate > 0 }
    /// Artwork URL (Spotify, web) — stays empty when the artwork arrives as an image instead.
    var artworkURL: String = ""
    /// Playback speed (web players); the position is extrapolated at this rate.
    var rate: Double = 1
    /// Native track ID or browser media element key, used to target control commands.
    var elementKey: String = ""

    var id: String { [title, artist, album].joined(separator: "\u{1}") }

    func position(at date: Date = Date()) -> TimeInterval {
        let raw = isAdvancing ? elapsed + date.timeIntervalSince(stamp) * rate : elapsed
        return duration > 0 ? min(max(raw, 0), duration) : max(raw, 0)
    }
}

/// Keep the reason, not a translated string that would survive a language switch.
enum PlaybackHint: Equatable {
    case automation(String), javaScript(Browser), missingBridge, unavailable
    var text: String {
        switch self {
        case .automation(let name): return ScriptablePlayer.automationHint(name)
        case .javaScript(let browser): return browser.javaScriptHint
        case .missingBridge: return L("The experimental Now Playing bridge is missing from this build.")
        case .unavailable: return L("Now Playing from any app isn't available on this macOS version.")
        }
    }
}

enum MediaGroup { case local, web, system }
typealias WebPlayerAddress = (browser: Browser, window: Int, tab: Int, key: String)

/// A single audio source: knows how to report the current track and control itself.
protocol MediaSource: AnyObject {
    var id: String { get }
    var group: MediaGroup { get }
    var canPin: Bool { get }
    var waitsForSeek: Bool { get }
    func webAddress(for elementKey: String) -> WebPlayerAddress?
    func verifyPlayback()
    var displayName: String { get }
    var icon: NSImage? { get }
    var track: Track? { get }
    var fullscreenVideo: FullscreenVideo? { get }
    /// Whether forward/back buttons make sense (a web player has none).
    var canSkip: Bool { get }
    /// A hint when the source is enabled but something is missing (Automation not granted, etc.).
    var hint: PlaybackHint? { get }
    /// The source calls this whenever its state changes.
    var onChange: (() -> Void)? { get set }

    func setRunning(_ on: Bool)
    func togglePlayPause()
    func next()
    func previous()
    func seek(to position: TimeInterval)
    func activate()
    func loadArtwork(for track: Track, completion: @escaping (NSImage?) -> Void)
}

extension MediaSource {
    var canPin: Bool { true }
    var waitsForSeek: Bool { false }
    var fullscreenVideo: FullscreenVideo? { track?.fullscreenVideo }
    func webAddress(for elementKey: String) -> WebPlayerAddress? { nil }
    func verifyPlayback() {}
}

/// Gathers all the sources and shows the island the one that's currently in charge.
final class NowPlaying: ObservableObject {
    /// How long a paused track stays visible in the collapsed island.
    private static let pauseLinger: TimeInterval = 30

    @Published private(set) var track: Track?
    // A pinned audio source must not mask video in the foreground browser.
    @Published private(set) var fullscreenVideos: [FullscreenVideo] = []
    /// Publish the player and playback state together, even for an identical track
    /// handed off to another app. Unknown experimental sources stay animation-only.
    @Published private(set) var audioPlayerID: String?
    private static let audioPlayers = Set([ScriptablePlayer.Kind.music.bundleID, ScriptablePlayer.Kind.spotify.bundleID]
                                          + Browser.allCases.map(\.bundleID))

    static func audioPlayer(for source: String?) -> String? {
        guard let source else { return nil }
        let prefix = MediaRemoteSource.prefix
        let bundle = source.hasPrefix(prefix) ? String(source.dropFirst(prefix.count)) : source
        return audioPlayers.contains(bundle) ? bundle : nil
    }

    /// One delay per stall, shared by compact and expanded windows on all displays.
    @Published private(set) var bufferingStart: Date?
    private var pendingBuffering: DispatchWorkItem?
    /// A cover, its blurred fill and its fallback colour are one visual change.
    private struct Cover {
        var image: NSImage?
        var backdrop: NSImage?
        var accent: NSColor = .white
    }
    @Published private var cover = Cover()
    var artwork: NSImage? { cover.image }
    var backdrop: NSImage? { cover.backdrop }
    var accent: NSColor { cover.accent }
    /// Whether to show the track in the collapsed island.
    @Published private(set) var isLive = false
    /// Name and icon of the app that's currently playing.
    @Published private(set) var activeName = "Music"
    @Published private(set) var activeIcon: NSImage?
    @Published private(set) var canSkip = true
    /// Hint about the current track (e.g. control not permitted).
    @Published private(set) var hint: PlaybackHint?
    /// Setup hint when a source is enabled but not reporting anything yet.
    @Published private(set) var setupHint: PlaybackHint?
    /// A drag must not seek a different track, browser tab or source after a handoff.
    struct PlaybackID: Equatable {
        var source: String
        var track: String
        var element: String
    }
    var playbackID: PlaybackID? {
        guard let active, let track else { return nil }
        return PlaybackID(source: active.id, track: track.id, element: track.elementKey)
    }

    // The experimental bridge spawns a process per action. Only send the final position there.
    var supportsLiveSeek: Bool { active?.group != .system && (track?.duration ?? 0) > 0 }

    private static func defaultSources() -> [MediaSource] {
        [ScriptablePlayer(.music), ScriptablePlayer(.spotify)] + Browser.allCases.map { BrowserSource($0) }
            + [MediaRemoteSource()]
    }

    private let fetchArtwork: (URL, @escaping (NSImage?) -> Void) -> Void
    private let sources: [MediaSource]
    private var active: MediaSource?

    var webAddress: WebPlayerAddress? {
        guard let key = track?.elementKey, !key.isEmpty else { return nil }
        return active?.webAddress(for: key)
    }
    private var lastActiveID: String?
    private let preferences: UserDefaults?
    private static let pinKey = "pinnedPlayer"
    @Published private(set) var pinnedID: String?
    @Published private(set) var playerIDs: [String] = []
    var players: [MediaSource] { sources.filter { playerIDs.contains($0.id) && $0.track != nil } }
    var pinnedName: String? {
        guard let id = pinnedID else { return nil }
        if let stored = sources.first(where: { $0.id == id }) { return stored.displayName }
        guard id.hasPrefix(MediaRemoteSource.prefix) else { return nil }
        let bundle = String(id.dropFirst(MediaRemoteSource.prefix.count))
        return MediaRemoteSource.name(for: bundle) ?? bundle
    }
    var pinActive: Bool { pinnedID != nil && pinnedID == active?.id }

    /// Choose the app that the island controls. Never start or pause another player.
    /// A disconnected pin falls back to automatic routing until the app returns.
    @discardableResult
    func pinPlayer(_ id: String?) -> Bool {
        if let id, !players.contains(where: { $0.id == id }) { return false }
        guard pinnedID != id else { return true }
        pinnedID = id
        preferences?.set(id, forKey: Self.pinKey)
        recompute()
        return true
    }

    @discardableResult
    func cyclePlayer(forward: Bool) -> Bool {
        let ids = playerIDs
        guard ids.count > 1, let current = ids.firstIndex(where: { $0 == active?.id }) else { return false }
        return pinPlayer(ids[(current + (forward ? 1 : ids.count - 1)) % ids.count])
    }
    private var startedPlaying: [String: Date] = [:]
    private var wasPlaying: [String: Bool] = [:]
    /// What the current artwork was loaded for: source, track and URL (the URL may arrive after the title).
    // The key deduplicates polls. Only the request ID distinguishes two visits to A in A → B → A.
    private var artworkKey: String?
    private var artworkRequest: UUID?
    private var lingerEnd: DispatchWorkItem?

    /// `sources` and `fetchArtwork` are replaced only in tests.
    init(sources custom: [MediaSource]? = nil, preferences: UserDefaults? = nil,
         fetchArtwork: @escaping (URL, @escaping (NSImage?) -> Void) -> Void = NowPlaying.download) {
        self.fetchArtwork = fetchArtwork
        self.preferences = preferences
        sources = custom ?? Self.defaultSources()
        if let id = preferences?.string(forKey: Self.pinKey), id != MediaRemoteSource.prefix,
           sources.contains(where: { $0.id == id }) || id.hasPrefix(MediaRemoteSource.prefix) {
            pinnedID = id
        }
        for source in sources {
            source.onChange = { [weak self, weak source] in self?.recompute(changed: source) }
        }
    }

    /// Enables the desired sources: local players and/or the web.
    func configure(localPlayers: Bool, web: Bool, anyApp: Bool = false) {
        for source in sources {
            switch source.group {
            case .local: source.setRunning(localPlayers)
            case .web: source.setRunning(web)
            case .system: source.setRunning(anyApp)
            }
        }
        recompute()
    }

    // MARK: - Choosing the active source

    private func recompute(changed: MediaSource? = nil) {
        let videos = sources.compactMap(\.fullscreenVideo)
        if videos != fullscreenVideos { fullscreenVideos = videos }
        if let lastActiveID, lastActiveID != active?.id {
            wasPlaying[lastActiveID] = nil
            startedPlaying[lastActiveID] = nil
        }
        let newlyPlaying = changed.map { $0.track?.isPlaying == true && wasPlaying[$0.id] != true } ?? false
        for source in sources {
            let playing = source.track?.isPlaying ?? false
            if playing && !(wasPlaying[source.id] ?? false) { startedPlaying[source.id] = Date() }
            wasPlaying[source.id] = playing
        }
        // The system-wide source mirrors what the dedicated sources already report (with better artwork and
        // controls) — it only counts when it has something they don't.
        let candidates = sources.filter { source in
            guard source.group == .system, let title = source.track?.title else { return true }
            return !sources.contains { $0.group != .system && $0.track?.title == title }
        }
        let available = candidates.filter { $0.track != nil }
        let ids = available.filter(\.canPin).map(\.id)
        if playerIDs != ids { playerIDs = ids }
        let playing = available.filter { $0.track?.isPlaying == true }
        let chosen: MediaSource?
        if let pinned = available.first(where: { $0.id == pinnedID }) {
            chosen = pinned
        } else if let active, available.contains(where: { $0 === active }), active.track?.isPlaying == true {
            // Don't interrupt the current source while it's playing — otherwise the island flickers.
            chosen = active
        } else if !playing.isEmpty {
            // Something new started — show the most recently started one, like on iPhone.
            chosen = playing.max { (startedPlaying[$0.id] ?? .distantPast) < (startedPlaying[$1.id] ?? .distantPast) }
        } else if let active, available.contains(where: { $0 === active }) {
            // Nothing is playing, but the previous source is paused — stay on it.
            chosen = active
        } else {
            chosen = available.first
        }
        let switched = active !== chosen || lastActiveID != chosen?.id
        lastActiveID = chosen?.id
        active = chosen
        let name = chosen?.displayName ?? "Music"
        if activeName != name { activeName = name }
        if activeIcon !== chosen?.icon { activeIcon = chosen?.icon }
        let skip = chosen?.canSkip ?? true
        if canSkip != skip { canSkip = skip }
        let problem = chosen?.track != nil ? chosen?.hint : nil
        if hint != problem { hint = problem }
        let setup = sources.first { $0.track == nil && $0.hint != nil }?.hint
        if setupHint != setup { setupHint = setup }

        // Unrelated sources may refresh while a control is in flight. Don't roll back the UI.
        guard switched || (changed != nil && changed === chosen) else {
            // A new player can be the first indication that a native app
            // silently paused. Confirm the incumbent before keeping it.
            if newlyPlaying, !pinActive { chosen?.verifyPlayback() }
            return
        }
        let shown = chosen?.track
        var key: String?
        if let shown, let chosen { key = [chosen.id, shown.id, shown.artworkURL].joined(separator: "\u{2}") }
        if key != artworkKey {
            artworkKey = key
            artworkRequest = nil
            if switched, artwork != nil { setArtwork(nil) }
            if let shown, let chosen {
                let request = UUID()
                artworkRequest = request
                let apply: (NSImage?) -> Void = { [weak self] image in
                    guard let self, self.artworkRequest == request else { return }
                    // Music may retry with an image after an initial nil for this same request.
                    self.setArtwork(image)
                }
                if let url = URL(string: shown.artworkURL), !shown.artworkURL.isEmpty {
                    fetchArtwork(url, apply)
                } else {
                    chosen.loadArtwork(for: shown, completion: apply)
                }
            } else {
                setArtwork(nil)
            }
        }
        present(shown, sourceChanged: switched)
    }

    // MARK: - State (also used by the layout snapshots)

    private func updateBuffering(_ new: Track?, reset: Bool) {
        let waiting = new?.isPlaying == true && new?.isBuffering == true
        if reset || !waiting {
            pendingBuffering?.cancel()
            pendingBuffering = nil
            if bufferingStart != nil { bufferingStart = nil }
        }
        guard waiting, bufferingStart == nil, pendingBuffering == nil else { return }
        let work = DispatchWorkItem { [weak self] in
            self?.pendingBuffering = nil
            self?.bufferingStart = Date()
        }
        pendingBuffering = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.35, execute: work)
    }

    func present(_ new: Track?, resetBuffering: Bool = false, sourceChanged: Bool = false) {
        guard new != track || resetBuffering || sourceChanged else { return }
        updateBuffering(new, reset: sourceChanged || resetBuffering || track?.id != new?.id || track?.elementKey != new?.elementKey)
        let wasPlaying = track?.isPlaying
        let player = new?.isAdvancing == true ? Self.audioPlayer(for: active?.id) : nil
        if audioPlayerID != player { audioPlayerID = player }
        track = new
        if new?.isPlaying == true || new == nil {
            lingerEnd?.cancel()
            lingerEnd = nil
        }
        guard let new else {
            if artwork != nil { setArtwork(nil) }
            artworkKey = nil
            artworkRequest = nil
            if isLive { isLive = false }
            return
        }
        if new.isPlaying {
            if !isLive { isLive = true }
        } else if (isLive && wasPlaying == true) || (sourceChanged && pinActive) {
            lingerEnd?.cancel()
            if !isLive { isLive = true }
            let item = DispatchWorkItem { [weak self] in self?.isLive = false }
            lingerEnd = item
            DispatchQueue.main.asyncAfter(deadline: .now() + Self.pauseLinger, execute: item)
        }
    }

    func setArtwork(_ image: NSImage?) {
        guard image != nil || cover.image != nil else { return }
        cover = Cover(image: image, backdrop: image.flatMap(BlurredArtwork.make),
                      accent: image.flatMap(Self.accentColor) ?? .white)
    }

    static func download(_ url: URL, completion: @escaping (NSImage?) -> Void) {
        URLSession.shared.dataTask(with: url) { data, _, _ in
            let image = data.flatMap(NSImage.init(data:))
            DispatchQueue.main.async { completion(image) }
        }.resume()
    }

    // MARK: - Control (goes to the active source)

    func togglePlayPause() {
        guard let active, var current = track else { return }
        // The button responds immediately, without waiting for the player's reply.
        let now = Date()
        current.elapsed = current.position(at: now)
        current.stamp = now
        current.isPlaying.toggle()
        present(current)
        active.togglePlayPause()
    }

    func next() { active?.next() }
    func previous() { active?.previous() }

    func seek(to position: TimeInterval) {
        guard let active, var current = track, position.isFinite, current.duration > 0 else { return }
        let position = min(max(position, 0), current.duration)
        current.elapsed = position
        // Do not count time spent waiting for a web seek to be confirmed.
        if active.waitsForSeek { current.isBuffering = true }
        current.stamp = Date()
        present(current, resetBuffering: true)
        active.seek(to: position)
    }

    func openPlayer() { active?.activate() }

    // MARK: - Artwork color

    private static func accentColor(of image: NSImage) -> NSColor? {
        let side = 12
        guard let source = image.cgImage(forProposedRect: nil, context: nil, hints: nil),
              let context = CGContext(data: nil, width: side, height: side, bitsPerComponent: 8, bytesPerRow: side * 4,
                                      space: CGColorSpaceCreateDeviceRGB(),
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        context.interpolationQuality = .high
        context.draw(source, in: CGRect(x: 0, y: 0, width: side, height: side))
        guard let data = context.data else { return nil }
        let pixels = data.bindMemory(to: UInt8.self, capacity: side * side * 4)
        var sum = (r: 0.0, g: 0.0, b: 0.0)
        for index in 0..<(side * side) {
            sum.r += Double(pixels[index * 4])
            sum.g += Double(pixels[index * 4 + 1])
            sum.b += Double(pixels[index * 4 + 2])
        }
        let scale = 255.0 * Double(side * side)
        let average = NSColor(srgbRed: sum.r / scale, green: sum.g / scale, blue: sum.b / scale, alpha: 1)
        var (hue, saturation, brightness, alpha) = (CGFloat(0), CGFloat(0), CGFloat(0), CGFloat(0))
        average.getHue(&hue, saturation: &saturation, brightness: &brightness, alpha: &alpha)
        // A dark color is invisible on the black island — pull the brightness up.
        return NSColor(hue: hue, saturation: min(saturation * 1.25, 0.8), brightness: max(brightness, 0.9), alpha: 1)
    }
}
