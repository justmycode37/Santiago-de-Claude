import SwiftUI
import UIKit

/// The web's sheet over the map: it rests at three heights, follows a finger from anywhere on it and hands on to the list in it once it is
/// all the way up (src/app/sheet.ts: `bindSheet`, `moveSheet`, `enterSheet`, `dismissSheet`). The content is laid out once, as high as the
/// sheet gets, and only moved from then on: nothing of it is laid out again on the way.
///
/// What scrolls in it can only be scrolled at full height. The head is what stands over the scroll view (`sheetHead()`), what stays at the
/// foot of the screen goes into `sheetFoot { }`.
struct BottomSheet<Content: View>: UIViewControllerRepresentable {
    let kind: SheetKind
    let space: SheetSpace
    @Binding var detent: SheetDetent
    /// It goes down and is gone (`onGone`).
    var isLeaving = false
    /// What the grip does while the sheet is not all the way up, for VoiceOver.
    var more: LocalizedStringKey = "Show more of the list"
    /// Nothing lies over it.
    var isOnTop = true
    /// How much of the screen it covers where it rests: the map keeps clear of it.
    var onCover: (CGFloat) -> Void = { _ in }
    /// A finger has it so high that it would cover the buttons over the map.
    var onHigh: (Bool) -> Void = { _ in }
    var onGone: () -> Void = {}
    /// The traveller has sent it to another height.
    var onPulled: () -> Void = {}
    @ViewBuilder let content: Content

    func makeUIViewController(context: Context) -> BottomSheetController { BottomSheetController(kind) }

    func updateUIViewController(_ c: BottomSheetController, context: Context) {
        let detent = $detent
        c.onDetent = { new, isByHand in
            if isByHand, new != detent.wrappedValue {
                Haptics.answer(.snap)
                onPulled()
            }
            detent.wrappedValue = new
        }
        (c.onCover, c.onHigh, c.onGone, c.isOnTop) = (onCover, onHigh, onGone, isOnTop)
        let grip = SheetGrip(kind: kind, label: self.detent == .full ? "Show more of the map" : more) { [weak c] in c?.gripTapped() }
        c.show(SheetContent(grip: grip, slots: c.slots, content: content).environment(\.self, context.environment))
        c.set(kind, space, self.detent, isLeaving: isLeaving)
    }
}

// MARK: What a screen in the sheet says about itself

/// What of a screen the sheet has to know, how high its head is and what it has at the foot, and what the screen has to know of the sheet.
@Observable
final class SheetSlots {
    @ObservationIgnored fileprivate(set) var head: CGFloat = 60
    @ObservationIgnored fileprivate(set) var foot: CGFloat = 0
    /// How tall what scrolls in it is, where it says so (`sheetFits()`).
    @ObservationIgnored fileprivate(set) var content: CGFloat = 0
    /// What the foot, or the system, takes from the lower end of what scrolls.
    fileprivate(set) var room: CGFloat = 0
    /// What is kept free under the foot: the system's line, and the bottom bar.
    fileprivate(set) var safeBottom: CGFloat = 0
    @ObservationIgnored fileprivate var onChange: () -> Void = {}
    @ObservationIgnored fileprivate weak var controller: BottomSheetController?

    fileprivate func set(head: CGFloat? = nil, foot: CGFloat? = nil, content: CGFloat? = nil) {
        let old = (self.head, self.foot, self.content)
        (self.head, self.foot, self.content) = (head ?? old.0, foot ?? old.1, content ?? old.2)
        if old != (self.head, self.foot, self.content) { onChange() }
    }
}

extension EnvironmentValues {
    /// Of the sheet a screen is in; nil on a page and in a screen that is not the one on show.
    @Entry var sheetSlots: SheetSlots?
}

extension View {
    /// The head of a screen in a sheet, whether it scrolls away or not: a journey's sheet rests so low that only this is seen.
    func sheetHead() -> some View { modifier(SheetHeadMeasure()) }

    /// The same for a head that stays over what scrolls.
    func sheetHead(@ViewBuilder _ head: () -> some View) -> some View {
        VStack(spacing: 0) {
            head().sheetHead().zIndex(1)
            frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        }
    }

    /// On what scrolls: a sheet that is as high as what it shows (`SheetKind.hikes`) goes by its height.
    func sheetFits() -> some View { modifier(SheetContentMeasure()) }

    /// Stays at the foot of the screen while the sheet moves (`.sheet-foot`): the button a sheet is opened for. On a page it stands under
    /// what scrolls.
    func sheetFoot(@ViewBuilder _ foot: () -> some View) -> some View { modifier(SheetFoot(foot: foot())) }

    /// For the lower of two screens in the same sheet: it says nothing about its height.
    func sheetIsBehind(_ isBehind: Bool) -> some View { transformEnvironment(\.sheetSlots) { if isBehind { $0 = nil } } }
}

private struct SheetHeadMeasure: ViewModifier {
    @Environment(\.sheetSlots) private var slots
    @State private var height: CGFloat = 0

    func body(content: Content) -> some View {
        content.onGeometryChange(for: CGFloat.self) { $0.size.height } action: { height = $0; slots?.set(head: $0) }
            .onChange(of: slots == nil, initial: true) { _, _ in if height > 0 { slots?.set(head: height) } } // (it is on show again)
    }
}

private struct SheetContentMeasure: ViewModifier {
    @Environment(\.sheetSlots) private var slots

    func body(content: Content) -> some View {
        content.onGeometryChange(for: CGFloat.self) { $0.size.height } action: { slots?.set(content: $0) }
    }
}

private struct SheetFoot<Foot: View>: ViewModifier {
    let foot: Foot
    @Environment(\.sheetSlots) private var slots
    @Environment(\.isInSheet) private var isInSheet

    func body(content: Content) -> some View {
        if isInSheet {
            content.background { if let slots { FootPortal(slots: slots, foot: foot).frame(width: 0, height: 0) } }
        } else {
            content.safeAreaInset(edge: .bottom, spacing: 0) { FootFrame(foot: foot).background(Palette.surface.ignoresSafeArea()) }
        }
    }
}

private extension EnvironmentValues {
    @Entry var isInSheet = false
}

/// `.sheet-foot`: a line over it, 8 points round it, and the room the system keeps below.
private struct FootFrame<Foot: View>: View {
    let foot: Foot
    /// nil on a page, which keeps clear of it by itself.
    var slots: SheetSlots?

    var body: some View {
        foot.frame(maxWidth: .infinity).padding(.bottom, slots?.safeBottom ?? 0)
            .background(Palette.surface)
            .overlay(alignment: .top) { Palette.line.frame(height: 1) }
    }
}

/// Puts the foot into the sheet's own layer, over what moves: SwiftUI has it where it was written, UIKit where it is seen.
private struct FootPortal<Foot: View>: UIViewControllerRepresentable {
    let slots: SheetSlots, foot: Foot

    func makeUIViewController(context: Context) -> Portal { Portal(slots) }
    func updateUIViewController(_ portal: Portal, context: Context) {
        portal.host.rootView = AnyView(FootFrame(foot: foot, slots: slots)
            .fixedSize(horizontal: false, vertical: true)
            .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { [slots] in slots.set(foot: $0) }
            .environment(\.self, context.environment))
        slots.controller?.put(foot: portal.host)
    }
    static func dismantleUIViewController(_ portal: Portal, coordinator: ()) { portal.slots.controller?.remove(foot: portal.host) }

    final class Portal: UIViewController {
        let slots: SheetSlots
        let host = UIHostingController(rootView: AnyView(EmptyView()))
        init(_ slots: SheetSlots) { self.slots = slots; super.init(nibName: nil, bundle: nil) }
        @available(*, unavailable) required init?(coder: NSCoder) { fatalError() }
    }
}

/// The grip and the content under it.
private struct SheetContent<Content: View>: View {
    let grip: SheetGrip, slots: SheetSlots, content: Content

    var body: some View {
        VStack(spacing: 0) {
            grip
            content.safeAreaPadding(.bottom, slots.room).frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        }
        // (with less room than it needs, as over the keyboard, it is cut off below: the grip stays)
        .frame(minHeight: 0, maxHeight: .infinity, alignment: .top)
        .environment(\.sheetSlots, slots)
        .environment(\.isInSheet, true)
    }
}

/// The grip at the upper edge (`.sheet-handle`, `.home-grip`): tapped it takes the sheet to its next height.
struct SheetGrip: View {
    let kind: SheetKind
    let label: LocalizedStringKey
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Capsule(style: .circular).fill(kind == .home ? Color(hex: 0x9DA5B0) : Palette.handle).frame(width: 40, height: 4)
                .frame(maxWidth: .infinity).frame(height: kind.grip)
                .contentShape(Rectangle())
        }
        .buttonStyle(.feltPlain)
        .accessibilityLabel(label)
    }
}

// MARK: The sheet itself

final class BottomSheetController: UIViewController {
    fileprivate let slots = SheetSlots()
    fileprivate var onDetent: (SheetDetent, _ isByHand: Bool) -> Void = { _, _ in }
    fileprivate var onCover: (CGFloat) -> Void = { _ in }, onHigh: (Bool) -> Void = { _ in }, onGone: () -> Void = {}
    fileprivate var isOnTop = true

    private(set) var kind: SheetKind
    private var space = SheetSpace(), detent = SheetDetent.mid, positions = SheetPositions(full: 0, mid: 0, low: 0, hides: 0)
    /// Shadow, ground and content: moved as one by its transform.
    private let panel = SheetPanel()
    private let host = UIHostingController(rootView: AnyView(EmptyView()))
    private weak var foot: UIViewController?
    private var isFootNew = false
    private var animator: UIViewPropertyAnimator?
    private var isPlaced = false, isLeaving = false, isHigh = false
    /// Where its upper edge is to be, from the top of the screen.
    private var y: CGFloat = 0

    init(_ kind: SheetKind) {
        self.kind = kind
        super.init(nibName: nil, bundle: nil)
    }
    @available(*, unavailable) required init?(coder: NSCoder) { fatalError() }

    override func loadView() { view = SheetLayer() }

    override func viewDidLoad() {
        super.viewDidLoad()
        (view as? SheetLayer)?.sheet = self
        view.addSubview(panel)
        addChild(host)
        host.view.backgroundColor = .clear
        host.safeAreaRegions = .keyboard
        panel.content.addSubview(host.view)
        host.didMove(toParent: self)
        let pan = SheetPan(target: self, action: #selector(panned))
        pan.sheet = self
        panel.addGestureRecognizer(pan)
        slots.controller = self
        slots.onChange = { [weak self] in self?.measured() }
        NotificationCenter.default.addObserver(self, selector: #selector(focused), name: UIAccessibility.elementFocusedNotification, object: nil)
    }

    fileprivate func show(_ content: some View) { host.rootView = AnyView(content) }

    // MARK: Heights

    fileprivate func set(_ kind: SheetKind, _ space: SheetSpace, _ detent: SheetDetent, isLeaving: Bool) {
        let isNew = !isPlaced || self.isLeaving && !isLeaving
        let changed = kind != self.kind || space != self.space || detent != self.detent
        (self.kind, self.space) = (kind, space)
        if slots.safeBottom != space.safeBottom + space.bar { slots.safeBottom = space.safeBottom + space.bar }
        if isLeaving { return leave() }
        // (the app has only just started: it comes up once the screen has its size)
        guard space.screen.height > 0 else {
            if !isPlaced { self.isLeaving = false }
            return
        }
        if isNew {
            self.isLeaving = false
            view.isUserInteractionEnabled = true
            if !UIAccessibility.isReduceMotionEnabled { move(to: space.screen.height, isAnimated: false) }
            isPlaced = true
            place(detent, isAnimated: true)
            if !isFootNew { raiseFoot() } // (it was on its way out with the sheet)
        } else if changed, !isDragged { place(detent, isAnimated: true) }
    }

    /// Its head or its foot has another height.
    private func measured() {
        if isPlaced, !isLeaving, !isDragged { place(detent, isAnimated: true) }
        layOut()
        guard isFootNew, slots.foot > 0 else { return }
        isFootNew = false
        raiseFoot()
    }

    /// It comes up from under the screen.
    private func raiseFoot() {
        guard let foot = foot?.view else { return }
        foot.layer.removeAllAnimations()
        guard !UIAccessibility.isReduceMotionEnabled else { return foot.transform = .identity }
        foot.transform = CGAffineTransform(translationX: 0, y: slots.foot)
        let a = UIViewPropertyAnimator(duration: 0.32, timingParameters: WebCurve.sheetSlide.timing())
        a.addAnimations { foot.transform = .identity }
        a.startAnimation()
    }

    private func place(_ new: SheetDetent, isAnimated: Bool, toTop: Bool = true) {
        var space = space
        (space.head, space.foot, space.content) = (slots.head, slots.foot, slots.content)
        positions = SheetPositions(kind, in: space)
        let there = positions.there(new)
        if there != detent, toTop { scrollToTop() }
        detent = there
        if there != new { later { [weak self] in self?.onDetent(there, false) } }
        layOut()
        move(to: positions[there], isAnimated: isAnimated)
        setHigh(false)
        let covered = space.screen.height - positions[there]
        later { [weak self] in self?.onCover(covered) }
    }

    private func layOut() {
        let size = CGSize(width: view.bounds.width, height: max(0, space.screen.height - positions.full))
        panel.layOut(size, corner: kind.corner, isHome: kind == .home)
        // (what scrolls ends over the foot, or over what the system keeps free)
        host.view.frame = CGRect(origin: .zero, size: size)
        let room = max(slots.safeBottom, slots.foot)
        if room != slots.room { later { [slots] in slots.room = room } }
        if let foot { // (it may be on its way: a frame says nothing under a transform)
            foot.view.bounds = CGRect(x: 0, y: 0, width: view.bounds.width, height: slots.foot)
            foot.view.center = CGPoint(x: view.bounds.midX, y: view.bounds.height - slots.foot / 2)
        }
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        layOut()
    }

    // MARK: Moving

    /// Where it is seen just now.
    fileprivate var seen: CGFloat { animator?.isRunning == true ? panel.layer.presentation()?.affineTransform().ty ?? y : y }

    private func move(to new: CGFloat, isAnimated: Bool) {
        let from = seen
        animator?.stopAnimation(true)
        animator = nil
        y = new
        panel.transform = CGAffineTransform(translationX: 0, y: from)
        guard isAnimated, !UIAccessibility.isReduceMotionEnabled, abs(from - new) > 0.5 else { return panel.transform = CGAffineTransform(translationX: 0, y: new) }
        run(WebCurve.sheetSlide.duration ?? 0.32, WebCurve.sheetSlide.timing(), to: new)
    }

    private func run(_ duration: Double, _ timing: UICubicTimingParameters, to new: CGFloat, _ then: (() -> Void)? = nil) {
        let a = UIViewPropertyAnimator(duration: duration, timingParameters: timing)
        a.addAnimations { [panel] in panel.transform = CGAffineTransform(translationX: 0, y: new) }
        a.addCompletion { [weak self] at in
            if self?.animator === a { self?.animator = nil }
            if at == .end { then?() }
        }
        animator = a
        a.startAnimation()
    }

    /// `dismissSheet`: down and away in 220 ms.
    private func leave() {
        guard !isLeaving else { return }
        isLeaving = true
        setHigh(false)
        guard isPlaced, !UIAccessibility.isReduceMotionEnabled else { return later { [weak self] in self?.onGone() } }
        view.isUserInteractionEnabled = false
        let from = seen
        animator?.stopAnimation(true)
        panel.transform = CGAffineTransform(translationX: 0, y: from)
        y = space.screen.height + 24
        run(0.22, UICubicTimingParameters(controlPoint1: CGPoint(x: 0.4, y: 0), controlPoint2: CGPoint(x: 0.7, y: 1)), to: y) { [weak self] in self?.onGone() }
        if let foot { UIView.animate(withDuration: 0.22, delay: 0, options: .curveEaseIn) { foot.view.transform = CGAffineTransform(translationX: 0, y: foot.view.bounds.height + 24) } }
    }

    fileprivate func gripTapped() { settle(positions.tapped(kind, at: detent)) }

    private func settle(_ new: SheetDetent, toTop: Bool = true) {
        let there = positions.there(new)
        place(there, isAnimated: true, toTop: toTop)
        onDetent(there, true)
    }

    /// VoiceOver goes from row to row also below the screen's edge, where the sheet is not all the way up: it comes up for that (the web's `focusin`
    /// in src/app/place-sheet.ts).
    @objc private func focused(_ note: Notification) {
        guard isOnTop, isPlaced, !isLeaving, detent != .full, let element = note.userInfo?[UIAccessibility.focusedElementUserInfoKey] as? NSObject,
              element.accessibilityFrame.midY > UIAccessibility.convertToScreenCoordinates(view.bounds, in: view).maxY else { return }
        settle(.full, toTop: false) // (what is read may have been scrolled to)
    }

    private func setHigh(_ new: Bool) {
        guard new != isHigh else { return }
        isHigh = new
        later { [weak self] in self?.onHigh(new) }
    }

    /// What the app hears of the sheet, not while SwiftUI is still drawing it.
    private func later(_ tell: @escaping () -> Void) { DispatchQueue.main.async(execute: tell) }

    // MARK: The finger

    private var drag: SheetDrag?, grabbed: (sheet: CGFloat, finger: CGFloat) = (0, 0)
    private var isDragged: Bool { drag != nil }

    /// What to do with a finger that has gone so far: on what scrolls it is the list's where the list can take it.
    fileprivate func turn(dx: CGFloat, dy: CGFloat, on view: UIView?) -> SheetDrag.Turn {
        let list = view.flatMap { Self.list($0) }
        return SheetDrag.turn(dx: dx, dy: dy, at: detent, inList: list != nil, scrolled: list.map { $0.contentOffset.y + $0.adjustedContentInset.top } ?? 0)
    }

    @objc private func panned(_ pan: SheetPan) {
        let finger = pan.location(in: view).y, now = pan.time
        switch pan.state {
        case .began:
            let at = seen
            animator?.stopAnimation(true)
            animator = nil
            (grabbed, drag) = ((at, pan.start.y), SheetDrag(time: pan.startTime, y: pan.start.y))
            Haptics.prepare(.snap)
            follow(finger, now)
        case .changed: follow(finger, now)
        case .ended, .cancelled:
            let speed = pan.state == .ended ? drag?.speed(at: now) ?? 0 : 0
            drag = nil
            settle(positions.rest(at: y, speed: speed, from: detent))
        default: break
        }
    }

    private func follow(_ finger: CGFloat, _ time: Double) {
        y = positions.held(grabbed.sheet + finger - grabbed.finger)
        panel.transform = CGAffineTransform(translationX: 0, y: y)
        setHigh(y < positions.hides)
        drag?.moved(time: time, y: finger)
    }

    /// The list a view is in: the nearest scroll view that goes up and down.
    private static func list(_ view: UIView) -> UIScrollView? {
        sequence(first: view, next: \.superview).lazy.compactMap { $0 as? UIScrollView }.first { $0.isScrollEnabled && ($0.alwaysBounceVertical || $0.contentSize.height > $0.bounds.height + 1) }
    }

    private func scrollToTop() {
        func visit(_ v: UIView) {
            guard !v.isHidden, v.alpha > 0.01 else { return }
            if let s = v as? UIScrollView, s.contentSize.height > s.bounds.height { return s.setContentOffset(CGPoint(x: s.contentOffset.x, y: -s.adjustedContentInset.top), animated: false) }
            v.subviews.forEach(visit)
        }
        visit(host.view)
    }

    // MARK: The foot

    fileprivate func put(foot new: UIViewController) {
        guard foot !== new else { return }
        if let foot { remove(foot: foot) }
        addChild(new)
        new.view.backgroundColor = .clear
        (new as? UIHostingController<AnyView>)?.safeAreaRegions = []
        new.view.frame = CGRect(x: 0, y: view.bounds.height, width: view.bounds.width, height: 200)
        view.addSubview(new.view)
        new.didMove(toParent: self)
        (foot, isFootNew) = (new, true)
        layOut()
    }

    fileprivate func remove(foot old: UIViewController) {
        guard foot === old else { return }
        old.willMove(toParent: nil)
        old.view.removeFromSuperview()
        old.removeFromParent()
        foot = nil
        slots.set(foot: 0)
    }

    fileprivate func hit(_ point: CGPoint, _ event: UIEvent?) -> UIView? {
        if let foot, let v = foot.view.hitTest(view.convert(point, to: foot.view), with: event) { return v }
        // (also on its way it is where it is seen)
        return panel.hitTest(CGPoint(x: point.x, y: point.y - seen), with: event)
    }

    override func accessibilityPerformEscape() -> Bool {
        guard detent != .low else { return false }
        settle(detent == .full ? positions.there(.mid) : .low)
        return true
    }
}

/// As large as the screen: what is not on the sheet goes through to the map.
private final class SheetLayer: UIView {
    weak var sheet: BottomSheetController?
    override func hitTest(_ point: CGPoint, with event: UIEvent?) -> UIView? { isUserInteractionEnabled ? sheet?.hit(point, event) : nil }
}

private final class SheetPanel: UIView {
    /// Clips the content to the rounded corners.
    let content = UIView()
    private var shadows: [CALayer] = []
    private var corner: CGFloat = 0, isHome = false
    /// (over full height it gives way a little: there must be no gap under it)
    private static let below: CGFloat = 40

    init() {
        super.init(frame: .zero)
        content.layer.maskedCorners = [.layerMinXMinYCorner, .layerMaxXMinYCorner]
        content.clipsToBounds = true
        addSubview(content)
        registerForTraitChanges([UITraitUserInterfaceStyle.self]) { (v: SheetPanel, _: UITraitCollection) in v.shade() }
    }
    @available(*, unavailable) required init?(coder: NSCoder) { fatalError() }

    func layOut(_ size: CGSize, corner: CGFloat, isHome: Bool) {
        content.backgroundColor = UIColor(isHome ? Palette.sheetBg : Palette.surface)
        self.isHome = isHome
        let frame = CGRect(origin: .zero, size: CGSize(width: size.width, height: size.height + Self.below))
        guard frame != content.frame || corner != self.corner else { return }
        self.corner = corner
        (bounds, center, layer.anchorPoint) = (frame, .zero, .zero)
        content.frame = frame
        content.layer.cornerRadius = corner
        shade()
    }

    private func shade() {
        shadows.forEach { $0.removeFromSuperlayer() }
        let path = UIBezierPath(roundedRect: bounds, byRoundingCorners: [.topLeft, .topRight], cornerRadii: CGSize(width: corner, height: corner)).cgPath
        shadows = (traitCollection.userInterfaceStyle == .dark && !isHome ? WebShadow.shadow2.dark : WebShadow.shadow2.light).map { l in
            let s = CALayer()
            (s.shadowPath, s.shadowOffset, s.shadowRadius) = (path, CGSize(width: l.x, height: l.y), l.blur / 2)
            (s.shadowColor, s.shadowOpacity) = (UIColor(hex: l.color).cgColor, Float(l.opacity))
            layer.insertSublayer(s, at: 0)
            return s
        }
    }
}

/// One finger that pulls the sheet. What scrolls in it waits until this one has decided (8 points on).
private final class SheetPan: UIGestureRecognizer, UIGestureRecognizerDelegate {
    weak var sheet: BottomSheetController?
    private(set) var start = CGPoint.zero, startTime = 0.0, time = 0.0
    private var finger: UITouch?

    override init(target: Any?, action: Selector?) {
        super.init(target: target, action: action)
        delegate = self
    }

    override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent) {
        guard finger == nil, touches.count == 1, let t = touches.first else { return state = state == .possible ? .failed : .cancelled } // (a second finger ends it)
        (finger, start, startTime, time) = (t, t.location(in: sheet?.view), t.timestamp, t.timestamp)
    }

    override func touchesMoved(_ touches: Set<UITouch>, with event: UIEvent) {
        guard let finger, touches.contains(finger), let sheet else { return }
        time = finger.timestamp
        if state != .possible { return state = .changed }
        let at = finger.location(in: sheet.view)
        switch sheet.turn(dx: at.x - start.x, dy: at.y - start.y, on: finger.view) {
        case .wait: break
        case .mine:
            state = .began
            takeFinger()
        case .notMine: state = .failed
        }
    }

    /// A button that is touched has begun already: it lets go now, and does nothing.
    private func takeFinger() {
        guard let view, let others = finger?.gestureRecognizers else { return }
        for g in others where g !== self && g.isEnabled && g.view?.isDescendant(of: view) == true {
            g.isEnabled = false
            g.isEnabled = true
        }
    }
    override func canBePrevented(by other: UIGestureRecognizer) -> Bool { false }

    override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent) {
        guard let finger, touches.contains(finger) else { return }
        time = finger.timestamp
        state = state == .possible ? .failed : .ended
    }
    override func touchesCancelled(_ touches: Set<UITouch>, with event: UIEvent) { state = state == .possible ? .failed : .cancelled }
    override func reset() { finger = nil }

    override func location(in view: UIView?) -> CGPoint { finger?.location(in: view) ?? super.location(in: view) }

    func gestureRecognizer(_ g: UIGestureRecognizer, shouldBeRequiredToFailBy other: UIGestureRecognizer) -> Bool {
        guard other is UIPanGestureRecognizer, let list = other.view as? UIScrollView, let view else { return false }
        return list.isDescendant(of: view)
    }
}
