// DynamicIsland — turns the MacBook notch into an iPhone-style dynamic island.
//
//  At rest the island hides behind the camera cutout. When there is something to show, it stretches sideways:
//    • a track playing in Music — artwork on the left, equalizer on the right;
//    • a running timer — the remaining time;
//    • charger plugged in, battery low, volume or output device changed — a brief alert.
//  Hovering the cursor (or clicking) expands the island into a panel with the player, clock and timer.
//  Settings live in the menu bar icon or the right-click menu on the island.
//
//  Build:  ./build.sh   (requires Command Line Tools: xcode-select --install)
//  Needs no permissions up front, except one: on the first track macOS asks whether it may control Music.

import AppKit
import Combine

@main
enum DynamicIslandApp {
    @MainActor static func main() {
        let app = NSApplication.shared
        let delegate = AppDelegate()
        app.delegate = delegate
        // No Dock icon and no menu bar of its own.
        app.setActivationPolicy(.accessory)
        withExtendedLifetime(delegate) { app.run() }
    }
}

final class AppDelegate: NSObject, NSApplicationDelegate, NSMenuDelegate {
    private let settings = Settings.shared
    private let media = NowPlaying(preferences: .standard)
    private let power = PowerMonitor()
    private let audio = AudioMonitor()
    private let timer = CountdownTimer()
    private let codex = CodexMonitor()
    private let shelf = FileShelf()
    private let downloads = DownloadMonitor()
    private let meter = AudioMeter()
    private let updates = UpdateChecker()
    private let settingsWindow = SettingsWindowController()
    private let installer = SelfUpdater()
    private var lastShownPercent = -1

    private let menu = NSMenu()
    private var controller: IslandController?
    private var statusItem: NSStatusItem?
    private var settingsWatch: AnyCancellable?
    private var visualizerWatch: VisualizerRouter?

    func applicationDidFinishLaunching(_ notification: Notification) {
        menu.delegate = self
        let controller = IslandController(settings: settings, menu: menu) { [self] in
            let model = IslandModel(settings: settings, media: media, power: power, timer: timer,
                                    downloads: downloads, codex: codex, meter: meter, shelf: shelf)
            model.openUpdate = { [weak self] in self?.installUpdate() }
            return model
        }
        self.controller = controller
        codex.onPermission = { [weak self] in self?.controller?.show(.codexPermission) }
        codex.onFinish = { [weak self] in self?.controller?.show(.codexDone) }

        if let dir = ProcessInfo.processInfo.environment["ISLAND_SNAPSHOT_DIR"] {
            if let primary = controller.primary {
                Snapshots.run(model: primary.model, panel: primary.panel, into: dir)
            }
            return
        }

        timer.onFinish = { [weak self] in self?.controller?.show(.timerDone) }
        downloads.onFinish = { [weak self] name in self?.controller?.show(.downloaded(name: name)) }
        power.onAlert = { [weak self] kind in
            guard let self, self.settings.power else { return }
            self.controller?.show(kind)
        }
        audio.onOutputChange = { [weak self] in self?.meter.outputChanged() }
        audio.onVolume = { [weak self] kind in
            guard let self, self.settings.volume else { return }
            self.controller?.show(kind)
        }
        audio.devices.enabled = settings.devices
        audio.devices.currentAlert = { [weak controller] in controller?.primary?.model.alert?.kind }
        audio.devices.onAlert = { [weak self] kind in
            guard let self, self.settings.devices else { return }
            self.controller?.show(kind)
        }
        visualizerWatch = VisualizerRouter(media, meter, settings)
        power.start()
        audio.start()
        updates.onPendingChange = { [weak self] release in
            self?.controller?.setPendingUpdate(release?.version)
            self?.updateBadge(release != nil)
        }
        installer.onPhase = { [weak self] phase in
            guard let self else { return }
            switch phase {
            case .downloading(let fraction):
                let percent = Int(fraction * 100)
                guard percent != self.lastShownPercent else { return }
                self.lastShownPercent = percent
                self.controller?.show(.updating(percent: percent))
            case .verifying, .installing:
                self.controller?.show(.updating(percent: nil))
            }
        }
        installer.onFailure = { [weak self] message in
            self?.lastShownPercent = -1
            self?.controller?.installationFailed()
            self?.offerReleasePage(title: L("Couldn't install the update"), detail: message)
        }
        updates.onNewVersion = { [weak self] release in
            self?.controller?.show(.update(version: release.version))
            if ProcessInfo.processInfo.environment["ISLAND_TEST_AUTO_INSTALL"] != nil { self?.installUpdate() }
        }

        if ProcessInfo.processInfo.environment["ISLAND_OPEN_SETTINGS"] != nil { openSettings() }

        applySettings()
        settingsWatch = settings.objectWillChange.receive(on: DispatchQueue.main).sink { [weak self] _ in
            self?.applySettings()
        }
    }

    private func applySettings() {
        media.configure(localPlayers: settings.music, web: settings.web, anyApp: settings.anyApp)
        audio.devices.enabled = settings.devices
        downloads.setEnabled(settings.downloads)
        if !settings.fileShelf, !shelf.files.isEmpty { shelf.remove(shelf.files) }
        codex.showPermissionRequests = settings.codexPermissionAlerts
        codex.setEnabled(settings.codex)
        controller?.place()
        settings.updateCheck ? updates.start() : updates.stop()

        if settings.menuBarIcon, statusItem == nil {
            let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
            item.button?.image = ["platter.filled.top.iphone", "rectangle.topthird.inset.filled", "capsule.fill"]
                .lazy.compactMap { NSImage(systemSymbolName: $0, accessibilityDescription: "DynamicIsland") }.first
            item.menu = menu
            statusItem = item
            badge = nil
            updateBadge(hasBadge)
        } else if !settings.menuBarIcon, let item = statusItem {
            NSStatusBar.system.removeStatusItem(item)
            statusItem = nil
        }
    }

    // MARK: - Menu

    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()
        let preferences = NSMenuItem(title: L("Settings…"), action: #selector(openSettings), keyEquivalent: ",")
        preferences.target = self
        menu.addItem(preferences)
        let update: NSMenuItem
        if let release = updates.available {
            update = NSMenuItem(title: String(format: L("Update available: v%@ — install…"), release.version),
                                action: #selector(installUpdate), keyEquivalent: "")
        } else {
            update = NSMenuItem(title: L("Check for updates…"), action: #selector(checkForUpdates), keyEquivalent: "")
        }
        update.target = self
        menu.addItem(update)
        menu.addItem(.separator())
        menu.addItem(NSMenuItem(title: L("Quit DynamicIsland"), action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q"))
    }

    /// A green dot on the menu bar icon while there's an update the user hasn't looked at. It's a separate view over
    /// the (template) icon, so the icon itself still follows the menu bar's light/dark appearance.
    private var hasBadge = false
    private var badge: NSView?
    private func updateBadge(_ on: Bool) {
        hasBadge = on
        guard let button = statusItem?.button else { return }
        if badge == nil {
            let dot = NSView(frame: NSRect(x: button.bounds.maxX - 9, y: button.bounds.maxY - 9, width: 7, height: 7))
            dot.wantsLayer = true
            dot.layer?.backgroundColor = NSColor.systemGreen.cgColor
            dot.layer?.cornerRadius = 3.5
            dot.autoresizingMask = [.minXMargin, .minYMargin]
            button.addSubview(dot)
            badge = dot
        }
        badge?.isHidden = !on
    }

    @objc private func openSettings() {
        settingsWindow.show(settings: settings, checkForUpdates: { [weak self] in self?.checkForUpdates() },
                            replayAirPods: { [weak self] in
            #if ISLAND_PREVIEW
            self?.controller?.previewAirPods()
            #endif
        })
    }

    /// Asks, then downloads and installs the new version over this one and restarts.
    @objc private func installUpdate() {
        guard let release = updates.available, !installer.isBusy else { return }
        if let reason = SelfUpdater.blocker(for: release) {
            return offerReleasePage(title: String(format: L("DynamicIsland v%@ is available"), release.version), detail: reason)
        }
        // Test hook: install without asking (used to try the whole update on a copy of the app).
        if ProcessInfo.processInfo.environment["ISLAND_TEST_AUTO_INSTALL"] != nil {
            lastShownPercent = -1
            return installer.install(release)
        }
        let alert = NSAlert()
        alert.messageText = String(format: L("Install DynamicIsland v%@?"), release.version)
        alert.informativeText = L("The update is downloaded from GitHub, checked against its published checksum and replaces this copy; the app then restarts. Your settings are kept. macOS may ask for some permissions again.")
        alert.addButton(withTitle: L("Install and restart"))
        alert.addButton(withTitle: L("Release notes"))
        alert.addButton(withTitle: L("Cancel"))
        NSApp.activate(ignoringOtherApps: true)
        switch alert.runModal() {
        case .alertFirstButtonReturn:
            updates.acknowledge()
            lastShownPercent = -1
            installer.install(release)
        case .alertSecondButtonReturn:
            updates.openReleasePage()
        default:
            break
        }
    }

    private func offerReleasePage(title: String, detail: String) {
        let alert = NSAlert()
        alert.messageText = title
        alert.informativeText = detail
        alert.addButton(withTitle: L("Open release page"))
        alert.addButton(withTitle: L("OK"))
        NSApp.activate(ignoringOtherApps: true)
        if alert.runModal() == .alertFirstButtonReturn { updates.openReleasePage() }
    }

    @objc private func checkForUpdates() {
        updates.check(userInitiated: true) { [weak self] result in
            switch result {
            case .success(.some): self?.installUpdate()    // the island announces it too
            case .success(.none):
                self?.report(L("You're up to date"),
                             String(format: L("DynamicIsland %@ is the latest version."), UpdateChecker.currentVersion))
            case .failure(let error):
                self?.report(L("Couldn't check for updates"), error.localizedDescription)
            }
        }
    }

    private func report(_ title: String, _ detail: String) {
        let alert = NSAlert()
        alert.messageText = title
        alert.informativeText = detail
        NSApp.activate(ignoringOtherApps: true)
        alert.runModal()
    }
}
