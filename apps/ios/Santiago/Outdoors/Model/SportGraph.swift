import Foundation

/// One step of a route.
nonisolated struct SportLeg: Hashable, Sendable {
    /// `way`: a run or a trail.
    enum Kind: Sendable { case way, lift, walk }
    var kind: Kind
    /// Its name or number, "" without one.
    var name: String
    /// A lift's kind.
    var liftKind: String?
    /// A run's or trail's difficulty as mapped; nil: not rated.
    var grade: Int?
    var metres: Double
    var seconds: Double
    var up = 0.0
    var down = 0.0
    var path: [SportPoint]
}

/// A way through an area: a route option.
nonisolated struct SportRoute: Hashable, Sendable {
    var seconds: Double
    var metres: Double
    var up = 0.0
    var down = 0.0
    var legs: [SportLeg]
    /// The hardest run or trail on it (`SkiGrade` or S0…S5).
    var hardest: Int

    var liftCount: Int { legs.count { $0.kind == .lift } }
    var usesWays: Bool { legs.contains { $0.kind == .way } }
}

/// Local routing in kante-rules. Only the lifts and ways cross the boundary.
/// A leg identifies its feature by index, lifts first.
nonisolated enum SportGraph {
    struct Lift: Encodable {
        let name: String?, kind: String, path: [[Double]], seconds: Double?
        let joined: Bool, down: Bool, closed: Bool, wait: Double?
    }

    struct Way: Encodable {
        let name: String, path: [[Double]], heights: [Double], grade: Int?, difficulty: Int, twoWay: Bool

        init(_ w: SportWay, bike: Bool) {
            name = w.label
            path = w.path.map { [$0.lon, $0.lat] }
            heights = w.heights
            grade = w.grade
            difficulty = bike ? BikeRouter.grade(w) : SkiRouter.grade(w).rawValue
            twoWay = w.twoWay
        }
    }

    struct Plan: Encodable {
        let lifts: [Lift], ways: [Way], kmh: Double, climb: Double?, limit: Int, noLiftDown: Bool
        let from: [Double]?, to: [Double]?, starts: [[Double]]

        init(_ a: SportArea, from: SportPoint? = nil, to: SportPoint? = nil, starts: [SportPoint] = [],
             ski: SkiPrefs = SkiPrefs(), bike: BikePrefs? = nil)
        {
            kmh = bike?.kmh ?? ski.kmh
            climb = bike?.climb
            limit = bike?.max ?? ski.max.rawValue
            noLiftDown = bike?.noLiftDown ?? ski.skisDown
            self.from = from.map { [$0.lon, $0.lat] }
            self.to = to.map { [$0.lon, $0.lat] }
            self.starts = starts.map { [$0.lon, $0.lat] }
            ways = a.ways.map { Way($0, bike: bike != nil) }
            lifts = a.lifts.enumerated().map { f, l in
                let wait = ski.waits.flatMap { f < $0.count ? $0[f] : nil }
                return Lift(
                    name: l.name, kind: l.kind, path: l.path.map { [$0.lon, $0.lat] },
                    seconds: l.seconds.flatMap { $0 <= 7200 ? $0 : nil },
                    joined: l.goesOn, down: l.ridesDown, closed: l.isOutOfService || wait == .infinity,
                    wait: wait == .infinity ? nil : wait
                )
            }
        }
    }

    private struct Result: Decodable {
        struct Leg: Decodable {
            let f: Int?, s: Double, m: Double, up: Double, down: Double, c: [[Double]]
        }

        let s: Double, m: Double, up: Double, down: Double, hardest: Int, legs: [Leg]

        func route(_ a: SportArea) -> SportRoute {
            let parts = legs.map { l in
                var leg = SportLeg(
                    kind: .walk, name: "", metres: l.m, seconds: l.s, up: l.up, down: l.down,
                    path: l.c.map { SportPoint($0[0], $0[1]) }
                )
                if let f = l.f {
                    if f < a.lifts.count {
                        let lift = a.lifts[f]
                        (leg.kind, leg.name, leg.liftKind) = (.lift, lift.name ?? "", lift.kind)
                    } else {
                        let way = a.ways[f - a.lifts.count]
                        (leg.kind, leg.name, leg.grade) = (.way, way.label, way.grade)
                    }
                }
                return leg
            }
            return SportRoute(seconds: s, metres: m, up: up, down: down, legs: parts, hardest: hardest)
        }
    }

    static func route(_ a: SportArea, _ p: Plan) -> SportRoute? {
        Rules.ask("sport", ["route": p], as: Result.self)?.route(a)
    }

    static func options(_ a: SportArea, _ p: Plan) -> [SportRoute] {
        Rules.ask("sport", ["options": p], as: [Result].self)?.map { $0.route(a) } ?? []
    }
}
