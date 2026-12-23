import SwiftUI

/// What lies under it blurs out towards the edge of the screen, without a line where that begins: the map under the clock and the
/// buttons. Lists have the system's own for this (`softEdges`).
struct EdgeBlur: View {
    var edge: VerticalEdge = .top
    @Environment(\.accessibilityReduceTransparency) private var isOpaque

    var body: some View {
        let from: UnitPoint = edge == .top ? .top : .bottom, to: UnitPoint = edge == .top ? .bottom : .top
        ZStack {
            // (two layers, the second shorter: the blur grows towards the edge)
            layer(.ultraThinMaterial, from, to, clear: 1)
            layer(.thinMaterial, from, to, clear: 0.6)
            if isOpaque { Palette.sheet.mask(LinearGradient(colors: [.black, .clear], startPoint: from, endPoint: to)) }
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }

    private func layer(_ material: Material, _ from: UnitPoint, _ to: UnitPoint, clear: CGFloat) -> some View {
        Rectangle().fill(material)
            .mask(LinearGradient(stops: [.init(color: .black, location: 0), .init(color: .black.opacity(0.55), location: clear * 0.55), .init(color: .clear, location: clear)],
                                 startPoint: from, endPoint: to))
    }
}

extension View {
    /// Content that scrolls under a bar or the edge of a sheet blurs out softly. Put what stays there (a field, the main button) in
    /// a `safeAreaBar`, which gets the same.
    func softEdges() -> some View { scrollEdgeEffectStyle(.soft, for: .all) }
}
