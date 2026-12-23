import SwiftUI
import UIKit

/// The edge of the screen, at the top and at the foot alike: what lies there is strongly blurred, as the page behind the side menu, and
/// stays in soft patches of its own colours, a line's yellow, the map's water. No colour of its own, no line where it begins. It is full from the
/// edge up to `reach` points before its inner end. Scrolling content gets it with `softEdges()`; put it by hand where nothing scrolls: over the map.
struct EdgeBlur: View {
    let edge: VerticalEdge
    /// 0: nothing is to be seen of it.
    var strength: CGFloat = 1
    @Environment(\.accessibilityReduceTransparency) private var isOpaque

    /// Over how many points it comes in.
    static let reach: CGFloat = 52

    var body: some View {
        Group {
            if isOpaque {
                VStack(spacing: 0) {
                    if edge == .top { Palette.sheet }
                    LinearGradient(colors: [Palette.sheet.opacity(0), Palette.sheet], startPoint: edge == .top ? .bottom : .top, endPoint: edge == .top ? .top : .bottom)
                        .frame(height: Self.reach)
                    if edge == .bottom { Palette.sheet }
                }
                .opacity(strength)
            } else {
                Backdrop(edge: edge, strength: strength)
            }
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }

    private struct Backdrop: UIViewRepresentable {
        let edge: VerticalEdge
        let strength: CGFloat

        func makeUIView(context: Context) -> EdgeBlurView { EdgeBlurView(edge) }
        func updateUIView(_ view: EdgeBlurView, context: Context) { view.strength = strength }
        func sizeThatFits(_ proposal: ProposedViewSize, uiView: EdgeBlurView, context: Context) -> CGSize? { proposal.replacingUnspecifiedDimensions() }
    }
}

extension View {
    /// What scrolls blurs out under the edges of the screen and under what stays there (`EdgeBlur`), once something is there. Put it on
    /// the scroll view or list itself, and what stays (a header, the main button) after it in a `safeAreaBar`: it goes by their height.
    func softEdges() -> some View { modifier(SoftEdges()) }
}

private struct SoftEdges: ViewModifier {
    /// How much has gone under each edge, 0 to 1: at the start of a list its title stands clear, at its end the last row.
    private nonisolated struct Under: Equatable, Sendable { var top: CGFloat = 0, bottom: CGFloat = 0 }
    @State private var under = Under()

    func body(content: Content) -> some View {
        content
            .scrollEdgeEffectHidden()
            .onScrollGeometryChange(for: Under.self) { g in
                func share(_ points: CGFloat) -> CGFloat { min(max((points - 1) / 24, 0), 1) }
                return Under(top: share(g.contentOffset.y + g.contentInsets.top), bottom: share(g.contentSize.height + g.contentInsets.bottom - g.bounds.maxY))
            } action: { under = $1 }
            .overlay {
                GeometryReader { g in
                    let top = g.safeAreaInsets.top, bottom = g.safeAreaInsets.bottom
                    EdgeBlur(edge: .top, strength: under.top).frame(height: top + EdgeBlur.reach).offset(y: -top)
                    EdgeBlur(edge: .bottom, strength: under.bottom).frame(height: bottom + EdgeBlur.reach).offset(y: g.size.height - EdgeBlur.reach)
                }
            }
    }
}

/// A blur of what is behind it that grows towards one edge: a weak one first, so that no sharp letter shows through the beginning of the
/// strong one. The system's blurs have one strength each and a veil that goes with it; here an animation towards one of them stands
/// still part of the way, which gives less of both.
final class EdgeBlurView: UIView {
    var strength: CGFloat = 1 { didSet { if strength != oldValue { showStrength() } } }

    private let edge: VerticalEdge
    private let faint: MaskedBlur, strong: MaskedBlur
    /// How far the faint one goes on under the strong one, where it fades out again.
    private static let overlap: CGFloat = 44

    init(_ edge: VerticalEdge) {
        self.edge = edge
        faint = MaskedBlur(innerIsTop: edge == .bottom)
        strong = MaskedBlur(innerIsTop: edge == .bottom)
        super.init(frame: .zero)
        isUserInteractionEnabled = false
        addSubview(faint)
        addSubview(strong)
        registerForTraitChanges([UITraitUserInterfaceStyle.self]) { (view: EdgeBlurView, _: UITraitCollection) in view.start() }
        // (in the background the system ends every animation, the standing ones too)
        NotificationCenter.default.addObserver(self, selector: #selector(start), name: UIApplication.willEnterForegroundNotification, object: nil)
    }

    @available(*, unavailable) required init?(coder: NSCoder) { fatalError() }

    /// (an animation that stands still must be ended before it is let go)
    override func willMove(toWindow window: UIWindow?) {
        super.willMove(toWindow: window)
        if window == nil { faint.stop(); strong.stop() }
    }

    override func didMoveToWindow() {
        super.didMoveToWindow()
        start()
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        let h = bounds.height, reach = EdgeBlur.reach
        func place(_ view: MaskedBlur, from inner: CGFloat, height: CGFloat, _ ramp: [(at: CGFloat, alpha: CGFloat)]) {
            view.frame = CGRect(x: 0, y: edge == .bottom ? inner : h - inner - height, width: bounds.width, height: height)
            view.show(ramp)
        }
        place(faint, from: 0, height: min(h, reach + Self.overlap), [(0, 0), (reach * 0.2, 0.35), (reach * 0.45, 1), (reach, 1), (reach + Self.overlap, 0)])
        let from = reach * 0.3, full = reach - from
        place(strong, from: from, height: max(0, h - from), [(0, 0), (full * 0.25, 0.12), (full * 0.5, 0.5), (full * 0.75, 0.88), (full, 1)])
    }

    @objc private func start() {
        guard window != nil else { return }
        let look = Look.of(traitCollection.userInterfaceStyle)
        faint.start(look.style)
        strong.start(look.style)
        showStrength()
    }

    private func showStrength() {
        let look = Look.of(traitCollection.userInterfaceStyle)
        isHidden = strength < 0.01 || Look.isLeftOut
        faint.part = look.part * 0.3 * strength
        strong.part = look.part * strength
        strong.contentView.backgroundColor = UIColor(Palette.sheet).withAlphaComponent(look.veil * strength)
    }

    /// Which of the system's blurs, how much of it, and how much of the page's colour over it: together no more veil than the side menu's.
    private struct Look {
        var style: UIBlurEffect.Style, part: CGFloat, veil: CGFloat

        static func of(_ scheme: UIUserInterfaceStyle) -> Look {
            #if DEBUG
            if let tried { return tried }
            #endif
            return scheme == .dark ? Look(style: .dark, part: 0.7, veil: 0) : Look(style: .light, part: 0.8, veil: 0.1)
        }

        #if DEBUG
        /// `-santiago.edge light,0.8,0.1` tries another; `-santiago.no-edge-blur YES`: what it costs over the map, scene "map-meter".
        private static let tried: Look? = {
            let p = (UserDefaults.standard.string(forKey: "santiago.edge") ?? "").split(separator: ",").map(String.init)
            guard p.count == 3, let part = Double(p[1]), let veil = Double(p[2]) else { return nil }
            let styles: [String: UIBlurEffect.Style] = ["light": .light, "dark": .dark, "regular": .regular, "ultraThin": .systemUltraThinMaterial, "thin": .systemThinMaterial, "chrome": .systemChromeMaterial]
            return Look(style: styles[p[0]] ?? .regular, part: part, veil: veil)
        }()
        static let isLeftOut = UserDefaults.standard.bool(forKey: "santiago.no-edge-blur")
        #else
        static let isLeftOut = false
        #endif
    }
}

/// One of the system's blurs, part of the way, that comes in over a ramp.
private final class MaskedBlur: UIVisualEffectView {
    var part: CGFloat = 0 { didSet { animator?.fractionComplete = part } }

    private let ramp = RampView()
    private let innerIsTop: Bool
    private var animator: UIViewPropertyAnimator?

    init(innerIsTop: Bool) {
        self.innerIsTop = innerIsTop
        super.init(effect: nil)
        mask = ramp
    }

    @available(*, unavailable) required init?(coder: NSCoder) { fatalError() }

    func start(_ style: UIBlurEffect.Style) {
        stop()
        effect = nil
        // (SwiftUI may be placing its views without animations just now: the blur would be all there at once)
        let animates = UIView.areAnimationsEnabled
        UIView.setAnimationsEnabled(true)
        defer { UIView.setAnimationsEnabled(animates) }
        let a = UIViewPropertyAnimator(duration: 1, curve: .linear) { [weak self] in self?.effect = UIBlurEffect(style: style) }
        a.pausesOnCompletion = true
        a.fractionComplete = part
        animator = a
    }

    func stop() {
        animator?.stopAnimation(true)
        animator = nil
    }

    /// `points`: how much of it is there, by the distance from its inner end.
    func show(_ points: [(at: CGFloat, alpha: CGFloat)]) {
        ramp.frame = bounds
        guard bounds.height > 0, let layer = ramp.layer as? CAGradientLayer else { return }
        layer.startPoint = CGPoint(x: 0.5, y: innerIsTop ? 0 : 1)
        layer.endPoint = CGPoint(x: 0.5, y: innerIsTop ? 1 : 0)
        layer.locations = points.map { NSNumber(value: min(1, $0.at / bounds.height)) }
        layer.colors = points.map { UIColor(white: 0, alpha: $0.alpha).cgColor }
    }

    private final class RampView: UIView {
        override class var layerClass: AnyClass { CAGradientLayer.self }
    }
}
