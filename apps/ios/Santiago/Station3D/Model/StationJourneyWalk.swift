import CoreLocation
import Foundation

/// A walk of a planned journey, drawn in the layout of a station that has no walking graph of its own
/// (station-route.ts `stationJourneyRoute`).
nonisolated struct StationJourneyWalk: Hashable, Sendable {
    struct Direction: Hashable, Sendable {
        var coords: [CLLocationCoordinate2D]
        var text: String
        /// "stairs", "lift", "escalator", "ramp"; nil on the flat.
        var connector: String?
        init(coords: [CLLocationCoordinate2D], text: String, connector: String? = nil) {
            self.coords = coords; self.text = text; self.connector = connector
        }
        static func == (a: Direction,
                        b: Direction) -> Bool
        {
            a.text == b.text && a.connector == b.connector && StationJourneyWalk.same(
                a.coords,
                b.coords
            )
        }
        func hash(into h: inout Hasher) {
            h.combine(text); h.combine(coords.count)
        }
    }
    struct Part: Hashable, Sendable {
        var coords: [CLLocationCoordinate2D]
        /// The level at each point, where it is known; empty: not known.
        var levels: [Double?] = []
        var directions: [Direction] = []
        /// Drawn as a straight line: not a way.
        var approx = false
        /// The straight line at its end starts at this point, the one at its start ends at that one.
        var approxFrom: Int?
        var approxTo: Int?
        init(
            coords: [CLLocationCoordinate2D],
            levels: [Double?] = [],
            directions: [Direction] = [],
            approx: Bool = false,
            approxFrom: Int? = nil,
            approxTo: Int? = nil
        ) {
            self.coords = coords; self.levels = levels; self.directions = directions; self.approx = approx; self
                .approxFrom = approxFrom; self.approxTo = approxTo
        }
        static func == (a: Part, b: Part) -> Bool {
            a.approx == b.approx && a.approxFrom == b.approxFrom && a.approxTo == b.approxTo && a.levels == b
                .levels && a.directions == b.directions && StationJourneyWalk.same(
                    a.coords,
                    b.coords
                )
        }
        func hash(into h: inout Hasher) {
            h.combine(coords.count); h.combine(levels); h.combine(directions)
        }
    }
    var parts: [Part]
    /// The walk leads to a train here (its last stretch in the station is shown), else from one (its first).
    var boarding: Bool

    private static func same(_ a: [CLLocationCoordinate2D], _ b: [CLLocationCoordinate2D]) -> Bool {
        a.count == b.count && zip(a, b).allSatisfy { $0.latitude == $1.latitude && $0.longitude == $1.longitude }
    }

    private struct Walk: Decodable {
        let points: [Station3D.XYL], nodes: [Int], length: Int, seconds: Int
        let steps: [StationRouter.Instruction], dists: [Double], edges: [Int]
        let fromDist: Double, toDist: Double
    }

    func route(in model: Station3D.Model, fallbackLevel: Double = 0) -> StationRouter.Route? {
        func local(_ line: [CLLocationCoordinate2D]) -> [[Double]] {
            line.map(model.toLocal).map { [$0.x, $0.y] }
        }
        let request = StationWire.Journey(
            arrive: String(localized: "Arrive at the end of the station walk"),
            bbox: (0 ..< 4).map { model.bbox[$0] },
            boarding: boarding,
            fallbackLevel: fallbackLevel,
            follow: String(localized: "Follow the walking route"),
            heights: model.heights,
            rounded: true,
            walks: parts.map { part in
                .init(
                    approx: part.approx, approxFrom: part.approxFrom, approxTo: part.approxTo,
                    coords: local(part.coords),
                    dirs: part.directions.map {
                        .init(connector: $0.connector, coords: local($0.coords), text: $0.text)
                    },
                    levels: part.levels
                )
            }
        )
        guard let r: Walk = StationWire.journey(request) else { return nil }
        return .init(
            points: r.points, nodes: r.nodes, length: r.length, seconds: r.seconds,
            steps: r.steps.map { $0.rendered($0.text) }, dists: r.dists, edges: r.edges,
            fromDist: r.fromDist, toDist: r.toDist
        )
    }
}
