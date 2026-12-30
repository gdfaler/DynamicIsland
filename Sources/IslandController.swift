import AppKit
import SwiftUI

/// The island window doesn't take focus away from the app the user is working with.
final class IslandPanel: NSPanel {
    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }

    // Don't let the system push the window out from under the menu bar.
    override func constrainFrameRect(_ frameRect: NSRect, to screen: NSScreen?) -> NSRect { frameRect }
}

final class IslandHostingView: NSHostingView<IslandView> {
    // Only accept file URLs over the visible island, never over the transparent canvas.
    var acceptsFilesAt: ((NSPoint) -> Bool)?

    private func canDrop(_ sender: NSDraggingInfo) -> Bool {
        sender.draggingSourceOperationMask.contains(.copy)
            && !(sender.draggingSource is ShelfDragSource)
            && rootView.model.canReceiveFiles
            && acceptsFilesAt?(sender.draggingLocation) == true
            && sender.draggingPasteboard.availableType(from: [.fileURL]) != nil
    }

    override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation {
        draggingUpdated(sender)
    }

    override func draggingUpdated(_ sender: NSDraggingInfo) -> NSDragOperation {
        let accepted = canDrop(sender)
        rootView.model.targetFiles(accepted)
        return accepted ? .copy : []
    }

    override func draggingExited(_ sender: NSDraggingInfo?) { rootView.model.targetFiles(false) }
    override func draggingEnded(_ sender: NSDraggingInfo) { rootView.model.targetFiles(false) }
    override func prepareForDragOperation(_ sender: NSDraggingInfo) -> Bool { canDrop(sender) }

    override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
        guard canDrop(sender) else { rootView.model.targetFiles(false); return false }
        return rootView.model.receiveFiles(FileShelf.read(sender.draggingPasteboard))
    }

    // The island's buttons work on the first click even though the app isn't active.
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
}

/// One island on one display: a transparent window over the notch that decides when it catches the mouse.
///
/// The window is always one size — with room for the expanded island — and the island draws and animates inside it.
/// Clicks outside the island pass through the window: it accepts the mouse only while the cursor is over the island.
final class IslandWindow {
    private static let canvas = CGSize(width: 560, height: 356)
    private var canvas: CGSize { CGSize(width: Self.canvas.width * model.scale, height: Self.canvas.height * model.scale) }

    let panel: IslandPanel
    let model: IslandModel
    let displayID: CGDirectDisplayID
    private let host: IslandHostingView
    private var hoverWatch: Timer?
    private var menuBarHeight: CGFloat = 0

    init(model: IslandModel, displayID: CGDirectDisplayID) {
        self.model = model
        self.displayID = displayID
        panel = IslandPanel(contentRect: NSRect(origin: .zero, size: Self.canvas),
                            styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = false
        panel.isMovable = false
        panel.hidesOnDeactivate = false
        panel.isReleasedWhenClosed = false
        panel.animationBehavior = .none
        panel.ignoresMouseEvents = true
        panel.acceptsMouseMovedEvents = true
        // Above the menu bar and its icons, but below drop-down menus.
        panel.level = NSWindow.Level(rawValue: NSWindow.Level.mainMenu.rawValue + 3)

        host = IslandHostingView(rootView: IslandView(model: model))
        host.sizingOptions = []
        host.safeAreaRegions = []
        panel.contentView = host
        host.registerForDraggedTypes([.fileURL])
        host.acceptsFilesAt = { [weak self] point in
            guard let self, self.panel.isVisible else { return false }
            let frame = self.panel.frame
            let local = CGPoint(x: (point.x - frame.width / 2) / self.model.scale,
                                y: (frame.height - point.y) / self.model.scale)
            let inside = self.model.containsFileDrop(local)
            if inside { self.watchHover() }
            return inside
        }
    }

    func applyFullscreenBehavior() {
        var behavior: NSWindow.CollectionBehavior = [.canJoinAllSpaces, .stationary, .ignoresCycle]
        if model.profile.fullscreen ?? model.settings.showInFullscreen { behavior.insert(.fullScreenAuxiliary) }
        panel.collectionBehavior = behavior
    }

    /// Fits the island to this display's notch — measured, so it follows the real size and display scaling —
    /// or to a virtual one on a display without a cutout.
    func place(on screen: NSScreen) {
        // The system menu bar does not grow with a custom island scale.
        menuBarHeight = max(screen.safeAreaInsets.top, NSStatusBar.system.thickness)
        model.configureDisplay(screen.uuid)
        applyFullscreenBehavior()
        let notch = screen.notch
        let scale = model.profile.scaleFactor(notched: notch != nil, global: model.settings.virtualScale,
                                              automatic: screen.autoScale)
        let centre = notch?.centre ?? screen.frame.midX
        var size = notch?.size ?? screen.virtualNotch
        // Keep the physical camera gap at its measured width when enlarging the UI.
        if notch != nil { size.width /= scale }
        if model.isVirtual != (notch == nil) { model.isVirtual = notch == nil }
        if model.scale != scale { model.scale = scale }
        if model.notch != size { model.notch = size }
        let frame = NSRect(x: centre - canvas.width / 2, y: screen.frame.maxY - canvas.height,
                           width: canvas.width, height: canvas.height)
        model.canvasWidth = frame.width
        if panel.frame != frame { panel.setFrame(frame, display: true) }
        if !panel.isVisible { panel.orderFrontRegardless() }
    }

    func close() {
        hoverWatch?.invalidate()
        panel.orderOut(nil)
        // AppKit may retain a closed panel. Detach its bars immediately on disconnect.
        panel.contentView = nil
        panel.close()
    }

    // MARK: - Mouse

    /// The island's area in screen coordinates, with a small margin so it doesn't collapse on a shaky hand.
    private var islandRect: CGRect {
        let layout = model.layout
        let scale = model.scale
        let margin: CGFloat = layout.isExpanded ? 10 : 3
        let frame = panel.frame
        let width = layout.width * scale, height = layout.height * scale
        return CGRect(x: frame.midX - width / 2 - margin, y: frame.maxY - height - margin,
                      width: width + 2 * margin, height: height + margin + 4)
    }

    /// The bubble beside the island (and the gap to it), in screen coordinates.
    private var bubbleRect: CGRect? {
        guard model.bubble != nil else { return nil }
        let scale = model.scale
        let frame = panel.frame
        let height = model.layout.height * scale
        return CGRect(x: frame.midX + model.layout.width * scale / 2, y: frame.maxY - height - 3,
                      width: (IslandModel.bubbleGap + model.bubbleSize + 3) * scale, height: height + 7)
    }

    func pointerMoved(to location: CGPoint = NSEvent.mouseLocation, buttonsDown: Bool = NSEvent.pressedMouseButtons != 0) {
        guard panel.isVisible else { return }
        // A display that doesn't carry the island lets everything through.
        guard model.isShown else {
            if !panel.ignoresMouseEvents { panel.ignoresMouseEvents = true }
            if model.isHovering { model.pointerExited() }
            return
        }
        let point = CGPoint(x: location.x - panel.frame.midX, y: panel.frame.maxY - location.y)
        if model.hiddenForVideo {
            model.resetMenuAccess()
            if buttonsDown || !model.revealsVideoControls(at: point) {
                if !panel.ignoresMouseEvents { panel.ignoresMouseEvents = true }
                return
            }
            model.pointerEntered()
            watchHover()
        }
        if model.routeToMenu(at: point, barHeight: menuBarHeight, buttonsDown: buttonsDown) {
            // Give the very first click to macOS, even while the island is animating.
            if !panel.ignoresMouseEvents { panel.ignoresMouseEvents = true }
            watchHover()
            return
        }
        let overBubble = bubbleRect?.contains(location) ?? false
        let inside = overBubble || islandRect.contains(location)
        if model.isFileTarget && (!inside || !model.canReceiveFiles) { model.targetFiles(false) }
        if panel.ignoresMouseEvents == inside { panel.ignoresMouseEvents = !inside }
        if inside != model.isHovering {
            if inside {
                model.pointerEntered()
                watchHover()
            } else {
                model.pointerExited()
            }
        }
        if inside {
            model.pointer(at: location, overBubble: overBubble)
            if model.isExpanded { model.pointAtCover(point) }
        }
    }

    /// The island also resizes under a still cursor, with no mouse events then — while it's under the cursor
    /// or expanded, the position is re-checked on a timer.
    private func watchHover() {
        guard hoverWatch == nil else { return }
        let timer = Timer(timeInterval: 0.3, repeats: true) { [weak self] timer in
            guard let self else { return timer.invalidate() }
            self.pointerMoved()
            if !self.model.isHovering && !self.model.isExpanded && !self.model.exposesMenuBar {
                timer.invalidate()
                self.hoverWatch = nil
            }
        }
        RunLoop.main.add(timer, forMode: .common)
        hoverWatch = timer
    }
}

/// Keeps an island window on every display and decides which of them carries the island, per the "show on" mode:
/// the notch display (or the main one), the display under the cursor, every display, or a pinned one.
/// Windows of displays that don't carry it are invisible; the island grows out of the notch on the one that does.
final class IslandController {
    private let settings: Settings
    private let makeModel: () -> IslandModel
    private let menu: NSMenu
    private var windows: [CGDirectDisplayID: IslandWindow] = [:]
    private var monitors: [Any] = []
    private var screenObserver: NSObjectProtocol?
    private var focusObserver: NSObjectProtocol?
    private var videos: [FullscreenVideo] = []
    private var installation: IslandAlert.Kind?
    private var swipe = SwipeRecognizer()
    private var swipingPlayer = false
    /// The display the island follows in `.follow` mode, and the one it's about to move to.
    private var followed: CGDirectDisplayID?
    private var pendingFollow: (id: CGDirectDisplayID, work: DispatchWorkItem)?

    /// The window to show in snapshots: the one carrying the island.
    var primary: IslandWindow? {
        // Screen order is stable when several islands can present a device alert.
        let connected = NSScreen.screens.compactMap { windows[$0.displayID] }
        return connected.first { $0.model.isShown } ?? connected.first
    }

    init(settings: Settings, menu: NSMenu, makeModel: @escaping () -> IslandModel) {
        self.settings = settings
        self.menu = menu
        self.makeModel = makeModel

        place()
        screenObserver = NotificationCenter.default.addObserver(
            forName: NSApplication.didChangeScreenParametersNotification, object: nil, queue: .main
        ) { [weak self] _ in self?.place() }

        focusObserver = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didActivateApplicationNotification, object: nil, queue: .main
        ) { [weak self] _ in
            guard let self, !self.videos.isEmpty else { return }
            self.refreshVideo()
        }

        let moves: NSEvent.EventTypeMask = [.mouseMoved, .leftMouseDragged]
        // While the app isn't active, mouse movements only reach the global monitor.
        if let monitor = NSEvent.addGlobalMonitorForEvents(matching: moves, handler: { [weak self] event in
            self?.pointerMoved(event)
        }) { monitors.append(monitor) }
        if let monitor = NSEvent.addLocalMonitorForEvents(matching: moves, handler: { [weak self] event in
            self?.pointerMoved(event)
            return event
        }) { monitors.append(monitor) }
        if let monitor = NSEvent.addLocalMonitorForEvents(matching: .rightMouseDown, handler: { [weak self] event in
            self?.showMenu(for: event) == true ? nil : event
        }) { monitors.append(monitor) }
        if let monitor = NSEvent.addLocalMonitorForEvents(matching: .scrollWheel, handler: { [weak self] event in
            self?.scrolled(event) == true ? nil : event
        }) { monitors.append(monitor) }
    }

    deinit {
        if let screenObserver { NotificationCenter.default.removeObserver(screenObserver) }
        if let focusObserver { NSWorkspace.shared.notificationCenter.removeObserver(focusObserver) }
        monitors.forEach { NSEvent.removeMonitor($0) }
        pendingFollow?.work.cancel()
        windows.values.forEach { $0.close() }
    }

    func connectedToPower() {
        guard installation == nil, settings.power else { return }
        windows.values.forEach { $0.model.connectedToPower() }
    }

    func setOutputSilent(_ silent: Bool) {
        windows.values.forEach { $0.model.setOutputSilent(silent) }
    }

    #if ISLAND_PREVIEW
    func previewCharge() {
        guard installation == nil else { return }
        for window in windows.values where !window.model.isFileTarget {
            let model = window.model
            model.collapse()
            // Let the context menu clear before replaying the compact gesture.
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) { [weak model] in
                model?.connectedToPower()
            }
        }
    }

    func previewAirPods() {
        guard installation == nil else { return }
        for window in windows.values where !window.model.isFileTarget {
            let model = window.model
            model.collapse()
            model.show(Snapshots.airPodsSample, replay: true)
        }
    }
    #endif

    /// An alert goes to every display's island; only the visible ones show it.
    func show(_ kind: IslandAlert.Kind) {
        if case .updating = kind { installation = kind }
        windows.values.forEach { $0.model.show(kind) }
    }

    func installationFailed() {
        installation = nil
        windows.values.forEach { $0.model.installationFailed() }
    }

    /// Matches the windows to the connected displays, fits each to its notch and re-decides which carries the island.
    func place() {
        let screens = NSScreen.screens
        let present = Set(screens.map(\.displayID))
        for id in windows.keys where !present.contains(id) {
            windows.removeValue(forKey: id)?.close()
        }
        for screen in screens {
            let window = windows[screen.displayID] ?? {
                let window = IslandWindow(model: makeModel(), displayID: screen.displayID)
                if let installation { window.model.show(installation) }
                windows[screen.displayID] = window
                return window
            }()
            window.place(on: screen)
        }
        refreshActive()
        if !videos.isEmpty { refreshVideo() }
    }

    func setFullscreenVideos(_ next: [FullscreenVideo]) {
        guard next != videos else { return }
        videos = next
        refreshVideo()
    }

    private func refreshVideo() {
        let front = NSWorkspace.shared.frontmostApplication?.bundleIdentifier
        for (id, window) in windows {
            let covered = videos.contains { $0.covers(CGDisplayBounds(id), count: windows.count, foreground: front) }
            if covered != window.model.videoOnDisplay {
                window.model.setVideoOnDisplay(covered)
                window.pointerMoved()
            }
        }
    }

    private func refreshActive() {
        let active = activeDisplays()
        for (id, window) in windows {
            window.model.setShown(active.contains(id))
            window.pointerMoved()
        }
    }

    private func activeDisplays() -> Set<CGDirectDisplayID> {
        let screens = NSScreen.screens.filter { $0.notch != nil || settings.virtualIsland }
        guard !screens.isEmpty else { return [] }
        let usual = (screens.first { $0.notch != nil } ?? screens[0]).displayID
        switch settings.displayMode {
        case .auto:
            return [usual]
        case .all:
            return Set(screens.map(\.displayID))
        case .pinned:
            return [screens.first { $0.uuid == settings.pinnedDisplay }?.displayID ?? usual]
        case .follow:
            let ids = Set(screens.map(\.displayID))
            if let followed, ids.contains(followed) { return [followed] }
            let underCursor = Self.screenUnderCursor()?.displayID
            followed = underCursor.flatMap { ids.contains($0) ? $0 : nil } ?? usual
            return [followed!]
        }
    }

    private static func screenUnderCursor() -> NSScreen? {
        let location = NSEvent.mouseLocation
        return NSScreen.screens.first { $0.frame.contains(location) }
    }

    // MARK: - Mouse

    private func pointerMoved(_ event: NSEvent) {
        // Keep the original samples even when several moves arrive on the same run-loop turn.
        let point = event.locationInWindow
        let location = event.window?.convertPoint(toScreen: point) ?? point
        windows.values.forEach { $0.pointerMoved(to: location, buttonsDown: event.type != .mouseMoved) }
        followCursor()
    }

    /// In `.follow` mode the island moves to the display the cursor has settled on — after a short pause, so a
    /// pass across a display doesn't drag it along, and never while it's expanded or showing an alert.
    private func followCursor() {
        guard settings.displayMode == .follow, let target = Self.screenUnderCursor() else { return }
        let id = target.displayID
        guard id != followed, target.notch != nil || settings.virtualIsland else {
            pendingFollow?.work.cancel()
            pendingFollow = nil
            return
        }
        guard pendingFollow?.id != id else { return }
        pendingFollow?.work.cancel()
        let work = DispatchWorkItem { [weak self] in
            guard let self else { return }
            self.pendingFollow = nil
            let busy = self.installation != nil || self.windows.values.contains {
                $0.model.isShown && ($0.model.isExpanded || $0.model.alert != nil)
            }
            guard !busy, Self.screenUnderCursor()?.displayID == id else { return }
            self.followed = id
            self.refreshActive()
        }
        pendingFollow = (id, work)
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.5, execute: work)
    }

    /// Two-finger swipes on a trackpad (or Magic Mouse) over an island. Wheel clicks and momentum don't count.
    private func scrolled(_ event: NSEvent) -> Bool {
        guard let window = windows.values.first(where: { $0.panel === event.window }) else { return false }
        guard event.hasPreciseScrollingDeltas, event.momentumPhase.isEmpty else { return true }
        if event.phase.contains(.began) {
            swipe.begin()
            let point = event.locationInWindow
            let frame = window.panel.frame
            let local = CGPoint(x: (point.x - frame.width / 2) / window.model.scale,
                                y: (frame.height - point.y) / window.model.scale)
            swipingPlayer = window.model.isPlayerTarget(local)
            window.model.gestureBegan()
        }
        // The deltas follow the content; turn them into the direction of the fingers.
        let sign: CGFloat = event.isDirectionInvertedFromDevice ? 1 : -1
        if let direction = swipe.move(dx: sign * event.scrollingDeltaX, dy: sign * event.scrollingDeltaY) {
            window.model.swipe(direction, overPlayer: swipingPlayer)
        }
        if !event.phase.isDisjoint(with: [.ended, .cancelled]) {
            swipe.end()
            window.model.gestureEnded()
        }
        return true
    }

    private func showMenu(for event: NSEvent) -> Bool {
        guard let window = windows.values.first(where: { $0.panel === event.window }),
              let view = window.panel.contentView else { return false }
        NSMenu.popUpContextMenu(menu, with: event, for: view)
        return true
    }
}
