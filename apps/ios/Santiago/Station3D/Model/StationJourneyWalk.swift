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

    private struct LocalDirection: Encodable {
        let coords: [Station3D.XY], text: String, connector: String?
    }
    private struct LocalPart: Encodable {
        let coords: [Station3D.XY], levels: [Double?], dirs: [LocalDirection]
        let approx: Bool, approxFrom: Int?, approxTo: Int?
    }
    private struct Request: Encodable {
        let bbox: SIMD4<Double>, heights: [[Double]], walks: [LocalPart]
        let boarding: Bool, fallbackLevel: Double
        let rounded = true
        let follow: String, arrive: String
    }
    private struct Walk: Decodable {
        let points: [Station3D.XYL], nodes: [Int], length: Int, seconds: Int
        let steps: [StationRouter.Instruction], dists: [Double], edges: [Int]
        let fromDist: Double, toDist: Double
    }

    func route(in model: Station3D.Model, fallbackLevel: Double = 0) -> StationRouter.Route? {
        let walks = parts.map { part in
            let dirs = part.directions.map {
                LocalDirection(coords: $0.coords.map(model.toLocal), text: $0.text, connector: $0.connector)
            }
            return LocalPart(
                coords: part.coords.map(model.toLocal), levels: part.levels, dirs: dirs,
                approx: part.approx, approxFrom: part.approxFrom, approxTo: part.approxTo
            )
        }
        let request = Request(
            bbox: model.bbox, heights: model.levels.map { [$0.id, $0.z] },
            walks: walks, boarding: boarding, fallbackLevel: fallbackLevel,
            follow: String(localized: "Follow the walking route"),
            arrive: String(localized: "Arrive at the end of the station walk")
        )
        guard let r: Walk = Rules.ask(.stationSteps, ["journey": request]) else { return nil }
        return .init(
            points: r.points, nodes: r.nodes, length: r.length, seconds: r.seconds,
            steps: r.steps.map { $0.rendered($0.text) }, dists: r.dists, edges: r.edges,
            fromDist: r.fromDist, toDist: r.toDist
        )
    }
}
