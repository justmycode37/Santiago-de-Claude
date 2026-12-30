import Foundation

/// What a way by bike counts with.
nonisolated struct BikePrefs: Hashable, Sendable {
    /// Your speed on the flat.
    var kmh = 16.0
    /// The height you climb in an hour (m).
    var climb = 600.0
    /// The hardest trails it takes (S0…S5).
    var max = 2
    /// Only by bike: no lift down.
    var noLiftDown = false
}

/// The quickest way by bike through one area, along its trails and up its lifts (apps/web/src/extensions/mtb/route.ts).
nonisolated enum BikeRouter {
    static let grades = 0 ... 5
    /// Pushing the bike, m/s.
    static let pushSpeed = 0.9
    /// The steepest climb ridden, by difficulty; steeper is pushed.
    static let steepest = [0.2, 0.15, 0.12, 0.05, 0, 0]

    private static func times(_ segments: [[Double]], kmh: Double, climb: Double) -> [Double]? {
        struct Bike: Encodable { let kmh, climb: Double; let segments: [[Double]] }
        return Rules.ask(.trails, ["bike": Bike(kmh: kmh, climb: climb, segments: segments)])
    }

    static func seconds(_ m: Double, rising dz: Double, grade d: Int, kmh: Double, climb: Double) -> Double {
        times([[m, dz, Double(d)]], kmh: kmh, climb: climb)?.first ?? .infinity
    }

    /// How hard a trail counts: as mapped, else S1 for a path and S0 for the others.
    static func grade(_ t: SportWay) -> Int {
        t.grade ?? (t.kind == "path" ? 1 : 0)
    }

    /// A trail's heights evened out over 100 m (50 m towards its ends): the terrain model's steps are no climbs.
    static func profile(_ t: SportWay) -> [Double] {
        let line = zip(t.path, t.heights).map { point, z in [point.lon, point.lat, z] }
        let profiles: [[Double]] = Rules.ask(.trails, ["smooth": [line]])!
        return profiles[0]
    }

    /// The nearest point of the network within `reachM` of p: on a trail, or a lift's station.
    static func nearest(_ area: SportArea, _ p: SportPoint) -> (metres: Double, point: SportPoint)? {
        var best = SportGeo.nearestWay(area.ways, p, within: SportGeo.reachM + 1e-9).map {
            (metres: $0.at.d, point: SportGeo.point(area.ways[$0.way].path, $0.at.i, $0.at.t))
        }
        for l in area.lifts {
            for q in [l.bottom, l.top] {
                let m = SportGeo.distM(q, p)
                if m <= SportGeo.reachM, m < best?.metres ?? .infinity { best = (m, q) }
            }
        }
        return best
    }

    static func route(_ area: SportArea, from: SportPoint, to: SportPoint,
                      _ prefs: BikePrefs = BikePrefs()) -> SportRoute?
    {
        SportGraph.paths(area, from: from, to: to, levels: [prefs.max], kmh: prefs.kmh,
                         climb: prefs.climb, noDown: prefs.noLiftDown).first.map { build(area, $0) }
    }

    /// The quickest way for each difficulty, easiest first, and only those worth it (`SportGraph.options`).
    static func options(
        _ area: SportArea,
        from: SportPoint,
        to: SportPoint,
        kmh: Double,
        climb: Double,
        noLiftDown: Bool = false
    ) -> [SportRoute] {
        let paths = SportGraph.paths(area, from: from, to: to, levels: [1, 2, 3, 4, 5],
                                     kmh: kmh, climb: climb, noDown: noLiftDown)
        return SportGraph.options(paths.map { build(area, $0) }, ski: false)
    }

    /// The tops of the lifts that surely carry bikes: where a trip by public transport can end.
    static func stations(_ area: SportArea) -> [SportPoint] {
        SportGraph.bikeStations(area)
    }

    private static func build(_ area: SportArea, _ found: SportGraph.Path) -> SportRoute {
        var hardest = 0
        let legs = SportGraph.legs(found, lifts: area.lifts) { e, path in
            var leg = SportLeg(
                kind: .walk,
                name: "",
                metres: e.m,
                seconds: e.s,
                up: max(0, e.dz),
                down: max(0, -e.dz),
                path: path
            )
            if e.f >= area.lifts.count {
                let t = area.ways[e.f - area.lifts.count]
                hardest = max(hardest, grade(t))
                (leg.kind, leg.name, leg.grade) = (.way, t.label, t.grade)
            } else if e.f >= 0 {
                (leg.kind, leg.name, leg.liftKind) = (.lift, area.lifts[e.f].name ?? "", area.lifts[e.f].kind)
            }
            return leg
        }
        func sum(_ k: KeyPath<SportLeg, Double>) -> Double {
            legs.reduce(0) { $0 + $1[keyPath: k] }
        }
        return SportRoute(
            seconds: found.seconds,
            metres: sum(\.metres),
            up: sum(\.up),
            down: sum(\.down),
            legs: legs,
            hardest: hardest
        )
    }
}
