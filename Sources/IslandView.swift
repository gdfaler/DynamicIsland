import SwiftUI

/// The whole island: the black shape pinned to the top edge of the window, and its content.
struct IslandView: View {
    @ObservedObject var model: IslandModel

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    // A diffuse neutral shadow darkens light menu bars and separates black from black.
    // Draw it behind the solid silhouette, so only the background picks up the tint.
    private static let ambient = Color(white: 0.27).opacity(0.34)

    /// Centring a scaled island in its window can land on half a pixel, which blurs the text — nudge it onto a whole one.
    private func pixelSnap(_ layout: IslandLayout) -> CGFloat {
        let offset = (model.canvasWidth - layout.width * model.scale) / 2
        return offset.rounded() - offset
    }

    @Namespace private var hero

    var body: some View {
        let layout = model.layout
        let visibility = model.visibility
        let reveal = model.menuReveal(for: layout)
        ZStack(alignment: .top) {
            island(layout, reveal: reveal)
            if let bubble = model.bubble {
                BubbleView(model: model, activity: bubble, merge: reveal.bubble, corner: layout.bottomRadius)
                    .id(bubble)
                    .offset(x: -(layout.width - model.notch.width) * reveal.right / 2)
                    .allowsHitTesting(reveal.bubble == 0)
                    .accessibilityHidden(reveal.bubble == 1)
                    .transition(.scale(scale: 0.72).combined(with: .opacity)
                        .combined(with: .offset(x: -model.bubbleSize * 0.65)))
                    .padding(.top, 2)
                    // Give the button real layout space, including on a scaled display.
                    .frame(width: layout.width + 2 * (IslandModel.bubbleGap + model.bubbleSize), alignment: .trailing)
            }
        }
        .opacity(visibility)
        .scaleEffect(x: 0.82 + 0.18 * visibility, y: 0.6 + 0.4 * visibility, anchor: .top)
        .animation(Motion.presence, value: visibility)
        .scaleEffect(model.scale, anchor: .top)
        .offset(x: pixelSnap(layout))
        .animation(layout.isExpanded ? Motion.open : Motion.close, value: layout.isExpanded)
        .animation(Motion.hover, value: model.overBubble)
        .animation(Motion.hover, value: model.isHovering)
        .animation(layout.isExpanded ? Motion.panel : Motion.resize, value: layout)
        .animation(Motion.resize, value: model.bubble)
        .animation(Motion.resize, value: model.alert?.slot)
        .animation(Motion.resize, value: model.primaryActivity)
        // A damped, retargetable response for both slow reversals and fast mouse events.
        .animation(.interactiveSpring(response: model.exposesMenuBar ? 0.115 : 0.19,
                                      dampingFraction: 1, blendDuration: 0), value: reveal)
        .transaction { transaction in
            if reduceMotion {
                transaction.animation = nil
                transaction.disablesAnimations = true
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .ignoresSafeArea()
        .environment(\.colorScheme, .dark)
        .environment(\.locale, model.settings.language.locale)
        .id(model.settings.language)
    }

    private func island(_ layout: IslandLayout, reveal: MenuBarReveal) -> some View {
        let visible = layout.menuInsets(reveal, notchWidth: model.notch.width)
        let shape = NotchShape(bottomRadius: layout.bottomRadius, topFillet: layout.topFillet)
        let flash = reduceMotion || !model.isShown || model.hiddenForVideo || model.exposesMenuBar || model.alert != nil || model.isFileTarget
            ? nil : model.powerFlash
        // Only the backing extends. The content, hit targets and menu buttons
        // stay put. A real camera needs a few clear points directly below it.
        let sweeping = !reduceMotion && model.isShown && model.alert?.kind == .timerDone && !model.isFileTarget
        let clearance: CGFloat = flash != nil ? ChargeGlint.height : (sweeping ? 3 : 0)
        let lift: CGFloat = !model.isVirtual && !layout.isExpanded ? clearance : 0
        let flashY = layout.isExpanded ? model.notch.height
            : layout.height + lift - ChargeGlint.height
        return ZStack(alignment: .top) {
            switch model.presentation {
            case .fileDrop:
                ShelfDropPrompt(notchHeight: model.notch.height).transition(.islandContent)
            case .expanded:
                ExpandedView(model: model, hero: hero).transition(.islandContent)
            case .alert(let alert):
                AlertRow(alert: alert, height: model.notch.height, visible: model.isShown,
                         reveal: reveal)
                    .id(alert.slot)
                    .transition(.islandContent)
            case .compact:
                CompactRow(model: model, activity: model.primaryActivity, hero: hero, reveal: reveal)
                    .id(model.primaryActivity)
                    .transition(.islandContent)
            case .idle:
                EmptyView()
            }
        }
        .frame(width: visible.width, height: layout.height, alignment: .top)
        .clipShape(shape)
        .background {
            // One opaque backing and one exterior shadow. Neither shape casts onto the other.
            ZStack(alignment: .topTrailing) {
                shape.fill(.black)
                    .shadow(color: layout.isExpanded ? .black.opacity(0.4) : .clear, radius: 12, y: 6)
                    .frame(height: layout.height + lift)
                    .overlay(alignment: .top) {
                        if sweeping {
                            TimerSweep(shape: shape)
                        } else if let flash {
                            ChargeGlint()
                                .id(flash)
                                .offset(y: flashY)
                                .frame(maxHeight: .infinity, alignment: .top)
                                .clipShape(shape)
                                .transition(.identity)
                        }
                    }
                    .frame(height: layout.height, alignment: .top)
                    .animation(.easeInOut(duration: lift > 0 ? 0.12 : 0.18), value: lift)
                if model.bubble != nil {
                    BubbleSurface(progress: reveal.bubble, size: model.bubbleSize,
                                  corner: layout.bottomRadius, virtual: model.isVirtual)
                        .frame(width: model.bubbleSize, height: model.bubbleSize)
                        .scaleEffect(model.overBubble ? 1.06 : 1)
                        .transition(.scale(scale: 0.72).combined(with: .opacity)
                            .combined(with: .offset(x: -model.bubbleSize * 0.65)))
                        .offset(x: IslandModel.bubbleGap + model.bubbleSize, y: 2)
                }
            }
            .compositingGroup()
            .shadow(color: model.isVirtual && !layout.isExpanded ? Self.ambient : .clear, radius: 2.7, y: 1)
            .allowsHitTesting(false)
        }
        .contentShape(Rectangle())
        .onTapGesture { model.tapped() }
        .onLongPressGesture(minimumDuration: 0.4) { model.userExpand() }
        .offset(x: visible.offset)
        .frame(width: layout.width)
    }
}

/// The disk slides into the island without changing size. A small circle rolling
/// along the two outlines gives a smooth, tangent join on each side of the neck.
struct BubbleDrop {
    let size: CGFloat
    let gap: CGFloat
    let corner: CGFloat
    let progress: CGFloat

    var iconOffset: CGFloat { -(size + gap) * progress }

    // Diffuse the symbol's actual colors once it reaches the island, across the whole
    // symbol at once. This avoids a straight dark band moving across the icon.
    var diffusion: CGFloat {
        let t = min(1, max(0, (progress - 0.25) / 0.54))
        return t * t * (3 - 2 * t)
    }

    func path() -> Path {
        guard progress < 1 else { return Path() }
        let r = size / 2
        let x = gap + r + iconOffset
        let disk = CGRect(x: x - r, y: -r, width: size, height: size)
        guard progress > 0 else { return Path(ellipseIn: disk) }

        // The side wall is x = 0. Leave room at the top as the disk crosses it.
        let k = 1.35 + 0.95 * min(1, max(0, x / r))
        let reach = r + k
        let h = sqrt(max(0, reach * reach - (x - k) * (x - k)))
        guard h > k else { return Path(ellipseIn: disk) }

        let upper = CGPoint(x: k, y: -h)
        // Widen the lower fillet after contact. By mid-merge the two bases
        // share a long, almost flat tangent instead of retaining a second dimple.
        let join = min(1, max(0, (progress - 0.055) / 0.46))
        let blend = k + 7 * r * join * join
        let lowerReach = r + blend
        let lowerHeight = sqrt(max(0, lowerReach * lowerReach - (x - blend) * (x - blend)))
        var lower = CGPoint(x: blend, y: lowerHeight)
        var end = -CGFloat.pi
        // Near the bottom, touch the actual rounded corner instead of a vertical wall.
        let b = r + 2 - corner
        if lowerHeight > b {
            let dx = x + corner
            let d = hypot(dx, b)
            let outer = corner + blend
            let along = (outer * outer - lowerReach * lowerReach + d * d) / (2 * d)
            let across = sqrt(max(0, outer * outer - along * along))
            lower = CGPoint(x: -corner + (along * dx + across * b) / d,
                            y: b + (across * dx - along * b) / d)
            end = atan2(b - lower.y, -corner - lower.x)
        }
        let t = atan2(upper.y, upper.x - x)
        let u = atan2(lower.y, lower.x - x)
        var path = Path()
        path.addArc(center: upper, radius: k, startAngle: .radians(.pi),
                    endAngle: .radians(t + .pi), clockwise: true)
        path.addArc(center: CGPoint(x: x, y: 0), radius: r, startAngle: .radians(t),
                    endAngle: .radians(u), clockwise: false)
        path.addArc(center: lower, radius: blend, startAngle: .radians(u - .pi),
                    endAngle: .radians(end), clockwise: true)
        // Overlap the front surface so rounding cannot open a seam.
        path.addLine(to: CGPoint(x: -corner, y: b))
        path.addLine(to: CGPoint(x: -corner, y: upper.y))
        path.closeSubpath()
        return path
    }
}

/// Animate the true outline even when a single mouse event crosses the whole bubble.
private struct BubbleSurface: View, Animatable {
    var progress: CGFloat
    let size: CGFloat
    let corner: CGFloat
    let virtual: Bool
    var animatableData: CGFloat {
        get { progress }
        set { progress = newValue }
    }

    var body: some View {
        let p = min(1, max(0, progress))
        let drop = BubbleDrop(size: size, gap: IslandModel.bubbleGap, corner: corner, progress: p)
        let rim = drop.path().offsetBy(dx: -drop.gap, dy: size / 2)
        ZStack {
            rim.fill(.black)
            if virtual && p < 0.25 {
                Circle().fill(RadialGradient(colors: [Color(white: 0.15), .black],
                                             center: UnitPoint(x: 0.35, y: 0),
                                             startRadius: 0, endRadius: size * 0.72))
                    .opacity(1 - 4 * p)
                    .offset(x: drop.iconOffset)
            }
        }
    }
}

/// The icon and the background have separate layers so the visualizer stays in front of the fill.
private struct BubbleInk: AnimatableModifier {
    var progress: CGFloat
    let size: CGFloat
    let corner: CGFloat
    var animatableData: CGFloat {
        get { progress }
        set { progress = newValue }
    }

    func body(content: Content) -> some View {
        let drop = BubbleDrop(size: size, gap: IslandModel.bubbleGap, corner: corner,
                              progress: min(1, max(0, progress)))
        return content
            .blur(radius: size * 0.16 * drop.diffusion)
            .opacity(1 - drop.diffusion)
            .clipShape(Circle())
            .offset(x: drop.iconOffset)
    }
}

/// The second activity, detached from the island like on iPhone. Tapping it swaps the two.
struct BubbleView: View {
    @ObservedObject var model: IslandModel
    var activity: Activity
    var merge: CGFloat
    var corner: CGFloat
    private var covered: Bool { merge == 1 }

    var body: some View {
        Button { model.swapActivities() } label: {
            content
                .frame(width: model.bubbleSize, height: model.bubbleSize)
                .modifier(BubbleInk(progress: merge, size: model.bubbleSize, corner: corner))
                .contentShape(Rectangle())
                .scaleEffect(model.overBubble ? 1.06 : 1)
        }
        .buttonStyle(IslandButtonStyle())
    }

    @ViewBuilder private var content: some View {
        switch activity {
        case .shelf:
            Image(systemName: "tray.fill").font(.system(size: 13, weight: .medium)).foregroundStyle(Color.mint)
        case .codex:
            CodexGlyph(waiting: model.codex.status?.needsPermission == true, size: min(14, model.bubbleSize * 0.5))
        case .music:
            if model.isShown, !model.hiddenForVideo, !covered, let start = model.media.bufferingStart {
                BufferingDots(start: start, image: model.media.backdrop, color: model.media.accent)
                    .frame(width: 20, height: 15)
                    .scaleEffect(min(1, (model.bubbleSize - 6) / 20))
            } else {
                ArtworkView(image: model.media.artwork)
                    .frame(width: model.bubbleSize - 10, height: model.bubbleSize - 10)
            }
        case .timer:
            TimerRing(timer: model.timer)
                .padding(3.5)
        case .download:
            ProgressRing(fraction: model.downloads.state?.fraction, color: Palette.blue, paused: !model.isShown || model.hiddenForVideo || covered)
                .overlay(Image(systemName: "arrow.down").font(.system(size: 10, weight: .bold))
                    .foregroundStyle(Palette.blue))
                .padding(3.5)
        }
    }
}

/// A row the height of the notch: one element on each side of the cutout.
struct EarRow<Leading: View, Trailing: View>: View {
    var inset: CGFloat
    var height: CGFloat
    var reveal = MenuBarReveal()
    @ViewBuilder var leading: Leading
    @ViewBuilder var trailing: Trailing

    var body: some View {
        HStack(spacing: 0) {
            leading
                .scaleEffect(max(0.01, 1 - reveal.left), anchor: .leading)
                .opacity(1 - reveal.left)
                .offset(x: -inset * reveal.left)
            Spacer(minLength: 0)
            trailing
                .scaleEffect(max(0.01, 1 - reveal.right), anchor: .trailing)
                .opacity(1 - reveal.right)
                .offset(x: inset * reveal.right)
        }
        .padding(.horizontal, inset)
        .frame(maxWidth: .infinity)
        .frame(height: height)
    }
}

/// The collapsed island with the main activity: an icon on the left of the cutout, its state on the right.
struct CompactRow: View {
    @ObservedObject var model: IslandModel
    let activity: Activity?
    let hero: Namespace.ID
    var reveal = MenuBarReveal()

    var body: some View {
        // Leave four points beside the camera for the cover and bars at normal size.
        EarRow(inset: activity == .music ? 12 : 15, height: model.notch.height, reveal: reveal) {
            switch activity {
            case .shelf:
                Image(systemName: "tray.fill").font(.system(size: 14, weight: .medium)).foregroundStyle(Color.mint)
            case .codex:
                Text("Codex").font(.system(size: 12, weight: .semibold)).foregroundStyle(Color.mint)
            case .music:
                ArtworkView(image: model.media.artwork)
                    .matchedGeometryEffect(id: "activitySymbol", in: hero)
                    .frame(width: 20, height: 20)
            case .timer:
                Image(systemName: "timer")
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(Palette.orange)
                    .matchedGeometryEffect(id: "activitySymbol", in: hero)
            case .download:
                if let fraction = model.downloads.state?.fraction {
                    ProgressRing(fraction: fraction, color: Palette.blue).frame(width: 16, height: 16)
                } else {
                    Image(systemName: "arrow.down.circle.fill")
                        .font(.system(size: 15, weight: .semibold))
                        .foregroundStyle(Palette.blue)
                }
            case nil:
                EmptyView()
            }
        } trailing: {
            switch activity {
            case .shelf:
                Text("\(model.shelf.files.count)").monospacedDigit()
                    .font(.system(size: 13, weight: .semibold)).foregroundStyle(Color.mint)
            case .codex:
                if let status = model.codex.status {
                    HStack(spacing: 5) {
                        if status.count > 1 {
                            Text("\(status.count)").font(.system(size: 12, weight: .semibold)).monospacedDigit()
                        }
                        if status.needsPermission {
                            CodexGlyph(waiting: true)
                        } else {
                            ProgressRing(fraction: nil, color: .mint, paused: !model.isShown || model.hiddenForVideo || reveal.right == 1)
                                .frame(width: 14, height: 14)
                        }
                    }
                    .foregroundStyle(Color.mint)
                }
            case .music:
                if model.isShown, !model.hiddenForVideo, reveal.right < 1, !model.mutedBars, let start = model.media.bufferingStart {
                    BufferingDots(start: start, image: model.media.backdrop, color: model.media.accent)
                        .frame(width: 20, height: 15)
                } else {
                    EqualizerBars(meter: model.meter, color: model.media.accent, image: model.media.backdrop,
                                  isPlaying: model.isShown && !model.hiddenForVideo && reveal.right < 1 && model.media.track?.isAdvancing == true,
                                  muted: model.mutedBars, interactive: model.isHovering)
                        .frame(width: 20, height: 15)
                }
            case .timer:
                CountdownText(timer: model.timer, size: 13)
            case .download:
                if let percent = model.downloads.state?.percent {
                    Text("\(percent) %")
                        .font(.system(size: 12.5, weight: .semibold, design: .rounded))
                        .monospacedDigit()
                        .foregroundStyle(Palette.blue)
                } else {
                    ProgressRing(fraction: nil, color: Palette.blue, paused: !model.isShown || model.hiddenForVideo || reveal.right == 1)
                        .frame(width: 14, height: 14)
                }
            case nil:
                EmptyView()
            }
        }
    }
}

/// A brief alert for events such as a new audio device or a finished timer.
struct AlertRow: View {
    var alert: IslandAlert
    var height: CGFloat
    var visible = true
    var reveal = MenuBarReveal()
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        if let start = alert.connectionStart, visible, !reduceMotion {
            AirPodsEntrance(start: start) { motion in row(motion) }.id(start)
        } else {
            row(.settled)
        }
    }

    func row(_ motion: PodMotion) -> some View {
        EarRow(inset: 17, height: height, reveal: reveal) { leading(motion) } trailing: { trailing(motion) }
            .font(.system(size: 12.5, weight: .medium))
            .foregroundStyle(.white)
            .lineLimit(1)
    }

    @ViewBuilder private func leading(_ motion: PodMotion) -> some View {
        switch alert.kind {
        case .codexPermission, .codexDone:
            Text("Codex").foregroundStyle(Color.mint)
        case .lowBattery:
            Text(L("Low battery"))
        case .airPods(let name, let data):
            HStack(spacing: 6) {
                ConnectionGlyph(symbol: data.symbol, motion: motion)
                Text(name).truncationMode(.tail)
                    .opacity(motion.title)
                    .offset(x: (1 - motion.title) * 5)
            }
            .frame(width: alert.earWidth - 23, alignment: .leading)
        case .device(_, let symbol):
            Image(systemName: symbol).font(.system(size: 14, weight: .medium))
        case .timerDone:
            Image(systemName: "bell.fill")
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(Palette.orange)
        case .update:
            Image(systemName: "arrow.down.circle.fill")
                .font(.system(size: 14, weight: .semibold))
                .foregroundStyle(Palette.green)
        case .updating:
            Image(systemName: "arrow.triangle.2.circlepath")
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(Palette.green)
        case .downloaded(let name):
            DownloadSuccess().id(name)
        }
    }

    @ViewBuilder private func trailing(_ motion: PodMotion) -> some View {
        switch alert.kind {
        case .codexPermission:
            Text(L("Review request")).foregroundStyle(Palette.orange)
        case .codexDone:
            Label(L("Finished"), systemImage: "checkmark").foregroundStyle(Color.mint)
        case .lowBattery(let percent):
            battery(percent, percent <= 10 ? Palette.red : Palette.orange)
        case .airPods(_, let data):
            AirPodsLevels(data: data, motion: motion)
                .frame(width: alert.earWidth - 23, alignment: .trailing)
        case .device(let name, _):
            Text(name)
        case .timerDone:
            Text(L("Timer")).foregroundStyle(Palette.orange)
        case .update(let version):
            Text("v\(version)").foregroundStyle(Palette.green).monospacedDigit()
        case .updating(let percent):
            Text(percent.map { "\($0) %" } ?? L("Installing")).foregroundStyle(Palette.green).monospacedDigit()
        case .downloaded(let name):
            Text(name.isEmpty ? L("Downloaded") : name).truncationMode(.middle)
        }
    }

    private func battery(_ percent: Int, _ color: Color) -> some View {
        HStack(spacing: 5) {
            Text("\(percent) %").foregroundStyle(color).monospacedDigit()
            BatteryGlyph(percent: percent, color: color)
        }
    }
}

/// Keep the centre clear for the camera, even with three fully charged components.
private struct AirPodsLevels: View {
    let data: AirPods
    let motion: PodMotion

    var body: some View {
        ViewThatFits(in: .horizontal) {
            readings(spacing: 9).font(.system(size: 12, weight: .medium))
            readings(spacing: 4).font(.system(size: 11, weight: .medium)).tracking(-0.25)
        }
        .monospacedDigit()
    }

    private func readings(spacing: CGFloat) -> some View {
        HStack(spacing: spacing) {
            if let left = data.left {
                level(left, symbol: data.symbol == "airpodspro" ? "airpodpro.left" : "airpod.left",
                      label: L("Left AirPod"), order: 0)
            }
            if let right = data.right {
                level(right, symbol: data.symbol == "airpodspro" ? "airpodpro.right" : "airpod.right",
                      label: L("Right AirPod"), order: 1)
            }
            if data.left == nil && data.right == nil, let main = data.main {
                level(main, symbol: nil, label: L("Headphones"), order: 0)
            }
            if let chargingCase = data.chargingCase {
                level(chargingCase, symbol: data.symbol == "airpodspro" ?
                      "airpodspro.chargingcase.wireless.fill" : "airpods.chargingcase.fill",
                      label: L("Charging case"), order: 2)
            }
            if data.left == nil && data.right == nil && data.chargingCase == nil && data.main == nil {
                Label(L("Connected"), systemImage: "checkmark.circle.fill")
                    .foregroundStyle(Palette.green)
                    .opacity(motion.reveal(0))
            }
        }
        .fixedSize(horizontal: true, vertical: false)
    }

    private func level(_ value: Int, symbol: String?, label: String, order: Int) -> some View {
        let color = value <= 10 ? Palette.red : value <= 20 ? Palette.orange : Palette.green
        return HStack(spacing: 2) {
            if let symbol { Image(systemName: symbol) }
            else { BatteryGlyph(percent: value, color: color) }
            Text("\(value)%")
                .foregroundStyle(color)
        }
        .opacity(motion.reveal(order))
        .offset(y: motion.rise(order))
        .transition(.opacity.combined(with: .offset(y: 3)))
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text(label))
        .accessibilityValue(Text("\(value)%"))
    }
}
