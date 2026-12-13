// What goes where in the collapsed island, and how a trackpad swipe is read. Plain logic, checked by the tests.

import Foundation
import Combine

/// Something ongoing the collapsed island can show. The order is the default priority.
enum Activity: CaseIterable, Equatable {
    case music, timer, download, codex, shelf

    /// iPhone-style split: one activity stays in the island, the next one detaches into a bubble beside it.
    /// `promoted` is the one the user brought to the front by tapping its bubble.
    static func arrange(live: Set<Activity>, promoted: Activity?) -> (primary: Activity?, secondary: Activity?) {
        var order = allCases.filter(live.contains)
        if let promoted, let index = order.firstIndex(of: promoted) {
            order.insert(order.remove(at: index), at: 0)
        }
        return (order.first, order.count > 1 ? order[1] : nil)
    }
}

/// The activity the user brought to the front. One for all displays, and only for as long as that activity lasts.
final class ActivityChoice: ObservableObject {
    static let shared = ActivityChoice()

    @Published var promoted: Activity?

    func expire(live: Set<Activity>) {
        if let promoted, !live.contains(promoted) { self.promoted = nil }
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
