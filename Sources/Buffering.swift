import SwiftUI

/// A highlight on the unplayed track. The white playhead never moves with it.
struct BufferingGlint: View {
    let fraction: Double
    let elapsed: TimeInterval

    struct Span {
        let start, width, beam, offset: CGFloat

        init(width total: CGFloat, height: CGFloat, fraction: Double, elapsed: TimeInterval) {
            // Match the minimum width of LevelBar's rounded playhead at time zero.
            start = min(total, max(height, total * fraction))
            width = total - start
            beam = min(width, 76)
            let phase = max(0, elapsed).truncatingRemainder(dividingBy: 1.5) / 1.5
            offset = (width + beam) * phase - beam
        }
    }

    var body: some View {
        GeometryReader { proxy in
            let s = Span(width: proxy.size.width, height: proxy.size.height, fraction: fraction, elapsed: elapsed)
            if s.width > 0 {
                LinearGradient(colors: [.clear, .white.opacity(0.63), .clear],
                               startPoint: .leading, endPoint: .trailing)
                    .frame(width: s.beam)
                    .offset(x: s.offset)
                    .frame(width: s.width, alignment: .leading)
                    .clipped()
                    .offset(x: s.start)
            }
        }
        .clipShape(Capsule())
        .accessibilityLabel(Text(L("Buffering")))
    }
}

/// A fixed artwork layer with three small animated holes. Core Animation moves
/// the mask directly, without rebuilding SwiftUI's view graph on every frame.
struct BufferingDots: NSViewRepresentable {
    let start: Date
    let image: NSImage?
    let color: NSColor
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func makeNSView(context: Context) -> DotLayerView { DotLayerView() }
    func updateNSView(_ view: DotLayerView, context: Context) {
        view.configure(start: start, image: image, color: color, reduceMotion: reduceMotion)
    }
}

final class DotLayerView: NSView {
    private let fill = CALayer()
    private let highlight = CALayer()
    private let mask = CALayer()
    private let dots = (0..<3).map { _ in CALayer() }
    private var animatedSince: Date?

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        layer?.addSublayer(fill)
        highlight.backgroundColor = NSColor.white.withAlphaComponent(0.08).cgColor
        fill.addSublayer(highlight)
        fill.mask = mask
        for dot in dots {
            dot.bounds = CGRect(x: 0, y: 0, width: 5, height: 5)
            dot.backgroundColor = NSColor.white.cgColor
            dot.cornerRadius = 2.5
            mask.addSublayer(dot)
        }
        setAccessibilityElement(true)
        setAccessibilityRole(.image)
        setAccessibilityLabel(L("Buffering"))
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    override func layout() {
        super.layout()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        fill.frame = bounds
        highlight.frame = fill.bounds
        mask.frame = fill.bounds
        for (index, dot) in dots.enumerated() {
            dot.position = CGPoint(x: bounds.midX + CGFloat(index - 1) * 7.5, y: bounds.midY)
        }
        CATransaction.commit()
    }

    func configure(start: Date, image: NSImage?, color: NSColor, reduceMotion: Bool) {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        defer { CATransaction.commit() }
        highlight.isHidden = image == nil
        fill.backgroundColor = color.cgColor
        fill.contents = image?.cgImage(forProposedRect: nil, context: nil, hints: nil)
        let target = reduceMotion ? nil : start
        guard animatedSince != target else { return }
        animatedSince = target
        for (index, dot) in dots.enumerated() {
            dot.removeAnimation(forKey: "pulse")
            guard !reduceMotion else { continue }
            let y = CAKeyframeAnimation(keyPath: "transform.translation.y")
            y.values = [-1.5, 2.0, -1.5, -1.5]
            y.keyTimes = [0, 0.25, 0.5, 1]
            y.timingFunctions = Array(repeating: CAMediaTimingFunction(name: .easeInEaseOut), count: 3)
            let alpha = CAKeyframeAnimation(keyPath: "opacity")
            alpha.values = [0.76, 1.0, 0.76, 0.76]
            alpha.keyTimes = y.keyTimes
            let loop = CAAnimationGroup()
            y.duration = 1.1
            alpha.duration = 1.1
            loop.duration = 1.1
            loop.animations = [y, alpha]
            loop.repeatCount = .infinity
            loop.preferredFrameRateRange = CAFrameRateRange(minimum: 20, maximum: 30, preferred: 30)
            loop.timeOffset = (max(0, -start.timeIntervalSinceNow) + 1.1 - Double(index) * 0.14)
                .truncatingRemainder(dividingBy: 1.1)
            dot.add(loop, forKey: "pulse")
        }
    }
}
