import CoreGraphics
import ImageIO
import simd

/// The edge of the screen that is up, in the world. The app stands upright on the phone whichever way it is held (portrait only), so the screen
/// does not tell: gravity does.
nonisolated enum ScreenEdge: Int, CaseIterable, Sendable {
    case top, right, bottom, left

    /// How the sensor's picture has to be turned to stand upright: it lies along the phone's long side, with its left where the screen's top is.
    var orientation: CGImagePropertyOrientation {
        switch self { case .top: .right; case .right: .up; case .bottom: .left; case .left: .down }
    }

    /// How far what lies on the screen has to turn, clockwise, to stand upright.
    var degrees: Double { switch self { case .top: 0; case .right: 90; case .bottom: 180; case .left: -90 } }

    var isSideways: Bool { self == .right || self == .left }

    /// The screen as whoever holds the phone this way sees it.
    func upright(_ screen: CGSize) -> CGSize {
        isSideways ? CGSize(width: screen.height, height: screen.width) : screen
    }

    /// Where a point of the screen lies on the upright one.
    func upright(_ p: CGPoint, on screen: CGSize) -> CGPoint {
        switch self {
        case .top: p
        case .right: CGPoint(x: p.y, y: screen.width - p.x)
        case .bottom: CGPoint(x: screen.width - p.x, y: screen.height - p.y)
        case .left: CGPoint(x: screen.height - p.y, y: p.x)
        }
    }
}

/// How the phone is held. It changes its mind only well past the middle between two ways, so that a phone held aslant does not jump to
/// and fro, and keeps it while the phone lies nearly flat (looking at the ground), where up is no edge of the screen.
nonisolated struct HeldPhone: Sendable {
    /// How far past the middle, degrees.
    static let room = 10.0
    /// How much of gravity has to run along the screen: 0 lying flat, 1 upright.
    static let least = 0.35

    private(set) var up = ScreenEdge.top

    /// `right`, `top`: how far up those edges of the screen point, −1 (down) to 1.
    mutating func feel(right: Double, top: Double) {
        guard hypot(right, top) > Self.least else { return }
        let angle = atan2(right, top) * 180 / .pi
        guard abs(GuidanceMath.turn(toward: angle, from: up.degrees)) > 45 + Self.room else { return }
        up = ScreenEdge(rawValue: (Int((angle / 90).rounded()) + 4) % 4) ?? up
    }

    /// By ARKit's camera in a world that stands on gravity: its x runs along the phone's long side, down from the screen's top, its y to the
    /// screen's right.
    mutating func feel(camera t: simd_float4x4) {
        feel(right: Double(t.columns.1.y), top: -Double(t.columns.0.y))
    }
}
