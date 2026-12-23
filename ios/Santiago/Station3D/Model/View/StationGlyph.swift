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
        case .arrive: "flag.checkered"
        case .walk: "figure.walk"
        }
    }
    static let escalatorUp = "escalator.up", escalatorDown = "escalator.down"
    static func isDrawn(_ name: String) -> Bool { name == escalatorUp || name == escalatorDown }

    /// The escalator's strokes in a square of side `s`, y down; the line is a tenth of it wide.
    static func escalator(down: Bool, side s: CGFloat) -> CGPath {
        let p = CGMutablePath()
        func line(_ pts: [(CGFloat, CGFloat)]) { p.addLines(between: pts.map { CGPoint(x: (down ? 24 - $0.0 : $0.0) * s / 24, y: $0.1 * s / 24) }) }
        line([(2, 19.5), (6.5, 19.5), (17, 7.5), (22, 7.5)])
        line([(6.5, 19.5), (5, 15.5)]); line([(10.5, 15), (9, 11)]); line([(14.5, 10.4), (13, 6.4)])
        return p
    }
}
