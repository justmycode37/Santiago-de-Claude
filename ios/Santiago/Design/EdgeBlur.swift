import SwiftUI
import UIKit

/// The soft edge of the screen where nothing scrolls, over the map: what lies there gets a little blurred and sinks into the page's colour,
/// so that clock and tabs stay easy to read and nobody notices an effect. How far: `EdgeReach`. What scrolls has the system's own
/// (`softEdges()`), which looks the same.
struct EdgeBlur: View {
    let edge: VerticalEdge
    let span: EdgeReach.Span
    /// Over the aerial photos the photo itself goes on to the edge of the screen, blurred: only what is bright there is held back, for the
    /// white clock and signs on it (`OnPhoto`).
    var isPhoto = false
    @Environment(\.colorScheme) private var scheme
    @Environment(\.colorSchemeContrast) private var contrast
    @Environment(\.accessibilityReduceTransparency) private var isOpaque

    var body: some View {
        let isPhoto = isPhoto && !isOpaque && contrast != .increased
        ZStack {
            if !isOpaque { Backdrop(edge: edge, span: span, isDark: scheme == .dark, isPhoto: isPhoto) }
            colour(.black, EdgeReach.shade).opacity(isPhoto ? 1 : 0)
            colour(Palette.sheet, isOpaque ? 1 : EdgeReach.colour).opacity(isPhoto ? 0 : 1)
        }
        .frame(height: span.end)
        .animation(.smooth(duration: 0.3), value: isPhoto)
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }

    private func colour(_ colour: Color, _ most: CGFloat) -> some View {
        LinearGradient(stops: Self.places.map { .init(color: colour.opacity(span.share(at: span.end * (1 - $0)) * most), location: $0) },
                       startPoint: edge == .top ? .bottom : .top, endPoint: edge == .top ? .top : .bottom)
    }

    /// From the inner end to the edge of the screen.
    fileprivate static let places: [CGFloat] = (0...12).map { CGFloat($0) / 12 }

    private struct Backdrop: UIViewRepresentable {
        let edge: VerticalEdge
        let span: EdgeReach.Span
        let isDark: Bool
        let isPhoto: Bool

        func makeUIView(context: Context) -> EdgeBlurView { EdgeBlurView(edge) }
        func updateUIView(_ view: EdgeBlurView, context: Context) {
            view.span = span
            view.isPhoto = isPhoto
            view.overrideUserInterfaceStyle = isDark ? .dark : .light
        }
        func sizeThatFits(_ proposal: ProposedViewSize, uiView: EdgeBlurView, context: Context) -> CGSize? { proposal.replacingUnspecifiedDimensions() }
    }
}

extension View {
    /// What scrolls gets softer and paler line by line under the edges of the screen and under what stays there: the system's own soft
    /// effect, on every page the same. Put it on the scroll view or list itself, and what stays (a header, the main button) after it in a
    /// `safeAreaBar`: it goes by their height.
    func softEdges() -> some View { scrollEdgeEffectStyle(.soft, for: .all) }
}

/// Room in a `safeAreaBar` for what stands over the page anyway, the round buttons, the strip and the tabs. (It is not empty: the system
/// has its effect only where something is in a bar.)
struct BarRoom: View {
    let height: CGFloat
    var body: some View {
        Text(verbatim: "·").foregroundStyle(.clear).frame(maxWidth: .infinity).frame(height: height).allowsHitTesting(false).accessibilityHidden(true)
    }
}

/// The blur under it: two (`HeldBlur`), the stronger coming in where the other is there already, so that no word is seen sharp and blurred
/// at once.
final class EdgeBlurView: UIView {
    var span = EdgeReach.Span(end: 0, full: 0) { didSet { if span != oldValue { showSpan() } } }

    /// Over an aerial photo: only soft, and what is bright in it is held back (`EdgeReach.brightest`).
    var isPhoto = false {
        didSet {
            guard isPhoto != oldValue else { return }
            for b in blurs { b.view.isPlain = isPhoto }
            UIView.animate(withDuration: 0.3) { self.dim.alpha = self.isPhoto ? 1 : 0 }
        }
    }

    private let edge: VerticalEdge
    private let dim = DimView()
    /// Each comes in over a part of the edge's own curve.
    private let blurs: [(view: HeldBlur, from: CGFloat, to: CGFloat)] = [(HeldBlur(radius: EdgeReach.radius * 0.4, isStill: true), 0, 0.5), (HeldBlur(radius: EdgeReach.radius, isStill: true), 0.3, 1)]

    init(_ edge: VerticalEdge) {
        self.edge = edge
        super.init(frame: .zero)
        isUserInteractionEnabled = false
        isHidden = Self.isLeftOut
        for b in blurs { addSubview(b.view) }
        dim.alpha = 0
        addSubview(dim)
    }

    @available(*, unavailable) required init?(coder: NSCoder) { fatalError() }

    override func layoutSubviews() {
        super.layoutSubviews()
        for b in blurs where b.view.frame != bounds { b.view.frame = bounds }
        if dim.frame != bounds { dim.frame = bounds }
    }

    private func showSpan() {
        let inner = CGPoint(x: 0.5, y: edge == .bottom ? 0 : 1), outer = CGPoint(x: 0.5, y: edge == .bottom ? 1 : 0)
        for b in blurs {
            b.view.fade(from: inner, to: outer, EdgeBlur.places.map { EdgeReach.part(span.share(at: span.end * (1 - $0)), from: b.from, to: b.to) })
        }
        dim.fade(from: inner, to: outer, EdgeBlur.places.map { span.share(at: span.end * (1 - $0)) })
    }

    /// A grey that is seen only where the photo is brighter than it. (SwiftUI's `blendMode` does not reach the map, which is UIKit's.)
    private final class DimView: UIView {
        override class var layerClass: AnyClass { CAGradientLayer.self }

        func fade(from start: CGPoint, to end: CGPoint, _ shares: [CGFloat]) {
            guard let g = layer as? CAGradientLayer else { return }
            g.compositingFilter = "darkenBlendMode"
            (g.startPoint, g.endPoint) = (start, end)
            g.colors = shares.map { UIColor(white: EdgeReach.brightest, alpha: $0).cgColor }
        }
    }

    #if DEBUG
    /// `-santiago.no-edge-blur YES`: what it costs over the map, scene "map-meter".
    private static let isLeftOut = UserDefaults.standard.bool(forKey: "santiago.no-edge-blur")
    #else
    private static let isLeftOut = false
    #endif
}
