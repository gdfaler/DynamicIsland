import SwiftUI

/// The expanded island: a status strip beside the notch, the player or clock below it, and the timer at the bottom.
struct ExpandedView: View {
    @ObservedObject var model: IslandModel
    let hero: Namespace.ID

    var body: some View {
        VStack(spacing: 0) {
            StatusStrip(model: model)
            if model.showsShelf {
                ShelfPanel(shelf: model.shelf)
                    .transition(.islandContent)
            }
            if model.showsTimerDetail {
                TimerDetail(model: model, hero: hero)
                    .transition(.activitySwap)
            } else if model.showsMusic, let track = model.media.track {
                MusicPanel(model: model, track: track, hero: hero)
                    .transition(.activitySwap)
            } else {
                ClockPanel(hint: model.allows(.music) ? model.media.setupHint?.text : nil)
                    .transition(.activitySwap)
            }
            if model.showsCodexPanel {
                CodexPanel(status: model.codexPanelStatus)
            }
            if model.showsDownloads {
                if let download = model.downloads.state {
                    DownloadPanel(download: download)
                        .transition(.islandContent)
                } else if case .downloaded(let name) = model.alert?.kind {
                    HStack(spacing: 8) {
                        DownloadSuccess().id(name)
                        Text(name.isEmpty ? L("Downloaded") : name)
                            .lineLimit(1).truncationMode(.middle).font(.system(size: 12, weight: .medium))
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .frame(height: DownloadPanel.height)
                    .transition(.opacity)
                }
            }
            if model.allows(.timer) { TimerPanel(model: model) }
        }
        .padding(.horizontal, 20)
        .frame(width: model.panelWidth, height: model.expandedHeight, alignment: .top)
    }
}

/// The strip at notch level: the music source on the left, output selection and battery on the right.
struct StatusStrip: View {
    @ObservedObject var model: IslandModel

    var body: some View {
        // The notch itself covers the middle of the strip, so the content is pushed to the edges.
        HStack(spacing: 0) {
            HStack(spacing: 5) {
                if model.allows(.music) && (model.showsMusic || model.media.pinnedID != nil) {
                    PlayerPicker(model: model, compact: model.pendingUpdate != nil)
                }
                if let version = model.pendingUpdate {
                    Button { model.openUpdate?() } label: {
                        HStack(spacing: 4) {
                            Image(systemName: "arrow.down.circle.fill")
                            Text("v\(version)").monospacedDigit()
                        }
                        .font(.system(size: 11.5, weight: .semibold))
                        .foregroundStyle(Palette.green)
                        .padding(.horizontal, 7).frame(height: 20)
                        .background(Palette.green.opacity(0.16), in: Capsule())
                    }
                    .buttonStyle(IslandButtonStyle())
                    .layoutPriority(1)
                }
            }
            .frame(maxWidth: (model.panelWidth - model.notch.width) / 2 - 20, alignment: .leading)
            Spacer(minLength: 0)
            HStack(spacing: 5) {
                OutputPicker(model: model).frame(width: 24, height: min(24, model.notch.height))
                if model.power.hasBattery {
                    ViewThatFits(in: .horizontal) {
                        battery(showPercent: true)
                        battery(showPercent: false)
                    }
                }
            }
            .frame(maxWidth: (model.panelWidth - model.notch.width) / 2 - 20, alignment: .trailing)
        }
        .font(.system(size: 12, weight: .medium))
        .foregroundStyle(Palette.secondary)
        .lineLimit(1)
        .frame(height: model.notch.height)
    }

    private func battery(showPercent: Bool) -> some View {
        HStack(spacing: 3) {
            if model.power.isPluggedIn {
                Image(systemName: "bolt.fill").font(.system(size: 10)).foregroundStyle(Palette.green)
            }
            if showPercent { Text("\(model.power.percent) %").monospacedDigit() }
            BatteryGlyph(percent: model.power.percent, color: batteryColor)
        }
        .fixedSize()
    }

    private var batteryColor: Color {
        if model.power.isPluggedIn { return Palette.green }
        return model.power.percent <= 20 ? Palette.red : .white
    }
}

struct MusicPanel: View {
    static let height: CGFloat = 146

    @ObservedObject var model: IslandModel
    private var media: NowPlaying { model.media }
    var track: Track
    let hero: Namespace.ID

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 12) {
                Button { media.openPlayer() } label: {
                    TiltingArtwork(image: media.artwork, side: 56, hover: model.artworkHover)
                        .matchedGeometryEffect(id: "activitySymbol", in: hero)
                        .frame(width: 56, height: 56)
                }
                    .buttonStyle(IslandButtonStyle())
                VStack(alignment: .leading, spacing: 2) {
                    FocusCaption(text: track.title)
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundStyle(.white)
                    FocusCaption(text: track.artist.isEmpty ? track.album : track.artist, delay: 0.12)
                        .font(.system(size: 12.5))
                        .foregroundStyle(Palette.secondary)
                }
                .lineLimit(1)
                .frame(maxWidth: .infinity, alignment: .leading)
                Spacer(minLength: 8)
                EqualizerBars(meter: model.meter, color: media.accent, image: media.backdrop,
                              isPlaying: model.isShown && track.isAdvancing, muted: model.mutedBars,
                              interactive: model.isHovering)
                    .frame(width: 30, height: 20)
            }
            .padding(.top, 8)

            ProgressRow(model: model, track: track)
                .padding(.top, 12)

            if let hint = media.hint?.text {
                Text(hint)
                    .font(.system(size: 11))
                    .foregroundStyle(Palette.secondary)
                    .multilineTextAlignment(.center)
                    .frame(height: 36)
                    .padding(.top, 6)
            } else {
                HStack(spacing: media.canSkip ? 38 : 0) {
                    if media.canSkip { control("backward.fill", size: 18) { media.previous() } }
                    control(track.isPlaying ? "pause.fill" : "play.fill", size: 26) { media.togglePlayPause() }
                    if media.canSkip { control("forward.fill", size: 18) { media.next() } }
                }
                .frame(height: 36)
                .padding(.top, 6)
            }
        }
        .frame(height: Self.height, alignment: .top)
    }

    private func control(_ symbol: String, size: CGFloat, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: size))
                .foregroundStyle(.white)
                .frame(width: 40, height: 36)
                .contentTransition(.identity)
        }
        .buttonStyle(IslandButtonStyle())
    }
}

/// Keep pointer motion local to one scrubber. Dispatch immediately, at most every
/// 120 ms during a long drag, then send the exact release position without a delay.
final class ScrubSession: ObservableObject {
    @Published private(set) var position: TimeInterval?
    private var target: NowPlaying.PlaybackID?
    private var lastSent: TimeInterval?
    private var lastTime = -Double.infinity

    func move(to fraction: Double, in media: NowPlaying, final: Bool,
              now: TimeInterval = ProcessInfo.processInfo.systemUptime) {
        defer { if final { reset() } }
        guard let id = media.playbackID, let duration = media.track?.duration, duration > 0,
              duration.isFinite, fraction.isFinite else { return }
        if target == nil { target = id }
        guard target == id else { return }
        let value = min(max(fraction, 0), 1) * duration
        if position != value { position = value }
        guard final || (media.supportsLiveSeek && now - lastTime >= 0.12) else { return }
        // A quick tap needs one command. After a hold the player has advanced.
        let advanced = final && media.track?.isPlaying == true && now - lastTime >= 0.12
        if let lastSent, abs(lastSent - value) < 0.005 && !advanced { return }
        lastTime = now
        lastSent = value
        media.seek(to: value)
    }

    func reset() {
        if position != nil { position = nil }
        target = nil
        lastTime = -Double.infinity
        lastSent = nil
    }
}

struct ProgressRow: View {
    let model: IslandModel
    var track: Track
    @StateObject private var scrub = ScrubSession()
    @GestureState private var dragging = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let loading = model.isShown && !dragging && scrub.position == nil && track.duration > 0
            ? model.media.bufferingStart : nil
        let moving = loading != nil && !reduceMotion
        TimelineView(.animation(minimumInterval: moving ? 1.0 / 30 : 1,
                               paused: !moving && (!track.isAdvancing || dragging))) { context in
            let position = scrub.position ?? track.position(at: max(track.stamp, context.date))
            HStack(spacing: 8) {
                Text(fmtClock(position))
                    .scaleEffect(dragging && !reduceMotion ? 1.18 : 1, anchor: .leading)
                    .animation(.easeOut(duration: 0.16), value: dragging)
                    .frame(minWidth: 40, alignment: .leading)
                scrubber(position, shimmer: loading.map { moving ? context.date.timeIntervalSince($0) : 0.5 })
                Text(track.duration > 0 ? "−" + fmtClock(track.duration - position) : "")
                    .scaleEffect(dragging && !reduceMotion ? 1.12 : 1, anchor: .trailing)
                    .animation(.easeOut(duration: 0.16), value: dragging)
                    .frame(minWidth: 44, alignment: .trailing)
            }
            .font(.system(size: 11, weight: .medium))
            .monospacedDigit()
            .foregroundStyle(dragging ? Color.white : Palette.secondary)
        }
        .frame(height: 16)
        .onChange(of: dragging) { _, active in
            if !active { finish() }
        }
        .onDisappear { if scrub.position != nil { finish() } }
    }

    private func finish() {
        scrub.reset()
        model.endInteraction()
    }

    private func scrubber(_ position: TimeInterval, shimmer: TimeInterval?) -> some View {
        GeometryReader { geometry in
            let fraction = track.duration > 0 ? position / track.duration : 0
            LevelBar(fraction: fraction, height: 5)
                .transaction { $0.animation = nil }
                .scaleEffect(x: 1, y: dragging ? 1.7 : 1)
                .animation(reduceMotion ? nil : .spring(response: 0.21, dampingFraction: 0.86), value: dragging)
                .overlay {
                    if let shimmer {
                        BufferingGlint(fraction: fraction, elapsed: shimmer)
                            .allowsHitTesting(false)
                    }
                }
                .frame(maxHeight: .infinity)
                .contentShape(Rectangle())
                .gesture(DragGesture(minimumDistance: 0)
                    .updating($dragging) { _, state, _ in state = true }
                    .onChanged { drag in
                        guard track.duration > 0, geometry.size.width > 0 else { return }
                        model.beginInteraction()
                        let fraction = drag.location.x / geometry.size.width
                        scrub.move(to: fraction, in: model.media, final: false)
                    }
                    .onEnded { drag in
                        if geometry.size.width > 0 {
                            scrub.move(to: drag.location.x / geometry.size.width, in: model.media, final: true)
                        }
                        finish()
                    })
        }
    }
}

/// When nothing is playing, the expanded island shows the time and date (and a setup hint if needed).
struct ClockPanel: View {
    static let height: CGFloat = 74
    var hint: String?

    @Environment(\.locale) private var locale

    private func format(_ date: Date, _ pattern: String) -> String {
        let formatter = DateFormatter()
        formatter.locale = locale
        formatter.dateFormat = pattern
        return formatter.string(from: date)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            TimelineView(.everyMinute) { context in
                HStack(alignment: .lastTextBaseline, spacing: 14) {
                    Text(format(context.date, "HH:mm"))
                        .font(.system(size: 40, weight: .semibold, design: .rounded))
                        .monospacedDigit()
                        .foregroundStyle(.white)
                    VStack(alignment: .leading, spacing: 1) {
                        Text(format(context.date, "EEEE").capitalized(with: locale))
                            .foregroundStyle(.white)
                        Text(format(context.date, "d MMMM"))
                            .foregroundStyle(Palette.secondary)
                    }
                    .font(.system(size: 13, weight: .medium))
                    Spacer(minLength: 0)
                }
            }
            if let hint {
                Text(hint)
                    .font(.system(size: 10.5))
                    .foregroundStyle(Palette.secondary)
                    .lineLimit(2)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .frame(height: Self.height, alignment: .top)
    }
}

/// A row for the running downloads.
struct DownloadPanel: View {
    static let height: CGFloat = 34
    var download: DownloadState

    var body: some View {
        HStack(spacing: 8) {
            if let fraction = download.fraction {
                ProgressRing(fraction: fraction, color: Palette.blue).frame(width: 16, height: 16)
            } else {
                Image(systemName: "arrow.down.circle.fill")
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(Palette.blue)
            }
            Text(download.count > 1 ? String(format: L("Downloads: %d"), download.count)
                    : download.name.isEmpty ? L("Downloading") : download.name)
                .foregroundStyle(.white)
                .truncationMode(.middle)
                .frame(maxWidth: .infinity, alignment: .leading)
            if let percent = download.percent {
                LevelBar(fraction: Double(percent) / 100).frame(width: 90)
                Text("\(percent) %").monospacedDigit().foregroundStyle(Palette.secondary)
                    .frame(width: 40, alignment: .trailing)
            } else {
                ProgressRing(fraction: nil, color: Palette.blue).frame(width: 14, height: 14)
            }
        }
        .font(.system(size: 12, weight: .medium))
        .lineLimit(1)
        .frame(height: Self.height)
    }
}

/// The bottom row: quick-start a timer or control one already running.
struct TimerPanel: View {
    static let height: CGFloat = 48
    private static let presets = [1, 5, 10, 15, 25, 45]

    @ObservedObject var model: IslandModel
    private var timer: CountdownTimer { model.timer }

    var body: some View {
        if model.showsTimerDetail {
            HStack(spacing: 7) {
                chip(L("+1 min"), width: nil) { timer.add(minutes: 1) }
                chip(symbol: timer.isRunning ? "pause.fill" : "play.fill") { timer.togglePause() }
                chip(symbol: "xmark") { timer.cancel() }
            }
            .frame(height: Self.height)
            .transition(.activitySwap)
        } else {
            regular
                .transition(.activitySwap)
        }
    }

    private var regular: some View {
        VStack(spacing: 0) {
            Rectangle().fill(Color.white.opacity(0.1)).frame(height: 1)
            HStack(spacing: 8) {
                Image(systemName: "timer")
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(timer.isActive ? Palette.orange : Palette.secondary)
                if timer.isActive {
                    Button { model.selectExpanded(.timer) } label: {
                        CountdownText(timer: timer, size: 19)
                            .frame(height: 30)
                    }
                    .buttonStyle(IslandButtonStyle())
                    Spacer(minLength: 0)
                    chip(L("+1 min"), width: 62) { timer.add(minutes: 1) }
                    chip(symbol: timer.isRunning ? "pause.fill" : "play.fill") { timer.togglePause() }
                    chip(symbol: "xmark") { timer.cancel() }
                } else {
                    ForEach(Self.presets, id: \.self) { minutes in
                        chip("\(minutes)", width: nil) {
                            timer.start(minutes: minutes)
                            model.selectExpanded(.timer)
                        }
                    }
                    Text(L("min"))
                        .font(.system(size: 12, weight: .medium))
                        .foregroundStyle(Palette.secondary)
                }
            }
            .frame(maxHeight: .infinity)
            .animation(Motion.close, value: timer.isActive)
        }
        .frame(height: Self.height)
    }

    private func chip(_ title: String, width: CGFloat?, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title)
                .font(.system(size: 12.5, weight: .semibold, design: .rounded))
                .foregroundStyle(model.showsTimerDetail ? Palette.orange : Color.white)
                .frame(maxWidth: width ?? .infinity)
                .frame(height: 26)
                .background(model.showsTimerDetail ? Palette.orange.opacity(0.18) : Palette.chip, in: Capsule())
        }
        .buttonStyle(IslandButtonStyle())
    }

    private func chip(symbol: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 11, weight: .bold))
                .foregroundStyle(.white)
                .frame(width: model.showsTimerDetail ? 68 : 26, height: 26)
                .background(Palette.chip, in: Capsule())
        }
        .buttonStyle(IslandButtonStyle())
    }
}

struct CodexGlyph: View {
    var waiting: Bool
    var size: CGFloat = 14

    var body: some View {
        Image(systemName: waiting ? "exclamationmark.circle.fill" : "terminal.fill")
            .font(.system(size: size, weight: .semibold))
            .foregroundStyle(waiting ? Palette.orange : Color.mint)
    }
}

struct CodexPanel: View {
    static let height: CGFloat = 34
    let status: CodexStatus?

    var body: some View {
        let waiting = status?.needsPermission == true
        HStack(spacing: 8) {
            CodexGlyph(waiting: waiting)
            Text("Codex").foregroundStyle(.white)
            if let status, status.count > 1 {
                Text("×\(status.count)").monospacedDigit().foregroundStyle(Palette.secondary)
            }
            Spacer()
            Text(status == nil ? L("Finished") : waiting ? L("Review request") : L("Working"))
                .foregroundStyle(waiting ? Palette.orange : Color.mint)
        }
        .font(.system(size: 12, weight: .medium))
        .lineLimit(1)
        .frame(height: Self.height)
    }
}
