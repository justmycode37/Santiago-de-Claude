import UIKit

/// One of the system's blurs at a radius of one's own, live, over a part of what lies behind it (`fade`). A radius cannot be set: it is
/// that of an animation from none that stands still on its way. An animation that never ends keeps the app from ever counting as at rest, and
/// tests with real taps wait for that: one that may be as strong as the system's (`isStill`) is let go, and has then all of its blur.
final class HeldBlur: UIVisualEffectView {
    /// In points, up to the system's own (30 light, 20 dark).
    var radius: CGFloat { didSet { if radius != oldValue { showRadius() } } }

    private let isStill: Bool
    /// Dark whatever the app looks like.
    private let isAlwaysDark: Bool
    private let fade = FadeView()
    private var animator: UIViewPropertyAnimator?

    init(radius: CGFloat, isStill: Bool = false, isAlwaysDark: Bool = false) {
        self.radius = radius
        self.isStill = isStill
        self.isAlwaysDark = isAlwaysDark
        super.init(effect: nil)
        isUserInteractionEnabled = false
        mask = fade
        fade.backgroundColor = .black
        if !isAlwaysDark { registerForTraitChanges([UITraitUserInterfaceStyle.self]) { (view: HeldBlur, _: UITraitCollection) in view.hold() } }
        // (the system ends an animation that stands still when the app goes away)
        for name in [UIApplication.didEnterBackgroundNotification, UIApplication.willEnterForegroundNotification] {
            NotificationCenter.default.addObserver(self, selector: #selector(hold), name: name, object: nil)
        }
    }

    @available(*, unavailable) required init?(coder: NSCoder) { fatalError() }

    isolated deinit { animator?.stopAnimation(true) }

    /// How much of it is there on the way from one side to the other, evenly spaced.
    func fade(from start: CGPoint, to end: CGPoint, _ shares: [CGFloat]) {
        guard let g = fade.layer as? CAGradientLayer else { return }
        fade.backgroundColor = nil
        (g.startPoint, g.endPoint) = (start, end)
        g.colors = shares.map { UIColor(white: 0, alpha: $0).cgColor }
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        if fade.frame != bounds { fade.frame = bounds }
    }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        // (one that begins on its way, while SwiftUI is placing its views, would be all there at once: a moment later. Out of the window it ends
        // now: a moment later the view may be gone, and UIKit ends the app when an animation is let go that stands still)
        if window == nil || isStill || radius < 0.05 { hold() } else { DispatchQueue.main.async { [weak self] in self?.hold() } }
    }

    @objc private func hold() {
        animator?.stopAnimation(true)
        (animator, effect) = (nil, nil)
        showRadius()
    }

    private func animate() -> UIViewPropertyAnimator {
        // (SwiftUI may be placing its views without animations just now: the blur would be all there at once)
        let animates = UIView.areAnimationsEnabled
        UIView.setAnimationsEnabled(true)
        defer { UIView.setAnimationsEnabled(animates) }
        let a = UIViewPropertyAnimator(duration: 1, curve: .linear) { [weak self] in
            guard let self else { return }
            let s = isStill || isAlwaysDark ? "" : UserDefaults.standard.string(forKey: "santiago.m-style") ?? ""
            effect = UIBlurEffect(style: s == "ultra" ? .systemUltraThinMaterial : s == "regular" ? .regular : isDark ? .dark : .light)
        }
        a.pausesOnCompletion = true
        return a
    }

    private var isDark: Bool { isAlwaysDark || traitCollection.userInterfaceStyle == .dark }

    private func showRadius() {
        isHidden = radius < 0.05
        guard window != nil, !isHidden else {
            animator?.stopAnimation(true)
            (animator, effect) = (nil, nil)
            return
        }
        let a = animator ?? animate()
        a.fractionComplete = min(1, radius / (isDark ? 20 : 30))
        if isStill {
            a.stopAnimation(false)
            a.finishAnimation(at: .current)
        } else {
            animator = a
        }
    }

    private final class FadeView: UIView {
        override class var layerClass: AnyClass { CAGradientLayer.self }
    }
}
