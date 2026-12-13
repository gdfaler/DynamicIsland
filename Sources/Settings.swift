import Foundation
import Combine

/// Which display(s) show the island.
enum DisplayMode: String, CaseIterable {
    case auto, follow, all, pinned
}

/// How the island looks on a display without a notch.
enum VirtualStyle: String, CaseIterable {
    /// Invisible at rest; appears with activity or when the cursor comes near. Expands on hover.
    case hidden
    /// A pill that's always there. Expands on hover.
    case pill
    /// A pill that's always there. Expands only on click.
    case clickPill
}

/// Settings from the island's menu. Stored in UserDefaults.
final class Settings: ObservableObject {
    static let shared = Settings()

    @Published var music: Bool { didSet { defaults.set(music, forKey: "music") } }
    @Published var web: Bool { didSet { defaults.set(web, forKey: "web") } }
    @Published var reactiveViz: Bool { didSet { defaults.set(reactiveViz, forKey: "reactiveViz") } }
    /// EXPERIMENTAL: Now Playing from any app through a private API. Off by default.
    @Published var anyApp: Bool { didSet { defaults.set(anyApp, forKey: "anyApp") } }
    @Published var power: Bool { didSet { defaults.set(power, forKey: "power") } }
    @Published var volume: Bool { didSet { defaults.set(volume, forKey: "volume") } }
    @Published var devices: Bool { didSet { defaults.set(devices, forKey: "devices") } }
    @Published var codex: Bool { didSet { defaults.set(codex, forKey: "codex") } }
    @Published var fileShelf: Bool { didSet { defaults.set(fileShelf, forKey: "fileShelf") } }
    @Published var downloads: Bool { didSet { defaults.set(downloads, forKey: "downloads") } }
    @Published var expandOnHover: Bool { didSet { defaults.set(expandOnHover, forKey: "expandOnHover") } }
    @Published var haptics: Bool { didSet { defaults.set(haptics, forKey: "haptics") } }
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

    private let defaults = UserDefaults.standard

    private init() {
        defaults.register(defaults: [
            "music": true, "web": true, "reactiveViz": true, "updateCheck": true, "power": true, "volume": true, "devices": true,
            "downloads": true, "codex": true, "fileShelf": true,
            "expandOnHover": true, "haptics": true, "showInFullscreen": true, "menuBarIcon": true, "virtualIsland": true,
        ])
        music = defaults.bool(forKey: "music")
        web = defaults.bool(forKey: "web")
        reactiveViz = defaults.bool(forKey: "reactiveViz")
        anyApp = defaults.bool(forKey: "anyApp")
        power = defaults.bool(forKey: "power")
        volume = defaults.bool(forKey: "volume")
        devices = defaults.bool(forKey: "devices")
        codex = defaults.bool(forKey: "codex")
        fileShelf = defaults.bool(forKey: "fileShelf")
        downloads = defaults.bool(forKey: "downloads")
        expandOnHover = defaults.bool(forKey: "expandOnHover")
        haptics = defaults.bool(forKey: "haptics")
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
