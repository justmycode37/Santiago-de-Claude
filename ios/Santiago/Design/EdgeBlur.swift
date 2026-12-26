import SwiftUI
import UIKit

/// The soft edge of the screen where nothing scrolls, over the map: what lies there gets a little blurred and sinks into the page's colour,
/// so that clock and tabs stay easy to read and nobody notices an effect. How far: `EdgeReach`. What scrolls has the system's own
/// (`softEdges()`), which looks the same.
struct EdgeBlur: View {
    let edge: VerticalEdge
    let span: EdgeReach.Span
    /// Over the aerial photos the photo itself goes on to the edge of the screen, softer and darker, for the white clock and signs on it
    /// (`OnPhoto`).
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
            view.overrideUserInterfaceStyle = isDark ? .dark : .light
            view.isPhoto = isPhoto
        }
        func sizeThatFits(_ proposal: ProposedViewSize, uiView: EdgeBlurView, context: Context) -> CGSize? { proposal.replacingUnspecifiedDimensions() }
    }
}

extension View {
    /// What scrolls gets softer and paler line by line under the edges of the screen and under what stays there: the system's own soft
    /// effect, on every page the same. Put it on the scroll view or list itself, and what stays (a header, the main button) after it in a
    /// `safeAreaBar`: it goes by their height.
    func softEdges() -> some View { scrollEdgeEffectStyle(.soft, for: .all).knowsItsDrag() }
    /// For a row that scrolls sideways, on the scroll view itself: a finger that moves it, or the list it lies in, opens nothing. (Lists have it
    /// from `softEdges`. A list hears nothing of the rows in it: each has its own.)
    func knowsItsDrag() -> some View { modifier(KnowsItsDrag()) }
}

/// Whether a finger moves the list, or one around it, for the buttons in it (`PrimitiveButtonStyleConfiguration.felt`). (No view is drawn for it.)
final class ListDrag {
    var isMoved = false
    weak var outer: ListDrag?
    /// Only of a finger that is there or has just gone: VoiceOver, a switch or a keyboard always gets its answer.
    var isDragged: Bool { TouchWatch.isHere && (isMoved || outer?.isDragged == true) }
}
extension EnvironmentValues { @Entry var listDrag: ListDrag? = nil }

private struct KnowsItsDrag: ViewModifier {
    @State private var drag = ListDrag()
    @Environment(\.listDrag) private var outer

    func body(content: Content) -> some View {
        content.environment(\.listDrag, drag)
            .onScrollPhaseChange { _, phase in drag.isMoved = phase == .interacting }
            .onAppear { drag.outer = outer }
            .onDisappear { drag.isMoved = false } // (gone in mid-drag it does not hear of the finger's end)
    }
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

    /// Over an aerial photo: at its own small radius, so that the photo's shapes stay to be seen; else as strong as the system's, all one colour.
    var isPhoto = false {
        didSet {
            guard isPhoto != oldValue else { return }
            for b in blurs { b.view.removeFromSuperview() }
            blurs = Self.blurs(isPhoto)
            for b in blurs { addSubview(b.view) }
            showSpan()
            setNeedsLayout()
        }
    }

    private let edge: VerticalEdge
    /// Each comes in over a part of the edge's own curve.
    private var blurs = blurs(false)
    private static func blurs(_ isPhoto: Bool) -> [(view: HeldBlur, from: CGFloat, to: CGFloat)] {
        [(EdgeReach.radius * 0.4, 0, 0.5), (EdgeReach.radius, 0.3, 1)].map { (HeldBlur(radius: $0, isStill: !isPhoto, isAlwaysDark: isPhoto), $1, $2) }
    }

    init(_ edge: VerticalEdge) {
        self.edge = edge
        super.init(frame: .zero)
        isUserInteractionEnabled = false
        isHidden = Self.isLeftOut
        for b in blurs { addSubview(b.view) }
    }

    @available(*, unavailable) required init?(coder: NSCoder) { fatalError() }

    override func layoutSubviews() {
        super.layoutSubviews()
        for b in blurs where b.view.frame != bounds { b.view.frame = bounds }
    }

    private func showSpan() {
        let inner = CGPoint(x: 0.5, y: edge == .bottom ? 0 : 1), outer = CGPoint(x: 0.5, y: edge == .bottom ? 1 : 0)
        for b in blurs {
            b.view.fade(from: inner, to: outer, EdgeBlur.places.map { EdgeReach.part(span.share(at: span.end * (1 - $0)), from: b.from, to: b.to) })
        }
    }

    #if DEBUG
    /// `-santiago.no-edge-blur YES`: what it costs over the map, scene "map-meter".
    private static let isLeftOut = UserDefaults.standard.bool(forKey: "santiago.no-edge-blur")
    #else
    private static let isLeftOut = false
    #endif
}
