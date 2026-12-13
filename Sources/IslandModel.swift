import AppKit
import Combine

/// A brief alert: the island stretches sideways for a couple of seconds and shows it beside the notch.
struct IslandAlert: Equatable {
    enum Kind: Equatable {
        case charging(percent: Int)
        case lowBattery(percent: Int)
        case volume(level: Double, muted: Bool)
        case device(name: String, symbol: String)
        case timerDone
        case update(version: String)
        /// An update being installed: the download's percentage, or nil for the steps without one.
        case updating(percent: Int?)
        case downloaded(name: String)
        case codexPermission, codexDone
    }

    var kind: Kind

    /// Same for events of one kind: volume updates in place instead of reappearing.
    var slot: Int {
        switch kind {
        case .charging: return 0
        case .lowBattery: return 1
        case .volume: return 2
        case .device: return 3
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
        case .downloaded: return 4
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
    /// Enlargement of the whole island (1 on a real notch).
    @Published var scale: CGFloat = 1
    /// Width of the island's window, to place the island on a whole pixel.
    var canvasWidth: CGFloat = 560
    /// Whether this display currently carries the island (per the "show on" mode).
    @Published private(set) var isShown = true
    @Published private(set) var isExpanded = false
    @Published private(set) var isHovering = false
    @Published private(set) var overBubble = false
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
        choice.expire(live: liveActivities)
    }

    // MARK: - State

    // The island enables sources per settings, so the track already reflects them — no need to re-check.
    var showsMusic: Bool { media.track != nil }
    var musicIsLive: Bool { media.isLive }

    /// How far the island drops below the notch. 0 = flush with it (the straight top already removed the earlier
    /// mismatch), so it blends with the notch at rest and doesn't cover windows in fullscreen.
    static let drop: CGFloat = 0

    private var liveActivities: Set<Activity> {
        var live: Set<Activity> = []
        if musicIsLive { live.insert(.music) }
        if timer.isActive { live.insert(.timer) }
        if downloads.state != nil { live.insert(.download) }
        if codex.status != nil { live.insert(.codex) }
        if showsShelf { live.insert(.shelf) }
        return live
    }

    private var arrangement: (primary: Activity?, secondary: Activity?) {
        var slots = Activity.arrange(live: liveActivities, promoted: choice.promoted)
        if codex.status?.needsPermission == true, slots.primary != .codex {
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
        if isVirtual, settings.virtualStyle == .hidden, presentation == .idle, !isHovering { return 0 }
        return 1
    }

    /// On a "click" pill the island never expands under the cursor.
    private var hoverExpands: Bool {
        settings.expandOnHover && !(isVirtual && settings.virtualStyle == .clickPill)
    }

    func setShown(_ shown: Bool) {
        guard shown != isShown else { return }
        isShown = shown
        if !shown {
            isFileTarget = false
            pointerExited()
            pendingExpansion?.cancel()
            collapse()
        }
    }

    // Each display previews its own drop. Only the references are shared.
    var showsShelf: Bool { settings.fileShelf && !shelf.files.isEmpty }

    var canReceiveFiles: Bool {
        if case .updating = alert?.kind { return false }
        return isShown && settings.fileShelf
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

    var showsCodexPanel: Bool { alert?.kind == .codexDone || codex.status != nil }

    // A completion is briefly visible even if a different chat is still running.
    var codexPanelStatus: CodexStatus? { alert?.kind == .codexDone ? nil : codex.status }

    var expandedHeight: CGFloat {
        notch.height + (showsMusic ? MusicPanel.height : ClockPanel.height) + TimerPanel.height
            + (downloads.state != nil ? DownloadPanel.height : 0)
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
            // Exactly the notch width and a touch below it — at rest it blends with the notch.
            return IslandLayout(width: notch.width + 16 * lift, height: base + 4 * lift,
                                bottomRadius: 10, topFillet: 3 * lift, isExpanded: false)
        }
    }

    // MARK: - Cursor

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
        guard isHovering, !isExpanded, !isFileTarget, hoverExpands, !rest.isHolding else { return }
        schedule(&pendingExpansion, after: 0.28) { [weak self] in self?.userExpand() }
    }

    /// Check when the gesture or hover delay completes: an install may have begun in between.
    func userExpand() {
        guard !isFileTarget else { return }
        if case .updating = alert?.kind { return }
        expand()
    }

    // MARK: - Gestures

    /// Fingers are on the trackpad over the island: don't expand under them mid-gesture.
    func gestureBegan() {
        didSwipe = false
        pendingExpansion?.cancel()
    }

    /// A touch that turned out not to be a swipe leaves hover expansion as it was.
    func gestureEnded() {
        if !didSwipe { armExpansion() }
    }

    /// Sideways: the next or previous track, or swap the two activities when there's no track to skip.
    /// Down expands; up collapses, or dismisses an alert.
    func swipe(_ direction: SwipeDirection) {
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
            if showsMusic, media.canSkip, isExpanded || primaryActivity == .music {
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

    func show(_ kind: IslandAlert.Kind) {
        if case .updating = kind {
            isFileTarget = false
            pendingExpansion?.cancel()
            if isExpanded { collapse() }
        } else if case .updating = alert?.kind {
            return
        }
        let alert = IslandAlert(kind: kind)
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
