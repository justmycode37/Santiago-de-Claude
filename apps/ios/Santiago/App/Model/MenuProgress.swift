import CoreGraphics

/// How far the side menu is in while a finger moves it: 0 away, 1 all of it.
nonisolated enum MenuProgress {
    /// The way of the finger that brings the whole menu in. (Shorter than the screen: a thumb does not reach across it.)
    static let width: CGFloat = 230

    /// - Parameters:
    ///   - start: where the menu was when the finger came down
    ///   - moved: how far the finger has gone to the right
    static func at(_ start: CGFloat, moved: CGFloat, isRightToLeft: Bool) -> CGFloat {
        min(1, max(0, start + inwards(moved, isRightToLeft) / width))
    }

    /// Whether it opens as the finger is lifted: where it would come to rest. A quick flick is enough, either way.
    static func opens(_ progress: CGFloat, speed: CGFloat, isRightToLeft: Bool) -> Bool {
        progress + inwards(speed, isRightToLeft) * 0.18 / width > 0.5
    }

    /// Whether a movement that begins is one for the menu: across rather than up or down, and in the direction that is left to go.
    static func begins(_ speed: CGPoint, isOpen: Bool, isRightToLeft: Bool) -> Bool {
        let across = inwards(speed.x, isRightToLeft)
        return abs(speed.x) > abs(speed.y) * 1.4 && (isOpen ? across < 0 : across > 0)
    }

    private static func inwards(_ x: CGFloat, _ isRightToLeft: Bool) -> CGFloat {
        isRightToLeft ? -x : x
    }
}
