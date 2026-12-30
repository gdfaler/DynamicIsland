import SwiftUI

/// A tour is a draft. Closing it never grants a new source or enables a tap.
struct WelcomeChoices: Equatable {
    enum Mode { case animated, direct, fallback }
    var music: Bool
    var web: Bool
    var downloads: Bool
    var mode: Mode

    static func prepare(_ settings: Settings, domain: [String: Any]) -> Bool {
        // Ignore AppKit window metadata. Older versions have no onboarding marker.
        guard domain.keys.allSatisfy({ $0.hasPrefix("NS") || $0.hasPrefix("Apple") }) else { return false }
        settings.music = false
        settings.web = false
        settings.downloads = false
        return true
    }

    init(_ settings: Settings) {
        music = settings.music
        web = settings.web
        downloads = settings.downloads
        mode = settings.reactiveViz ? (settings.captureIfNeeded ? .fallback : .direct) : .animated
    }

    var availableMode: Mode {
        if mode == .direct && !web { return .animated }
        if mode == .fallback && !web && !music { return .animated }
        return mode
    }

    func apply(to settings: Settings, initial: Self) {
        // Leave unrelated edits in an open Settings window alone. Set the
        // fallback policy before enabling levels so a stale opt-in can't fire.
        if availableMode != initial.mode && (mode != initial.mode || web != initial.web || music != initial.music) {
            settings.captureIfNeeded = availableMode == .fallback
            settings.reactiveViz = availableMode != .animated
        }
        if music != initial.music { settings.music = music }
        if web != initial.web { settings.web = web }
        if downloads != initial.downloads { settings.downloads = downloads }
    }
}

struct WelcomeView: View {
    @ObservedObject var settings: Settings
    @ObservedObject var windowState: SettingsWindowState
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    private let close: () -> Void
    private let initial: WelcomeChoices
    @State private var choices: WelcomeChoices
    @State private var step = 0
    @State private var expanded = false

    init(settings: Settings, windowState: SettingsWindowState, close: @escaping () -> Void) {
        self.settings = settings
        self.windowState = windowState
        self.close = close
        initial = WelcomeChoices(settings)
        var draft = initial
        draft.mode = initial.availableMode
        _choices = State(initialValue: draft)
    }

    var body: some View {
        VStack(spacing: 16) {
            HStack(spacing: 6) {
                ForEach(0..<3) { index in
                    Capsule().fill(Color.primary.opacity(index == step ? 0.9 : 0.18))
                        .frame(width: index == step ? 22 : 6, height: 6)
                }
            }.accessibilityHidden(true)
            Text([L("Try the island"), L("Choose sources"), L("Sound visualizer")][step])
                .font(.system(size: 25, weight: .bold, design: .rounded))
            VStack(spacing: 12) {
                switch step {
                case 0: demo
                case 1: sources
                default: visualizer
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .id(step)
            HStack {
                Button(L("Skip"), action: close).buttonStyle(.plain).keyboardShortcut(.cancelAction)
                Spacer()
                if step > 0 { Button(L("Back")) { step -= 1 } }
                Button(step == 2 ? L("Save choices") : L("Continue")) {
                    if step < 2 { step += 1 }
                    else {
                        choices.apply(to: settings, initial: initial)
                        close()
                    }
                }
                .keyboardShortcut(.defaultAction)
            }.controlSize(.large)
        }
        .padding(26)
        .modifier(SettingsPanel())
        .padding(18).padding(.top, 12)
        .background { SettingsWallpaper(isVisible: windowState.isVisible).ignoresSafeArea() }
        .frame(width: 516, height: 414)
        .environment(\.locale, settings.language.locale)
        .animation(reduceMotion ? nil : .easeInOut(duration: 0.2), value: step)
    }

    @ViewBuilder private var demo: some View {
        Button { expanded.toggle() } label: {
            VStack(spacing: 12) {
                HStack {
                    Image(systemName: "timer")
                    Spacer()
                    Text("05:00").monospacedDigit()
                }
                if expanded {
                    ProgressView(value: 0.5).tint(.orange)
                    HStack(spacing: 32) {
                        Image(systemName: "pause.fill")
                        Text(L("Timer"))
                        Image(systemName: "stop.fill")
                    }
                }
            }
            .font(.headline).foregroundStyle(.orange)
            .padding(.horizontal, 16)
            .frame(width: expanded ? 294 : 210, height: expanded ? 102 : 36)
            .background(Color.black, in: RoundedRectangle(cornerRadius: expanded ? 26 : 18, style: .continuous))
            .animation(reduceMotion ? nil : .spring(response: 0.36, dampingFraction: 0.82), value: expanded)
        }
        .buttonStyle(.plain).frame(height: 106)
        .accessibilityLabel(Text(L("Try the island")))
        Text(L("Click the island to expand it. Right-click the real island to open its menu."))
            .multilineTextAlignment(.center).foregroundStyle(.secondary).frame(maxWidth: 342)
    }

    private func source(_ name: String, enabled: Binding<Bool>) -> some View {
        Toggle(isOn: enabled) {
            Text(name).frame(maxWidth: .infinity, alignment: .leading)
        }
        .toggleStyle(.switch)
    }

    @ViewBuilder private var sources: some View {
        source(L("Music and Spotify"), enabled: $choices.music)
        source(L("Web players"), enabled: $choices.web)
        source(L("Download progress"), enabled: $choices.downloads)
        VStack(alignment: .leading, spacing: 4) {
            Text(L("After you save, macOS may ask to control selected players or access Downloads."))
            if choices.web { Text(L("Web players need JavaScript from Apple Events enabled in the browser.")) }
        }.font(.callout).foregroundStyle(.secondary).frame(maxWidth: .infinity, alignment: .leading)
    }

    @ViewBuilder private var visualizer: some View {
        if AudioMeter.supported {
            Picker(L("Animation"), selection: Binding(get: { choices.availableMode }, set: { choices.mode = $0 })) {
                Text(L("No capture")).tag(WelcomeChoices.Mode.animated)
                Text(L("Direct levels only")).tag(WelcomeChoices.Mode.direct).disabled(!choices.web)
                Text(L("Direct levels or player audio")).tag(WelcomeChoices.Mode.fallback)
                    .disabled(!choices.web && !choices.music)
            }.labelsHidden().pickerStyle(.radioGroup)
                .frame(maxWidth: .infinity, alignment: .leading)
            VStack(alignment: .leading, spacing: 5) {
                if choices.availableMode == .animated {
                    Text(L("The bars animate in the artwork’s colors without capturing the screen or audio."))
                } else {
                    if choices.web {
                        Text(L("YouTube and Yandex Music can send levels directly in Safari and Chrome. Yandex Music in Safari may use up to 8 MB extra per track."))
                    }
                    if choices.availableMode == .fallback {
                        Text(L("Only for the selected player. All tabs of the selected browser may be heard. Some apps may hide sensitive content."))
                    }
                }
            }.font(.callout).foregroundStyle(.secondary).frame(maxWidth: .infinity, alignment: .leading)
        } else {
            Text(L("The sound visualizer requires macOS 14.2 or later."))
        }
    }
}
