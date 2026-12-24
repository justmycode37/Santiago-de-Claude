import UIKit

/// Tells `Haptics` that a finger is on the window, and when it has gone: only then does something that can also happen by itself answer
/// (`Haptics.answer`). It takes no touch from anything and never recognizes a gesture. (The keyboard has a window of its own.)
final class TouchWatch: UIGestureRecognizer {
    private var fingers: Set<UITouch> = []

    static func watch(_ window: UIWindow) {
        if window.gestureRecognizers?.contains(where: { $0 is TouchWatch }) != true { window.addGestureRecognizer(TouchWatch()) }
    }

    init() {
        super.init(target: nil, action: nil)
        (cancelsTouchesInView, delaysTouchesBegan, delaysTouchesEnded) = (false, false, false)
    }

    override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent) {
        if fingers.isEmpty { Haptics.touchBegins() }
        fingers.formUnion(touches)
    }
    override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent) { lift(touches) }
    override func touchesCancelled(_ touches: Set<UITouch>, with event: UIEvent) { lift(touches) }

    private func lift(_ touches: Set<UITouch>) {
        guard !fingers.isEmpty else { return }
        fingers.subtract(touches)
        guard fingers.isEmpty else { return }
        Haptics.touchEnds()
        state = .failed // (else it would wait for ever, and iOS would not reset it)
    }

    override func reset() {
        super.reset()
        if !fingers.isEmpty { fingers = []; Haptics.touchEnds() }
    }

    // (no other gesture ends it, and it ends none)
    override func canPrevent(_ other: UIGestureRecognizer) -> Bool { false }
    override func canBePrevented(by other: UIGestureRecognizer) -> Bool { false }
    override func shouldRequireFailure(of other: UIGestureRecognizer) -> Bool { false }
    override func shouldBeRequiredToFail(by other: UIGestureRecognizer) -> Bool { false }
}
