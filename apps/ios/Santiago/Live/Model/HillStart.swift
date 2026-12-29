import CoreLocation
import Foundation

// The shared slope rule chooses the places to sample. The map supplies only what it has already loaded.
nonisolated extension WalkCues {
    enum Hill: String, Codable, Sendable {
        case up, down
        var text: String { self == .up ? String(localized: "Walk uphill") : String(localized: "Walk downhill") }
    }

    struct Street: Sendable { var a: CLLocationCoordinate2D, b: CLLocationCoordinate2D, isSeparated: Bool }

    private static func point(_ p: CLLocationCoordinate2D) -> [Double] {
        [p.longitude, p.latitude]
    }
    private static func place(_ p: [Double]) -> CLLocationCoordinate2D {
        .init(latitude: p[1], longitude: p[0])
    }

    private struct Position: Encodable {
        var origin: [Double], p: [Double], acc: Double, age: Double, metres: Double
    }

    static func mayTellHill(_ w: WalkParts, at fix: LiveFix?, now: Double, metres: Double) -> Bool {
        guard let fix, let origin = w.coordinates.first else { return false }
        let at = Position(
            origin: point(origin),
            p: point(fix.coordinate),
            acc: fix.accuracy,
            age: now - fix.time,
            metres: metres
        )
        return Rules.ask("slope", ["at": at], as: Bool.self) == true
    }

    private struct Way: Encodable {
        var coords: [[Double]], levels: [Double?], approxTo: Int?, approxFrom: Int?
        var mapped: Bool, covered: Bool, floors: Bool
        var stairsUp: Int, stairsDown: Int, lifts: Int, escalators: Int
    }

    struct HillSamples: Decodable, Sendable {
        var land: [[Double]], points: [[Double]], checks: [[Double]], bounds: [[Double]]
        var coverage: [CLLocationCoordinate2D] { land.map(WalkCues.place) }
    }

    static func hillSamples(_ w: WalkParts) -> HillSamples? {
        let f = w.facts
        let way = Way(
            coords: w.coordinates.map(point), levels: w.levels, approxTo: w.approxTo, approxFrom: w.approxFrom,
            mapped: !w.approximate && !w.noPath && !f.approximate, covered: !w.covered.isEmpty,
            floors: !w.floors.isEmpty,
            stairsUp: f.stairsUp, stairsDown: f.stairsDown, lifts: f.lifts, escalators: f.escalators
        )
        return Rules.ask("slope", ["sample": way])
    }

    private struct Segment: Encodable { var a: [Double], b: [Double], separated: Bool }
    private struct Cue: Encodable { var rise: Hill, checks: [[Double]], streets: [Segment] }

    static func hill(_ plan: HillSamples, height: (CLLocationCoordinate2D) -> Double?,
                     streets: () -> [Street]) -> Hill?
    {
        let heights = plan.points.map { height(place($0)) }
        guard let rise: Hill = Rules.ask("slope", ["rise": heights]) else { return nil }
        let lo = plan.bounds[0], hi = plan.bounds[1]
        let pieces = streets().compactMap { s -> Segment? in
            guard min(s.a.longitude, s.b.longitude) <= hi[0], max(s.a.longitude, s.b.longitude) >= lo[0],
                  min(s.a.latitude, s.b.latitude) <= hi[1], max(s.a.latitude, s.b.latitude) >= lo[1] else { return nil }
            return Segment(a: point(s.a), b: point(s.b), separated: s.isSeparated)
        }
        return Rules.ask("slope", ["cue": Cue(rise: rise, checks: plan.checks, streets: pieces)])
    }
}
