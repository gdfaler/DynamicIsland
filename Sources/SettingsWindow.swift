import SwiftUI
import Combine
import ServiceManagement

/// The "launch at login" switch, which lives in the system rather than in UserDefaults.
final class LoginItem: ObservableObject {
    @Published private(set) var isEnabled = SMAppService.mainApp.status == .enabled
    @Published var error: String?

    func refresh() {
        let enabled = SMAppService.mainApp.status == .enabled
        if isEnabled != enabled { isEnabled = enabled }
    }

    func set(_ on: Bool) {
        do {
            if on { try SMAppService.mainApp.register() } else { try SMAppService.mainApp.unregister() }
            error = nil
        } catch {
            self.error = error.localizedDescription
        }
        refresh()
    }
}

enum SettingsPage: String, CaseIterable, Identifiable {
    case general, music, content, displays, about
    var id: String { rawValue }

    var title: String {
        switch self {
        case .general: return L("General")
        case .displays: return L("Displays")
        case .music: return L("Music")
        case .content: return L("Activities")
        case .about: return L("About")
        }
    }

    var symbol: String {
        switch self {
        case .general: return "gearshape.fill"
        case .displays: return "display"
        case .music: return "music.note"
        case .content: return "bell.fill"
        case .about: return "info.circle.fill"
        }
    }

    var tint: Color {
        switch self {
        case .general: return Color(white: 0.55)
        case .displays: return .blue
        case .music: return .pink
        case .content: return .orange
        case .about: return .teal
        }
    }
}

final class SettingsWindowState: NSObject, ObservableObject, NSWindowDelegate {
    @Published private(set) var isVisible = false
    @Published var page: SettingsPage = ProcessInfo.processInfo.environment["ISLAND_SETTINGS_PAGE"]
        .flatMap(SettingsPage.init(rawValue:)) ?? .general

    func windowDidChangeOcclusionState(_ notification: Notification) {
        guard let window = notification.object as? NSWindow else { return }
        isVisible = window.occlusionState.contains(.visible)
    }
}

/// A System Settings–style icon: a white symbol on a colored rounded square.
private struct IconTile: View {
    var symbol: String
    var tint: Color
    var size: CGFloat = 24

    var body: some View {
        Image(systemName: symbol)
            .font(.system(size: size * 0.55, weight: .semibold))
            .foregroundStyle(.white)
            .frame(width: size, height: size)
            .background(tint.gradient, in: RoundedRectangle(cornerRadius: size * 0.26, style: .continuous))
    }
}

/// A switch with a title and a line of explanation under it.
struct SettingToggle: View {
    var title: String
    var detail: String?
    @Binding var isOn: Bool

    var body: some View {
        Toggle(isOn: $isOn) {
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                if let detail {
                    Text(detail).font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                }
            }
        }
        .toggleStyle(.switch)
    }
}

/// The artwork from the README, drawn in window-relative coordinates at any display scale.
struct SettingsWallpaper: View {
    @Environment(\.controlActiveState) private var active
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let isVisible: Bool

    var body: some View {
        TimelineView(.animation(minimumInterval: active == .inactive ? 1.0 / 10 : 1.0 / 24, paused: reduceMotion || !isVisible)) { tick in
            waves(at: reduceMotion ? 0 : tick.date.timeIntervalSinceReferenceDate)
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }

    private func waves(at time: TimeInterval) -> some View {
        // Move the curves independently, keeping the gradient and window edges fixed.
        let back = CGFloat(sin(time * .pi / 11))
        let middle = CGFloat(sin(time * .pi / 14))
        let front = CGFloat(sin(time * .pi / 9))

        return Canvas { context, size in
            func point(_ x: CGFloat, _ y: CGFloat) -> CGPoint {
                CGPoint(x: x * size.width, y: y * size.height)
            }
            func gradient(_ colors: [Int], from start: CGPoint, to end: CGPoint) -> GraphicsContext.Shading {
                let stops = colors.map { rgb in
                    Color(.sRGB, red: Double(rgb >> 16) / 255,
                          green: Double((rgb >> 8) & 255) / 255, blue: Double(rgb & 255) / 255)
                }
                return .linearGradient(Gradient(colors: stops), startPoint: start, endPoint: end)
            }
            func wave(_ start: CGPoint, _ control1: CGPoint, _ control2: CGPoint, _ end: CGPoint,
                      fill: GraphicsContext.Shading, blur: CGFloat = 0) {
                var path = Path()
                path.move(to: start)
                path.addCurve(to: end, control1: control1, control2: control2)
                path.addLine(to: point(1.2, 1.3))
                path.addLine(to: point(-0.2, 1.3))
                path.closeSubpath()
                if blur > 0 {
                    context.drawLayer { layer in
                        layer.addFilter(.blur(radius: blur))
                        layer.fill(path, with: fill)
                    }
                } else {
                    context.fill(path, with: fill)
                }
            }

            context.fill(Path(CGRect(origin: .zero, size: size)),
                         with: gradient([0x7ee6fb, 0x738ef4, 0xb8a0fa, 0xffbd9b],
                                        from: point(0, 0.7), to: point(1, 0)))
            wave(point(-0.2, 0.68), point(0.42 + 0.04 * middle, -0.46 + 0.06 * back),
                 point(0.8, 1.18 - 0.05 * back), point(1.2, -0.06),
                 fill: gradient([0x2878f0, 0x4c52bb, 0xb25ae8, 0xff948d],
                                from: point(0.02, 0.18), to: point(0.94, 0.8)), blur: 3)
            wave(point(-0.2, -0.65), point(0.14 + 0.035 * back, 1.19 - 0.045 * middle),
                 point(0.72, 0.18 + 0.055 * middle), point(1.2, 0.61),
                 fill: gradient([0x7354cb, 0x262d91, 0x0f50ac, 0x83a5fb, 0xf8a8c4],
                                from: point(1, 0.22), to: point(0, 0.93)))
            wave(point(-0.2, 1.21), point(0.42, 0.32 + 0.065 * front),
                 point(0.94 + 0.03 * middle, 1.14 - 0.05 * front), point(1.2, -0.04),
                 fill: gradient([0xffb3d0, 0xba8df9, 0x435ef0, 0x3798ff, 0x7addfb],
                                from: point(0.92, 0.22), to: point(0.25, 1.19)), blur: 0.8)
        }
    }
}

struct SettingsPanel: ViewModifier {
    @Environment(\.colorScheme) private var scheme
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @Environment(\.colorSchemeContrast) private var contrast

    func body(content: Content) -> some View {
        let dark = scheme == .dark
        let tint = dark ? Color(red: 0.045, green: 0.045, blue: 0.11) : .white
        let solid = reduceTransparency || contrast == .increased
        let shape = RoundedRectangle(cornerRadius: 20, style: .continuous)
        content
            .background(tint.opacity(solid ? 1 : (dark ? 0.58 : 0.62)))
            .background(.ultraThinMaterial)
            .clipShape(shape)
            .overlay(shape.strokeBorder(.white.opacity(dark ? 0.16 : 0.55)).allowsHitTesting(false))
    }
}

struct SettingsView: View {
    @ObservedObject var settings: Settings
    @StateObject private var login = LoginItem()
    @StateObject private var selection = DisplaySelection()
    @ObservedObject var windowState: SettingsWindowState
    var checkForUpdates: () -> Void
    var replayAirPods: () -> Void
    var showWelcome: () -> Void

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            VStack(alignment: .leading, spacing: 12) {
                HStack(spacing: 9) {
                    Image(nsImage: NSApp.applicationIconImage).resizable()
                        .frame(width: 36, height: 36)
                    VStack(alignment: .leading, spacing: 1) {
                        Text("DynamicIsland").font(.headline).lineLimit(1)
                        Text(UpdateChecker.currentVersion).font(.caption).foregroundStyle(.secondary)
                    }
                }
                .padding(.horizontal, 13)
                .padding(.top, 12)
                List(SettingsPage.allCases, selection: $windowState.page) { page in
                    HStack(spacing: 9) {
                        IconTile(symbol: page.symbol, tint: page.tint)
                            .accessibilityHidden(true)
                        Text(page.title)
                    }
                    .padding(.vertical, 4)
                    .tag(page)
                    .listRowSeparator(.hidden)
                }
                .listStyle(.inset)
                .scrollContentBackground(.hidden)
            }
            .frame(width: 186, height: 286)
            .modifier(SettingsPanel())

            VStack(alignment: .leading, spacing: 0) {
                Text(windowState.page.title)
                    .font(.title2.bold())
                    .accessibilityAddTraits(.isHeader)
                    .padding(.horizontal, 20)
                    .padding(.top, 14)
                detail.id(windowState.page)
                    .scrollContentBackground(.hidden)
            }
            .modifier(SettingsPanel())
        }
        .padding(12)
        .environment(\.locale, settings.language.locale)
        .id(settings.language)
        .background { SettingsWallpaper(isVisible: windowState.isVisible).ignoresSafeArea() }
        .onReceive(NotificationCenter.default.publisher(for: NSWindow.didBecomeKeyNotification)) { _ in
            login.refresh()
        }
        .frame(minWidth: 670, idealWidth: 704, maxWidth: 960,
               minHeight: 412, idealHeight: 480, maxHeight: 780)
    }

    @ViewBuilder private var detail: some View {
        switch windowState.page {
        case .general: general
        case .displays: displays
        case .music: music
        case .content: content
        case .about: about
        }
    }

    private var general: some View {
        Form {
            Section {
                Picker(L("Language"), selection: $settings.language) {
                    Text(L("System default")).tag(AppLanguage.system)
                    Text(verbatim: "Русский").tag(AppLanguage.ru)
                    Text(verbatim: "English").tag(AppLanguage.en)
                }
                .pickerStyle(.menu)
                SettingToggle(title: L("Launch at login"), detail: nil,
                              isOn: Binding(get: { login.isEnabled }, set: { login.set($0) }))
                if let error = login.error {
                    Text(error).font(.caption).foregroundStyle(.red)
                }
                SettingToggle(title: L("Menu bar icon"), detail: L("Right-click the island to open the menu at any time."),
                              isOn: $settings.menuBarIcon)
            }
            Section {
                SettingToggle(title: L("Expand on hover"), detail: L("Opens the island when the cursor rests on it."),
                              isOn: $settings.expandOnHover)
                SettingToggle(title: L("Trackpad haptics"), detail: L("A light tap when the island opens or reacts."),
                              isOn: $settings.haptics)
                SettingToggle(title: L("Show in fullscreen"), detail: nil, isOn: $settings.showInFullscreen)
                SettingToggle(title: L("Hide during fullscreen video"),
                              detail: L("Move the pointer to the top center to reveal the island in a browser."),
                              isOn: $settings.hideDuringVideo)
                    .disabled(!settings.web)
            } header: {
                Text(L("Interaction"))
            }
        }
        .formStyle(.grouped)
    }

    private var displays: some View {
        Form {
            Section {
                Picker(L("Show on"), selection: $settings.displayMode) {
                    Text(L("Automatic (notch display)")).tag(DisplayMode.auto)
                    Text(L("Follow the cursor")).tag(DisplayMode.follow)
                    Text(L("All displays")).tag(DisplayMode.all)
                    Text(L("A chosen display")).tag(DisplayMode.pinned)
                }
                if settings.displayMode == .pinned {
                    Picker(L("Display"), selection: $settings.pinnedDisplay) {
                        if !selection.screens.contains(where: { $0.uuid == settings.pinnedDisplay }) {
                            Text(L("Choose display")).tag(settings.pinnedDisplay)
                        }
                        ForEach(selection.screens, id: \.uuid) { screen in
                            Text(selection.name(screen)).tag(screen.uuid)
                        }
                    }
                }
            } header: {
                Text(L("Where the island lives"))
            }
            Section {
                Picker(L("Customize"), selection: $selection.id) {
                    Text(L("Display defaults")).tag("")
                    ForEach(selection.screens, id: \.uuid) { screen in
                        Text(selection.name(screen)).tag(screen.uuid)
                    }
                }
            } header: {
                Text(L("Per-display settings"))
            }
            if let screen = selection.screens.first(where: { $0.uuid == selection.id }) {
                MonitorSettings(settings: settings, id: screen.uuid, notched: screen.notch != nil)
                    .id(screen.uuid)
            } else {
                Section {
                    SettingToggle(title: L("Island on displays without a notch"),
                                  detail: L("A virtual notch at the top centre of the screen."),
                                  isOn: $settings.virtualIsland)
                    Picker(L("Look"), selection: $settings.virtualStyle) {
                        Text(L("Hidden until needed")).tag(VirtualStyle.hidden)
                        Text(L("Always visible")).tag(VirtualStyle.pill)
                        Text(L("Always visible, expand on click")).tag(VirtualStyle.clickPill)
                    }
                    .disabled(!settings.virtualIsland)
                    Picker(L("Size"), selection: $settings.virtualScale) {
                        Text(L("Automatic")).tag(0.0)
                        ForEach([1.0, 1.25, 1.5, 1.75, 2.0], id: \.self) { scale in
                            Text("\(Int(scale * 100)) %").tag(scale)
                        }
                    }
                    .disabled(!settings.virtualIsland)
                } header: {
                    Text(L("Without a notch"))
                }
            }
        }
        .formStyle(.grouped)
        .onAppear { selection.refresh() }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didChangeScreenParametersNotification)) { _ in
            selection.refresh()
        }
    }

    private var music: some View {
        Form {
            Section {
                SettingToggle(title: L("Music and Spotify"), detail: nil, isOn: $settings.music)
                SettingToggle(title: L("Web players"), detail: "Safari, Chrome, Brave, Edge, Arc", isOn: $settings.web)
            } header: {
                Text(L("Players"))
            }
            Section {
                if AudioMeter.supported {
                    Picker(L("Animation"), selection: $settings.reactiveViz) {
                        Text(L("No capture")).tag(false)
                        Text(L("Follow player audio")).tag(true)
                    }
                    .pickerStyle(.menu)
                    if settings.reactiveViz {
                        SettingToggle(title: L("Capture player audio if needed"),
                                      detail: L("Only for the selected player. All tabs of the selected browser may be heard. Some apps may hide sensitive content."),
                                      isOn: $settings.captureIfNeeded)
                    }
                } else {
                    Text(L("The sound visualizer requires macOS 14.2 or later."))
                        .foregroundStyle(.secondary)
                }
            } header: {
                Text(L("Sound visualizer"))
            } footer: {
                Text(settings.reactiveViz && AudioMeter.supported
                     ? L("YouTube and Yandex Music can send levels directly in Safari and Chrome. Yandex Music in Safari may use up to 8 MB extra per track.")
                     : L("The bars animate in the artwork’s colors without capturing the screen or audio."))
                    .fixedSize(horizontal: false, vertical: true)
            }
            Section {
                SettingToggle(title: L("Now Playing from any app"),
                              detail: L("Uses a private macOS interface and may stop working after a system update."),
                              isOn: $settings.anyApp)
            } header: {
                Text(L("Experimental"))
            }
        }
        .formStyle(.grouped)
    }

    private var content: some View {
        Form {
            Section {
                SettingToggle(title: L("Codex activity"),
                              detail: L("Shows when Codex is working or has finished."),
                              isOn: $settings.codex)
                if settings.codex {
                    SettingToggle(title: L("Codex approval alerts"),
                                  detail: L("Enable only for manual approvals. Automatic reviews also trigger these alerts."),
                                  isOn: $settings.codexPermissionAlerts)
                }
                SettingToggle(title: L("File shelf"),
                              detail: L("Drag files between apps using the island."),
                              isOn: $settings.fileShelf)
                SettingToggle(title: L("Download progress"), detail: nil, isOn: $settings.downloads)
            }
            Section {
                SettingToggle(title: L("Charging & low battery"), detail: nil, isOn: $settings.power)
                SettingToggle(title: L("Show dots when muted"), detail: nil, isOn: $settings.volume)
                SettingToggle(title: L("Audio devices"), detail: nil, isOn: $settings.devices)
                #if ISLAND_PREVIEW
                Button(L("Replay AirPods animation"), action: replayAirPods)
                #endif
            } header: {
                Text(L("Alerts"))
            }
        }
        .formStyle(.grouped)
    }

    private var about: some View {
        Form {
            Section {
                HStack(spacing: 14) {
                    Image(nsImage: NSApp.applicationIconImage).resizable().frame(width: 56, height: 56)
                    VStack(alignment: .leading, spacing: 4) {
                        Text("DynamicIsland").font(.headline).lineLimit(1)
                        Text(String(format: L("Version %@"), UpdateChecker.currentVersion))
                            .font(.callout).foregroundStyle(.secondary)
                    }
                }
                .padding(.vertical, 4)
                SettingToggle(title: L("Check for updates automatically"),
                              detail: L("Checks GitHub for a new version every 12 hours."),
                              isOn: $settings.updateCheck)
                Button(L("Quick tour"), action: showWelcome)
                Button(L("Check for updates…"), action: checkForUpdates)
            }
            Section {
                Link(destination: URL(string: "https://github.com/\(UpdateChecker.repository)")!) {
                    Label("GitHub", systemImage: "chevron.left.forwardslash.chevron.right")
                }
                Link(destination: URL(string: "https://github.com/\(UpdateChecker.repository)/issues")!) {
                    Label(L("Report a problem"), systemImage: "exclamationmark.bubble")
                }
                Link(destination: URL(string: "https://github.com/\(UpdateChecker.repository)/releases")!) {
                    Label(L("Release notes"), systemImage: "doc.text")
                }
            }
        }
        .formStyle(.grouped)
    }
}

/// Owns the window so it can be opened again from the menu.
final class SettingsWindowController {
    private var window: NSWindow?
    private let windowState = SettingsWindowState()
    private var titleWatch: AnyCancellable?
    private var welcome: NSWindow?
    private let welcomeState = SettingsWindowState()

    func showWelcome(settings: Settings) {
        if welcome?.isVisible != true {
            let tour = WelcomeView(settings: settings, windowState: welcomeState) { [weak self] in
                self?.welcome?.close()
            }
            let window = NSWindow(contentViewController: NSHostingController(rootView: tour))
            window.title = L("Quick tour")
            window.styleMask = [.titled, .closable, .fullSizeContentView]
            window.titlebarAppearsTransparent = true
            window.titleVisibility = .hidden
            window.delegate = welcomeState
            window.isReleasedWhenClosed = false
            window.center()
            welcome = window
        }
        NSApp.activate(ignoringOtherApps: true)
        welcome?.makeKeyAndOrderFront(nil)
    }

    func show(settings: Settings, checkForUpdates: @escaping () -> Void, replayAirPods: @escaping () -> Void) {
        if window == nil {
            let host = NSHostingController(rootView: SettingsView(settings: settings, windowState: windowState,
                                                                  checkForUpdates: checkForUpdates,
                                                                  replayAirPods: replayAirPods,
                                                                  showWelcome: { [weak self] in
                self?.showWelcome(settings: settings)
            }))
            let window = NSWindow(contentViewController: host)
            titleWatch = settings.$language.sink { [weak window] language in
                window?.title = language.text("DynamicIsland Settings")
            }
            window.styleMask = [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView]
            window.titlebarAppearsTransparent = true
            window.titleVisibility = .hidden
            window.delegate = windowState
            window.toolbarStyle = .unified
            window.setContentSize(NSSize(width: 704, height: 512))
            window.isReleasedWhenClosed = false
            window.center()
            window.setFrameAutosaveName("DynamicIslandPreferences")
            self.window = window
        }
        NSApp.activate(ignoringOtherApps: true)
        window?.makeKeyAndOrderFront(nil)
    }
}
