import CoreLocation
import Foundation

// The vehicles near the traveller (apps/web/src/app/pill.ts `nearTrips`, apps/web/src/live.ts `nearestVehicle`): whose trips are worth asking for
// when it is to be found out which one they are on, and which of a line's comes their way.

nonisolated enum NearVehicles {
    /// Trips looked at while a journey is followed, and when they say they are on board.
    static let followed = 6, onboard = 12
    struct Picks: Sendable { var vehicles: [Kante_V1_Vehicle]; var crowded: Bool }

    static func at(_ v: Kante_V1_Vehicle) -> CLLocationCoordinate2D {
        (v.hasPoint && !v.point.isZero ? v.point : v.from)
            .coordinate
    }

    struct Search: Encodable {
        struct Vehicle: Encodable {
            var key: String, extra: Bool, from: [Double], to: [Double], point: [Double]?, next: [Double]?
            var heading: Double?, path: String, onward: String, behind: String
        }
        var here: [Double], heading: Double?, dest: [Double]?, wide: Double?, limit: Int, vehicles: [Vehicle]
    }
    private struct Selection: Decodable {
        struct Pick: Decodable { var index: Int }
        var picks: [Pick], crowded: Bool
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
        func ll(_ c: CLLocationCoordinate2D) -> [Double] {
            [c.longitude, c.latitude]
        }
        let vehicles = all.map { v in
            Search.Vehicle(key: v.tripKey, extra: v.extra, from: ll(v.from.coordinate), to: ll(v.to.coordinate),
                           point: v.hasPoint && !v.point.isZero ? ll(v.point.coordinate) : nil,
                           next: v.hasOnward ? ll(v.onward.to.coordinate) : nil,
                           heading: v.hasHeading ? Double(v.heading) : nil, path: v.way.path,
                           onward: v.onward.way.path, behind: v.behind.path)
        }
        let search = Search(here: ll(p), heading: heading, dest: onboard ? dest.map(ll) : nil,
                            wide: onboard ? 800 : nil, limit: onboard ? self.onboard : followed, vehicles: vehicles)
        guard let out: Selection = RideDetect.ask("pick", [], [], 0, pick: search)
        else { return Picks(vehicles: [], crowded: false) }
        return Picks(vehicles: out.picks.map { all[$0.index] }, crowded: out.crowded)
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
