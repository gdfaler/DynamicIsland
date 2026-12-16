// Five spectrum bands from the selected player. The visualizer uses its built-in
// animation until a tap delivers sound. No screen capture or microphone input.
import Accelerate
import Combine
import CoreAudio
import Foundation

struct CaptureRetry {
    /// Stay off after a refusal until the user explicitly re-enables the visualizer.
    private(set) var blocked = false
    private var processes: [AudioObjectID] = []
    private var unsupportedFormat = false
    private var failures = 0
    private var notBefore = Date.distantPast
    private var startedAt: Date?

    // A new helper can have a different format. Do not carry its predecessor's
    // backoff forward, but never retry a potential permission denial on a switch.
    mutating func select(_ ids: [AudioObjectID]) {
        guard ids != processes, !blocked || unsupportedFormat else { return }
        reset()
        processes = ids
    }

    func allows(at now: Date = Date()) -> Bool { !blocked && now >= notBefore }

    mutating func started(at now: Date = Date()) { startedAt = now }

    mutating func failed(_ status: OSStatus, at now: Date = Date()) -> TimeInterval? {
        // Only a known transient HAL failure warrants automatic retries.
        switch status {
        case kAudioHardwareNotRunningError, kAudioHardwareNotReadyError,
             kAudioHardwareBadDeviceError, kAudioHardwareBadObjectError, kAudioHardwareBadStreamError:
            break
        default:
            unsupportedFormat = status == kAudioDeviceUnsupportedFormatError
            blocked = true
            return nil
        }
        // A capture that ran for a while was healthy: start counting again.
        if let startedAt, now.timeIntervalSince(startedAt) > 30 { failures = 0 }
        startedAt = nil
        let delay = min(pow(2, Double(failures)), 60)
        failures += 1
        notBefore = now.addingTimeInterval(delay)
        return delay
    }

    mutating func reset() { self = CaptureRetry() }
}

final class AudioMeter: ObservableObject {
    static var supported: Bool {
        if #available(macOS 14.2, *) { return true }
        return false
    }

    static let bandCount = 5
    /// Band edges, Hz (bass → treble). Musical energy is mostly below ~10 kHz.
    private static let edges: [Float] = [40, 160, 500, 1500, 5000, 12000]
    private static let fftSize = TapSamples.count

    /// Whether capture is actually running with data — then the visualizer dances to the sound.
    @Published private(set) var isReactive = false

    private let lock = NSLock()
    private var levels = [Float](repeating: 0, count: bandCount)
    // The browser can send a short look-ahead. Consume it on the existing
    // 30 Hz animation clock instead of scheduling a second timer per frame.
    private var pending: [[UInt8]] = []
    private var pendingIndex = 0
    private var batchStart: TimeInterval = 0
    private var previousSample: TimeInterval?
    private var responses = Array(repeating: BandResponse(), count: bandCount)

    private let queue = DispatchQueue(label: "island.audio", qos: .userInitiated)
    private let makeInput: ([AudioObjectID]) -> AudioTapInput?
    private let fft = vDSP_create_fftsetup(vDSP_Length(log2(Float(AudioMeter.fftSize))), FFTRadix(kFFTRadix2))
    private var hann = [Float](repeating: 0, count: fftSize)
    private var frame = [Float](repeating: 0, count: fftSize)

    // Only the main thread changes demand or publishes reactive state.
    private var visibleBars: Set<ObjectIdentifier> = []
    private var visibilityChange: DispatchWorkItem?
    @Published private(set) var hasVisibleBars = false

    /// Ignore brief gaps while switching layouts or scrubbing. A deliberate pause
    /// still shuts down immediately through the separate playback condition.
    func setBarsVisible(_ visible: Bool, for id: ObjectIdentifier) {
        let wasEmpty = visibleBars.isEmpty
        if visible { visibleBars.insert(id) } else { visibleBars.remove(id) }
        guard wasEmpty != visibleBars.isEmpty else { return }
        visibilityChange?.cancel()
        let change = DispatchWorkItem { [weak self] in
            guard let self, self.hasVisibleBars != visible, visible == !self.visibleBars.isEmpty else { return }
            self.hasVisibleBars = visible
        }
        visibilityChange = change
        DispatchQueue.main.asyncAfter(deadline: .now() + (visible ? 0 : 0.55), execute: change)
    }

    private var processes: [AudioObjectID] = []
    private var generation: UInt64 = 0
    private var change: DispatchWorkItem?

    // One serial queue owns the tap, timer, analysis and retry state. In
    // particular, stopping a tap never waits on its own real-time callback.
    private var input: AudioTapInput?
    private var ticker: DispatchSourceTimer?
    private var retry = CaptureRetry()
    private var retryItem: DispatchWorkItem?
    private var hasSound = false

    init(makeInput: @escaping ([AudioObjectID]) -> AudioTapInput? = { processes in
        if #available(macOS 14.2, *) { return SystemAudioTap(processes: processes) }
        return nil
    }) {
        self.makeInput = makeInput
        vDSP_hann_window(&hann, vDSP_Length(Self.fftSize), Int32(vDSP_HANN_NORM))
    }

    deinit {
        ticker?.cancel()
        retryItem?.cancel()
        input?.stop()
        if let fft { vDSP_destroy_fftsetup(fft) }
    }

    /// The current band levels (a copy, callable from any thread).
    func read(at time: TimeInterval = ProcessInfo.processInfo.systemUptime) -> [Float] {
        lock.lock(); defer { lock.unlock() }
        if !pending.isEmpty {
            if time - batchStart > 0.55 { resetLevels() }
            while pendingIndex < pending.count {
                let stamp = batchStart + Double(pendingIndex) / 30
                guard stamp <= time else { break }
                consume(pending[pendingIndex].map { Float($0) / 255 }, at: stamp)
                pendingIndex += 1
            }
        }
        return levels
    }

    static func processIDs(_ player: String) -> AnyPublisher<[AudioObjectID], Never> {
        if #available(macOS 14.2, *) { return PlayerAudioProcesses.watch(player) }
        return Just([]).eraseToAnyPublisher()
    }

    func setProcesses(_ ids: [AudioObjectID]) {
        guard processes != ids else { return }
        processes = ids
        reconfigure()
    }

    func outputChanged() {
        if !processes.isEmpty { reconfigure() }
    }

    func resetRetry() {
        queue.async { [weak self] in self?.retry.reset() }
    }

    private func reconfigure() {
        let token = lock.withLock {
            generation &+= 1
            // Retire the old signal now. HAL teardown can finish after a
            // browser has already published its first direct frame.
            resetLevels()
            return generation
        }
        let ids = processes
        if isReactive { isReactive = false }
        change?.cancel()
        let item = DispatchWorkItem { [weak self] in
            guard let self else { return }
            self.stopCapture()
            if !ids.isEmpty { self.startCapture(token, ids) }
        }
        change = item
        queue.async(execute: item)
    }

    private func isCurrent(_ token: UInt64) -> Bool {
        lock.withLock { generation == token }
    }

    private func startCapture(_ token: UInt64, _ ids: [AudioObjectID]) {
        guard isCurrent(token) else { return }
        retry.select(ids)
        if retry.blocked { return }
        if !retry.allows() {
            scheduleRetry(token, ids, after: 1)
            return
        }
        guard let source = makeInput(ids), isCurrent(token) else { return }
        let samples = TapSamples()
        do {
            let rate = try source.start(into: samples) { self.isCurrent(token) }
            guard isCurrent(token) else { source.stop(); return }
            input = source
            let timer = DispatchSource.makeTimerSource(queue: queue)
            timer.schedule(deadline: .now(), repeating: .milliseconds(33), leeway: .milliseconds(3))
            var lastFrame = DispatchTime.now()
            timer.setEventHandler { [weak self, weak source] in
                guard let self, let source, self.input === source, self.isCurrent(token) else { return }
                if samples.copyWindow(into: &self.frame) {
                    lastFrame = .now()
                    self.analyze(sampleRate: rate, token: token)
                } else if self.hasSound && DispatchTime.now() > lastFrame + .milliseconds(500) {
                    // A disconnected stream must not leave the last spectrum frozen.
                    self.hasSound = false
                    self.publish(false, token: token)
                }
            }
            ticker = timer
            timer.resume()
        } catch {
            source.stop()
            let status = (error as? TapFailure)?.status ?? kAudioHardwareUnspecifiedError
            // Permission applies across players even if a handoff happened
            // while the system was asking. Transient failures are per input.
            guard isCurrent(token) || status == kAudioDevicePermissionsError else { return }
            if let delay = retry.failed(status) { scheduleRetry(token, ids, after: delay + 0.05) }
        }
    }

    private func scheduleRetry(_ token: UInt64, _ ids: [AudioObjectID], after delay: TimeInterval) {
        let item = DispatchWorkItem { [weak self] in self?.startCapture(token, ids) }
        retryItem = item
        queue.asyncAfter(deadline: .now() + delay, execute: item)
    }

    private func stopCapture() {
        retryItem?.cancel()
        retryItem = nil
        ticker?.cancel()
        ticker = nil
        input?.stop()
        input = nil
        hasSound = false
        frame = [Float](repeating: 0, count: Self.fftSize)
    }

    private func publish(_ active: Bool, token: UInt64) {
        DispatchQueue.main.async { [weak self] in
            guard let self, self.isCurrent(token), !self.processes.isEmpty else { return }
            #if ISLAND_PREVIEW
            if active { NSLog("DynamicIsland: player visualizer received a non-silent signal") }
            #endif
            self.isReactive = active
        }
    }

    private func analyze(sampleRate: Float, token: UInt64) {
        // macOS can supply zero-filled buffers until the user grants access.
        // Keep the fallback animation until the first actual sound arrives.
        if !hasSound {
            guard frame.contains(where: { abs($0) > 0.000001 }) else { return }
            hasSound = true
            retry.started()
            publish(true, token: token)
        }
        let bands = Self.spectrum(frame, sampleRate: sampleRate, fft: fft, hann: hann)
        lock.lock()
        if generation == token { consume(bands, at: ProcessInfo.processInfo.systemUptime) }
        lock.unlock()
    }

    // All setters run on the main thread. Publish only after releasing the
    // lock, since the view may immediately read the new values.
    func browserBatch(_ frames: [[UInt8]], at time: TimeInterval = ProcessInfo.processInfo.systemUptime) {
        guard let first = frames.first, frames.count <= 10,
              frames.allSatisfy({ $0.count == Self.bandCount }) else { return }
        lock.lock()
        pending = frames
        pendingIndex = 1
        batchStart = time
        consume(first.map { Float($0) / 255 }, at: time)
        lock.unlock()
        if !isReactive { isReactive = true }
    }

    func browserFrame(_ sample: [Float]?) {
        let active = sample?.count == Self.bandCount
        lock.lock()
        if let sample, active {
            pending = []
            consume(sample, at: ProcessInfo.processInfo.systemUptime)
        } else {
            resetLevels()
        }
        lock.unlock()
        if active != isReactive { isReactive = active }
    }

    private func resetLevels() {
        pending = []
        pendingIndex = 0
        previousSample = nil
        responses = Array(repeating: BandResponse(), count: Self.bandCount)
        levels = Array(repeating: 0, count: Self.bandCount)
    }

    private func consume(_ bands: [Float], at time: TimeInterval) {
        let elapsed = Float(min(0.25, max(1.0 / 120, time - (previousSample ?? (time - 1.0 / 30)))))
        previousSample = time
        // The 1.4 envelope closed by 6% and released by 20% per update.
        // Keep that feel at 30 Hz even when the browser sends fewer frames.
        let steps = elapsed * 30
        let follow = 1 - pow(0.94, steps)
        let release = pow(0.80, steps)
        for i in 0..<Self.bandCount {
            levels[i] = responses[i].update(bands[i], follow: follow, release: release)
        }
    }

    /// Each band uses its own recent range. Even a quiet band can accent
    /// a change in level, and a sustained note settles between attacks.
    private struct BandResponse {
        private var low: Float = 1
        private var high: Float = 0
        private var level: Float = 0

        mutating func update(_ sample: Float, follow: Float, release: Float) -> Float {
            let x = min(1, max(0, sample))
            high = max(x, high + (x - high) * follow)
            low = min(x, low + (x - low) * follow)
            guard x > 0 else { level = 0; return 0 }

            // Keep small changes visible in quiet bands without stretching
            // tiny fluctuations of a sustained loud note into full hits.
            let span = max(high - low, 0.030, 0.070 * x)
            let position = (x - low) / span
            // Restore 1.4's deep valleys and sharp accents. A fixed knee
            // replaces the cross-band mean so a kick cannot mute the treble.
            let knee: Float = 0.22
            let accent = max(0, pow(position, 1.8) - knee) / (1 - knee)
            let peak = min(0.68 + 0.22 * x * x, sqrt(x / 0.19))
            let target = accent * peak
            level = max(target, target + (level - target) * release)
            return level
        }
    }

    /// Pure transform of a sample window into band levels 0…1 (also checked by the sine-wave test).
    static func spectrum(_ input: [Float], sampleRate: Float, fft: FFTSetup?, hann: [Float]) -> [Float] {
        let n = input.count
        guard let fft, n == fftSize, n == hann.count else { return [Float](repeating: 0, count: bandCount) }

        var windowed = [Float](repeating: 0, count: n)
        vDSP_vmul(input, 1, hann, 1, &windowed, 1, vDSP_Length(n))

        let half = n / 2
        var realp = [Float](repeating: 0, count: half)
        var imagp = [Float](repeating: 0, count: half)
        var mags = [Float](repeating: 0, count: half)
        realp.withUnsafeMutableBufferPointer { rp in
            imagp.withUnsafeMutableBufferPointer { ip in
                var split = DSPSplitComplex(realp: rp.baseAddress!, imagp: ip.baseAddress!)
                windowed.withUnsafeBufferPointer { wp in
                    wp.baseAddress!.withMemoryRebound(to: DSPComplex.self, capacity: half) { cp in
                        vDSP_ctoz(cp, 2, &split, 1, vDSP_Length(half))
                    }
                }
                vDSP_fft_zrip(fft, &split, 1, vDSP_Length(log2(Float(n))), FFTDirection(FFT_FORWARD))
                split.imagp[0] = 0    // zrip packs Nyquist here — not needed for the bands
                vDSP_zvabs(&split, 1, &mags, 1, vDSP_Length(half))
            }
        }

        // Take the PEAK in the band, not the average: the upper bands span tens of times more bins, and the
        // average would smear them to zero — that was the "downward slope". The AGC finishes the balancing.
        let binHz = sampleRate / Float(n)
        var bands = [Float](repeating: 0, count: bandCount)
        for b in 0..<bandCount {
            let lo = max(1, Int(edges[b] / binHz))
            let hi = min(half - 1, Int(edges[b + 1] / binHz))
            guard hi >= lo else { continue }
            var peak: Float = 0
            mags.withUnsafeBufferPointer { vDSP_maxv($0.baseAddress! + lo, 1, &peak, vDSP_Length(hi - lo + 1)) }
            // A wide log scale (−80…−12 dB) so loud music doesn't hit 1 and keeps dynamics for the span stretch.
            let db = 20 * log10(peak / Float(n) + 1e-7)
            bands[b] = min(max((db + 80) / 68, 0), 1)
        }
        return bands
    }
}
