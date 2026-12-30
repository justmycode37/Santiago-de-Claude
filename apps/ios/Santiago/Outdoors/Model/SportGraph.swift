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

/// The chosen edges refer back to lifts, then ways, in the original area.
nonisolated struct SportEdge: Decodable, Sendable {
    let a, b: [Double]
    let f: Int
    let s, m, dz: Double
    let rev, j: Bool
}

nonisolated enum SportGraph {
    struct Path: Decodable {
        let seconds: Double
        let edges: [SportEdge]
    }

    private struct Lift: Encodable {
        let name: String?
        let kind: String
        let line: [[Double]]
        let seconds: Double?
        let joined, unconfirmed: Bool
    }

    private struct Way: Encodable {
        let line: [[Double]]
        let grade: Int
        let two, path: Bool
    }

    private struct Request: Encodable {
        let op: String
        let lifts: [Lift]
        let ways: [Way]
        let kmh: Double
        let climb: Double?
        let noDown: Bool
        let waits: [Double?]
        let levels: [Int]
        let from: [Double]?
        let to: [Double]
        let starts: [[Double]]
        let max: Int?
    }

    private static func ask<T: Decodable>(
        _ op: String, _ area: SportArea, from: SportPoint? = nil, to: SportPoint,
        levels: [Int], kmh: Double, climb: Double? = nil, noDown: Bool,
        waits: [Double]?, starts: [SportPoint] = [], max: Int? = nil
    ) -> T {
        let lifts = area.lifts.map {
            Lift(
                name: $0.name,
                kind: $0.kind,
                line: $0.path.map(\.trailPoint),
                seconds: $0.seconds,
                joined: $0.goesOn,
                unconfirmed: $0.unconfirmed
            )
        }
        let tracks = op == "stations" && climb != nil ? [] : area.ways
        let ways = tracks.map { way in
            let line = way.path.enumerated().map { i, p in
                [p.lon, p.lat, i < way.heights.count ? way.heights[i] : 0]
            }
            return Way(line: line, grade: way.grade ?? -1, two: way.twoWay, path: way.kind == "path")
        }
        let request = Request(
            op: op, lifts: lifts, ways: ways, kmh: kmh, climb: climb, noDown: noDown,
            waits: (waits ?? []).map { $0.isFinite ? $0 : nil }, levels: levels,
            from: from?.trailPoint, to: to.trailPoint, starts: starts.map(\.trailPoint), max: max
        )
        return Rules.ask(.trails, ["network": request])!
    }

    static func paths(
        _ area: SportArea, from: SportPoint, to: SportPoint,
        levels: [Int], kmh: Double, climb: Double? = nil, noDown: Bool, waits: [Double]? = nil
    ) -> [Path] {
        ask("routes", area, from: from, to: to, levels: levels, kmh: kmh, climb: climb, noDown: noDown, waits: waits)
    }

    private struct Station: Decodable {
        let f: Int
        let seconds: Double
    }

    static func skiStations(_ area: SportArea, to: SportPoint, _ prefs: SkiPrefs, max: Int) -> [(
        point: SportPoint,
        seconds: Double
    )] {
        let stations: [Station] = ask("stations", area, to: to, levels: [prefs.max.rawValue], kmh: prefs.kmh,
                                      noDown: prefs.skisDown, waits: prefs.waits, max: Swift.max(0, max))
        return stations.map { (area.lifts[$0.f].top, $0.seconds) }
    }

    static func bikeStations(_ area: SportArea) -> [SportPoint] {
        let prefs = BikePrefs()
        let stations: [Station] = ask("stations", area, to: SportPoint(area.box.west, area.box.south),
                                      levels: [], kmh: prefs.kmh, climb: prefs.climb, noDown: false, waits: nil)
        return stations.map { area.lifts[$0.f].top }
    }

    static func times(_ area: SportArea, starts: [SportPoint], to: SportPoint, _ prefs: SkiPrefs) -> [Double] {
        let times: [Double?] = ask("times", area, to: to, levels: [prefs.max.rawValue], kmh: prefs.kmh,
                                    noDown: prefs.skisDown, waits: prefs.waits, starts: starts)
        return times.map { $0 ?? .infinity }
    }

    static func reach(_ area: SportArea, starts: [SportPoint], _ prefs: SkiPrefs) -> [SkiRouter.Reach] {
        ask("reach", area, to: SportPoint(area.box.west, area.box.south), levels: [prefs.max.rawValue],
            kmh: prefs.kmh, noDown: prefs.skisDown, waits: prefs.waits, starts: starts)
    }

    /// The steps of the way found from S to T: the edges on one lift or way are one step, and so are steps of the same kind and
    /// name after each other.
    static func legs(
        _ route: Path,
        lifts: [SportLift],
        make: (SportEdge, [SportPoint]) -> SportLeg
    ) -> [SportLeg] {
        var legs: [SportLeg] = [], last: Int?
        for e in route.edges {
            let path: [SportPoint]
            if lifts.indices.contains(e.f) {
                path = e.rev ? lifts[e.f].path.reversed() : lifts[e.f].path
            } else {
                path = [SportPoint(e.a[0], e.a[1]), SportPoint(e.b[0], e.b[1])]
            }
            if !legs.isEmpty, e.f == last || e.j {
                join(
                    &legs[legs.count - 1],
                    metres: e.m,
                    seconds: e.s,
                    up: max(0, e.dz),
                    down: max(0, -e.dz),
                    path: path
                )
            } else {
                legs.append(make(e, path))
            }
            last = e.f
        }
        return merge(legs)
    }

    private static func join(
        _ leg: inout SportLeg,
        metres: Double,
        seconds: Double,
        up: Double,
        down: Double,
        path: [SportPoint]
    ) {
        leg.metres += metres
        leg.seconds += seconds
        leg.up += up
        leg.down += down
        leg.path += path.dropFirst()
    }

    private static func merge(_ legs: [SportLeg]) -> [SportLeg] {
        var out: [SportLeg] = []
        for l in legs {
            if let p = out.last, l.kind != .walk, l.kind == p.kind, !l.name.isEmpty, l.name == p.name,
               l.liftKind == p.liftKind, l.grade == p.grade
            {
                join(&out[out.count - 1], metres: l.metres, seconds: l.seconds, up: l.up, down: l.down, path: l.path)
            } else {
                out.append(l)
            }
        }
        return out
    }

    /// The quickest way for each difficulty, easiest first: a harder one only when it is a minute quicker than the easier one
    /// before it and takes harder ways than it.
    static func options(_ routes: [SportRoute], ski: Bool) -> [SportRoute] {
        struct Options: Encodable { let ski: Bool; let routes: [[Double]] }
        let request = Options(ski: ski, routes: routes.map { [$0.seconds, Double($0.hardest)] })
        let indices: [Int] = Rules.ask(.trails, ["options": request])!
        return indices.map { routes[$0] }
    }
}
