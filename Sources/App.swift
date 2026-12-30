// DynamicIsland — turns the MacBook notch into an iPhone-style dynamic island.
//
//  At rest the island hides behind the camera cutout. When there is something to show, it stretches sideways:
//    • a track playing in Music — artwork on the left, equalizer on the right;
//    • a running timer — the remaining time;
//    • power and mute feedback, low battery and output device alerts.
//  Hovering the cursor (or clicking) expands the island into a panel with the player, clock and timer.
//  Settings live in the menu bar icon or the right-click menu on the island.
//
//  Build:  ./build.sh   (requires Command Line Tools: xcode-select --install)
//  On first run the tour lets people choose media sources before the system asks for access.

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
    private var subscriptions: Set<AnyCancellable> = []
    private var visualizerWatch: VisualizerRouter?

    func applicationDidFinishLaunching(_ notification: Notification) {
        menu.delegate = self
        let activities = IslandActivities(settings: settings, media: media, timer: timer,
                                          downloads: downloads, codex: codex, shelf: shelf)
        let controller = IslandController(settings: settings, menu: menu) { [weak self, power, meter, audio, updates] in
            let model = IslandModel(activities: activities, power: power, meter: meter, updates: updates)
            model.setOutputSilent(audio.silent)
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

        // Read only stored preferences. Registered defaults also exist on a clean install.
        let firstRun = Bundle.main.bundleIdentifier.map {
            WelcomeChoices.prepare(settings, domain: UserDefaults.standard.persistentDomain(forName: $0) ?? [:])
        } ?? false

        timer.onFinish = { [weak self] in self?.controller?.show(.timerDone) }
        downloads.onFinish = { [weak self] name in self?.controller?.show(.downloaded(name: name)) }
        power.onConnect = { [weak controller] in controller?.connectedToPower() }
        power.onAlert = { [weak self] kind in
            guard let self, self.settings.power else { return }
            self.controller?.show(kind)
        }
        audio.onOutputChange = { [weak self] in self?.meter.outputChanged() }
        audio.onSilenceChange = { [weak controller] silent in controller?.setOutputSilent(silent) }
        audio.devices.enabled = settings.devices
        audio.devices.currentAlert = { [weak controller] in controller?.primary?.model.alert?.kind }
        audio.devices.onAlert = { [weak self] kind in
            guard let self, self.settings.devices else { return }
            self.controller?.show(kind)
        }
        media.$fullscreenVideos.sink { [weak controller] videos in
            controller?.setFullscreenVideos(videos)
        }.store(in: &subscriptions)
        visualizerWatch = VisualizerRouter(media, meter, settings)
        power.start()
        audio.start()
        updates.$pending.map { $0 != nil }.removeDuplicates().sink { [weak self] in
            self?.updateBadge($0)
        }.store(in: &subscriptions)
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
            #if ISLAND_PREVIEW
            if ProcessInfo.processInfo.environment["ISLAND_TEST_AUTO_INSTALL"] != nil { self?.installUpdate() }
            #endif
        }

        if ProcessInfo.processInfo.environment["ISLAND_OPEN_SETTINGS"] != nil { openSettings() }

        applySettings()
        // Invalidate the subscription at the toggle, before queued progress can reach the main run loop.
        settings.$downloads.removeDuplicates().sink { [downloads] enabled in
            downloads.setEnabled(enabled)
        }.store(in: &subscriptions)
        settings.$updateCheck.removeDuplicates().sink { [updates] enabled in
            enabled ? updates.start() : updates.stop()
        }.store(in: &subscriptions)
        settings.objectWillChange.receive(on: DispatchQueue.main).sink { [weak self] _ in
            self?.applySettings()
        }.store(in: &subscriptions)
        if firstRun { settingsWindow.showWelcome(settings: settings) }
    }

    private func applySettings() {
        media.configure(localPlayers: settings.music, web: settings.web, anyApp: settings.anyApp)
        audio.devices.enabled = settings.devices
        if !settings.fileShelf, !shelf.files.isEmpty { shelf.remove(shelf.files) }
        codex.showPermissionRequests = settings.codexPermissionAlerts
        codex.setEnabled(settings.codex)
        controller?.place()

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
        #if ISLAND_PREVIEW
        let charging = NSMenuItem(title: L("Replay charging animation"), action: #selector(previewCharge), keyEquivalent: "")
        charging.target = self
        menu.addItem(charging)
        #endif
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

    #if ISLAND_PREVIEW
    @objc private func previewCharge() { controller?.previewCharge() }
    #endif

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
        #if ISLAND_PREVIEW
        // Only a test build can run the installation exercise without a dialog.
        if ProcessInfo.processInfo.environment["ISLAND_TEST_AUTO_INSTALL"] != nil {
            lastShownPercent = -1
            return installer.install(release)
        }
        #endif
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
