import CoreLocation
import Foundation

/// The ways a vehicle lies on, one after the other: its rear may still be on the one it came, its front already on the next. Metres are counted from where `now` begins, before that they
/// are negative: the same metres its parts are laid by (`VehicleLayout.Placed.along`).
nonisolated struct RideWay: Hashable, Sendable {
    var behind: EncodedPath?, now: EncodedPath, next: EncodedPath?
    var mode: Kante_V1_Mode
    /// Metres of `now` and of `behind`.
    var length: Double, back: Double
}

/// A vehicle's hop as the shared fleet is told of it, and one by itself that no map moves: a preview, or where one would be.
/// Rust measures the track and lays out the whole vehicle, over the ways beside its own too; the paths stay here, for heights.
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

    private func mark(_ v: VehicleHop, _ quay: CLLocationCoordinate2D) -> CLLocationCoordinate2D? {
        guard v.mode == .tram, let stopMark else { return nil }
        let key = Halt(lat: quay.latitude, lon: quay.longitude, line: v.lineName)
        if let hit = marks[key] { return hit }
        let m = stopMark(quay, v.lineName)
        if marks.count > 1000 { marks = [:] }
        marks[key] = .some(m)
        return m
    }
    /// Where the cab of a tram halts: where it leaves, where it goes to and at the stop after that.
    func marks(_ v: VehicleHop) -> [CLLocationCoordinate2D?] {
        [mark(v, v.from), mark(v, v.to), v.onward.flatMap { mark(v, $0.to) }]
    }

    // MARK: What the fleet is told

    struct Way: Encodable {
        var id: Int, start: Double, end: Double
        var before: Double?, after: Double?, tail: Int?, lead: Int?
        /// The path as it was sent, how it is laid, and where it leaves or enters a platform's own track.
        var key: UInt64, laid: [Double]?, sides: [[Double]?]?
    }
    struct Onward: Encodable {
        var to: [Double], seq: Int, dep: Double, arr: Double, motion: HopMotion?, way: Way?
    }
    struct Record: Encodable {
        var id: String, mode: Int, from: [Double], to: [Double], point: [Double]?
        var seq: Int, dep: Double, arr: Double, anchor: [Double]?, motion: HopMotion?
        var likely: OwnWire.Forecast?
        var way: Way?, behind: Way?, onward: Onward?, goesOn: Bool, marks: [[Double]?], make: VehicleMake
    }

    func record(_ v: MapVehicle) -> Record {
        record(v.hop, v.make, id: v.id)
    }
    /// - Parameter before: the hop it came by, where that is known better than this one tells
    func record(_ v: VehicleHop, _ make: VehicleMake, id: String = "", before: VehicleHop? = nil) -> Record {
        let o = v.onward
        return Record(
            id: id, mode: v.mode.rawValue, from: Self.point(v.from), to: Self.point(v.to),
            point: v.point.map(Self.point),
            seq: v.nextSeq, dep: v.dep, arr: v.arr, anchor: v.t.flatMap { t in v.frac.map { [t, $0] } },
            motion: v.way?.motion, likely: v.likely, way: paths.way(v.way, v.mode),
            behind: paths.way(before?.way, v.mode) ?? paths.way(v.behind, v.mode),
            onward: o.map { .init(
                to: Self.point($0.to), seq: $0.nextSeq, dep: $0.dep, arr: $0.arr, motion: $0.way.motion,
                way: paths.way($0.way, v.mode)
            ) },
            goesOn: v.goesOn, marks: marks(v).map { $0.map(Self.point) }, make: make
        )
    }

    // MARK: What it answers

    struct Ride: Decodable {
        let behind: Int?, now: Int, next: Int?, length: Double, back: Double
        func resolve(_ paths: HopPaths, _ mode: Kante_V1_Mode) -> RideWay? {
            guard let path = paths.path(now) else { return nil }
            return RideWay(
                behind: behind.flatMap(paths.path), now: path,
                next: next.flatMap(paths.path), mode: mode, length: length, back: back
            )
        }
    }
    struct Body: Decodable {
        var points: [[Double]], ride: Ride?, rear: Double, middle: [Double], toward: [Double]
        var line: [CLLocationCoordinate2D] { points.map(VehicleBodies.coordinate) }
    }

    // MARK: One by itself

    private struct Once: Encodable { var row: Record, now = 0.0, f: Double? = nil, back = 0.0 }
    private struct Alone: Decodable { var mark: VehicleLayout.Mark, body: Body? }

    /// Where one is at `t` (unix s) by its own times.
    func mark(_ v: VehicleHop, at t: Double) -> VehicleLayout.Mark? {
        let on: Alone? = Rules.ask(.vehicleMap, ["once": Once(row: record(v, .init(length: 0)), now: t)])
        return on?.mark
    }
    func position(_ v: VehicleHop, at t: Double) -> CLLocationCoordinate2D {
        mark(v, at: t)?.coordinate ?? v.point ?? v.from
    }
    /// The same, so far along the hop it is on, whatever its times say.
    func point(_ v: VehicleHop, share: Double) -> CLLocationCoordinate2D {
        let on: Alone? = Rules.ask(.vehicleMap, ["once": Once(row: record(v, .init(length: 0)), f: share)])
        return on?.mark.coordinate ?? v.point ?? v.from
    }

    private func lie(_ v: VehicleHop, _ share: Double, _ length: Double, _ before: VehicleHop?,
                     _ back: Double) -> Body?
    {
        let row = record(v, .init(length: length), before: before)
        let on: Alone? = Rules.ask(.vehicleMap, ["once": Once(row: row, f: share, back: back)])
        return on?.body
    }
    /// The line it covers, from its rear.
    func body(_ v: VehicleHop, share: Double, length: Double, before: VehicleHop?,
              back: Double = 0) -> [CLLocationCoordinate2D]?
    {
        lie(v, share, length, before, back)?.line
    }
    /// How many metres along its way its middle is.
    func middle(_ v: VehicleHop, share: Double, length: Double, before: VehicleHop?) -> (
        at: CLLocationCoordinate2D, metres: Double, ride: RideWay?
    )? {
        lie(v, share, length, before, 0).map {
            (Self.coordinate($0.middle), $0.rear + length / 2, $0.ride?.resolve(paths, v.mode))
        }
    }
}
