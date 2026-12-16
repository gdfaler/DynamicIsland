import Combine
import CoreAudio
import Foundation

/// Owns the single input to the visualizer. Direct browser frames always
/// supersede process audio, including when all five bands are silent.
final class VisualizerRouter {
    typealias Resolver = (String) -> AnyPublisher<[AudioObjectID], Never>
    private let player: NowPlaying
    private let meter: AudioMeter
    private let runner: ScriptRunning
    private let resolve: Resolver
    private let clock: () -> TimeInterval
    private var watch: AnyCancellable?
    private var audioWatch: AnyCancellable?
    private var captureID: String?
    private var captureGeneration = 0
    private var timer: Timer?
    private var browser: Browser?
    private var source: String?
    private var item: [String]?
    private var captureAllowed = false
    private var revision = 0
    private var busy = false
    private var query = ""
    private var addressKey = ""
    private var direct = false
    private var missing: (since: TimeInterval, position: Double)?
    private var lastResponse = -TimeInterval.infinity
    private var nextCheck: TimeInterval = 0

    init(_ player: NowPlaying, _ meter: AudioMeter, _ settings: Settings,
         runner: ScriptRunning = AppleScriptRunner(),
         clock: @escaping () -> TimeInterval = { ProcessInfo.processInfo.systemUptime },
         resolve: @escaping Resolver = AudioMeter.processIDs) {
        self.player = player
        self.meter = meter
        self.runner = runner
        self.resolve = resolve
        self.clock = clock
        let items = player.$track.map { $0.map { [$0.id, $0.elementKey] } }.removeDuplicates()
        watch = settings.$web.combineLatest(settings.$music, settings.$reactiveViz, settings.$captureIfNeeded)
            .combineLatest(player.$audioPlayerID, meter.$hasVisibleBars, items)
            .sink { [weak self] options, source, visible, item in
                guard let self else { return }
                let (web, music, enabled, fallback) = options
                WebSpectrum.enabled = web && enabled
                let allowed = enabled && fallback && AudioMeter.supported
                if allowed && !self.captureAllowed { self.meter.resetRetry() }
                let browser = Browser.allCases.first { $0.bundleID == source }
                let active = visible && enabled && (browser == nil ? music : web)
                self.select(active ? source : nil, item: browser == nil ? nil : item, allow: allowed)
            }
    }

    deinit {
        timer?.invalidate()
        audioWatch?.cancel()
        if captureID != nil { meter.setProcesses([]) }
        if direct { meter.browserFrame(nil) }
    }

    private func select(_ playerID: String?, item: [String]?, allow: Bool) {
        guard source != playerID || self.item != item || captureAllowed != allow else { return }
        revision &+= 1
        source = playerID
        self.item = item
        captureAllowed = allow
        busy = false
        timer?.invalidate()
        timer = nil
        browser = nil
        addressKey = ""
        nextCheck = 0
        resetInput()
        guard let playerID else { return }
        guard let app = Browser.allCases.first(where: { $0.bundleID == playerID }) else {
            if allow && (playerID == ScriptablePlayer.Kind.spotify.bundleID || playerID == ScriptablePlayer.Kind.music.bundleID) {
                capture(playerID)
            }
            return
        }
        guard WebSpectrum.supports(app) || allow else { return }
        browser = app
        let interval = app == .chrome ? 0.085 : (app == .safari ? 0.235 : 0.5)
        let timer = Timer(timeInterval: interval, repeats: true) { [weak self] _ in self?.poll() }
        timer.tolerance = interval * 0.08
        self.timer = timer
        RunLoop.main.add(timer, forMode: .common)
        DispatchQueue.main.async { [weak self] in self?.poll() }
    }

    private func capture(_ id: String?) {
        guard id != captureID else { return }
        captureGeneration &+= 1
        let generation = captureGeneration
        audioWatch?.cancel()
        audioWatch = nil
        captureID = id
        meter.setProcesses([])
        guard let id else { return }
        audioWatch = resolve(id).removeDuplicates().sink { [weak self] ids in
            guard let self, generation == self.captureGeneration else { return }
            self.meter.setProcesses(ids)
        }
    }

    private func clearDirect() {
        if direct { meter.browserFrame(nil); direct = false }
    }

    private func resetInput() {
        missing = nil
        capture(nil)
        clearDirect()
    }

    private func poll() {
        guard let browser else { return }
        let now = clock()
        if now - lastResponse > 1.5 { resetInput() }
        guard let address = player.webAddress, address.browser == browser else {
            resetInput()
            return
        }
        let identity = "\(browser.bundleID)/\(address.window)/\(address.tab)/\(address.key)"
        if addressKey != identity {
            revision &+= 1
            busy = false
            resetInput()
            addressKey = identity
            query = WebSpectrum.readScript(browser: browser, window: address.window, tab: address.tab, key: address.key)
            nextCheck = 0
        }
        guard !busy, now >= nextCheck else { return }
        let token = revision
        busy = true
        runner.run(query) { [weak self] value, error in
            guard let self, self.revision == token else { return }
            self.busy = false
            guard error == nil, self.clock() - now <= 1.5, let current = self.player.webAddress,
                  current.browser == browser, current.window == address.window,
                  current.tab == address.tab, current.key == address.key else {
                self.resetInput()
                return
            }
            self.receive(value?.stringValue ?? "", browser: browser)
        }
    }

    private func receive(_ value: String, browser: Browser) {
        let now = clock()
        lastResponse = now
        if let frames = WebSpectrum.decode(value) {
            missing = nil
            capture(nil)
            direct = true
            meter.browserBatch(frames)
        } else if value.utf8.count <= 48, value.hasPrefix("unavailable:"),
                  let position = Double(value.dropFirst("unavailable:".count)), position.isFinite, position >= 0 {
            clearDirect()
            // Confirm an advancing player over several polls, so ordinary
            // startup, track changes and short decoder gaps don't open a tap.
            if let last = missing, position > last.position {
                missing = (last.since, position)
                if captureAllowed && now - last.since >= 2 { capture(browser.bundleID) }
            } else {
                capture(nil)
                missing = (now, position)
            }
            nextCheck = now + 0.45
        } else if value == "pause" {
            capture(nil)
            missing = nil
            direct = true
            meter.browserFrame([Float](repeating: 0, count: AudioMeter.bandCount))
            nextCheck = now + 0.15
        } else {
            // A stale tab, failed command or malformed data never
            // authorizes listening to the browser's other tabs.
            resetInput()
            nextCheck = now + 0.45
        }
    }
}
