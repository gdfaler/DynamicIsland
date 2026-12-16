import SwiftUI

/// A finite schedule: after the last frame the banner stays still until dismissal.
/// Late charge readings update the same view, keeping its original start date.
struct AirPodsEntrance<Content: View>: View {
    let start: Date
    @ViewBuilder let content: (PodMotion) -> Content

    var body: some View {
        TimelineView(.explicit((0...60).map { start.addingTimeInterval(Double($0) / 60) })) { context in
            content(PodMotion(elapsed: context.date.timeIntervalSince(start)))
        }
    }
}

struct PodMotion {
    let elapsed: TimeInterval
    static let settled = PodMotion(elapsed: 1)

    private func ease(_ start: Double, _ duration: Double) -> Double {
        let t = min(1, max(0, (elapsed - start) / duration))
        return t * t * (3 - 2 * t)
    }

    var lid: Double { ease(0.18, 0.20) }
    var exit: Double { ease(0.39, 0.25) }
    var title: Double { ease(0.21, 0.28) }
    var ripple: Double { ease(0.38, 0.54) }
    var spread: Double { ease(0.31, 0.25) }
    var recoil: Double { sin(.pi * ease(0.35, 0.46)) }

    func reveal(_ index: Int) -> Double { ease(0.32 + Double(index) * 0.095, 0.22) }
    func rise(_ index: Int) -> Double {
        let start = 0.32 + Double(index) * 0.095
        return 5 * (1 - reveal(index)) - 1.4 * sin(.pi * ease(start, 0.39))
    }
}

/// The lid pivots away, then each bud rises out of the case and settles independently.
struct ConnectionGlyph: View {
    let symbol: String
    let motion: PodMotion
    private var pro: Bool { symbol == "airpodspro" }

    var body: some View {
        ZStack {
            if motion.ripple > 0 && motion.ripple < 1 {
                Circle().stroke(Color.mint, lineWidth: 1.2 - 0.7 * motion.ripple)
                    .frame(width: 26, height: 26)
                    .opacity(0.52 * (1 - motion.ripple))
                    .scaleEffect(0.48 + motion.ripple * 0.52)
            }
            if symbol == "airpodsmax" {
                Image(systemName: symbol)
                    .font(.system(size: 16, weight: .medium))
                    .scaleEffect(0.66 + 0.34 * motion.lid + 0.15 * motion.recoil)
                    .rotationEffect(.degrees(-18 * (1 - motion.lid) + 7 * motion.recoil))
            } else {
                if motion.exit < 1 {
                    lid
                        .opacity(1 - motion.exit)
                        .offset(y: motion.exit * 8)
                }
                bud(left: true)
                bud(left: false)
                if motion.exit < 1 {
                    base
                        .opacity(1 - motion.exit)
                        .offset(y: motion.exit * 8)
                }
            }
        }
        .frame(width: 24, height: 24)
        .accessibilityHidden(true)
    }

    private var lid: some View {
        UnevenRoundedRectangle(topLeadingRadius: 6, bottomLeadingRadius: 1,
                               bottomTrailingRadius: 1, topTrailingRadius: 6)
            .fill(LinearGradient(colors: [.white, Color(white: 0.82)], startPoint: .top, endPoint: .bottom))
            .frame(width: 20, height: 6)
            .rotation3DEffect(.degrees(-112 * motion.lid), axis: (x: 1, y: 0, z: 0), anchor: .bottom)
            .offset(y: -5)
    }

    private var base: some View {
        UnevenRoundedRectangle(topLeadingRadius: 1, bottomLeadingRadius: 6,
                               bottomTrailingRadius: 6, topTrailingRadius: 1)
            .fill(LinearGradient(colors: [.white, Color(white: 0.82)], startPoint: .top, endPoint: .bottom))
            .frame(width: 20, height: 9)
            .overlay {
                Circle().fill(Color(red: 0, green: 0.68, blue: 0.25))
                    .frame(width: 2.1, height: 2.1).offset(y: -1)
            }
            .offset(y: 3.5)
    }

    private func bud(left: Bool) -> some View {
        let direction: Double = left ? -1 : 1
        let side = left ? "left" : "right"
        let pulse = motion.recoil
        return Image(systemName: (pro ? "airpodpro." : "airpod.") + side)
            .font(.system(size: 15, weight: .medium))
            .scaleEffect(0.58 + 0.42 * motion.spread)
            .rotationEffect(.degrees(direction * 19 * pulse))
            .offset(x: direction * (3.2 + 2.0 * motion.spread + 2.4 * pulse),
                    y: 3.8 * (1 - motion.spread) - (left ? 3.5 : 2.4) * pulse)
            .opacity(motion.lid)
    }
}
