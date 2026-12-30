import SwiftUI

enum Palette {
    static let green = Color(red: 0.19, green: 0.82, blue: 0.35)
    static let orange = Color(red: 1.0, green: 0.62, blue: 0.04)
    static let blue = Color(red: 0.04, green: 0.52, blue: 1.0)
    static let red = Color(red: 1.0, green: 0.27, blue: 0.23)
    static let secondary = Color.white.opacity(0.55)
    static let groove = Color.white.opacity(0.18)
    static let chip = Color.white.opacity(0.12)
}

enum Motion {
    // Keep the response to a passing cursor shorter than the hover delay.
    static let hover = Animation.spring(response: 0.20, dampingFraction: 0.88)
    static let resize = Animation.spring(response: 0.32, dampingFraction: 0.88)
    static let open = Animation.spring(response: 0.47, dampingFraction: 0.90)
    static let panel = Animation.spring(response: 0.46, dampingFraction: 0.94)
    static let close = Animation.spring(response: 0.31, dampingFraction: 0.94)
    static let presence = Animation.spring(response: 0.34, dampingFraction: 0.87)
}

/// 75 → "1:15", 3725 → "1:02:05".
func fmtClock(_ seconds: TimeInterval) -> String {
    let total = max(0, Int(seconds))
    let (hours, minutes, rest) = (total / 3600, total / 60 % 60, total % 60)
    return hours > 0 ? String(format: "%d:%02d:%02d", hours, minutes, rest) : String(format: "%d:%02d", minutes, rest)
}

/// The island outline: it hangs from the top edge of the screen like the real notch — flush with the edge at the
/// top (straight corners), vertical walls on the sides, and rounded at the bottom with small concave "fillets"
/// at the corners, so the bottom blends into the menu bar instead of looking like a pasted-on rectangle.
struct NotchShape: Shape {
    var bottomRadius: CGFloat
    /// Concave fillet at the top sides; 0 = straight vertical walls.
    var topFillet: CGFloat = 0

    var animatableData: AnimatablePair<CGFloat, CGFloat> {
        get { AnimatablePair(bottomRadius, topFillet) }
        set {
            bottomRadius = newValue.first
            topFillet = newValue.second
        }
    }

    func path(in rect: CGRect) -> Path {
        let bottom = max(0, min(bottomRadius, rect.width / 2, rect.height))
        let fillet = max(0, min(topFillet, (rect.width - 2 * bottom) / 2, rect.height - bottom))
        var path = Path()
        // The top edge — flush with the screen edge.
        path.move(to: CGPoint(x: rect.minX, y: rect.minY))
        path.addLine(to: CGPoint(x: rect.maxX, y: rect.minY))
        // The right side: down, through a concave fillet if needed.
        if fillet > 0 {
            path.addLine(to: CGPoint(x: rect.maxX, y: rect.minY))
            path.addQuadCurve(to: CGPoint(x: rect.maxX - fillet, y: rect.minY + fillet),
                              control: CGPoint(x: rect.maxX - fillet, y: rect.minY))
            path.addLine(to: CGPoint(x: rect.maxX - fillet, y: rect.maxY - bottom))
            path.addArc(tangent1End: CGPoint(x: rect.maxX - fillet, y: rect.maxY),
                        tangent2End: CGPoint(x: rect.maxX - fillet - bottom, y: rect.maxY), radius: bottom)
            path.addLine(to: CGPoint(x: rect.minX + fillet + bottom, y: rect.maxY))
            path.addArc(tangent1End: CGPoint(x: rect.minX + fillet, y: rect.maxY),
                        tangent2End: CGPoint(x: rect.minX + fillet, y: rect.maxY - bottom), radius: bottom)
            path.addLine(to: CGPoint(x: rect.minX + fillet, y: rect.minY + fillet))
            path.addQuadCurve(to: CGPoint(x: rect.minX, y: rect.minY),
                              control: CGPoint(x: rect.minX + fillet, y: rect.minY))
        } else {
            path.addLine(to: CGPoint(x: rect.maxX, y: rect.maxY - bottom))
            path.addArc(tangent1End: CGPoint(x: rect.maxX, y: rect.maxY),
                        tangent2End: CGPoint(x: rect.maxX - bottom, y: rect.maxY), radius: bottom)
            path.addLine(to: CGPoint(x: rect.minX + bottom, y: rect.maxY))
            path.addArc(tangent1End: CGPoint(x: rect.minX, y: rect.maxY),
                        tangent2End: CGPoint(x: rect.minX, y: rect.maxY - bottom), radius: bottom)
        }
        path.closeSubpath()
        return path
    }
}

extension AnyTransition {
    static let activitySwap = AnyTransition.asymmetric(
        insertion: .opacity.combined(with: .scale(scale: 0.96, anchor: .top))
            .animation(.easeOut(duration: 0.29).delay(0.09)),
        removal: .opacity.combined(with: .scale(scale: 0.95, anchor: .top))
            .animation(.easeOut(duration: 0.16))
    )

    // Let the previous row clear first. Keep text at its native scale throughout.
    static let islandContent = AnyTransition.asymmetric(
        insertion: .opacity.combined(with: .offset(y: -5))
            .animation(.easeOut(duration: 0.18).delay(0.055)),
        removal: .opacity.animation(.easeOut(duration: 0.095))
    )
}

struct IslandButtonStyle: ButtonStyle {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .contentShape(Rectangle())
            .scaleEffect(configuration.isPressed && !reduceMotion ? 0.91 : 1)
            .opacity(configuration.isPressed ? 0.55 : 1)
            .animation(.spring(response: 0.22, dampingFraction: 0.78), value: configuration.isPressed)
    }
}
