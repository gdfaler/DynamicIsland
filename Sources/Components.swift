import SwiftUI
import AppKit
import QuartzCore

/// Track artwork; while there's none, a music-note placeholder. A picture that isn't square (a video thumbnail)
/// is shown whole, in the middle of the square slot, neither cropped nor stretched, with its own corners rounded.
struct ArtworkFace: View {
    let image: NSImage?
    let bounds: CGSize
    var scale: CGFloat = 1
    var radius: CGFloat = 0

    var body: some View {
        Group {
            if let image {
                Image(nsImage: image).resizable().scaledToFill()
            } else {
                LinearGradient(colors: [Color(red: 0.98, green: 0.36, blue: 0.45), Color(red: 0.86, green: 0.15, blue: 0.35)],
                               startPoint: .top, endPoint: .bottom)
                    .overlay {
                        Image(systemName: "music.note")
                            .font(.system(size: min(bounds.width, bounds.height) * 0.5, weight: .semibold))
                            .foregroundStyle(.white)
                    }
            }
        }
        .frame(width: bounds.width, height: bounds.height)
        .animation(.easeInOut(duration: CoverMotion.duration)) { view in
            view.scaleEffect(scale)
        }
        .animation(.easeInOut(duration: CoverMotion.duration / 2)) { view in
            view.blur(radius: radius)
        }
        .clipShape(RoundedRectangle(cornerRadius: min(bounds.width, bounds.height) * 0.24, style: .continuous))
    }
}

/// Equalizer bars: sharp stripes cut out of the track's artwork blurred beyond recognition (it shows through them
/// like color through stained glass). When audio capture is working (`meter.isReactive`), the heights follow
/// the real spectrum of the music; otherwise a smooth fallback animation keeps them from standing still.
struct EqualizerBars: NSViewRepresentable {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @ObservedObject var meter: AudioMeter
    var color: NSColor
    /// The blurred artwork the bars are filled with; without it they take the plain `color`.
    var image: NSImage?
    var isPlaying: Bool
    var muted: Bool = false
    var interactive = false

    func makeNSView(context: Context) -> EqualizerBarsView {
        let view = EqualizerBarsView()
        view.meter = meter
        return view
    }

    static func dismantleNSView(_ view: EqualizerBarsView, coordinator: ()) {
        view.isPlaying = false
    }

    func updateNSView(_ view: EqualizerBarsView, context: Context) {
        view.updateFill(image: image, color: color, animate: !reduceMotion)
        view.setMuted(muted, animated: !reduceMotion)
        view.interactive = interactive && !reduceMotion
        view.liveSpectrum = meter.isReactive
        view.isPlaying = isPlaying
    }
}

/// The original response was tuned at 30 Hz. Preserve its time constants
/// when a pointer interaction or a settled signal changes the draw rate.
struct SpectrumCadence {
    private var settledSince: TimeInterval?
    private(set) var quiet = false

    mutating func sample(movement: CGFloat, now: TimeInterval) {
        if movement >= 0.003 {
            settledSince = nil
            quiet = false
        } else if let settledSince {
            quiet = now - settledSince >= 0.6
        } else {
            settledSince = now
        }
    }

    func fps(interactive: Bool, lowPower: Bool) -> Int {
        if quiet { return 10 }
        return interactive && !lowPower ? 60 : 30
    }

    static func response(rising: Bool, elapsed: TimeInterval) -> CGFloat {
        1 - pow(rising ? 0.40 : 0.78, min(max(elapsed * 30, 0.1), 3))
    }
}

final class EqualizerBarsView: NSView {
    static let barCount = AudioMeter.bandCount
    private static let minScale: CGFloat = 0.14

    weak var meter: AudioMeter?
    private var color = NSColor.white
    private var image: NSImage?
    var liveSpectrum = false { didSet { if liveSpectrum != oldValue { refresh() } } }
    var isPlaying = false { didSet { if isPlaying != oldValue { refresh() } } }

    private let bars = (0..<barCount).map { _ in CALayer() }
    /// The blurred artwork, visible only through the bars: they're its mask.
    private let fill = CALayer()
    private let mask = CALayer()
    // The same five layers draw both the moving bars and the muted dots.
    // Animate their actual bounds: scaling a full-height bar would squash
    // the rounded ends, and replacing the layer would lose its live height.
    private let gray = CALayer()
    private var muted = false
    private static let morphDuration: TimeInterval = 0.38
    private var resume: DispatchWorkItem?
    private var previousSize: CGSize = .zero
    private var heights = [CGFloat](repeating: minScale, count: barCount)
    private var ticker: Timer?
    private var cadence = SpectrumCadence()
    private var previousTick: TimeInterval?
    var interactive = false {
        didSet { if interactive != oldValue, ticker != nil { scheduleTicks() } }
    }

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        layer?.masksToBounds = false
        fill.contentsGravity = .resize
        fill.magnificationFilter = .linear
        fill.minificationFilter = .trilinear
        fill.mask = mask
        gray.backgroundColor = NSColor(white: 0.62, alpha: 1).cgColor
        gray.opacity = 0
        fill.addSublayer(gray)
        layer?.addSublayer(fill)
        for bar in bars {
            bar.backgroundColor = NSColor.white.cgColor
            mask.addSublayer(bar)
        }
        fill.backgroundColor = color.cgColor
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    override func layout() {
        super.layout()
        guard previousSize != bounds.size else { return }
        previousSize = bounds.size
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        fill.frame = bounds
        gray.frame = fill.bounds
        mask.frame = fill.bounds
        for bar in bars { bar.removeAllAnimations() }
        CATransaction.commit()
        positionBars(transition: false)
        refresh()
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        if window == nil { resume?.cancel(); resume = nil }
        refresh()
    }

    func setMuted(_ value: Bool, animated: Bool) {
        guard value != muted else { return }
        muted = value
        resume?.cancel()
        resume = nil
        let morph = animated && window != nil && !bounds.isEmpty
        if !muted && isPlaying {
            heights = liveSpectrum ? targetHeights() : Self.idleMotion.map { $0[0] }
            if morph {
                // Request live levels immediately, then hand the layers back to
                // the spectrum after their individual transitions have ended.
                let item = DispatchWorkItem { [weak self] in
                    self?.resume = nil
                    self?.refresh()
                }
                resume = item
                DispatchQueue.main.asyncAfter(deadline: .now() + Self.morphDuration, execute: item)
            }
        }
        positionBars(transition: morph)
        refresh()
    }

    private func positionBars(transition: Bool) {
        let step = bounds.width / CGFloat(Self.barCount)
        let width = muted ? ceil(step * 0.65) : max(2, (step * 0.6).rounded())
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        func move(_ layer: CALayer, _ key: String, from initial: Any?, duration: Double) {
            layer.removeAnimation(forKey: key)
            guard transition, let initial else { return }
            let animation = CABasicAnimation(keyPath: key)
            animation.fromValue = initial
            animation.toValue = layer.value(forKeyPath: key)
            animation.duration = duration
            animation.timingFunction = CAMediaTimingFunction(controlPoints: 0.37, 0.03, 0.40, 1)
            animation.preferredFrameRateRange = CAFrameRateRange(minimum: 24, maximum: 60, preferred: 60)
            layer.add(animation, forKey: key)
        }
        let initialGray = gray.presentation()?.opacity ?? gray.opacity
        gray.opacity = muted ? 1 : 0
        move(gray, "opacity", from: initialGray, duration: Self.morphDuration * 0.90)
        for (i, bar) in bars.enumerated() {
            let source = bar.presentation() ?? bar
            let size = source.bounds, radius = source.cornerRadius
            bar.removeAnimation(forKey: "fallback")
            let height = muted ? width : max(width, bounds.height * heights[i])
            bar.bounds = CGRect(x: 0, y: 0, width: width, height: height)
            // The default center anchor keeps both ends equidistant from the midline, even during mute.
            bar.position = CGPoint(x: step * (CGFloat(i) + 0.5), y: mask.bounds.midY)
            bar.cornerRadius = width / 2
            let center = Double(Self.barCount / 2)
            let distance = abs(Double(i) - center)
            let duration = Self.morphDuration - 0.032 * (muted ? distance : center - distance)
            move(bar, "bounds", from: NSValue(rect: size), duration: duration)
            move(bar, "cornerRadius", from: radius, duration: duration)
        }
        CATransaction.commit()
    }

    func updateFill(image: NSImage?, color: NSColor, animate: Bool) {
        guard self.image !== image || (image == nil && self.color != color) else { return }
        let fade = animate && window != nil && (self.image != nil || isPlaying)
        self.image = image
        self.color = color
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        if fade {
            // Change the artwork under the mask without resetting the live bar heights.
            let blend = CATransition()
            blend.type = .fade
            blend.duration = CoverMotion.duration + 0.10
            blend.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
            fill.add(blend, forKey: "cover")
        } else {
            fill.removeAnimation(forKey: "cover")
        }
        if let image, let cg = image.cgImage(forProposedRect: nil, context: nil, hints: nil) {
            fill.contents = cg
            fill.backgroundColor = nil
        } else {
            fill.contents = nil
            fill.backgroundColor = color.cgColor
        }
        CATransaction.commit()
    }

    /// Only real spectrum updates need a timer. The fallback loop is composited by
    /// Core Animation, without a main-thread callback per bar or per display.
    private func refresh() {
        let visible = isPlaying && window != nil && !muted
        meter?.setBarsVisible(visible, for: ObjectIdentifier(self))
        let moving = visible && resume == nil && !bounds.isEmpty
        let reactive = moving && liveSpectrum
        for (index, bar) in bars.enumerated() {
            if moving && !liveSpectrum {
                guard bar.animation(forKey: "fallback") == nil else { continue }
                let animation = CAKeyframeAnimation(keyPath: "bounds.size.height")
                let frames = Self.idleMotion[index]
                animation.values = frames.map { $0 * bounds.height }
                animation.duration = Double(frames.count - 1) * (0.09 + Double(index) * 0.004)
                animation.repeatCount = .infinity
                animation.preferredFrameRateRange = CAFrameRateRange(minimum: 20, maximum: 30, preferred: 30)
                bar.add(animation, forKey: "fallback")
            } else {
                bar.removeAnimation(forKey: "fallback")
            }
        }
        if reactive {
            scheduleTicks()
        } else {
            ticker?.invalidate()
            ticker = nil
            cadence = SpectrumCadence()
            previousTick = nil
            if !visible && !muted {
                heights = [CGFloat](repeating: Self.minScale, count: Self.barCount)
                apply(animated: true)
            }
        }
    }

    // Decorative motion only when the player supplies no spectrum. Build
    // independent phrases once so the five bars never march across as a wave.
    private static let idleMotion: [[CGFloat]] = (0..<barCount).map { _ in
        let start = CGFloat.random(in: 0.22...0.36)
        var frames = [start]
        for beat in 0...20 {
            let peak = CGFloat.random(in: 0.42...0.76)
            let rest = beat == 20 ? start : CGFloat.random(in: 0.20...0.38)
            frames.append(peak)
            let fall = Int.random(in: 2...5)
            for step in 1...fall {
                let remaining = 1 - CGFloat(step) / CGFloat(fall)
                frames.append(rest + (peak - rest) * remaining * remaining)
            }
        }
        return frames
    }

    private func scheduleTicks() {
        let rate = cadence.fps(interactive: interactive, lowPower: ProcessInfo.processInfo.isLowPowerModeEnabled)
        let interval = 1.0 / Double(rate)
        guard ticker?.timeInterval != interval else { return }
        ticker?.invalidate()
        let clock = Timer(timeInterval: interval, repeats: true) { [weak self] timer in
            guard let self else { timer.invalidate(); return }
            self.tick()
        }
        clock.tolerance = interval * 0.20
        self.ticker = clock
        RunLoop.main.add(clock, forMode: .common)
    }

    private func tick() {
        let now = ProcessInfo.processInfo.systemUptime
        let elapsed = previousTick.map { now - $0 } ?? (ticker?.timeInterval ?? 1 / 30)
        previousTick = now
        let rise = SpectrumCadence.response(rising: true, elapsed: elapsed)
        let fall = SpectrumCadence.response(rising: false, elapsed: elapsed)
        let targets = targetHeights()
        var movement: CGFloat = 0
        for i in 0..<Self.barCount {
            let delta = targets[i] - heights[i]
            movement = max(movement, abs(delta))
            heights[i] += delta * (delta > 0 ? rise : fall)
        }
        let quiet = cadence.quiet
        cadence.sample(movement: movement, now: now)
        if quiet != cadence.quiet { scheduleTicks() }
        if movement > 0.0001 { apply() }
    }

    private func targetHeights() -> [CGFloat] {
        guard let meter else { return heights }
        return meter.read().map { Self.minScale + (1 - Self.minScale) * CGFloat(min(max($0, 0), 1)) }
    }

    private func apply(animated: Bool = false) {
        CATransaction.begin()
        CATransaction.setDisableActions(!animated)
        if animated { CATransaction.setAnimationDuration(0.25) }
        for (index, bar) in bars.enumerated() {
            let height = max(bar.bounds.width, bounds.height * heights[index])
            if abs(height - bar.bounds.height) >= 0.04 { bar.bounds.size.height = height }
        }
        CATransaction.commit()
    }
}

/// A battery glyph filled to the charge level.
struct BatteryGlyph: View {
    var percent: Int
    var color: Color

    var body: some View {
        HStack(spacing: 1) {
            ZStack(alignment: .leading) {
                RoundedRectangle(cornerRadius: 3.5, style: .continuous)
                    .strokeBorder(Color.white.opacity(0.4), lineWidth: 1)
                RoundedRectangle(cornerRadius: 2, style: .continuous)
                    .fill(color)
                    .frame(width: max(3, 19 * CGFloat(percent) / 100))
                    .padding(2)
            }
            .frame(width: 23, height: 11.5)
            RoundedRectangle(cornerRadius: 1)
                .fill(Color.white.opacity(0.4))
                .frame(width: 1.5, height: 4)
        }
    }
}

/// A level bar: volume in an alert, track position in the player.
struct LevelBar: View {
    var fraction: Double
    var height: CGFloat = 5

    var body: some View {
        GeometryReader { geometry in
            ZStack(alignment: .leading) {
                Capsule().fill(Palette.groove)
                Capsule().fill(Color.white)
                    .frame(width: max(height, geometry.size.width * min(max(fraction, 0), 1)))
            }
        }
        .frame(height: height)
    }
}

/// The timer's remaining time in orange digits.
struct CountdownText: View {
    let seconds: Int
    let running: Bool
    let size: CGFloat

    init(timer: CountdownTimer, size: CGFloat) {
        seconds = timer.seconds
        running = timer.isRunning
        self.size = size
    }

    var body: some View {
        Text(fmtClock(TimeInterval(seconds)))
            .font(.system(size: size, weight: .semibold, design: .rounded))
            .monospacedDigit()
            .foregroundStyle(running ? Palette.orange : Palette.orange.opacity(0.5))
            .contentTransition(.numericText(countsDown: true))
            .animation(.default, value: seconds)
    }
}

/// Spin a single small layer. This keeps the island's SwiftUI tree asleep
/// while an indeterminate download or a Codex turn runs in the background.
private struct RotatingArc: NSViewRepresentable {
    let color: Color
    let paused: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func makeNSView(context: Context) -> ArcLayerView { ArcLayerView() }
    func updateNSView(_ view: ArcLayerView, context: Context) {
        view.configure(color: NSColor(color), active: !paused && !reduceMotion)
    }
    static func dismantleNSView(_ view: ArcLayerView, coordinator: ()) { view.active = false }
}

private final class ArcLayerView: NSView {
    private let arc = CAShapeLayer()
    var active = false { didSet { if active != oldValue { refresh() } } }

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        arc.fillColor = nil
        arc.lineWidth = 2.5
        arc.lineCap = .round
        layer?.masksToBounds = false
        layer?.addSublayer(arc)
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }
    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        refresh()
    }
    override func layout() {
        super.layout()
        let radius = min(bounds.width, bounds.height) / 2
        let path = CGMutablePath()
        path.addArc(center: CGPoint(x: radius, y: radius), radius: radius, startAngle: .pi / 2, endAngle: 0, clockwise: true)
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        arc.bounds = CGRect(x: 0, y: 0, width: 2 * radius, height: 2 * radius)
        arc.position = CGPoint(x: bounds.midX, y: bounds.midY)
        arc.path = path
        CATransaction.commit()
    }

    func configure(color: NSColor, active: Bool) {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        arc.strokeColor = color.cgColor
        CATransaction.commit()
        self.active = active
    }

    private func refresh() {
        guard active && window != nil else { arc.removeAnimation(forKey: "rotation"); return }
        guard arc.animation(forKey: "rotation") == nil else { return }
        let spin = CABasicAnimation(keyPath: "transform.rotation.z")
        spin.fromValue = 0
        spin.toValue = -2 * Double.pi
        spin.duration = 1
        spin.repeatCount = .infinity
        spin.preferredFrameRateRange = CAFrameRateRange(minimum: 15, maximum: 24, preferred: 20)
        arc.add(spin, forKey: "rotation")
    }
}

/// A thin progress ring; without a fraction a quarter of it keeps turning.
struct ProgressRing: View {
    var fraction: Double?
    var color: Color
    /// Set in windows nobody sees, so the spinner doesn't redraw there.
    var paused = false

    var body: some View {
        ZStack {
            Circle().stroke(color.opacity(0.25), lineWidth: 2.5)
            if let fraction {
                arc(min(max(fraction, 0.02), 1))
            } else {
                RotatingArc(color: color, paused: paused)
            }
        }
    }

    private func arc(_ length: Double) -> some View {
        Circle()
            .trim(from: 0, to: length)
            .stroke(color, style: StrokeStyle(lineWidth: 2.5, lineCap: .round))
            .rotationEffect(.degrees(-90))
    }
}

/// The timer in a bubble: how much is left as a ring, with the minutes (the seconds in the last one) inside.
struct TimerRing: View {
    let seconds: Int
    let total: Int
    let running: Bool

    init(timer: CountdownTimer) {
        seconds = timer.seconds
        total = timer.total
        running = timer.isRunning
    }

    var body: some View {
        let left = seconds > 60 ? (seconds + 59) / 60 : seconds
        ProgressRing(fraction: total > 0 ? Double(seconds) / Double(total) : 0,
                     color: running ? Palette.orange : Palette.orange.opacity(0.5))
            .overlay(Text("\(left)")
                .font(.system(size: 9.5, weight: .bold, design: .rounded))
                .monospacedDigit()
                .foregroundStyle(Palette.orange))
    }
}
