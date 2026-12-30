import SwiftUI

private func ease(_ t: Double) -> Double {
    let x = min(1, max(0, t))
    return x * x * (3 - 2 * x)
}

/// Match the focus study. The old cover stays opaque under the arriving one
/// so there is no black frame at the midpoint.
struct CoverMotion {
    static let duration = 0.92
    let progress: Double
    init(_ elapsed: TimeInterval) { progress = min(1, max(0, elapsed / Self.duration)) }
    var mix: Double { ease((progress - 0.25) / 0.53) }
    var blur: CGFloat { 3.1 * sin(.pi * ease(progress)) }
    var outgoingScale: CGFloat { 1 + 0.25 * ease(progress) }
    var incomingScale: CGFloat { 1 + 0.25 * (1 - ease(progress)) }

    // One moving crop for both images, including switches between album art and video.
    func bounds(from old: CGSize?, to new: CGSize?, side: CGFloat) -> CGSize {
        func fit(_ size: CGSize?) -> CGSize {
            guard let size, size.width > 0, size.height > 0 else { return CGSize(width: side, height: side) }
            let factor = side / max(size.width, size.height)
            return CGSize(width: factor * size.width, height: factor * size.height)
        }
        let a = fit(old), b = fit(new)
        return CGSize(width: a.width + (b.width - a.width) * mix,
                      height: a.height + (b.height - a.height) * mix)
    }
}

/// Let the renderer interpolate zoom, focus and crop. SwiftUI only needs
/// the start and midpoint of a transition, not a fresh view every frame.
private struct CoverBlend: View {
    let old: NSImage?
    let new: NSImage?
    let side: CGFloat
    @State private var started = false
    @State private var soft = false

    var body: some View {
        let d = CoverMotion.duration
        let end = CoverMotion(started ? d : 0)
        let radius = soft ? CoverMotion(d / 2).blur * side / 56 : 0
        let crop = end.bounds(from: old?.size, to: new?.size, side: side)
        ZStack {
            ArtworkFace(image: old, bounds: crop, scale: end.outgoingScale, radius: radius)
            ArtworkFace(image: new, bounds: crop, scale: end.incomingScale, radius: radius)
                .opacity(end.mix)
        }
        .animation(.easeInOut(duration: d * 0.53).delay(d * 0.25), value: started)
        .task {
            started = true
            soft = true
            try? await Task.sleep(for: .seconds(d / 2))
            guard !Task.isCancelled else { return }
            soft = false
        }
    }
}

struct ArtworkView: View {
    var image: NSImage?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var previous: NSImage?
    @State private var start: Date?

    var body: some View {
        GeometryReader { geometry in
            let side = min(geometry.size.width, geometry.size.height)
            ZStack {
                if let start, !reduceMotion {
                    CoverBlend(old: previous, new: image, side: side)
                        .id(start)
                } else {
                    ArtworkFace(image: image, bounds: CoverMotion(1).bounds(from: nil, to: image?.size, side: side))
                }
            }
            .frame(width: side, height: side)
        }
        .onChange(of: image) { old, new in
            guard !reduceMotion else { previous = nil; start = nil; return }
            // A player may briefly report no URL. Keep the sharper face if
            // the decoded image arrives before that handoff has finished.
            if start.map({ CoverMotion(-$0.timeIntervalSinceNow).mix >= 0.5 }) ?? true {
                previous = old
            }
            start = Date()
        }
        .task(id: start) {
            guard let stamp = start else { return }
            try? await Task.sleep(for: .seconds(CoverMotion.duration))
            guard !Task.isCancelled, stamp == start else { return }
            start = nil
            previous = nil
        }
    }
}

private struct CaptionFocus: ViewModifier {
    var hidden: Bool
    func body(content: Content) -> some View {
        content.opacity(hidden ? 0 : 1).blur(radius: hidden ? 2.6 : 0)
    }
}

struct FocusCaption: View {
    let text: String
    var delay: Double = 0
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let focus = AnyTransition.modifier(active: CaptionFocus(hidden: true), identity: CaptionFocus(hidden: false))
        ZStack(alignment: .leading) {
            Text(text).id(text)
                .transition(.asymmetric(
                    insertion: focus.animation(.easeOut(duration: 0.28).delay(0.21 + delay)),
                    removal: focus.animation(.easeIn(duration: 0.24).delay(delay))))
        }
        .animation(reduceMotion ? nil : .linear(duration: 0.55 + delay), value: text)
    }
}

struct TimerDetail: View {
    static let height: CGFloat = 74
    @ObservedObject var model: IslandModel
    let hero: Namespace.ID
    private var timer: CountdownTimer { model.timer }

    var body: some View {
        HStack(spacing: 12) {
            ProgressRing(fraction: Double(timer.seconds) / Double(max(1, timer.total)),
                         color: timer.isRunning ? Palette.orange : Palette.orange.opacity(0.55))
                .overlay {
                    Image(systemName: "timer")
                        .font(.system(size: 22, weight: .medium))
                        .foregroundStyle(Palette.orange)
                }
                .padding(3)
                .matchedGeometryEffect(id: "activitySymbol", in: hero)
                .frame(width: 56, height: 56)
            VStack(alignment: .leading, spacing: 1) {
                CountdownText(timer: timer, size: 33)
                    .lineLimit(1).minimumScaleFactor(0.68)
                Text(timer.isRunning ? L("Timer") : L("Paused"))
                    .font(.system(size: 13, weight: .medium))
                    .foregroundStyle(Palette.secondary)
            }
            Spacer(minLength: 0)
            if model.showsMusic {
                Button { model.selectExpanded(.music) } label: {
                    HStack(spacing: 4) {
                        Image(systemName: "music.note")
                        Text(L("Music"))
                    }
                    .font(.system(size: 12, weight: .medium))
                    .foregroundStyle(.white)
                    .padding(.horizontal, 10).frame(height: 28)
                    .background(Palette.chip, in: Capsule())
                }
                .fixedSize()
                .buttonStyle(IslandButtonStyle())
            }
        }
        .padding(.top, 8)
        .frame(height: Self.height, alignment: .top)
    }
}

/// A pair of mirrored streaks with a shared origin. Their leading edges
/// start at the centre and their tails leave the island completely.
struct ChargeGlint: View {
    static let height: CGFloat = 4.5
    static let duration = 0.74
    @State private var out = false

    static func origin(halfWidth: CGFloat, progress: CGFloat) -> CGFloat {
        let t = min(1, max(0, progress))
        return halfWidth * (-0.88 + 1.92 * t)
    }

    var body: some View {
        HStack(spacing: 0) {
            beam.scaleEffect(x: -1, y: 1)
            beam
        }
        .frame(height: Self.height)
        .allowsHitTesting(false)
        .accessibilityHidden(true)
        .onAppear {
            withAnimation(.timingCurve(0.35, 0.02, 0.44, 0.96, duration: 0.62).delay(0.09)) {
                out = true
            }
        }
    }

    private var beam: some View {
        GeometryReader { box in
            let width = box.size.width
            let green = Color(red: 0.1, green: 0.96, blue: 0.46)
            LinearGradient(stops: [
                .init(color: .clear, location: 0),
                .init(color: green.opacity(0.30), location: 0.32),
                .init(color: green, location: 0.68),
                .init(color: Color(red: 0.72, green: 1, blue: 0.83), location: 0.8),
                .init(color: .clear, location: 1)
            ], startPoint: .leading, endPoint: .trailing)
            .frame(width: width * 0.88)
            .mask {
                LinearGradient(colors: [.clear, .white.opacity(0.32), .white, .white.opacity(0.38), .clear],
                               startPoint: .top, endPoint: .bottom)
            }
            .offset(x: Self.origin(halfWidth: width, progress: out ? 1 : 0))
        }
        .clipped()
    }
}

/// Motion is confined to the artwork, including on a wide video thumbnail.
final class ArtworkHover: ObservableObject {
    @Published private(set) var direction: CGPoint?

    // Follow the same pointer samples as menu routing. Only the artwork
    // subscribes, so moving over the cover never invalidates the whole player.
    func update(_ point: CGPoint?, in rect: CGRect = .zero) {
        var next: CGPoint?
        if let point, rect.contains(point), rect.width > 0, rect.height > 0 {
            next = CGPoint(x: 2 * (point.x - rect.midX) / rect.width,
                           y: 2 * (point.y - rect.midY) / rect.height)
        }
        if next != direction { direction = next }
    }
}

struct TiltingArtwork: View {
    let image: NSImage?
    let side: CGFloat
    @ObservedObject var hover: ArtworkHover
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let active = !reduceMotion && image != nil && hover.direction != nil
        let vector = active ? hover.direction ?? .zero : .zero
        let size = CoverMotion(1).bounds(from: nil, to: image?.size, side: side)
        ArtworkView(image: image)
            .frame(width: side, height: side)
            .overlay {
                if active {
                    RoundedRectangle(cornerRadius: min(size.width, size.height) * 0.24, style: .continuous)
                        .fill(RadialGradient(colors: [.white.opacity(0.20), .clear],
                                             center: UnitPoint(x: 0.5 + vector.x * 0.55,
                                                               y: 0.5 + vector.y * 0.55),
                                             startRadius: 0, endRadius: side * 0.64))
                        .frame(width: size.width, height: size.height)
                        .allowsHitTesting(false)
                        .transition(.opacity)
                }
            }
            .rotation3DEffect(.degrees(-11 * vector.y), axis: (1, 0, 0), perspective: 0.65)
            .rotation3DEffect(.degrees(11 * vector.x), axis: (0, 1, 0), perspective: 0.65)
            .scaleEffect(active ? 1.08 : 1)
            .offset(x: 2.6 * vector.x, y: 2.6 * vector.y)
            .animation(reduceMotion ? nil : .spring(response: active ? 0.17 : 0.29, dampingFraction: 0.85),
                       value: hover.direction)
            .contentShape(Rectangle())
    }
}

/// A single warm reflection follows the lower rim. Nothing crosses the camera.
struct TimerSweep: View {
    let shape: NotchShape
    @State private var moved = false

    var body: some View {
        GeometryReader { box in
            let width = box.size.width
            LinearGradient(colors: [.clear, Palette.orange.opacity(0.26), Palette.orange,
                                    Color(red: 1, green: 0.83, blue: 0.45), .clear],
                           startPoint: .leading, endPoint: .trailing)
                .frame(width: width * 0.65, height: box.size.height)
                .offset(x: moved ? width : -width * 0.65)
                .frame(width: width, alignment: .leading)
                .mask {
                    shape.stroke(.white, lineWidth: 4)
                        .mask(LinearGradient(colors: [.clear, .white, .white], startPoint: .top, endPoint: .bottom))
                }
                .clipShape(shape)
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
        .onAppear {
            withAnimation(.easeInOut(duration: 1.22).delay(0.14)) { moved = true }
        }
    }
}

/// One open path. The ends of the circle unfold into the ends of the tick.
struct DownloadTick: Shape {
    var amount: CGFloat
    var animatableData: CGFloat {
        get { amount }
        set { amount = newValue }
    }

    static func point(_ u: CGFloat, amount: CGFloat) -> CGPoint {
        let theta = CGFloat.pi * (1.03 - u * 1.98)
        let circle = CGPoint(x: 0.5 + 0.41 * cos(theta), y: 0.5 + 0.41 * sin(theta))
        let mark = u < 0.375 ? CGPoint(x: 0.12 + u * 0.72, y: 0.51 + u * 0.72)
            : CGPoint(x: 0.39 + (u - 0.375) * 0.8, y: 0.78 - (u - 0.375) * 0.912)
        let t = min(1, max(0, amount))
        return CGPoint(x: circle.x + t * (mark.x - circle.x), y: circle.y + t * (mark.y - circle.y))
    }

    func path(in rect: CGRect) -> Path {
        var path = Path()
        for i in 0...48 {
            let v = Self.point(CGFloat(i) / 48, amount: amount)
            let p = CGPoint(x: rect.minX + v.x * rect.width, y: rect.minY + v.y * rect.height)
            if i == 0 { path.move(to: p) } else { path.addLine(to: p) }
        }
        return path
    }
}

struct DownloadSuccess: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var done = false

    var body: some View {
        DownloadTick(amount: done || reduceMotion ? 1 : 0)
            .stroke(Palette.blue, style: StrokeStyle(lineWidth: 2, lineCap: .round, lineJoin: .round))
            .frame(width: 16, height: 16)
            .accessibilityLabel(Text(L("Downloaded")))
            .onAppear {
                guard !reduceMotion else { return }
                withAnimation(.timingCurve(0.33, 0, 0.24, 1, duration: 0.46).delay(0.18)) { done = true }
            }
            .transition(.opacity)
    }
}
