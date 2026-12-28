import CoreGraphics

/// The signs of the steps. Most are SF Symbols; there is none of an escalator, so that one is drawn here (station-view.ts
/// `ICON.escalator`).
nonisolated enum StationGlyph {
    static func symbol(_ k: StationRouter.StepKind, down: Bool = false) -> String {
        switch k {
        case .stairs: "figure.stairs"
        case .escalator: down ? escalatorDown : escalatorUp
        case .elevator: "arrow.up.arrow.down.square"
        case .ramp: "line.diagonal"
        case .arrive: "flag"
        case .walk: "figure.walk"
        }
    }
    static let escalatorUp = "escalator.up", escalatorDown = "escalator.down"
    static func isDrawn(_ name: String) -> Bool {
        name == escalatorUp || name == escalatorDown
    }

    /// The escalator's strokes in a square of side `s`, y down.
    static func escalator(down: Bool, side s: CGFloat) -> CGPath {
        let p = CGMutablePath()
        func line(_ pts: [(CGFloat, CGFloat)]) {
            p.addLines(between: pts.map { CGPoint(
                x: (down ? 24 - $0.0 : $0.0) * s / 24,
                y: $0.1 * s / 24
            ) })
        }
        line([(2, 20), (6.5, 20), (17, 9), (22, 9)])
        // (the arrow over it, the way it runs)
        line([(4, 13), (11, 5.7)])
        line(down ? [(4, 8.4), (4, 13), (8.6, 13)] : [(6.4, 5.7), (11, 5.7), (11, 10.3)])
        return p
    }
}
