// What goes where in the collapsed island, and how a trackpad swipe is read. Plain logic, checked by the tests.

import Foundation
import Combine

/// Something ongoing the collapsed island can show. The order is the default priority.
enum Activity: String, CaseIterable, Codable {
    case music, timer, download, codex, shelf

    /// iPhone-style split: one activity stays in the island, the next one detaches into a bubble beside it.
    /// `promoted` is the one the user brought to the front by tapping its bubble.
    static func arrange(live: Set<Activity>, promoted: Activity?, permission: Bool = false) -> (primary: Activity?, secondary: Activity?) {
        var order = allCases.filter(live.contains)
        if let promoted, let index = order.firstIndex(of: promoted) {
            order.insert(order.remove(at: index), at: 0)
        }
        if permission, live.contains(.codex), order.first != .codex { return (order.first, .codex) }
        return (order.first, order.dropFirst().first)
    }
}

/// One owner for activity lifetimes across all displays. A local filter must
/// never end another display's selection. Only membership changes affect it.
final class IslandActivities: ObservableObject {
    let settings: Settings
    let media: NowPlaying
    let timer: CountdownTimer
    let downloads: DownloadMonitor
    let codex: CodexMonitor
    let shelf: FileShelf

    @Published var promoted: Activity?
    private var live: Set<Activity> = []
    private var subscriptions: Set<AnyCancellable> = []

    init(settings: Settings, media: NowPlaying, timer: CountdownTimer, downloads: DownloadMonitor,
         codex: CodexMonitor, shelf: FileShelf = FileShelf()) {
        self.settings = settings
        self.media = media
        self.timer = timer
        self.downloads = downloads
        self.codex = codex
        self.shelf = shelf
        track(.music, media.$isLive)
        track(.timer, timer.$isActive)
        track(.download, downloads.$state.map { $0 != nil })
        track(.codex, codex.$status.map { $0 != nil })
        track(.shelf, settings.$fileShelf.combineLatest(shelf.$files) { $0 && !$1.isEmpty })
    }

    private func track<P: Publisher>(_ activity: Activity, _ active: P) where P.Output == Bool, P.Failure == Never {
        active.removeDuplicates().sink { [weak self] present in
            guard let self else { return }
            if present {
                self.live.insert(activity)
            } else {
                self.live.remove(activity)
                if self.promoted == activity { self.promoted = nil }
            }
        }.store(in: &subscriptions)
    }

    func arrangement(hiding hidden: Set<Activity>) -> (primary: Activity?, secondary: Activity?) {
        Activity.arrange(live: live.subtracting(hidden), promoted: promoted, permission: codex.status?.needsPermission == true)
    }
}

/// Distances are measured in screen points from the *unmodified* outline.
/// Separate curves let the bubble move away first and keep the opposite side fixed.
struct MenuBarReveal: Equatable {
    static let reach: CGFloat = 36
    let left: CGFloat
    let right: CGFloat
    let bubble: CGFloat

    init(pointerX: CGFloat? = nil, edge: CGFloat = 0, bubbleSpan: CGFloat = 0) {
        func progress(_ distance: CGFloat) -> CGFloat {
            let t = min(1, max(0, 1 - distance / Self.reach))
            return t * t * (3 - 2 * t)
        }
        let x = pointerX ?? .infinity
        left = x < 0 ? progress(-x - edge) : 0
        right = x > 0 ? progress(x - edge) : 0
        bubble = x > 0 && bubbleSpan > 0 ? progress(x - edge - bubbleSpan) : 0
    }
}

/// Latch horizontal intent independently of how much of the island is visible.
/// Coordinates are relative to the top centre of the island, mirrored on the left.
struct MenuBarApproach {
    private var onLeft: Bool?
    private var origin: CGFloat?
    private var previousX: CGFloat?
    private var exitX: CGFloat?

    mutating func reset() { self = MenuBarApproach() }

    mutating func update(at point: CGPoint, barHeight: CGFloat, notchEdge: CGFloat,
                         outerEdge: CGFloat, buttonsDown: Bool) -> Bool {
        let left = point.x < 0
        if onLeft != left { reset() }
        let x = abs(point.x)
        let near = outerEdge + MenuBarReveal.reach
        if let limit = exitX {
            // A small exit margin keeps a menu usable through minor vertical drift
            // or a change of activity. Visual progress still follows the cursor.
            if point.y >= 0, point.y <= barHeight + 5, x >= notchEdge - 5,
               x <= max(limit, near + 5) { return true }
            reset()
        }
        guard !buttonsDown, point.y >= 0, point.y <= barHeight, x >= notchEdge else {
            reset()
            return false
        }
        onLeft = left
        let approaching = x < (previousX ?? x)
        previousX = x
        if approaching, let start = origin, start > outerEdge, x < near,
           start - x >= 4 || x <= outerEdge {
            exitX = near + 5
            origin = nil
            return true
        }
        origin = x > outerEdge ? max(origin ?? x, x) : nil
        return false
    }
}

/// Where the cursor was when it was last meant not to expand the island (on the bubble, or right after a swap).
/// The island changes size under a still cursor, so only a real movement away arms hover expansion again.
struct HoverRest {
    static let slack: CGFloat = 8

    private var spot: CGPoint?

    var isHolding: Bool { spot != nil }

    mutating func hold(at point: CGPoint) {
        spot = point
    }

    /// The cursor is on the island itself; true once it has really moved since it was held.
    mutating func release(at point: CGPoint) -> Bool {
        guard let spot, hypot(point.x - spot.x, point.y - spot.y) > Self.slack else { return false }
        self.spot = nil
        return true
    }

    mutating func reset() {
        spot = nil
    }
}

enum SwipeDirection: Equatable {
    case left, right, up, down
}

/// Turns the deltas of one two-finger gesture into at most one swipe.
struct SwipeRecognizer {
    static let threshold: CGFloat = 40

    private var travel = CGSize.zero
    /// Only a gesture seen from its beginning counts, and only once.
    private var armed = false

    mutating func begin() {
        travel = .zero
        armed = true
    }

    /// `dx` and `dy` follow the fingers: positive is to the right and down.
    mutating func move(dx: CGFloat, dy: CGFloat) -> SwipeDirection? {
        guard armed else { return nil }
        travel.width += dx
        travel.height += dy
        let (x, y) = (abs(travel.width), abs(travel.height))
        // A diagonal drag isn't a swipe.
        guard max(x, y) >= Self.threshold, max(x, y) >= 1.5 * min(x, y) else { return nil }
        armed = false
        if x > y { return travel.width > 0 ? .right : .left }
        return travel.height > 0 ? .down : .up
    }

    mutating func end() {
        armed = false
    }
}
