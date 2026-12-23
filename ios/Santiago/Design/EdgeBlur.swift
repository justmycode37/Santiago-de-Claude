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
            layer(.ultraThinMaterial, from, to, full: 0.35, clear: 1)
            layer(.regularMaterial, from, to, full: 0.2, clear: 0.75)
            if isOpaque { Palette.sheet.mask(LinearGradient(colors: [.black, .clear], startPoint: from, endPoint: to)) }
        }
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }

    private func layer(_ material: Material, _ from: UnitPoint, _ to: UnitPoint, full: CGFloat, clear: CGFloat) -> some View {
        Rectangle().fill(material)
            .mask(LinearGradient(stops: [.init(color: .black, location: full), .init(color: .black.opacity(0.5), location: (full + clear) / 2), .init(color: .clear, location: clear)],
                                 startPoint: from, endPoint: to))
    }
}

/// The foot of the screen under the strip and the tabs: what is there blurs and goes over into the page's own colour, which is plain
/// from `plain` points up to the edge. It blurs under one layer of material, but for a plain page in the dark, where the material would
/// show as a grey band: there it is the colour alone, and more of it, or a line's badge would shine through the strip.
struct FootFade: View {
    let height: CGFloat
    let plain: CGFloat
    /// Over the map; a page blurs too, but not in the dark.
    var isOnMap = false
    @Environment(\.colorScheme) private var scheme
    @Environment(\.accessibilityReduceTransparency) private var isOpaque
    /// (`-santiago.no-foot-blur YES`: what the blur costs over the map, scene "map-meter")
    #if DEBUG
    private static let isLeftOut = UserDefaults.standard.bool(forKey: "santiago.no-foot-blur")
    #else
    private static let isLeftOut = false
    #endif

    var body: some View {
        let full = 1 - plain / height, blurs = isOnMap || scheme == .light
        ZStack {
            if blurs, !isOpaque, !Self.isLeftOut {
                Rectangle().fill(.ultraThinMaterial)
                    .mask(LinearGradient(stops: [.init(color: .clear, location: 0), .init(color: .black.opacity(0.6), location: full * 0.35), .init(color: .black, location: full * 0.7)],
                                         startPoint: .top, endPoint: .bottom))
            }
            LinearGradient(stops: [.init(color: Palette.sheet.opacity(0), location: 0), .init(color: Palette.sheet.opacity(blurs ? 0.3 : 0.45), location: full * 0.25),
                                   .init(color: Palette.sheet.opacity(blurs ? 0.7 : 0.92), location: full * 0.5), .init(color: Palette.sheet.opacity(blurs ? 0.92 : 1), location: full * 0.75),
                                   .init(color: Palette.sheet, location: full)], startPoint: .top, endPoint: .bottom)
        }
        .frame(height: height)
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}

extension View {
    /// Content that scrolls under a bar or the edge of a sheet blurs out softly. Put what stays there (a field, the main button) in
    /// a `safeAreaBar`, which gets the same.
    func softEdges() -> some View { scrollEdgeEffectStyle(.soft, for: .all) }
}
