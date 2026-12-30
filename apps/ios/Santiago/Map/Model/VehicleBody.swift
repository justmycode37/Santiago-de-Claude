import CoreLocation
import Foundation

/// The renderer retains the resource keys for terrain and tunnel sampling. Rust
/// measures the track and lays out the entire vehicle, including adjacent ways.
nonisolated final class VehicleBodies {
    let paths: HopPaths
    var stopMark: ((CLLocationCoordinate2D, String) -> CLLocationCoordinate2D?)? {
        didSet { marks.removeAll() }
    }
    private struct Halt: Hashable { var lat: Double, lon: Double, line: String }
    private var marks: [Halt: CLLocationCoordinate2D?] = [:]

    init(paths: HopPaths = HopPaths(capacity: 3000)) {
        self.paths = paths
    }

    static func point(_ p: CLLocationCoordinate2D) -> [Double] {
        [p.latitude, p.longitude]
    }
    static func coordinate(_ p: [Double]) -> CLLocationCoordinate2D {
        .init(latitude: p[0], longitude: p[1])
    }

    private func mark(_ v: VehicleHop, _ quay: CLLocationCoordinate2D) -> [Double]? {
        guard v.mode == .tram, let stopMark else { return nil }
        let key = Halt(lat: quay.latitude, lon: quay.longitude, line: v.lineName)
        if let hit = marks[key] { return hit.map(Self.point) }
        let m = stopMark(quay, v.lineName)
        if marks.count > 1000 { marks = [:] }
        marks[key] = .some(m)
        return m.map(Self.point)
    }

    struct Way: Encodable {
        var id: Int, start: Double, end: Double
        var before: Double?, after: Double?, tail: Int?, lead: Int?
    }
    struct Plan: Encodable {
        var mode: Int, from: [Double], to: [Double], point: [Double]?
        var way: Way?, behind: Way?, ahead: Way?, goesOn: Bool
        var startMark: [Double]?, endMark: [Double]?
        var f: Double, len: Double, wayLen: Double, parts: [Double], gap: Double
    }
    struct Ride: Decodable {
        let behind: Int?, now: Int, next: Int?, length: Double, back: Double
        func resolve(_ paths: HopPaths, _ mode: Kante_V1_Mode) -> RideWay? {
            guard let path = paths.registered[now] else { return nil }
            return RideWay(
                behind: behind.flatMap { paths.registered[$0] }, now: path,
                next: next.flatMap { paths.registered[$0] }, mode: mode, length: length, back: back
            )
        }
    }
    struct Result: Decodable {
        var points: [[Double]], ride: Ride?, rear: Double, middle: [Double], toward: [Double], centre: [Double]
        var cars: [[[Double]]], along: [[Double]], seen: [Int]
        func lie(_ paths: HopPaths, _ mode: Kante_V1_Mode) -> Lie {
            Lie(points: points.map(VehicleBodies.coordinate), ride: ride?.resolve(paths, mode), rear: rear,
                centre: VehicleBodies.coordinate(centre), cars: cars.map { (
                    VehicleBodies.coordinate($0[0]),
                    VehicleBodies.coordinate($0[1])
                ) },
                along: along.map { ($0[0], $0[1]) }, seen: seen[0] ..< seen[1])
        }
    }
    struct Lie {
        var points: [CLLocationCoordinate2D], ride: RideWay?, rear: Double, centre: CLLocationCoordinate2D
        var cars: [(CLLocationCoordinate2D, CLLocationCoordinate2D)], along: [(Double, Double)], seen: Range<Int>
    }
    struct Request: Encodable {
        var plan: Plan, back: Double, ahead: Double, aside: Double
        var cut: [Double]? = nil, look: Double? = nil
    }

    func plan(_ v: VehicleHop, share: Double, length: Double, before: VehicleHop?, make: VehicleMake? = nil) -> Plan {
        Plan(
            mode: v.mode.rawValue, from: Self.point(v.from), to: Self.point(v.to), point: v.point.map(Self.point),
            way: paths.way(v.way), behind: paths.way(before?.way) ?? paths.way(v.behind),
            ahead: paths.way(v.onward?.way), goesOn: v.goesOn,
            startMark: mark(v, v.from), endMark: mark(v, v.to),
            f: share, len: length, wayLen: VehicleMotion.wayLenM(v, paths: paths),
            parts: make?.parts ?? [], gap: make?.gap ?? 0
        )
    }

    func inset(_ v: VehicleHop, share: Double, length: Double) -> Double {
        Rules.ask(.vehicleMap, ["inset": plan(v, share: share, length: length, before: nil)]) ?? 0
    }

    private func sample(_ query: Request) -> Result? {
        let rows: [Result?]? = Rules.ask(.vehicleMap, ["bodies": [query]])
        return rows?[0]
    }

    func body(_ v: VehicleHop, share: Double, length: Double, before: VehicleHop?, back: Double = 0,
              ahead: Double = 0) -> [CLLocationCoordinate2D]?
    {
        lie(v, share: share, length: length, before: before, back: back, ahead: ahead)?.points
    }

    func lie(_ v: VehicleHop, share: Double, length: Double, before: VehicleHop?, back: Double = 0,
             ahead: Double = 0, make: VehicleMake? = nil, aside: Double = 0, cut: [Double]? = nil,
             look: Double? = nil) -> Lie?
    {
        let input = plan(v, share: share, length: length, before: before, make: make)
        return sample(.init(plan: input, back: back, ahead: ahead, aside: aside, cut: cut, look: look))?.lie(
            paths,
            v.mode
        )
    }

    func middle(_ v: VehicleHop, share: Double, length: Double, before: VehicleHop?, back: Double) -> (
        at: CLLocationCoordinate2D, toward: CLLocationCoordinate2D, metres: Double, ride: RideWay?
    )? {
        let input = plan(v, share: share, length: length, before: before)
        guard let row = sample(.init(plan: input, back: back, ahead: 0, aside: 0)) else { return nil }
        return (
            Self.coordinate(row.middle),
            Self.coordinate(row.toward),
            row.rear + length / 2,
            row.ride?.resolve(paths, v.mode)
        )
    }
}
