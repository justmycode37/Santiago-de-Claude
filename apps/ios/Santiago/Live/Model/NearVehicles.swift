import CoreLocation
import Foundation

/// Which of a line's vehicles comes their way (apps/web/src/live.ts `nearestVehicle`).
nonisolated enum NearVehicles {
    static func at(_ v: Kante_V1_Vehicle) -> CLLocationCoordinate2D {
        (v.hasPoint && !v.point.isZero ? v.point : v.from)
            .coordinate
    }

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
