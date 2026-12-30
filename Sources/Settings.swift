import Foundation
import Combine

/// Which display(s) show the island.
enum DisplayMode: String, CaseIterable {
    case auto, follow, all, pinned
}

/// How the island looks on a display without a notch.
enum VirtualStyle: String, CaseIterable, Codable {
    /// Invisible at rest; appears with activity or when the cursor comes near. Expands on hover.
    case hidden
    /// A pill that's always there. Expands on hover.
    case pill
    /// A pill that's always there. Expands only on click.
    case clickPill
}

/// Missing overrides follow the global settings. Keys are stable display UUIDs.
struct DisplayProfile: Codable, Equatable {
    var scale: Double?
    var style: VirtualStyle?
    var hover: Bool?
    var fullscreen: Bool?
    var hidden: Set<Activity> = []

    func scaleFactor(notched: Bool, global: Double, automatic: CGFloat) -> CGFloat {
        let requested = scale ?? (notched ? 1 : global)
        if requested == 0 { return notched ? 1 : automatic }
        return min(max(requested, 1), notched ? 1.5 : 2)
    }

    func permits(_ kind: IslandAlert.Kind) -> Bool {
        switch kind {
        case .timerDone: return !hidden.contains(.timer)
        case .downloaded: return !hidden.contains(.download)
        case .codexPermission, .codexDone: return !hidden.contains(.codex)
        default: return true
        }
    }
}

/// Preferences shared by the island and its settings window.
final class Settings: ObservableObject {
    static let shared = Settings()

    @Published var language: AppLanguage { didSet { defaults.set(language.rawValue, forKey: "appLanguage") } }
    @Published var music: Bool { didSet { defaults.set(music, forKey: "music") } }
    @Published var web: Bool { didSet { defaults.set(web, forKey: "web") } }
    // The existing animation preference alone must never authorize an audio tap.
    @Published var reactiveViz: Bool { didSet { defaults.set(reactiveViz, forKey: "useSystemAudioForVisualizer") } }
    @Published var captureIfNeeded: Bool {
        didSet { defaults.set(captureIfNeeded, forKey: "capturePlayerWhenNeeded") }
    }
    /// EXPERIMENTAL: Now Playing from any app through a private API. Off by default.
    @Published var anyApp: Bool { didSet { defaults.set(anyApp, forKey: "anyApp") } }
    @Published var power: Bool { didSet { defaults.set(power, forKey: "power") } }
    @Published var volume: Bool { didSet { defaults.set(volume, forKey: "volume") } }
    @Published var devices: Bool { didSet { defaults.set(devices, forKey: "devices") } }
    @Published var codex: Bool { didSet { defaults.set(codex, forKey: "codex") } }
    @Published var codexPermissionAlerts: Bool {
        didSet { defaults.set(codexPermissionAlerts, forKey: "codexPermissionAlerts") }
    }
    @Published var fileShelf: Bool { didSet { defaults.set(fileShelf, forKey: "fileShelf") } }
    @Published var downloads: Bool { didSet { defaults.set(downloads, forKey: "downloads") } }
    @Published var expandOnHover: Bool { didSet { defaults.set(expandOnHover, forKey: "expandOnHover") } }
    @Published var haptics: Bool { didSet { defaults.set(haptics, forKey: "haptics") } }
    @Published var hideDuringVideo: Bool { didSet { defaults.set(hideDuringVideo, forKey: "hideDuringVideo") } }
    @Published var showInFullscreen: Bool { didSet { defaults.set(showInFullscreen, forKey: "showInFullscreen") } }
    @Published var displayMode: DisplayMode { didSet { defaults.set(displayMode.rawValue, forKey: "displayMode") } }
    /// UUID of the display the island is pinned to (`DisplayMode.pinned`).
    @Published var pinnedDisplay: String { didSet { defaults.set(pinnedDisplay, forKey: "pinnedDisplay") } }
    @Published var virtualStyle: VirtualStyle { didSet { defaults.set(virtualStyle.rawValue, forKey: "virtualStyle") } }
    /// Size of the island on displays without a notch; 0 = automatic, by the display's width.
    @Published var virtualScale: Double { didSet { defaults.set(virtualScale, forKey: "virtualScale") } }
    @Published var updateCheck: Bool { didSet { defaults.set(updateCheck, forKey: "updateCheck") } }
    @Published var virtualIsland: Bool { didSet { defaults.set(virtualIsland, forKey: "virtualIsland") } }
    @Published var menuBarIcon: Bool { didSet { defaults.set(menuBarIcon, forKey: "menuBarIcon") } }

    private let defaults: UserDefaults
    @Published private(set) var profiles: [String: DisplayProfile]

    func setProfile(_ profile: DisplayProfile, for id: String) {
        guard !id.isEmpty, (profiles[id] ?? DisplayProfile()) != profile else { return }
        profiles[id] = profile == DisplayProfile() ? nil : profile
        if let data = try? JSONEncoder().encode(profiles) { defaults.set(data, forKey: "displayProfiles") }
    }

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        profiles = defaults.data(forKey: "displayProfiles").flatMap {
            try? JSONDecoder().decode([String: DisplayProfile].self, from: $0)
        } ?? [:]
        defaults.register(defaults: [
            "hideDuringVideo": true, "music": true, "web": true, "updateCheck": true, "power": true, "volume": true, "devices": true,
            "downloads": true, "codex": true, "fileShelf": true,
            "expandOnHover": true, "haptics": true, "showInFullscreen": true, "menuBarIcon": true, "virtualIsland": true,
        ])
        music = defaults.bool(forKey: "music")
        web = defaults.bool(forKey: "web")
        language = defaults.string(forKey: "appLanguage").flatMap(AppLanguage.init(rawValue:)) ?? .system
        reactiveViz = defaults.bool(forKey: "useSystemAudioForVisualizer")
        captureIfNeeded = defaults.bool(forKey: "capturePlayerWhenNeeded")
        anyApp = defaults.bool(forKey: "anyApp")
        power = defaults.bool(forKey: "power")
        volume = defaults.bool(forKey: "volume")
        devices = defaults.bool(forKey: "devices")
        codex = defaults.bool(forKey: "codex")
        codexPermissionAlerts = defaults.bool(forKey: "codexPermissionAlerts")
        fileShelf = defaults.bool(forKey: "fileShelf")
        downloads = defaults.bool(forKey: "downloads")
        expandOnHover = defaults.bool(forKey: "expandOnHover")
        haptics = defaults.bool(forKey: "haptics")
        hideDuringVideo = defaults.bool(forKey: "hideDuringVideo")
        showInFullscreen = defaults.bool(forKey: "showInFullscreen")
        displayMode = DisplayMode(rawValue: defaults.string(forKey: "displayMode") ?? "") ?? .auto
        pinnedDisplay = defaults.string(forKey: "pinnedDisplay") ?? ""
        virtualStyle = VirtualStyle(rawValue: defaults.string(forKey: "virtualStyle") ?? "") ?? .hidden
        virtualScale = defaults.double(forKey: "virtualScale")
        updateCheck = defaults.bool(forKey: "updateCheck")
        virtualIsland = defaults.bool(forKey: "virtualIsland")
        menuBarIcon = defaults.bool(forKey: "menuBarIcon")
    }
}
