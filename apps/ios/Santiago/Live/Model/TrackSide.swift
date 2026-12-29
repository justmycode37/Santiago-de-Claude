import CoreLocation
import Foundation

/// Lays a vehicle's way where it really drives. The engine's ways are the middle lines of OpenStreetMap's tracks and roads, each found for a line's usual run, so four things are off:
/// - what runs on rails is up to some metres beside the drawn ones: `TrackNet.match` lays its whole way on them.
/// - a train whose platform is another one that day is on the usual track, right through the train that stands there: `TrackNet` leads it over the points to the platform's own, and `from` and `to` say which.
/// - buses in both directions drive on the one line of the road: each keeps to its right half.
/// - both cars of a funicular go over the same track of the loop half way: each has one for itself (`FunicularTracks`).
nonisolated struct TrackSide: Hashable, Sendable {
    /// Where a train stands on its platform's track at the way's start and end, if that is another one than the engine's way is on; or where a way begins that goes on from the one before.
    var from: Spot?, to: Spot?
    /// Metres to the right of the line.
    var right = 0.0
    /// A funicular's car, which passes the other one.
    var passes = false

    struct Spot: Hashable, Sendable {
        var latitude: Double, longitude: Double
        init(_ c: CLLocationCoordinate2D) {
            (latitude, longitude) = (c.latitude, c.longitude)
        }
        var coordinate: CLLocationCoordinate2D { .init(latitude: latitude, longitude: longitude) }
    }

    /// Half the way from a road's middle to its edge.
    static let lane = 1.7
    /// Of a way by itself.
    static func of(_ mode: Kante_V1_Mode) -> TrackSide? {
        switch mode {
        case .bus, .onDemand: TrackSide(right: lane)
        case .funicular: TrackSide(passes: true)
        default: nil
        }
    }

    func line(_ way: [CLLocationCoordinate2D]) -> LiveLine {
        passes ? FunicularTracks.app
            .line(way) : LiveLine(lay(way))
    }

    func lay(_ line: [CLLocationCoordinate2D],
             on funiculars: @autoclosure () -> FunicularTracks = .app) -> [CLLocationCoordinate2D]
    {
        if passes { return funiculars().lay(line) }
        guard line.count > 1, right != 0 else { return line }
        let zero = line[0], way = LiveLine(line), total = way.lengthKm
        guard total > 0.001 else { return line }
        return line.indices.map { k in
            // (from a little before to a little after, as its points are a metre off)
            let a = LiveGeo.pointAt(line, way.cum, km: max(0, way.cum[k] - 0.004)), v = LiveGeo.xy(
                LiveGeo.pointAt(line, way.cum, km: min(total, way.cum[k] + 0.004)),
                from: a
            ), l = hypot(v.x, v.y)
            guard l > 0 else { return line[k] }
            let p = LiveGeo.xy(line[k], from: zero)
            return LiveGeo.offset(zero, east: p.x + v.y / l * right, north: p.y - v.x / l * right)
        }
    }
}
