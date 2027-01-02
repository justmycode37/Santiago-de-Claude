import CoreLocation
import Foundation

// The lines as drawn. Rust matches positions to these same cumulative distances.
/// A part of a walk that is behind the traveller, from before it was asked again from where they were.
nonisolated struct WalkedPiece: Sendable {
    var coordinates: [CLLocationCoordinate2D]
    /// The level at each point, where it is known.
    var levels: [Double] = []
    var lengthKm: Double { LiveGeo.lengthKm(coordinates) }
    /// One for each point; the street's where none is known.
    var allLevels: [Double] {
        levels.count == coordinates.count ? levels : coordinates.map { _ in 0 }
    }
}

nonisolated struct TripLayout: Sendable {
    struct Step: Sendable {
        var line: LiveLine
        /// A ride's stops, km along the line.
        var stops: [Double] = []
    }

    private(set) var steps: [Step] = []
    private(set) var lens: [Double] = []
    /// Where each step starts, km into the trip.
    private(set) var km0: [Double] = []
    private(set) var total = 0.0

    init(_ t: JourneyTimeline) {
        steps = t.steps.map { st in
            let line = LiveLine(st.line)
            return Step(line: line, stops: st.stopAt.map { line.cum.indices.contains($0) ? line.cum[$0] : 0 })
        }
        for s in steps {
            lens.append(s.line.lengthKm)
            km0.append(total)
            total += s.line.lengthKm
        }
    }
}

nonisolated extension WalkedPiece {
    init(_ p: FollowWire.WalkedPiece) {
        self.init(coordinates: p.points.map { .init($0) }, levels: p.levels)
    }
}
