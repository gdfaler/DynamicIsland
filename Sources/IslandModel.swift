import AppKit
import Combine

/// A brief alert: the island stretches sideways for a couple of seconds and shows it beside the notch.
struct IslandAlert: Equatable {
    enum Kind: Equatable {
        case charging(percent: Int)
        case lowBattery(percent: Int)
        case volume(level: Double, muted: Bool)
        case device(name: String, symbol: String)
        case airPods(name: String, data: AirPods)
        case timerDone
        case update(version: String)
        /// An update being installed: the download's percentage, or nil for the steps without one.
        case updating(percent: Int?)
        case downloaded(name: String)
        case codexPermission, codexDone
    }

    var kind: Kind
    var connectionStart: Date?

    /// Same for events of one kind: volume updates in place instead of reappearing.
    var slot: Int {
        switch kind {
        case .charging: return 0
        case .lowBattery: return 1
        case .volume: return 2
        case .device, .airPods: return 3
        case .timerDone: return 4
        case .update: return 5
        case .updating: return 6
        case .downloaded: return 7
        case .codexPermission: return 8
        case .codexDone: return 9
        }
    }

    /// Width of the "ear" — the part of the island beside the notch.
    var earWidth: CGFloat {
        switch kind {
        case .charging: return 82
        case .lowBattery: return 98
        case .volume: return 84
        case .device(let name, _): return Self.textEar(name)
        case .airPods(let name, let data):
            let cells = (data.left == nil ? 0 : 1) + (data.right == nil ? 0 : 1) + (data.chargingCase == nil ? 0 : 1)
            let width: CGFloat = cells == 3 ? 169 : data.chargingCase != nil ? 145 : 126
            return max(min(Self.textEar(name) + 39, 156), width)
        case .downloaded(let name): return Self.textEar(name.isEmpty ? L("Downloaded") : name)
        case .codexPermission, .codexDone: return 116
        case .timerDone: return 76
        case .update: return 96
        case .updating: return 104
        }
    }

    private static func textEar(_ text: String) -> CGFloat {
        let font = NSFont.systemFont(ofSize: 12.5, weight: .medium)
        let width = (text as NSString).size(withAttributes: [.font: font]).width
        return min(max(ceil(width), 30), 128) + 18
    }

    var duration: TimeInterval? {
        switch kind {
        case .volume: return 1.6
        case .timerDone: return 6
        case .update: return 9
        case .updating: return nil
        case .downloaded, .airPods: return 4
        default: return 3
        }
    }
}

enum Presentation: Equatable {
    case idle
    case compact
    case alert(IslandAlert)
    case expanded
    case fileDrop
}

struct IslandLayout: Equatable {
    var width: CGFloat
    var height: CGFloat
    var bottomRadius: CGFloat
    /// Concave transition at the top sides (0 = straight vertical walls).
    var topFillet: CGFloat
    var isExpanded: Bool

    /// Inset only the approaching edge. Neither the camera gap nor the opposite
    /// shoulder moves, even when one of the shoulders is fully retracted.
    func menuInsets(_ reveal: MenuBarReveal, notchWidth: CGFloat) -> (width: CGFloat, offset: CGFloat) {
        let shoulder = max(0, (width - notchWidth) / 2)
        return (width - shoulder * (reveal.left + reveal.right), shoulder * (reveal.left - reveal.right) / 2)
    }
}

/// What the island is showing right now and how big it is.
final class IslandModel: ObservableObject {
    static let expandedWidth: CGFloat = 420

    let settings: Settings
    let media: NowPlaying
    let power: PowerMonitor
    let timer: CountdownTimer
    let downloads: DownloadMonitor
    let codex: CodexMonitor
    let shelf: FileShelf
    @Published private(set) var isFileTarget = false
    /// Sound level for the visualizer — capture turns on only while something is playing.
    let meter: AudioMeter

    /// Size of the camera cutout on the built-in display.
    @Published var notch = CGSize(width: 179, height: 32)
    /// True when there's no physical cutout and the island sits on a virtual one (invisible at rest).
    @Published var isVirtual = false
    private(set) var displayUUID = ""
    var profile: DisplayProfile { settings.profiles[displayUUID] ?? DisplayProfile() }
    func allows(_ activity: Activity) -> Bool { !profile.hidden.contains(activity) }

    func configureDisplay(_ id: String) {
        if displayUUID != id {
            displayUUID = id
            resetMenuAccess()
        }
        if let alert, !profile.permits(alert.kind) {
            pendingDismissal?.cancel()
            self.alert = nil
        }
        if isFileTarget && !canReceiveFiles { targetFiles(false) }
        if !hoverExpands { pendingExpansion?.cancel() }
    }
    /// Enlargement of the whole island (1 by default on a real notch).
    @Published var scale: CGFloat = 1
    /// Width of the island's window, to place the island on a whole pixel.
    var canvasWidth: CGFloat = 560
    /// Whether this display currently carries the island (per the "show on" mode).
    @Published private(set) var isShown = true
    @Published private(set) var isExpanded = false
    @Published private(set) var isHovering = false
    @Published private(set) var overBubble = false
    @Published private var menuPointerX: CGFloat?
    var exposesMenuBar: Bool { menuPointerX != nil }
    private var menuApproach = MenuBarApproach()
    private var swiping = false
    @Published private(set) var alert: IslandAlert?
    private let choice = ActivityChoice.shared
    private var rest = HoverRest()
    private var pointer = CGPoint.zero
    private var didSwipe = false

    /// A release the user hasn't opened yet: the expanded island shows a chip for it.
    @Published var pendingUpdate: String?
    /// Opens the release page; set by the app. A tap on an "update available" alert calls it.
    var openUpdate: (() -> Void)?

    private var subscriptions: Set<AnyCancellable> = []
    private var pendingExpansion: DispatchWorkItem?
    private var pendingCollapse: DispatchWorkItem?
    private var pendingDismissal: DispatchWorkItem?

    init(settings: Settings, media: NowPlaying, power: PowerMonitor, timer: CountdownTimer, downloads: DownloadMonitor,
         codex: CodexMonitor, meter: AudioMeter, shelf: FileShelf = FileShelf()) {
        self.shelf = shelf
        self.codex = codex
        self.downloads = downloads
        self.settings = settings
        self.meter = meter
        self.media = media
        self.power = power
        self.timer = timer
        // The island's size depends on both the activities — their changes redraw the whole island.
        for source in [settings.objectWillChange, media.objectWillChange, power.objectWillChange, timer.objectWillChange,
                       downloads.objectWillChange, codex.objectWillChange, shelf.objectWillChange,
                       ActivityChoice.shared.objectWillChange] {
            source.sink { [weak self] _ in self?.objectWillChange.send() }.store(in: &subscriptions)
        }
        // A choice made by tapping a bubble ends with the activity it was made for (checked after the change).
        for source in [media.objectWillChange, timer.objectWillChange, downloads.objectWillChange, codex.objectWillChange, shelf.objectWillChange] {
            source.sink { [weak self] _ in DispatchQueue.main.async { self?.expireChoice() } }.store(in: &subscriptions)
        }
        codex.$status.dropFirst().sink { [weak self] status in
            guard let self else { return }
            switch self.alert?.kind {
            case .codexPermission where status?.needsPermission != true, .codexDone where status != nil:
                self.pendingDismissal?.cancel()
                self.alert = nil
            default: break
            }
        }.store(in: &subscriptions)
    }

    private func expireChoice() {
        // Promotions are shared. A monitor hiding an activity must not unpin it on another.
        choice.expire(live: allActivities)
    }

    // MARK: - State

    // The island enables sources per settings, so the track already reflects them — no need to re-check.
    var showsMusic: Bool { allows(.music) && media.track != nil }
    var musicIsLive: Bool { allows(.music) && media.isLive }

    /// How far the island drops below the notch. 0 = flush with it (the straight top already removed the earlier
    /// mismatch), so it blends with the notch at rest and doesn't cover windows in fullscreen.
    static let drop: CGFloat = 0

    private var allActivities: Set<Activity> {
        var live: Set<Activity> = []
        if media.isLive { live.insert(.music) }
        if timer.isActive { live.insert(.timer) }
        if downloads.state != nil { live.insert(.download) }
        if codex.status != nil { live.insert(.codex) }
        if settings.fileShelf && !shelf.files.isEmpty { live.insert(.shelf) }
        return live
    }

    private var arrangement: (primary: Activity?, secondary: Activity?) {
        var slots = Activity.arrange(live: allActivities.subtracting(profile.hidden), promoted: choice.promoted)
        if allows(.codex), codex.status?.needsPermission == true, slots.primary != .codex {
            slots.secondary = .codex
        }
        return slots
    }

    /// What the collapsed island itself shows.
    var primaryActivity: Activity? { arrangement.primary }

    /// The second activity, detached into a bubble beside the collapsed island.
    var bubble: Activity? { presentation == .compact ? arrangement.secondary : nil }

    static let bubbleGap: CGFloat = 6
    var bubbleSize: CGFloat { notch.height - 4 }

    func swapActivities() {
        guard let other = bubble else { return }
        choice.promoted = other
        rest.hold(at: pointer)
        pendingExpansion?.cancel()
        haptic(.levelChange)
    }

    var presentation: Presentation {
        if isFileTarget && canReceiveFiles { return .fileDrop }
        if isExpanded { return .expanded }
        if let alert { return .alert(alert) }
        if primaryActivity != nil { return .compact }
        return .idle
    }

    /// 0 = the island isn't drawn (not on this display, or resting invisibly on a virtual notch), 1 = fully there.
    var visibility: Double {
        guard isShown else { return 0 }
        if isVirtual, (profile.style ?? settings.virtualStyle) == .hidden, presentation == .idle, !isHovering { return 0 }
        return 1
    }

    /// On a "click" pill the island never expands under the cursor.
    private var hoverExpands: Bool {
        (profile.hover ?? settings.expandOnHover) && !(isVirtual && (profile.style ?? settings.virtualStyle) == .clickPill)
    }

    func setShown(_ shown: Bool) {
        guard shown != isShown else { return }
        isShown = shown
        if !shown {
            resetMenuAccess()
            swiping = false
            isFileTarget = false
            pointerExited()
            pendingExpansion?.cancel()
            collapse()
        }
    }

    // Each display previews its own drop. Only the references are shared.
    var showsShelf: Bool { allows(.shelf) && settings.fileShelf && !shelf.files.isEmpty }

    var canReceiveFiles: Bool {
        if case .updating = alert?.kind { return false }
        return isShown && allows(.shelf) && settings.fileShelf
    }

    /// Logical coordinates measured from the top center. Hover slop is not a drop target.
    func containsFileDrop(_ point: CGPoint) -> Bool {
        let box = layout
        let bounds = CGRect(x: -box.width / 2, y: 0, width: box.width, height: box.height)
        let outline = NotchShape(bottomRadius: box.bottomRadius, topFillet: box.topFillet)
        if bounds.contains(point) && outline.path(in: bounds).contains(point) { return true }
        guard bubble != nil else { return false }
        let dx = point.x - (box.width / 2 + Self.bubbleGap + bubbleSize / 2)
        return hypot(dx, point.y - notch.height / 2) <= bubbleSize / 2
    }

    func targetFiles(_ targeted: Bool) {
        let target = targeted && canReceiveFiles
        guard target != isFileTarget else { return }
        isFileTarget = target
        if target {
            resetMenuAccess()
            pendingExpansion?.cancel()
            pendingCollapse?.cancel()
        } else if !isHovering && isExpanded {
            schedule(&pendingCollapse, after: 0.35) { [weak self] in self?.collapse() }
        } else if !overBubble {
            armExpansion()
        }
    }

    @discardableResult
    func receiveFiles(_ urls: [URL]) -> Bool {
        defer { targetFiles(false) }
        guard canReceiveFiles, shelf.add(urls) else { return false }
        expand()
        return true
    }

    var showsCodexPanel: Bool { allows(.codex) && (alert?.kind == .codexDone || codex.status != nil) }
    var showsDownloads: Bool { allows(.download) && downloads.state != nil }

    // A completion is briefly visible even if a different chat is still running.
    var codexPanelStatus: CodexStatus? { alert?.kind == .codexDone ? nil : codex.status }

    var expandedHeight: CGFloat {
        notch.height + (showsMusic ? MusicPanel.height : ClockPanel.height)
            + (allows(.timer) ? TimerPanel.height : 12)
            + (showsDownloads ? DownloadPanel.height : 0)
            + (showsCodexPanel ? CodexPanel.height : 0)
            + (showsShelf ? ShelfPanel.height : 0)
    }

    var layout: IslandLayout {
        // Under the cursor the island grows slightly — like the press response on iPhone.
        let lift: CGFloat = isHovering && !overBubble ? 1 : 0
        let base = notch.height + Self.drop
        switch presentation {
        case .fileDrop:
            // Keep the previous hit area inside the target when dragging onto an open panel or bubble.
            let width = isExpanded ? Self.expandedWidth : max(Self.expandedWidth, notch.width + 2 * (alert?.earWidth ?? 0) + 24)
            return IslandLayout(width: width, height: isExpanded ? expandedHeight : base + 56,
                                bottomRadius: 22, topFillet: 7, isExpanded: isExpanded)
        case .expanded:
            return IslandLayout(width: Self.expandedWidth, height: expandedHeight,
                                bottomRadius: 26, topFillet: 7, isExpanded: true)
        case .alert(let alert):
            return IslandLayout(width: notch.width + 2 * alert.earWidth + 8 * lift, height: base + 3 * lift,
                                bottomRadius: 13, topFillet: 3 * lift, isExpanded: false)
        case .compact:
            let ear: CGFloat
            switch primaryActivity {
            case .timer: ear = 54
            case .download: ear = 50
            case .shelf: ear = 42
            case .codex: ear = 62
            default: ear = 36
            }
            return IslandLayout(width: notch.width + 2 * ear + 8 * lift, height: base + 3 * lift,
                                bottomRadius: 13, topFillet: 3 * lift, isExpanded: false)
        case .idle:
            // Keep the resting shape flush with the hardware even at a larger UI scale.
            let restingHeight = isVirtual ? base : base / scale
            return IslandLayout(width: notch.width + 16 * lift, height: restingHeight + 4 * lift,
                                bottomRadius: 10, topFillet: 3 * lift, isExpanded: false)
        }
    }

    // MARK: - Cursor

    private var bubbleSpan: CGFloat { bubble == nil ? 0 : Self.bubbleGap + bubbleSize }

    func menuReveal(for box: IslandLayout) -> MenuBarReveal {
        guard let x = menuPointerX else { return MenuBarReveal() }
        return MenuBarReveal(pointerX: x, edge: box.width * scale / 2, bubbleSpan: bubbleSpan * scale)
    }

    private func resetMenuAccess() {
        menuApproach.reset()
        if exposesMenuBar { menuPointerX = nil }
    }

    /// Mouse routing changes immediately. Drawing follows distance from each original edge.
    func routeToMenu(at point: CGPoint, barHeight: CGFloat, buttonsDown: Bool) -> Bool {
        guard point.y >= 0, point.y <= barHeight + 5, isShown, !isFileTarget, !interacting, !swiping else {
            resetMenuAccess()
            return false
        }
        let edge = layout.width / 2 + (point.x > 0 ? bubbleSpan : 0)
        let reveal = menuApproach.update(at: point, barHeight: barHeight, notchEdge: notch.width * scale / 2,
                                         outerEdge: edge * scale, buttonsDown: buttonsDown)
        if reveal && !exposesMenuBar {
            pointerExited()
            pendingExpansion?.cancel()
            if isExpanded { collapse() }
        }
        let next = reveal ? point.x : nil
        if menuPointerX != next { menuPointerX = next }
        return reveal
    }

    // Native output menus and scrubbing may take the pointer beyond the island.
    private var interacting = false

    func beginInteraction() {
        pendingCollapse?.cancel()
        interacting = true
    }

    func endInteraction() {
        guard interacting else { return }
        interacting = false
        if !isHovering && isExpanded && !isFileTarget {
            schedule(&pendingCollapse, after: 0.35) { [weak self] in self?.collapse() }
        }
    }

    func pointerEntered() {
        guard !isHovering else { return }
        isHovering = true
        pendingCollapse?.cancel()
        guard !isExpanded else { return }
        haptic(.alignment)
        armExpansion()
    }

    func pointerExited() {
        guard isHovering else { return }
        isHovering = false
        swiping = false
        overBubble = false
        rest.reset()
        pendingExpansion?.cancel()
        if isExpanded && !isFileTarget && !interacting {
            schedule(&pendingCollapse, after: 0.35) { [weak self] in self?.collapse() }
        }
    }

    /// The bubble is for tapping: resting the cursor on it doesn't expand the island.
    func pointer(at location: CGPoint, overBubble: Bool) {
        pointer = location
        if self.overBubble != overBubble { self.overBubble = overBubble }
        if overBubble {
            rest.hold(at: location)
            pendingExpansion?.cancel()
        } else if rest.release(at: location) {
            armExpansion()
        }
    }

    private func armExpansion() {
        guard isHovering, !exposesMenuBar, !isExpanded, !isFileTarget, hoverExpands, !rest.isHolding else { return }
        schedule(&pendingExpansion, after: 0.28) { [weak self] in self?.userExpand() }
    }

    /// Check when the gesture or hover delay completes: an install may have begun in between.
    func userExpand() {
        guard !isFileTarget, !exposesMenuBar else { return }
        if case .updating = alert?.kind { return }
        expand()
    }

    // MARK: - Gestures

    /// Fingers are on the trackpad over the island: don't expand under them mid-gesture.
    func gestureBegan() {
        swiping = true
        didSwipe = false
        pendingExpansion?.cancel()
    }

    /// A touch that turned out not to be a swipe leaves hover expansion as it was.
    func gestureEnded() {
        swiping = false
        if !didSwipe { armExpansion() }
    }

    /// Sideways: the next or previous track, or swap the two activities when there's no track to skip.
    /// Down expands; up collapses, or dismisses an alert.
    /// The source label and its artwork switch players. Other areas retain track navigation.
    func isPlayerTarget(_ point: CGPoint) -> Bool {
        guard showsMusic, media.playerIDs.count > 1 else { return false }
        let left = -layout.width / 2
        if !isExpanded {
            return presentation == .compact && primaryActivity == .music && point.x < -notch.width / 2
        }
        let artTop = notch.height + (showsShelf ? ShelfPanel.height : 0) + 8
        return (point.y <= notch.height && point.x < -notch.width / 2)
            || CGRect(x: left + 20, y: artTop, width: 56, height: 56).contains(point)
    }

    func swipe(_ direction: SwipeDirection, overPlayer: Bool = false) {
        didSwipe = true
        switch direction {
        case .down:
            userExpand()
        case .up:
            if isExpanded {
                collapse()
                haptic(.levelChange)
            } else if let alert {
                if case .updating = alert.kind { return }
                pendingDismissal?.cancel()
                self.alert = nil
                haptic(.levelChange)
            }
        case .left, .right:
            if case .alert = presentation { return }
            if overPlayer {
                // A source may have closed since gestureBegan. Never turn a player swipe into a skip.
                if showsMusic, media.cyclePlayer(forward: direction == .left) { haptic(.alignment) }
            } else if showsMusic, media.canSkip, isExpanded || primaryActivity == .music {
                direction == .left ? media.next() : media.previous()
                haptic(.alignment)
            } else {
                swapActivities()
            }
        }
    }

    /// A tap on the island: an "update" alert opens the release page, anything else expands the island.
    func tapped() {
        if case .update = alert?.kind {
            alert = nil
            pendingDismissal?.cancel()
            openUpdate?()
        } else {
            userExpand()
        }
    }

    func expand() {
        pendingExpansion?.cancel()
        guard !isExpanded else { return }
        isExpanded = true
        haptic(.levelChange)
    }

    func collapse() {
        pendingCollapse?.cancel()
        interacting = false
        isExpanded = false
    }

    // MARK: - Alerts

    func show(_ kind: IslandAlert.Kind, replay: Bool = false) {
        guard profile.permits(kind) else { return }
        if case .updating = kind {
            isFileTarget = false
            pendingExpansion?.cancel()
            if isExpanded { collapse() }
        } else if case .updating = alert?.kind {
            return
        }
        var alert = IslandAlert(kind: kind)
        if case .airPods(let name, _) = kind {
            if !replay, case .airPods(let old, _) = self.alert?.kind, old == name {
                alert.connectionStart = self.alert?.connectionStart
            } else {
                alert.connectionStart = Date()
            }
        }
        self.alert = alert
        pendingDismissal?.cancel()
        if let duration = alert.duration {
            schedule(&pendingDismissal, after: duration) { [weak self] in self?.alert = nil }
        }
    }

    func installationFailed() {
        if case .updating = alert?.kind { alert = nil }
    }

    private func schedule(_ slot: inout DispatchWorkItem?, after delay: TimeInterval, _ action: @escaping () -> Void) {
        slot?.cancel()
        let item = DispatchWorkItem(block: action)
        slot = item
        DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: item)
    }

    private func haptic(_ pattern: NSHapticFeedbackManager.FeedbackPattern) {
        guard settings.haptics else { return }
        NSHapticFeedbackManager.defaultPerformer.perform(pattern, performanceTime: .now)
    }
}
