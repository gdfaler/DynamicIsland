import AppKit

/// A brief alert: the island stretches sideways for a couple of seconds and shows it beside the notch.
struct IslandAlert: Equatable {
    enum Kind: Equatable {
        case lowBattery(percent: Int)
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

    /// Related alerts update in place, including late battery details for AirPods.
    var slot: Int {
        switch kind {
        case .lowBattery: return 1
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
        case .lowBattery: return 98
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
        case .timerDone: return 2.35
        case .update: return 9
        case .updating: return nil
        case .downloaded: return 2.4
        case .airPods: return 4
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

extension Activity {
    var earWidth: CGFloat {
        switch self {
        case .music: return 36
        case .timer: return 54
        case .download: return 50
        case .shelf: return 42
        case .codex: return 62
        }
    }
}

/// Geometry in unscaled points, shared by drawing and pointer hit testing.
struct IslandLayout: Equatable {
    static let expandedWidth: CGFloat = 420

    var width: CGFloat
    var height: CGFloat
    var bottomRadius: CGFloat
    /// Concave transition at the top sides (0 = straight vertical walls).
    var topFillet: CGFloat
    var isExpanded: Bool

    static func panelWidth(timerOnly: Bool, isVirtual: Bool, notchWidth: CGFloat) -> CGFloat {
        guard timerOnly else { return expandedWidth }
        return isVirtual ? 333 : min(expandedWidth, max(333, notchWidth + 168))
    }

    static func panel(width: CGFloat, height: CGFloat) -> Self {
        Self(width: width, height: height, bottomRadius: 26, topFillet: 7, isExpanded: true)
    }

    static func compact(notch: CGSize, ear: CGFloat, lifted: Bool) -> Self {
        let lift: CGFloat = lifted ? 1 : 0
        return Self(width: notch.width + 2 * ear + 8 * lift, height: notch.height + 3 * lift,
                    bottomRadius: 13, topFillet: 3 * lift, isExpanded: false)
    }

    static func resting(notch: CGSize, scale: CGFloat, isVirtual: Bool, lifted: Bool) -> Self {
        // Keep the resting shape flush with the camera even at a larger UI scale.
        let height = isVirtual ? notch.height : notch.height / scale
        let lift: CGFloat = lifted ? 1 : 0
        return Self(width: notch.width + 16 * lift, height: height + 4 * lift,
                    bottomRadius: 10, topFillet: 3 * lift, isExpanded: false)
    }

    static func fileDrop(notch: CGSize, ear: CGFloat, expandedHeight: CGFloat?) -> Self {
        // Keep the previous hit area inside the target during a drag.
        let width = expandedHeight != nil ? expandedWidth : max(expandedWidth, notch.width + 2 * ear + 24)
        return Self(width: width, height: expandedHeight ?? (notch.height + 56),
                    bottomRadius: 22, topFillet: 7, isExpanded: expandedHeight != nil)
    }

    /// Inset only the approaching edge. Neither the camera gap nor the opposite
    /// shoulder moves, even when one of the shoulders is fully retracted.
    func menuInsets(_ reveal: MenuBarReveal, notchWidth: CGFloat) -> (width: CGFloat, offset: CGFloat) {
        let shoulder = max(0, (width - notchWidth) / 2)
        return (width - shoulder * (reveal.left + reveal.right), shoulder * (reveal.left - reveal.right) / 2)
    }
}
