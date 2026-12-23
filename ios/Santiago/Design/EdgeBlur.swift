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
    static let reach: CGFloat = 60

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

/// One of the system's blurs, whole and still, that comes in over a ramp. (One that is held part of the way, by an animation that stands
/// still, has less of a veil, but keeps the main thread busy at every frame, 3 ms, and the app never comes to rest.)
final class EdgeBlurView: UIVisualEffectView {
    var strength: CGFloat = 1 { didSet { if strength != oldValue { showStrength() } } }

    private let edge: VerticalEdge
    private let ramp = RampView()

    init(_ edge: VerticalEdge) {
        self.edge = edge
        super.init(effect: nil)
        isUserInteractionEnabled = false
        mask = ramp
        let layer = ramp.layer as? CAGradientLayer
        layer?.startPoint = CGPoint(x: 0.5, y: edge == .bottom ? 0 : 1)
        layer?.endPoint = CGPoint(x: 0.5, y: edge == .bottom ? 1 : 0)
        layer?.colors = Self.steps.map { UIColor(white: 0, alpha: $0.alpha).cgColor }
        registerForTraitChanges([UITraitUserInterfaceStyle.self]) { (view: EdgeBlurView, _: UITraitCollection) in view.showStyle() }
        showStyle()
        showStrength()
    }

    @available(*, unavailable) required init?(coder: NSCoder) { fatalError() }

    /// How much of it is there on the way through `EdgeBlur.reach`: soft at both ends, so that no line is seen.
    private static let steps: [(at: CGFloat, alpha: CGFloat)] = [(0, 0), (0.2, 0.09), (0.4, 0.4), (0.6, 0.76), (0.8, 0.96), (1, 1)]

    override func layoutSubviews() {
        super.layoutSubviews()
        guard bounds.height > 0, ramp.frame != bounds else { return }
        ramp.frame = bounds
        (ramp.layer as? CAGradientLayer)?.locations = Self.steps.map { NSNumber(value: min(1, $0.at * EdgeBlur.reach / bounds.height)) }
    }

    private func showStrength() {
        isHidden = strength < 0.01 || Self.isLeftOut
        ramp.alpha = strength
    }

    private func showStyle() { effect = UIBlurEffect(style: Self.tried ?? (traitCollection.userInterfaceStyle == .dark ? .dark : .light)) }

    private final class RampView: UIView {
        override class var layerClass: AnyClass { CAGradientLayer.self }
    }

    #if DEBUG
    /// `-santiago.edge ultraThin` tries another; `-santiago.no-edge-blur YES`: what it costs over the map, scene "map-meter".
    private static let tried: UIBlurEffect.Style? = ["regular": .regular, "ultraThin": .systemUltraThinMaterial, "thin": .systemThinMaterial, "chrome": .systemChromeMaterial][UserDefaults.standard.string(forKey: "santiago.edge") ?? ""]
    private static let isLeftOut = UserDefaults.standard.bool(forKey: "santiago.no-edge-blur")
    #else
    private static let tried: UIBlurEffect.Style? = nil
    private static let isLeftOut = false
    #endif
}
