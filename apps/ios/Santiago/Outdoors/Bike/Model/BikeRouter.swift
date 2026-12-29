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

/// The quickest way by bike through one area, along its trails and up its lifts (kante-rules).
nonisolated enum BikeRouter {
    static let grades = 0 ... 5
    /// Pushing the bike, m/s.
    static let pushSpeed = 0.9
    /// The steepest climb ridden, by difficulty; steeper is pushed.
    static let steepest = [0.2, 0.15, 0.12, 0.05, 0, 0]
    /// The wait at a lift, with a bike to load (s).
    static let liftWait = 240.0

    static func seconds(_ m: Double, rising dz: Double, grade d: Int, kmh: Double, climb: Double) -> Double {
        struct Segment: Encodable {
            var m: Double, dz: Double, grade: Int, kmh: Double, climb: Double
        }
        let input = Segment(m: m, dz: dz, grade: d, kmh: kmh, climb: climb)
        return Rules.ask("sport", ["segment": input]) ?? 0
    }

    /// How hard a trail counts: as mapped, else S1 for a path and S0 for the others.
    static func grade(_ t: SportWay) -> Int {
        t.grade ?? (t.kind == "path" ? 1 : 0)
    }

    /// A trail's heights evened out over 100 m (50 m towards its ends): the terrain model's steps are no climbs.
    static func profile(_ t: SportWay) -> [Double] {
        Rules.ask("sport", ["profile": SportGraph.Way(t, bike: true)]) ?? t.heights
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
        SportGraph.route(area, .init(area, from: from, to: to, bike: prefs))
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
        let prefs = BikePrefs(kmh: kmh, climb: climb, noLiftDown: noLiftDown)
        return SportGraph.options(area, .init(area, from: from, to: to, bike: prefs))
    }

    /// The tops of the lifts that surely carry bikes: where a trip by public transport can end.
    static func stations(_ area: SportArea) -> [SportPoint] {
        let tops = area.lifts.filter { $0.ridesDown && !$0.unconfirmed }.map(\.top)
        let order = Rules.ask("sport", ["bikeStations": tops.map { [$0.lon, $0.lat] }], as: [Int].self) ?? []
        return order.map { tops[$0] }
    }
}
