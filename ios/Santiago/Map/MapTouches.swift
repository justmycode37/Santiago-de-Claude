import UIKit

/// Every finger on the map, as it comes, moves and goes. It recognises nothing and keeps no other from the touches; only who takes them from outside of the
/// map (the menu's swipe) ends them.
final class MapTouches: UIGestureRecognizer {
    /// All that are down now, in the order they came, and when.
    var onTouch: ((MapHand.Phase, [MapHand.Finger], Double) -> Void)?
    private var fingers: [(touch: UITouch, id: Int)] = [], came = 0

    override init(target: Any?, action: Selector?) {
        super.init(target: target, action: action)
        cancelsTouchesInView = false
        delaysTouchesEnded = false
    }

    private func tell(_ phase: MapHand.Phase, at t: Double) {
        onTouch?(phase, fingers.map { let p = $0.touch.location(in: view); return .init(id: $0.id, at: SIMD2(p.x, p.y)) }, t)
    }

    override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent) {
        for t in touches.sorted(by: { $0.timestamp < $1.timestamp }) { came += 1; fingers.append((t, came)) }
        tell(.start, at: event.timestamp)
    }

    override func touchesMoved(_ touches: Set<UITouch>, with event: UIEvent) { tell(.move, at: event.timestamp) }

    override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent) {
        fingers.removeAll { touches.contains($0.touch) }
        tell(.end, at: event.timestamp)
        if fingers.isEmpty { state = .failed }
    }

    override func touchesCancelled(_ touches: Set<UITouch>, with event: UIEvent) { state = .failed; drop(at: event.timestamp) }

    override func reset() { drop(at: ProcessInfo.processInfo.systemUptime) }

    private func drop(at t: Double) {
        guard !fingers.isEmpty else { return }
        fingers = []
        tell(.cancel, at: t)
    }

    override func canPrevent(_ other: UIGestureRecognizer) -> Bool { false }
    override func canBePrevented(by other: UIGestureRecognizer) -> Bool {
        guard let mine = view, let its = other.view else { return true }
        return !its.isDescendant(of: mine)
    }
}
