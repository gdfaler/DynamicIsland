import AppKit
import Combine

/// What the island is showing right now and how big it is.
final class IslandModel: ObservableObject {
    let activities: IslandActivities
    let power: PowerMonitor
    var settings: Settings { activities.settings }
    var media: NowPlaying { activities.media }
    var timer: CountdownTimer { activities.timer }
    var downloads: DownloadMonitor { activities.downloads }
    var codex: CodexMonitor { activities.codex }
    var shelf: FileShelf { activities.shelf }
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
    @Published private(set) var videoOnDisplay = false
    func setVideoOnDisplay(_ value: Bool) {
        if videoOnDisplay != value { videoOnDisplay = value }
    }
    var hiddenForVideo: Bool {
        videoOnDisplay && settings.hideDuringVideo && settings.web && (profile.fullscreen ?? settings.showInFullscreen)
            && !isHovering && !isExpanded && !isFileTarget && alert == nil
    }

    /// While hidden, only the narrow band above the camera can wake the island.
    func revealsVideoControls(at point: CGPoint) -> Bool {
        isShown && hiddenForVideo && (0...12).contains(point.y) && abs(point.x) <= notch.width * scale / 2 + 18
    }

    @Published private(set) var isExpanded = false
    @Published private(set) var isHovering = false
    @Published private(set) var overBubble = false
    @Published private var menuPointerX: CGFloat?
    var exposesMenuBar: Bool { menuPointerX != nil }
    private var menuApproach = MenuBarApproach()
    private var swiping = false
    @Published private(set) var alert: IslandAlert?
    let artworkHover = ArtworkHover()
    private var rest = HoverRest()
    private var pointer = CGPoint.zero
    private var didSwipe = false

    /// A release the user hasn't opened yet: the expanded island shows a chip for it.
    @Published var pendingUpdate: String?
    /// Opens the release page; set by the app. A tap on an "update available" alert calls it.
    var openUpdate: (() -> Void)?

    private var contentWatch: AnyCancellable?
    private var alertWatch: AnyCancellable?
    private var pendingExpansion: DispatchWorkItem?
    private var pendingCollapse: DispatchWorkItem?
    private var pendingDismissal: DispatchWorkItem?

    init(activities: IslandActivities, power: PowerMonitor, meter: AudioMeter, updates: UpdateChecker? = nil) {
        self.activities = activities
        self.meter = meter
        self.power = power
        if let updates {
            updates.$pending.map { $0?.version }.removeDuplicates().assign(to: &$pendingUpdate)
        }
        observeContent()
        // Alert lifetimes still matter during a hand-off to another screen.
        alertWatch = codex.$status.dropFirst().sink { [weak self] status in
            guard let self else { return }
            switch self.alert?.kind {
            case .codexPermission where status?.needsPermission != true, .codexDone where status != nil:
                self.pendingDismissal?.cancel()
                self.alert = nil
            default: break
            }
        }
    }

    private func observeContent() {
        guard isShown else {
            contentWatch = nil
            return
        }
        contentWatch = Publishers.MergeMany([
            settings.objectWillChange, media.objectWillChange, power.objectWillChange, timer.objectWillChange,
            downloads.objectWillChange, codex.objectWillChange, shelf.objectWillChange, activities.objectWillChange
        ]).sink { [weak self] in self?.objectWillChange.send() }
    }

    // MARK: - State

    // The island enables sources per settings, so the track already reflects them — no need to re-check.
    var showsMusic: Bool { allows(.music) && media.track != nil }
    var musicIsLive: Bool { allows(.music) && media.isLive }

    private var arrangement: (primary: Activity?, secondary: Activity?) {
        activities.arrangement(hiding: profile.hidden)
    }

    /// What the collapsed island itself shows.
    var primaryActivity: Activity? { arrangement.primary }

    /// The second activity, detached into a bubble beside the collapsed island.
    var bubble: Activity? { presentation == .compact ? arrangement.secondary : nil }

    static let bubbleGap: CGFloat = 6
    var bubbleSize: CGFloat { notch.height - 4 }

    func swapActivities() {
        guard let other = bubble else { return }
        activities.promoted = other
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
        guard isShown, !hiddenForVideo else { return 0 }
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
        // isShown itself refreshes the whole view from the latest shared state.
        observeContent()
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
        return isShown && !hiddenForVideo && allows(.shelf) && settings.fileShelf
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
    var showsDownloads: Bool {
        guard allows(.download) else { return false }
        if case .downloaded = alert?.kind { return true }
        return downloads.state != nil
    }

    // A completion is briefly visible even if a different chat is still running.
    var codexPanelStatus: CodexStatus? { alert?.kind == .codexDone ? nil : codex.status }

    // Looking at the timer in an open island doesn't rearrange the compact
    // activities on this display or change the other displays' selection.
    @Published private var expandedSelection: Activity?
    private var timerTransitionUntil = Date.distantPast

    var showsTimerDetail: Bool {
        allows(.timer) && timer.isActive && (!showsMusic || (expandedSelection ?? primaryActivity) == .timer)
    }

    func selectExpanded(_ activity: Activity) {
        guard isExpanded else { return }
        switch activity {
        case .timer where allows(.timer) && timer.isActive:
            // Presets are below the new, shorter panel. Allow time to move up
            // without capturing clicks in the vacated space.
            timerTransitionUntil = Date().addingTimeInterval(1.25)
        case .music where showsMusic:
            timerTransitionUntil = .distantPast
        default: return
        }
        expandedSelection = activity
    }

    var panelWidth: CGFloat {
        let timerOnly = showsTimerDetail && !showsShelf && !showsDownloads && !showsCodexPanel && pendingUpdate == nil
        return IslandLayout.panelWidth(timerOnly: timerOnly, isVirtual: isVirtual, notchWidth: notch.width)
    }

    var expandedHeight: CGFloat {
        let main = showsTimerDetail ? TimerDetail.height : (showsMusic ? MusicPanel.height : ClockPanel.height)
        return notch.height + main
            + (allows(.timer) ? TimerPanel.height : 12)
            + (showsDownloads ? DownloadPanel.height : 0)
            + (showsCodexPanel ? CodexPanel.height : 0)
            + (showsShelf ? ShelfPanel.height : 0)
    }

    var layout: IslandLayout {
        let lifted = isHovering && !overBubble
        switch presentation {
        case .fileDrop:
            return .fileDrop(notch: notch, ear: alert?.earWidth ?? 0, expandedHeight: isExpanded ? expandedHeight : nil)
        case .expanded:
            return .panel(width: panelWidth, height: expandedHeight)
        case .alert(let alert):
            return .compact(notch: notch, ear: alert.earWidth, lifted: lifted)
        case .compact:
            return .compact(notch: notch, ear: (primaryActivity ?? .music).earWidth, lifted: lifted)
        case .idle:
            return .resting(notch: notch, scale: scale, isVirtual: isVirtual, lifted: lifted)
        }
    }

    // MARK: - Cursor

    private var bubbleSpan: CGFloat { bubble == nil ? 0 : Self.bubbleGap + bubbleSize }

    func menuReveal(for box: IslandLayout) -> MenuBarReveal {
        guard let x = menuPointerX else { return MenuBarReveal() }
        return MenuBarReveal(pointerX: x, edge: box.width * scale / 2, bubbleSpan: bubbleSpan * scale)
    }

    func resetMenuAccess() {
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
        artworkHover.update(nil)
        guard isHovering else { return }
        isHovering = false
        swiping = false
        overBubble = false
        rest.reset()
        pendingExpansion?.cancel()
        if isExpanded && !isFileTarget && !interacting {
            let delay = showsTimerDetail ? max(0.35, timerTransitionUntil.timeIntervalSinceNow) : 0.35
            schedule(&pendingCollapse, after: delay) { [weak self] in self?.collapse() }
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

    private var coverRect: CGRect {
        CGRect(x: -panelWidth / 2 + 20, y: notch.height + (showsShelf ? ShelfPanel.height : 0) + 8,
               width: 56, height: 56)
    }

    func pointAtCover(_ point: CGPoint) {
        guard isExpanded, showsMusic, !showsTimerDetail, !isFileTarget else {
            if artworkHover.direction != nil { artworkHover.update(nil) }
            return
        }
        artworkHover.update(CGPoint(x: point.x / scale, y: point.y / scale), in: coverRect)
    }

    /// Sideways: the next or previous track, or swap the two activities when there's no track to skip.
    /// Down expands; up collapses, or dismisses an alert.
    /// The source label and its artwork switch players. Other areas retain track navigation.
    func isPlayerTarget(_ point: CGPoint) -> Bool {
        guard showsMusic, media.playerIDs.count > 1 else { return false }
        if !isExpanded {
            return presentation == .compact && primaryActivity == .music && point.x < -notch.width / 2
        }
        return (point.y <= notch.height && point.x < -notch.width / 2)
            || (!showsTimerDetail && coverRect.contains(point))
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
            if isExpanded, showsTimerDetail, showsMusic {
                selectExpanded(.music)
                haptic(.levelChange)
            } else if overPlayer {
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
        artworkHover.update(nil)
        pendingCollapse?.cancel()
        interacting = false
        isExpanded = false
        expandedSelection = nil
        timerTransitionUntil = .distantPast
    }

    // MARK: - Feedback alongside the system indicators

    @Published private(set) var powerFlash: Date?
    @Published private var outputSilent = false
    var mutedBars: Bool { settings.volume && outputSilent }
    private var powerRelease: DispatchWorkItem?

    func setOutputSilent(_ value: Bool) {
        if value != outputSilent { outputSilent = value }
    }

    private var acceptsFeedback: Bool {
        guard isShown, !exposesMenuBar, !isFileTarget else { return false }
        if case .updating = alert?.kind { return false }
        if case .alert = presentation { return false }
        return true
    }

    func connectedToPower() {
        guard acceptsFeedback else { return }
        powerFlash = Date()
        schedule(&powerRelease, after: ChargeGlint.duration) { [weak self] in self?.powerFlash = nil }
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
