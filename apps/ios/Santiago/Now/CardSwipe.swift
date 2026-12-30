import Observation
import SwiftUI

/// A card of the Now page while a finger moves it across. An object of its own, so that a frame of the movement moves the card and draws
/// what is behind it, and nothing else of the page.
@Observable
final class CardSwipe {
    /// How far it is from its place, along the reading direction (`SwipeRules`).
    private(set) var x: CGFloat = 0
    /// Let go here, it is deleted, pinned or unpinned.
    private(set) var isPast = false
    @ObservationIgnored var rules = SwipeRules(width: 353, goesAtOnce: true)
    @ObservationIgnored private var start: CGFloat = 0
    @ObservationIgnored private var turn = HapticPoint(1, slack: 0.04, isPast: false)
    @ObservationIgnored private(set) var isLeaving = false
    /// The finger that came down on it last has gone further than a tap does.
    @ObservationIgnored var hasMoved = false

    /// What a button does now comes of a finger that scrolled the page or moved the card. (iOS does not always take the touch from the
    /// button then. VoiceOver and a keyboard have no finger.)
    var isDragged: Bool { hasMoved && TouchWatch.isHere }

    /// - Parameter goesAtOnce: the card's, said each time: one that is back with "Undo" may not have been measured anew (`rules`)
    func fingerDown(goesAtOnce: Bool) {
        rules.goesAtOnce = goesAtOnce
        (start, turn) = (x, HapticPoint(turn.at, slack: turn.slack, isPast: false))
        Haptics.prepare(.snap)
    }
    func finger(moved: CGFloat) {
        x = rules.at(start, moved: moved)
        if turn.passes(rules.share(x)) { Haptics.play(.snap) }
        if isPast != turn.isPast { isPast = turn.isPast }
    }
    func fingerUp(speed: CGFloat) -> SwipeRules.Rest {
        let rest = rules.rest(x, speed: speed, isPast: turn.isPast)
        if turn.settles(rest == .deleted || rest == .pinned) { Haptics.play(.snap) }
        return rest
    }

    func rest(open: Bool, _ motion: Animation?) {
        guard !isLeaving else { return }
        withAnimation(motion) { (x, isPast) = (open ? -SwipeRules.button : 0, false) }
    }

    /// Off to the side it was swiped to, then what comes of it.
    func leave(_ then: @escaping () -> Void) {
        guard !isLeaving else { return }
        isLeaving = true
        withAnimation(.easeOut(duration: 0.18), completionCriteria: .logicallyComplete) { x = -rules.width - 24
        } completion: { then() }
    }

    /// In its place.
    func begin() {
        (x, isPast, isLeaving) = (0, false, false)
    }

    #if DEBUG
        /// Half way, for a picture.
        func hold(at x: CGFloat) {
            (self.x, isPast) = (x, rules.share(x) >= 1)
        }
    #endif
}

/// The cards of the page: only one is open at a time.
@Observable
final class CardSwipes {
    private(set) var open: CardSwipe?
    @ObservationIgnored private var all: [String: CardSwipe] = [:]
    /// The page is being scrolled, or still runs on: a finger lifted now has tapped nothing.
    @ObservationIgnored var isScrolling = false

    static func motion(_ still: Bool) -> Animation {
        still ? .easeOut(duration: 0.12) : .smooth(duration: 0.3)
    }

    func settle(_ s: CardSwipe, open isOpen: Bool, still: Bool) {
        if open !== s, isOpen { close(still: still) }
        s.rest(open: isOpen, Self.motion(still))
        if isOpen { open = s } else if open === s { open = nil }
    }

    func close(_ other: CardSwipe? = nil, still: Bool) {
        guard let s = open, s !== other else { return }
        open = nil
        s.rest(open: false, Self.motion(still))
    }

    /// Its card goes: with none open, the others take taps again.
    func gone(_ s: CardSwipe) {
        if open === s { open = nil }
    }

    /// The card's own.
    func of(_ id: String) -> CardSwipe {
        if let s = all[id] { return s }
        let s = CardSwipe()
        all[id] = s
        return s
    }
    /// It was deleted. Back with "Undo", perhaps while the old one is still on its way out, it begins anew.
    func forget(_ id: String) {
        if let s = all.removeValue(forKey: id) { gone(s) }
    }
}

/// `PressFade`, for a card that can be swiped: at the end of a drag it does nothing, and nothing is felt.
struct CardPress: PrimitiveButtonStyle {
    let isDragged: () -> Bool

    func makeBody(configuration: Configuration) -> some View {
        Button(role: configuration.role) {
            guard !isDragged() else { return }
            configuration.trigger()
            Haptics.answer(.select)
        } label: { configuration.label }
            .buttonStyle(PressFadeLook())
    }
}

/// Closes the open card: a tap elsewhere, scrolling, the menu, leaving the page.
struct ClosesCards: ViewModifier {
    let swipes: CardSwipes
    let isOnShow: Bool
    @Environment(AppModel.self) private var app
    @Environment(\.accessibilityReduceMotion) private var still

    func body(content: Content) -> some View {
        content
            .onScrollPhaseChange { _, phase in
                swipes
                    .isScrolling = phase == .interacting || phase ==
                    .decelerating // (`tracking` is a finger that only rests on it, as in a tap)
                if phase == .interacting { swipes.close(still: still) }
            }
            // (after the buttons: the bin's tap is the bin's, and a card has a cover of its own for this)
            .gesture(TapGesture().onEnded { swipes.close(still: still) }, isEnabled: swipes.open != nil)
            .onChange(of: app.menu.isOpen) { _, isOpen in if isOpen { swipes.close(still: still) } }
            .onChange(of: isOnShow) { _, on in if !on { swipes.close(still: true) } }
    }
}

/// What makes a card one that can be swiped: to its start the bin, to its end the pin.
struct SwipeCard: ViewModifier {
    let swipe: CardSwipe
    let swipes: CardSwipes
    let shape: RoundedRectangle
    let goesAtOnce: Bool
    let isPinned: Bool
    let id: String
    let delete: () -> Void
    let pin: () -> Void
    @Environment(AppModel.self) private var app
    @Environment(\.layoutDirection) private var direction
    @Environment(\.accessibilityReduceMotion) private var still

    func body(content: Content) -> some View {
        content
            .overlay {
                // (with one open the first tap on any card only closes it)
                if swipes
                    .open !=
                    nil
                {
                    Color.clear.contentShape(shape).onTapGesture { swipes.close(still: still) }
                        .accessibilityHidden(true)
                }
            }
            .modifier(Slid(swipe: swipe, shape: shape))
            .background { SwipeGround(
                swipe: swipe,
                shape: shape,
                isPinned: isPinned,
                isOpen: swipes.open === swipe,
                still: still
            ) { if !swipe.isDragged { delete() } } }
            .gesture(CardPan(
                swipe: swipe,
                menu: app.menu,
                isRightToLeft: direction == .rightToLeft,
                goesAtOnce: goesAtOnce,
                begins: { swipes.close(swipe, still: still) }
            ) { rest in
                switch rest {
                case .closed, .open: swipes.settle(swipe, open: rest == .open, still: still)
                case .deleted: delete()
                case .pinned:
                    swipes.settle(swipe, open: false, still: still)
                    pin()
                }
            })
            .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { swipe.rules = SwipeRules(
                width: $0,
                goesAtOnce: goesAtOnce
            ) }
            .onAppear {
                swipe.begin()
                #if DEBUG
                    if let x = NowScenes.swiped(id) { swipe.hold(at: x) }
                #endif
            }
            .onDisappear {
                swipes.gone(swipe)
                swipe.begin()
            }
    }
}

/// The card where the finger has it.
private struct Slid: ViewModifier {
    let swipe: CardSwipe
    let shape: RoundedRectangle

    func body(content: Content) -> some View {
        content.modifier(At(x: swipe.x, shape: shape))
    }

    private struct At: ViewModifier, Animatable {
        var x: CGFloat
        let shape: RoundedRectangle
        var animatableData: CGFloat { get { x } set { x = newValue } }

        func body(content: Content) -> some View {
            content
                .background { if x != 0 { shape.fill(Palette.tile) } } // (a card held down is a little clear)
                .offset(x: x) // (mirrored by itself)
        }
    }
}

/// Behind the card, in its shape: red with the bin, petrol with the pin.
private struct SwipeGround: View {
    let swipe: CardSwipe
    let shape: RoundedRectangle
    let isPinned: Bool
    let isOpen: Bool
    let still: Bool
    let delete: () -> Void

    var body: some View { At(
        x: swipe.x,
        isPast: swipe.isPast,
        shape: shape,
        isPinned: isPinned,
        isOpen: isOpen,
        still: still,
        delete: delete
    ) }

    private struct At: View, Animatable {
        var x: CGFloat
        let isPast: Bool
        let shape: RoundedRectangle
        let isPinned: Bool, isOpen: Bool, still: Bool
        let delete: () -> Void
        var animatableData: CGFloat { get { x } set { x = newValue } }

        var body: some View {
            if abs(x) > 0.5 {
                let isBin = x < 0
                shape.fill(isBin ? Palette.alertGround : Palette.accentGround)
                    .overlay(alignment: isBin ? .trailing : .leading) {
                        // (past the point the bin goes along with the card)
                        Color.clear.frame(width: isBin && isPast ? max(SwipeRules.button, -x) : SwipeRules.button)
                            .overlay(alignment: isBin ? .leading : .center) {
                                Image(systemName: isBin ? "trash" : isPinned ? "pin.slash" : "pin")
                                    .font(.system(size: 21, weight: .medium))
                                    .foregroundStyle(.white)
                                    .scaleEffect(isPast ? 1.2 : 1)
                                    .frame(width: SwipeRules.button)
                            }
                            .animation(still ? nil : .snappy(duration: 0.22), value: isPast)
                    }
                    .overlay(alignment: .trailing) {
                        if isOpen {
                            Button(action: delete) {
                                Color.clear.frame(width: SwipeRules.button).contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            .accessibilityLabel("Remove")
                        }
                    }
                    .accessibilityHidden(!isOpen)
            }
        }
    }
}

/// The finger that moves a card across. UIKit's own recognizer, as the menu's (`MenuSwipe`): the page scrolls, and the menu comes in, only
/// once it is known that the movement is not the card's. That is known at once.
private struct CardPan: UIGestureRecognizerRepresentable {
    let swipe: CardSwipe
    let menu: MenuState
    let isRightToLeft: Bool
    let goesAtOnce: Bool
    let begins: () -> Void
    let ends: (SwipeRules.Rest) -> Void

    func makeCoordinator(converter: CoordinateSpaceConverter) -> CardFinger {
        CardFinger()
    }

    func makeUIGestureRecognizer(context: Context) -> CardPanRecognizer {
        let pan = CardPanRecognizer()
        pan.maximumNumberOfTouches = 1
        pan.delegate = context.coordinator
        update(pan, context.coordinator)
        return pan
    }

    func updateUIGestureRecognizer(_ pan: CardPanRecognizer, context: Context) {
        update(pan, context.coordinator)
    }

    private func update(_ pan: CardPanRecognizer, _ c: CardFinger) {
        (pan.swipe, c.swipe, c.menu, c.isRightToLeft) = (
            swipe,
            swipe,
            menu,
            isRightToLeft
        )
    }

    func handleUIGestureRecognizerAction(_ pan: CardPanRecognizer, context: Context) {
        let way: CGFloat = isRightToLeft ? -1 : 1
        switch pan.state {
        case .began:
            let dx = SwipeRules.beyondTap(pan.translation(in: pan.view).x)
            pan.setTranslation(CGPoint(x: dx, y: 0), in: pan.view)
            swipe.fingerDown(goesAtOnce: goesAtOnce)
            begins()
            fallthrough
        case .changed: swipe.finger(moved: pan.translation(in: pan.view).x * way)
        case .ended:
            swipe.finger(moved: pan.translation(in: pan.view).x * way)
            ends(swipe.fingerUp(speed: pan.velocity(in: pan.view).x * way))
        case .cancelled, .failed: ends(.closed)
        default: break
        }
    }
}

/// Tells the card when its finger has gone further than a tap does, whoever takes the movement then.
final class CardPanRecognizer: UIPanGestureRecognizer {
    weak var swipe: CardSwipe?
    private var began = CGPoint.zero

    override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent) {
        // (only the first finger begins anew: a second one in the middle of a drag does not make a tap of it)
        let others = (event.touches(for: self) ?? []).subtracting(touches)
            .filter { $0.phase != .ended && $0.phase != .cancelled }
        if let t = touches.first, others.isEmpty {
            began = t.location(in: nil)
            swipe?.hasMoved = false
        }
        super.touchesBegan(touches, with: event)
    }
    override func touchesMoved(_ touches: Set<UITouch>, with event: UIEvent) {
        if let t = touches.first?.location(in: nil),
           hypot(t.x - began.x, t.y - began.y) >= SwipeRules.tapSlop { swipe?.hasMoved = true }
        super.touchesMoved(touches, with: event)
    }
}

final class CardFinger: NSObject, UIGestureRecognizerDelegate {
    var swipe: CardSwipe?, menu: MenuState?
    var isRightToLeft = false

    func gestureRecognizerShouldBegin(_ g: UIGestureRecognizer) -> Bool {
        guard let pan = g as? UIPanGestureRecognizer, let swipe else { return false }
        swipe.hasMoved = true
        guard !swipe.isLeaving, menu?.isOpen != true else { return false }
        let window = pan.view?.window ?? pan.view, from = pan.location(in: window).x - pan.translation(in: window).x
        return SwipeRules.begins(
            pan.velocity(in: window),
            from: from,
            screen: window?.bounds.width ?? 0,
            isOpen: swipe.x != 0,
            isRightToLeft: isRightToLeft
        )
    }

    /// The page's scrolling and the menu wait for the card.
    func gestureRecognizer(_ g: UIGestureRecognizer, shouldBeRequiredToFailBy other: UIGestureRecognizer) -> Bool {
        other is MenuPan || other is UIPanGestureRecognizer && other.view is UIScrollView
    }
}
