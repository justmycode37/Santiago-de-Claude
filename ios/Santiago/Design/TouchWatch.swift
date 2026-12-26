import UIKit

/// Tells `Haptics` that a finger is on the window, and when it has gone: only then does something that can also happen by itself answer
/// (`Haptics.answer`). It also knows a swipe from a tap (`isSwipe`). It takes no touch from anything and
/// never recognizes a gesture. (The keyboard has a window of its own.)
final class TouchWatch: UIGestureRecognizer {
    private var fingers: Set<UITouch> = []
    private var start = CGPoint.zero
    /// The finger has gone too far for a tap. SwiftUI lets a button act all the same as long as it ends on it, so that a swipe along a row
    /// chose it: the buttons ask here first (`felt`).
    private(set) static var isSwipe = false
    private static let tapReach: CGFloat = 44

    static func watch(_ window: UIWindow) {
        if window.gestureRecognizers?.contains(where: { $0 is TouchWatch }) != true { window.addGestureRecognizer(TouchWatch()) }
    }

    init() {
        super.init(target: nil, action: nil)
        (cancelsTouchesInView, delaysTouchesBegan, delaysTouchesEnded) = (false, false, false)
    }

    override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent) {
        if fingers.isEmpty {
            Haptics.touchBegins()
            Self.isSwipe = false
            start = touches.first?.location(in: nil) ?? .zero
        }
        fingers.formUnion(touches)
    }
    override func touchesMoved(_ touches: Set<UITouch>, with event: UIEvent) {
        guard !Self.isSwipe, let touch = touches.first, case let at = touch.location(in: nil) else { return }
        Self.isSwipe = hypot(at.x - start.x, at.y - start.y) > Self.tapReach || Self.isScrolling(touch.view)
    }
    /// The list or row the finger is on goes along with it: iOS can leave a slow finger on the button all the same.
    private static func isScrolling(_ view: UIView?) -> Bool {
        sequence(first: view, next: { $0?.superview }).contains { ($0 as? UIScrollView)?.isDragging == true }
    }
    override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent) { lift(touches) }
    override func touchesCancelled(_ touches: Set<UITouch>, with event: UIEvent) { lift(touches) }

    private func lift(_ touches: Set<UITouch>) {
        guard !fingers.isEmpty else { return }
        fingers.subtract(touches)
        guard fingers.isEmpty else { return }
        end()
        state = .failed // (else it would wait for ever, and iOS would not reset it)
    }

    override func reset() {
        super.reset()
        if !fingers.isEmpty { fingers = []; end() }
    }

    private func end() {
        Haptics.touchEnds()
        // (once the buttons have had their turn: VoiceOver presses one without a finger)
        guard Self.isSwipe else { return }
        Task { try? await Task.sleep(for: .milliseconds(100)); if fingers.isEmpty { Self.isSwipe = false } }
    }

    // (no other gesture ends it, and it ends none)
    override func canPrevent(_ other: UIGestureRecognizer) -> Bool { false }
    override func canBePrevented(by other: UIGestureRecognizer) -> Bool { false }
    override func shouldRequireFailure(of other: UIGestureRecognizer) -> Bool { false }
    override func shouldBeRequiredToFail(by other: UIGestureRecognizer) -> Bool { false }
}
