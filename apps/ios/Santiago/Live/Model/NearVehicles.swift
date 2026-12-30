import CoreLocation
import Foundation

// The vehicles near the traveller (apps/web/src/app/pill.ts `nearTrips`, apps/web/src/live.ts `nearestVehicle`): whose trips are worth asking for
// when it is to be found out which one they are on, and which of a line's comes their way.

nonisolated enum NearVehicles {
    /// Trips looked at while a journey is followed, and when they say they are on board.
    static let followed = 6, onboard = 12
    static let followedM = 400.0, onboardM = 800.0, maxTurn = 100.0, crowdM = 150.0

    /// Half the side of the box looked at while a journey is followed, m.
    static func half(speed: Double) -> Double {
        min(3000, max(900, speed * 120))
    }

    struct Picks: Sendable { var vehicles: [Kante_V1_Vehicle]; var crowded: Bool }

    private static func same(_ a: Kante_V1_Coord,
                             _ b: Kante_V1_Coord) -> Bool
    {
        a.latE7 == b.latE7 && a.lonE7 == b.lonE7
    }
    static func at(_ v: Kante_V1_Vehicle) -> CLLocationCoordinate2D {
        (v.hasPoint && !v.point.isZero ? v.point : v.from)
            .coordinate
    }

    private static func distance(_ p: CLLocationCoordinate2D, from a: Kante_V1_Coord, to b: Kante_V1_Coord,
                                 way: String) -> Double
    {
        let path = Polyline.decode(way), line = LiveLine(path.count > 1 ? path : [a.coordinate, b.coordinate])
        return line.project(p)?.d ?? .infinity
    }

    /// Which of the vehicles they may be on, the likeliest first. While a journey is followed (`onboard` false) only those on
    /// whose way they are, going their way; else, wider, those further away and going elsewhere after the others.
    static func pick(
        _ all: [Kante_V1_Vehicle],
        near p: CLLocationCoordinate2D,
        heading: Double?,
        onboard: Bool = false,
        toward dest: CLLocationCoordinate2D? = nil
    ) -> Picks {
        let toward = heading ?? (onboard ? dest.map { LiveGeo.bearing(p, $0) } : nil)
        var seen = Set<String>()
        let near = all.filter { !$0.extra && seen.insert($0.tripKey).inserted }.compactMap { v -> (
            v: Kante_V1_Vehicle,
            d: Double,
            rank: Double
        )? in
            var d = distance(p, from: v.from, to: v.to, way: v.way.path)
            if v.hasOnward { d = min(d, distance(p, from: v.to, to: v.onward.to, way: v.onward.way.path)) }
            if v.hasBehind { d = min(d, distance(p, from: v.from, to: v.from, way: v.behind.path)) }
            if v.hasPoint { d = min(d, LiveGeo.distM(p, v.point.coordinate)) }
            let going: Double? = v.hasHeading ? Double(v.heading) : !same(v.from, v.to) ? LiveGeo.bearing(
                v.from.coordinate,
                v.to.coordinate
            )
                : v.hasOnward ? LiveGeo.bearing(v.to.coordinate, v.onward.to.coordinate) : nil
            guard onboard else {
                if d > followedM { return nil }
                if let heading, let going, LiveGeo.turn(going, heading) > maxTurn { return nil }
                return (v, d, d)
            }
            if d > onboardM { return nil }
            let away = going.flatMap { g in toward.map { 300 * (1 - cos(LiveGeo.turn(g, $0) * LiveGeo.rad)) } } ?? 0
            return (v, d, d + away + 0.25 * LiveGeo.distM(p, at(v)))
        }.sorted { $0.rank < $1.rank }
        let max = onboard ? self.onboard : followed
        return Picks(vehicles: near.prefix(max).map(\.v), crowded: near.filter { $0.d <= crowdM }.count > max)
    }

    // MARK: A line's vehicles

    private struct LineVehicles: Encodable {
        var at: [Double], known: Bool, vehicles: [[[Double]?]]
    }

    private struct Ranked: Decodable {
        struct Near: Decodable { var index: Int }
        var near: [Near], pick: Int?, coming: Bool
    }

    private static func ranked(_ all: [Kante_V1_Vehicle], _ p: CLLocationCoordinate2D, _ known: Bool) -> Ranked? {
        guard !all.isEmpty else { return nil }
        func place(_ c: Kante_V1_Coord) -> [Double]? {
            c.isZero ? nil : [c.coordinate.latitude, c.coordinate.longitude]
        }
        let rows = all.map { [place($0.point), place($0.from), place($0.to), place($0.onward.to)] }
        let request = LineVehicles(at: [p.latitude, p.longitude], known: known, vehicles: rows)
        return Rules.ask(.vehicleMap, ["nearby": request])
    }

    static func nearest(_ all: [Kante_V1_Vehicle], to p: CLLocationCoordinate2D,
                        known: Bool) -> (vehicle: Kante_V1_Vehicle, coming: Bool)?
    {
        guard let result = ranked(all, p, known), let pick = result.pick else { return nil }
        return (all[pick], result.coming)
    }

    static func sorted(_ all: [Kante_V1_Vehicle], from p: CLLocationCoordinate2D) -> [Kante_V1_Vehicle] {
        ranked(all, p, false)?.near.map { all[$0.index] } ?? []
    }
}
