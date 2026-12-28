import Observation
import SwiftUI

/// The side menu while a finger or a button moves it. An object of its own, so that a frame of the movement draws the menu and the blur
/// again and nothing of the pages.
@Observable
final class MenuState {
    /// 0 away, 1 all of it (`MenuProgress`).
    private(set) var progress: CGFloat = 0
    /// It is in, or on its way in.
    private(set) var isOpen = false
    /// Becomes true on the first open or swipe; while false at launch, closed menu views and blur masks are not mounted.
    private(set) var isActive = false
    /// Whether it would be in if the finger let go here without a flick: flips as the finger passes that point, either way. (What is
    /// felt there is `turn`, which does not tremble with the finger. Written only when it flips: who reads it is not drawn again at every frame.)
    private(set) var wouldOpen = false
    /// Where each of its lines stands in the list, up to its last letter, and where the list begins on the screen: the blur follows them.
    var words: [String: CGRect] = [:]
    var wordsTop: CGFloat = 0
    @ObservationIgnored private var start: CGFloat = 0
    /// Where it would open or close: felt once each time the finger passes.
    @ObservationIgnored private var turn = HapticPoint(0.5, slack: 0.04, isPast: false)

    static let motion = Animation.smooth(duration: 0.34)

    /// A button, or a tap beside it.
    func open() {
        Haptics.answer(.snap)
        if !isActive {
            (isActive, isOpen, wouldOpen) = (true, true, true)
            DispatchQueue.main.async { [weak self] in
                guard let self, self.isOpen else { return }
                withAnimation(Self.motion) { self.progress = 1 }
            }
            return
        }
        settle(true)
    }
    func close() {
        if isOpen || progress > 0 { Haptics.answer(.snap); settle(false) }
    }

    func fingerDown() {
        if !isActive { isActive = true }
        (start, turn) = (progress, HapticPoint(turn.at, slack: turn.slack, isPast: progress > turn.at))
        Haptics.prepare(.snap)
    }
    func finger(moved: CGFloat, isRightToLeft: Bool) {
        progress = MenuProgress.at(start, moved: moved, isRightToLeft: isRightToLeft)
        if progress > 0, !isActive { isActive = true }
        let now = MenuProgress.opens(progress, speed: 0, isRightToLeft: isRightToLeft)
        if now != wouldOpen { wouldOpen = now }
        if turn.passes(progress) { Haptics.play(.snap) }
    }
    func fingerUp(speed: CGFloat, isRightToLeft: Bool) {
        let opens = MenuProgress.opens(progress, speed: speed, isRightToLeft: isRightToLeft)
        if turn.settles(opens) { Haptics.play(.snap) }
        settle(opens)
    }

    private func settle(_ open: Bool) {
        if open, !isActive { isActive = true }
        if wouldOpen != open { wouldOpen = open }
        withAnimation(Self.motion) { (isOpen, progress) = (open, open ? 1 : 0) }
    }

    #if DEBUG
        /// Half way, for a picture.
        func hold(at p: CGFloat) {
            if p > 0, !isActive { isActive = true }
            (isOpen, progress) = (p > 0.5, p)
        }
    #endif
}

/// The page behind the menu is out of VoiceOver's way.
struct UnderMenu: ViewModifier {
    let menu: MenuState
    func body(content: Content) -> some View {
        content.accessibilityHidden(menu.isOpen)
    }
}

/// What the menu is made of while it moves. In the scene "menu-meter" each can be left out, to see what it costs
/// (`-- -santiago.menu-without list,foot`).
enum MenuPart: String {
    case blur, list, foot

    #if DEBUG
        private static let without = Set((UserDefaults.standard.string(forKey: "santiago.menu-without") ?? "")
            .split(separator: ",").map(String.init))
        var isLeftOut: Bool { Self.without.contains(rawValue) }
    #else
        var isLeftOut: Bool { false }
    #endif
}

/// A part of the menu that comes in with it: clearer the further it is in, from `from` on, and from the side when it `slides`.
struct MenuFade: ViewModifier {
    let menu: MenuState
    var from: CGFloat = 0
    var slides = false
    @Environment(\.accessibilityReduceMotion) private var still
    @Environment(\.layoutDirection) private var direction

    func body(content: Content) -> some View {
        let p = menu.progress
        content
            .modifier(MenuSlide(x: slides && !still ? (p - 1) * 110 * (direction == .rightToLeft ? -1 : 1) : 0)
                .ignoredByLayout())
            .opacity(max(0, (p - from) / (1 - from)))
    }
}

/// Moves what it is on across without a new layout: nothing in the menu is placed again while a finger moves it.
private struct MenuSlide: GeometryEffect {
    var x: CGFloat
    var animatableData: CGFloat { get { x } set { x = newValue } }
    func effectValue(size: CGSize)
        -> ProjectionTransform
    {
        ProjectionTransform(CGAffineTransform(translationX: x, y: 0))
    }
}

/// Known by its class: a card of the Now page goes before it (`CardFinger`).
final class MenuPan: UIPanGestureRecognizer {}

/// The finger that brings the menu in from anywhere on the page, and out again. UIKit's own recognizer: it lets lists scroll, and a row
/// of chips that can still go back, before it takes a movement for the menu's.
struct MenuSwipe: UIGestureRecognizerRepresentable {
    let menu: MenuState
    /// The page on show lets it in (the map moves with a finger, a page that was opened goes back).
    let isAllowed: Bool
    @Environment(\.layoutDirection) private var direction

    func makeCoordinator(converter: CoordinateSpaceConverter) -> Coordinator {
        Coordinator()
    }

    func makeUIGestureRecognizer(context: Context) -> MenuPan {
        let pan = MenuPan()
        pan.maximumNumberOfTouches = 1
        pan.delegate = context.coordinator
        update(context.coordinator)
        return pan
    }

    func updateUIGestureRecognizer(_ pan: MenuPan, context: Context) {
        update(context.coordinator)
    }

    private func update(_ c: Coordinator) {
        (c.menu, c.isAllowed, c.isRightToLeft) = (
            menu,
            isAllowed,
            direction == .rightToLeft
        )
    }

    func handleUIGestureRecognizerAction(_ pan: MenuPan, context: Context) {
        let mirrored = direction == .rightToLeft
        switch pan.state {
        case .began: menu.fingerDown()
        case .changed: menu.finger(moved: pan.translation(in: pan.view).x, isRightToLeft: mirrored)
        case .ended: menu.fingerUp(speed: pan.velocity(in: pan.view).x, isRightToLeft: mirrored)
        case .cancelled, .failed: menu.fingerUp(speed: 0, isRightToLeft: mirrored)
        default: break
        }
    }

    final class Coordinator: NSObject, UIGestureRecognizerDelegate {
        var menu: MenuState?
        var isAllowed = false, isRightToLeft = false

        func gestureRecognizerShouldBegin(_ g: UIGestureRecognizer) -> Bool {
            guard let pan = g as? UIPanGestureRecognizer, let menu, menu.isOpen || isAllowed else { return false }
            if !menu.isOpen, let view = pan.view,
               pan.location(in: view).y > view.bounds.height - ShellSize
                   .tabs { return false } // (there it takes the tabs' pill along)
            let v = pan.velocity(in: pan.view)
            return MenuProgress.begins(v, isOpen: menu.isOpen, isRightToLeft: isRightToLeft) && !goesToARow(pan)
        }

        /// A row that scrolls across and has something left on that side goes there first.
        private func goesToARow(_ pan: UIPanGestureRecognizer) -> Bool {
            guard let menu, !menu.isOpen, let root = pan.view else { return false }
            var v = root.hitTest(pan.location(in: root), with: nil)
            while let at = v, at !== root {
                if let row = at as? UIScrollView, row.contentSize.width > row.bounds.width + 1 {
                    let rest = isRightToLeft ? row.contentSize.width + row.adjustedContentInset.right - row.bounds
                        .width - row.contentOffset.x : row.contentOffset.x + row.adjustedContentInset.left
                    if rest > 1 { return true }
                }
                v = at.superview
            }
            return false
        }

        /// A list waits until it is known that the movement is not across. (That is known at once.)
        func gestureRecognizer(_ g: UIGestureRecognizer, shouldBeRequiredToFailBy other: UIGestureRecognizer) -> Bool {
            (isAllowed || menu?.isOpen == true) && other is UIPanGestureRecognizer && other.view is UIScrollView
        }
    }
}
