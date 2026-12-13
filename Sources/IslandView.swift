import SwiftUI

/// The whole island: the black shape pinned to the top edge of the window, and its content.
struct IslandView: View {
    @ObservedObject var model: IslandModel

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    // A diffuse neutral shadow darkens light menu bars and separates black from black.
    // Draw it behind the solid silhouette, so only the background picks up the tint.
    fileprivate static let ambient = Color(white: 0.27).opacity(0.34)

    /// Centring a scaled island in its window can land on half a pixel, which blurs the text — nudge it onto a whole one.
    private func pixelSnap(_ layout: IslandLayout) -> CGFloat {
        let offset = (model.canvasWidth - layout.width * model.scale) / 2
        return offset.rounded() - offset
    }

    var body: some View {
        let layout = model.layout
        let visibility = model.visibility
        ZStack(alignment: .top) {
            island(layout)
            if let bubble = model.bubble {
                BubbleView(model: model, activity: bubble)
                    .id(bubble)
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
        .animation(Motion.resize, value: layout)
        .animation(Motion.resize, value: model.bubble)
        .animation(Motion.resize, value: model.alert?.slot)
        .animation(Motion.resize, value: model.primaryActivity)
        .transaction { transaction in
            if reduceMotion {
                transaction.animation = nil
                transaction.disablesAnimations = true
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .ignoresSafeArea()
        .environment(\.colorScheme, .dark)
    }

    private func island(_ layout: IslandLayout) -> some View {
        let shape = NotchShape(bottomRadius: layout.bottomRadius, topFillet: layout.topFillet)
        return ZStack(alignment: .top) {
            switch model.presentation {
            case .fileDrop:
                ShelfDropPrompt(notchHeight: model.notch.height).transition(.islandContent)
            case .expanded:
                ExpandedView(model: model).transition(.islandContent)
            case .alert(let alert):
                AlertRow(alert: alert, height: model.notch.height)
                    .id(alert.slot)
                    .transition(.islandContent)
            case .compact:
                CompactRow(model: model, activity: model.primaryActivity)
                    .id(model.primaryActivity)
                    .transition(.islandContent)
            case .idle:
                EmptyView()
            }
        }
        .frame(width: layout.width, height: layout.height, alignment: .top)
        .clipShape(shape)
        .background {
            shape.fill(.black)
                .shadow(color: model.isVirtual && !layout.isExpanded ? Self.ambient : .clear, radius: 2.7, y: 1)
        }
        .shadow(color: .black.opacity(layout.isExpanded ? 0.4 : 0), radius: 12, y: 6)
        .contentShape(Rectangle())
        .onTapGesture { model.tapped() }
        .onLongPressGesture(minimumDuration: 0.4) { model.userExpand() }
    }
}

/// The second activity, detached from the island like on iPhone. Tapping it swaps the two.
struct BubbleView: View {
    @ObservedObject var model: IslandModel
    var activity: Activity

    var body: some View {
        Button { model.swapActivities() } label: {
            ZStack {
                if model.isVirtual {
                    Circle()
                        .fill(RadialGradient(colors: [Color(white: 0.15), .black],
                                             center: UnitPoint(x: 0.35, y: 0),
                                             startRadius: 0, endRadius: model.bubbleSize * 0.72))
                        .shadow(color: IslandView.ambient, radius: 2.7, y: 1)
                } else {
                    Circle().fill(.black)
                }
                content
            }
            .frame(width: model.bubbleSize, height: model.bubbleSize)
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
            ArtworkView(image: model.media.artwork, size: model.bubbleSize - 10)
        case .timer:
            TimerRing(timer: model.timer)
                .padding(3.5)
        case .download:
            ProgressRing(fraction: model.downloads.state?.fraction, color: Palette.blue, paused: !model.isShown)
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
    @ViewBuilder var leading: Leading
    @ViewBuilder var trailing: Trailing

    var body: some View {
        HStack(spacing: 0) {
            leading
            Spacer(minLength: 0)
            trailing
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

    var body: some View {
        EarRow(inset: 15, height: model.notch.height) {
            switch activity {
            case .shelf:
                Image(systemName: "tray.fill").font(.system(size: 14, weight: .medium)).foregroundStyle(Color.mint)
            case .codex:
                Text("Codex").font(.system(size: 12, weight: .semibold)).foregroundStyle(Color.mint)
            case .music:
                ArtworkView(image: model.media.artwork, size: 20)
            case .timer:
                Image(systemName: "timer")
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(Palette.orange)
            case .download:
                Image(systemName: "arrow.down.circle.fill")
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(Palette.blue)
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
                            ProgressRing(fraction: nil, color: .mint, paused: !model.isShown)
                                .frame(width: 14, height: 14)
                        }
                    }
                    .foregroundStyle(Color.mint)
                }
            case .music:
                EqualizerBars(meter: model.meter, color: model.media.accent, image: model.media.backdrop,
                              isPlaying: model.isShown && model.media.track?.isAdvancing == true)
                    .frame(width: 20, height: 15)
            case .timer:
                CountdownText(timer: model.timer, size: 13)
            case .download:
                if let percent = model.downloads.state?.percent {
                    Text("\(percent) %")
                        .font(.system(size: 12.5, weight: .semibold, design: .rounded))
                        .monospacedDigit()
                        .foregroundStyle(Palette.blue)
                } else {
                    ProgressRing(fraction: nil, color: Palette.blue, paused: !model.isShown)
                        .frame(width: 14, height: 14)
                }
            case nil:
                EmptyView()
            }
        }
    }
}

/// A brief alert: charging, volume, a new audio device, or a finished timer.
struct AlertRow: View {
    var alert: IslandAlert
    var height: CGFloat

    var body: some View {
        EarRow(inset: 17, height: height) { leading } trailing: { trailing }
            .font(.system(size: 12.5, weight: .medium))
            .foregroundStyle(.white)
            .lineLimit(1)
    }

    @ViewBuilder private var leading: some View {
        switch alert.kind {
        case .codexPermission, .codexDone:
            Text("Codex").foregroundStyle(Color.mint)
        case .charging:
            Text(L("Charging"))
        case .lowBattery:
            Text(L("Low battery"))
        case .volume(let level, let muted):
            Image(systemName: muted ? "speaker.slash.fill" : level < 0.34 ? "speaker.wave.1.fill"
                    : level < 0.67 ? "speaker.wave.2.fill" : "speaker.wave.3.fill")
                .font(.system(size: 13, weight: .semibold))
                .frame(width: 22, alignment: .leading)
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
        case .downloaded:
            Image(systemName: "checkmark.circle.fill")
                .font(.system(size: 14, weight: .semibold))
                .foregroundStyle(Palette.blue)
        }
    }

    @ViewBuilder private var trailing: some View {
        switch alert.kind {
        case .codexPermission:
            Text(L("Review request")).foregroundStyle(Palette.orange)
        case .codexDone:
            Label(L("Finished"), systemImage: "checkmark").foregroundStyle(Color.mint)
        case .charging(let percent):
            battery(percent, Palette.green)
        case .lowBattery(let percent):
            battery(percent, percent <= 10 ? Palette.red : Palette.orange)
        case .volume(let level, let muted):
            LevelBar(fraction: muted ? 0 : level)
                .frame(width: 46)
                .animation(.spring(response: 0.25, dampingFraction: 0.9), value: level)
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
