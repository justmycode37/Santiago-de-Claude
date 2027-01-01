import CoreLocation
import Foundation

// The shared slope rule chooses the places to sample. The map's engine looks what the land and the streets there are like.
nonisolated extension WalkCues {
    enum Hill: String, Codable, Sendable {
        case up, down
        var text: String { self == .up ? String(localized: "Walk uphill") : String(localized: "Walk downhill") }
    }

    private static func point(_ p: CLLocationCoordinate2D) -> [Double] {
        [p.longitude, p.latitude]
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
        return Rules.ask(.slope, ["at": at], as: Bool.self) == true
    }

    private struct Way: Encodable {
        var coords: [[Double]], levels: [Double?], approxTo: Int?, approxFrom: Int?
        var mapped: Bool, covered: Bool, floors: Bool
        var stairsUp: Int, stairsDown: Int, lifts: Int, escalators: Int
    }

    struct HillSamples: Decodable, Sendable {
        var points: [[Double]], checks: [[Double]], bounds: [[Double]]
    }

    static func hillSamples(_ w: WalkParts) -> HillSamples? {
        let f = w.facts
        let way = Way(
            coords: w.coordinates.map(point), levels: w.levels, approxTo: w.approxTo, approxFrom: w.approxFrom,
            mapped: !w.approximate && !w.noPath && !f.approximate, covered: !w.covered.isEmpty,
            floors: !w.floors.isEmpty,
            stairsUp: f.stairsUp, stairsDown: f.stairsDown, lifts: f.lifts, escalators: f.escalators
        )
        return Rules.ask(.slope, ["sample": way])
    }

    /// How high the land is at the points, metres above the sea, and the streets inside the bounds.
    struct HillGround: Decodable, Sendable {
        struct Street: Codable, Sendable { var a: [Double], b: [Double], separated: Bool }
        var heights: [Double?], streets: [Street]
    }
    private struct Cue: Encodable { var rise: Hill, checks: [[Double]], streets: [HillGround.Street] }

    static func hill(_ plan: HillSamples, on ground: HillGround) -> Hill? {
        guard let rise: Hill = Rules.ask(.slope, ["rise": ground.heights]) else { return nil }
        return Rules.ask(.slope, ["cue": Cue(rise: rise, checks: plan.checks, streets: ground.streets)])
    }
}
