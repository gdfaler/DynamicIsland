// What's playing, and playback control — using documented facilities only, without the system's locked-down
// "Now Playing". The island combines several sources:
//   • Music and Spotify — their own AppleScript interfaces (and they post a notification on track change);
//   • Safari — the public "do JavaScript", reading from the tab whatever the page exposes
//     (navigator.mediaSession and <video>/<audio> tags), which catches YouTube and other web audio.
// The one that started playing most recently becomes active. The island never launches an app itself.
// The sources need Automation permission (macOS will ask), and Safari additionally needs
// "Develop → Allow JavaScript from Apple Events".

import AppKit
import Combine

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

/// A single audio source: knows how to report the current track and control itself.
protocol MediaSource: AnyObject {
    var id: String { get }
    var displayName: String { get }
    var icon: NSImage? { get }
    var track: Track? { get }
    /// Whether forward/back buttons make sense (a web player has none).
    var canSkip: Bool { get }
    /// A hint when the source is enabled but something is missing (Automation not granted, etc.).
    var hint: String? { get }
    /// The source calls this whenever its state changes.
    var onChange: (() -> Void)? { get set }

    func start()
    func stop()
    func togglePlayPause()
    func next()
    func previous()
    func seek(to position: TimeInterval)
    func activate()
    func loadArtwork(for track: Track, completion: @escaping (NSImage?) -> Void)
}

/// Gathers all the sources and shows the island the one that's currently in charge.
final class NowPlaying: ObservableObject {
    /// How long a paused track stays visible in the collapsed island.
    private static let pauseLinger: TimeInterval = 30

    @Published private(set) var track: Track?
    @Published private(set) var artwork: NSImage?
    /// The artwork blurred beyond recognition — what the visualizer's bars are filled with.
    @Published private(set) var backdrop: NSImage?
    /// Equalizer bar color — the average color of the artwork.
    @Published private(set) var accent = NSColor.white
    /// Whether to show the track in the collapsed island.
    @Published private(set) var isLive = false
    /// Name and icon of the app that's currently playing.
    @Published private(set) var activeName = "Music"
    @Published private(set) var activeIcon: NSImage?
    @Published private(set) var canSkip = true
    /// Hint about the current track (e.g. control not permitted).
    @Published private(set) var hint: String?
    /// Setup hint when a source is enabled but not reporting anything yet.
    @Published private(set) var setupHint: String?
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
    var supportsLiveSeek: Bool { active !== systemSource && (track?.duration ?? 0) > 0 }

    private let music = ScriptablePlayer(.music)
    private let spotify = ScriptablePlayer(.spotify)
    private let browsers = Browser.allCases.map { BrowserSource($0) }
    private let fetchArtwork: (URL, @escaping (NSImage?) -> Void) -> Void
    /// EXPERIMENTAL: Now Playing from any app through the private MediaRemote framework (off by default).
    private let systemSource = MediaRemoteSource()
    private var sources: [MediaSource] = []

    private var active: MediaSource?
    private var startedPlaying: [String: Date] = [:]
    private var wasPlaying: [String: Bool] = [:]
    /// What the current artwork was loaded for: source, track and URL (the URL may arrive after the title).
    private var artworkKey: String?
    private var lingerEnd: DispatchWorkItem?

    /// `sources` and `fetchArtwork` are replaced only in tests.
    init(sources custom: [MediaSource]? = nil,
         fetchArtwork: @escaping (URL, @escaping (NSImage?) -> Void) -> Void = NowPlaying.download) {
        self.fetchArtwork = fetchArtwork
        sources = custom ?? [music, spotify] + browsers + [systemSource]
        for source in sources {
            source.onChange = { [weak self, weak source] in self?.recompute(changed: source) }
        }
    }

    /// Enables the desired sources: local players and/or the web.
    func configure(localPlayers: Bool, web: Bool, anyApp: Bool = false) {
        systemSource.setRunning(anyApp)
        music.setRunning(localPlayers)
        spotify.setRunning(localPlayers)
        browsers.forEach { $0.setRunning(web) }
        recompute()
    }

    // MARK: - Choosing the active source

    private func recompute(changed: MediaSource? = nil) {
        for source in sources {
            let playing = source.track?.isPlaying ?? false
            if playing && !(wasPlaying[source.id] ?? false) { startedPlaying[source.id] = Date() }
            wasPlaying[source.id] = playing
        }
        // The system-wide source mirrors what the dedicated sources already report (with better artwork and
        // controls) — it only counts when it has something they don't.
        let candidates = sources.filter { source in
            guard source === systemSource, let title = source.track?.title else { return true }
            return !sources.contains { $0 !== systemSource && $0.track?.title == title }
        }
        let playing = candidates.filter { $0.track?.isPlaying == true }
        let chosen: MediaSource?
        if let active, active.track?.isPlaying == true {
            // Don't interrupt the current source while it's playing — otherwise the island flickers.
            chosen = active
        } else if !playing.isEmpty {
            // Something new started — show the most recently started one, like on iPhone.
            chosen = playing.max { (startedPlaying[$0.id] ?? .distantPast) < (startedPlaying[$1.id] ?? .distantPast) }
        } else if let active, active.track != nil {
            // Nothing is playing, but the previous source is paused — stay on it.
            chosen = active
        } else {
            chosen = candidates.first { $0.track != nil }
        }
        let switched = active !== chosen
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
        guard switched || changed == nil || changed === chosen else { return }
        let shown = chosen?.track
        var key: String?
        if let shown, let chosen { key = [chosen.id, shown.id, shown.artworkURL].joined(separator: "\u{2}") }
        if key != artworkKey {
            artworkKey = key
            if let shown, let chosen {
                let apply: (NSImage?) -> Void = { [weak self] image in
                    guard let self, self.artworkKey == key else { return }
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
        present(shown)
    }

    // MARK: - State (also used by the layout snapshots)

    func present(_ new: Track?) {
        guard new != track else { return }
        let wasPlaying = track?.isPlaying
        track = new
        if new?.isPlaying == true || new == nil {
            lingerEnd?.cancel()
            lingerEnd = nil
        }
        guard let new else {
            if artwork != nil { setArtwork(nil) }
            artworkKey = nil
            if isLive { isLive = false }
            return
        }
        if new.isPlaying {
            if !isLive { isLive = true }
        } else if isLive && wasPlaying == true {
            let item = DispatchWorkItem { [weak self] in self?.isLive = false }
            lingerEnd = item
            DispatchQueue.main.asyncAfter(deadline: .now() + Self.pauseLinger, execute: item)
        }
    }

    func setArtwork(_ image: NSImage?) {
        artwork = image
        backdrop = image.flatMap(BlurredArtwork.make)
        accent = image.flatMap(Self.accentColor) ?? .white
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
        if active is BrowserSource { current.isBuffering = true }
        current.stamp = Date()
        present(current)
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
