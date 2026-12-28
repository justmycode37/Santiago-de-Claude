import CoreGraphics
import CoreLocation
import Foundation

/// From places to points of the screen for one frame, tilted or not: where four places lie says where all do, and hundreds
/// of points cost next to nothing. With the camera's lens it knows too where something high above the ground is.
nonisolated struct MapProjection: Sendable {
    /// The first of the four places on Mercator's square (0…1), and how far the others are from it.
    private let x0: Double, y0: Double, step: Double
    /// The screen's x is (a·u + b·v + c) / w, its y (d·u + e·v + f) / w, with w = g·u + h·v + 1: how far something is in front of the camera.
    private let a: Double, b: Double, c: Double, d: Double, e: Double, f: Double, g: Double, h: Double
    private let nearest: Double
    /// What a metre of height adds to the three of them.
    private let up: (x: Double, y: Double, w: Double)

    /// The camera's lens in points: how far the picture lies behind it, and the point of the screen it looks at straight.
    struct Lens: Sendable { var focal: Double; var middle: CGPoint }

    private static func x(_ longitude: Double) -> Double {
        (longitude + 180) / 360
    }

    /// - Parameters:
    ///   - middle: a place in the middle of the screen
    ///   - reach: metres from there to the four places
    ///   - lens: without it everything is on the ground
    ///   - point: where the map has a place
    init?(
        round middle: CLLocationCoordinate2D,
        reach: Double,
        lens: Lens? = nil,
        point: (CLLocationCoordinate2D) -> CGPoint
    ) {
        step = 2 * reach / (MapZoom.equatorM * cos(middle.latitude * .pi / 180))
        x0 = Self.x(middle.longitude) - step / 2
        y0 = MapFit.mercatorY(middle.latitude) - step / 2
        let (west, north, size) = (x0, y0, step)
        func at(_ u: Double, _ v: Double) -> CGPoint {
            point(CLLocationCoordinate2D(
                latitude: MapFit.latitude(mercatorY: north + v * size),
                longitude: (west + u * size) * 360 - 180
            ))
        }
        let p = at(0, 0), q = at(1, 0), r = at(1, 1), s = at(0, 1)
        let x1 = q.x - r.x, x2 = s.x - r.x, xs = p.x - q.x + r.x - s.x, y1 = q.y - r.y, y2 = s.y - r.y,
            ys = p.y - q.y + r.y - s.y, det = x1 * y2 - x2 * y1
        guard det.isFinite, abs(det) > 1e-9 else { return nil }
        g = (xs * y2 - x2 * ys) / det
        h = (x1 * ys - xs * y1) / det
        (a, b, c) = (q.x - p.x + g * q.x, s.x - p.x + h * s.x, p.x)
        (d, e, f) = (q.y - p.y + g * q.y, s.y - p.y + h * s.y, p.y)
        nearest = 0.02 * (1 + (g + h) / 2)
        guard let lens else { up = (0, 0, 0); return }
        // The steps to the east and to the south as the camera sees them (right, down, ahead); up is square to both, and as long.
        let mx = lens.middle.x, my = lens.middle.y, k = lens.focal
        let east = ((a - mx * g) / k, (d - my * g) / k, g), south = ((b - mx * h) / k, (e - my * h) / k, h)
        let length = (east.0 * east.0 + east.1 * east.1 + east.2 * east.2).squareRoot(), metre = 1 / (2 * reach) / max(
            length,
            1e-12
        )
        let v = (
            -(east.1 * south.2 - east.2 * south.1) * metre,
            -(east.2 * south.0 - east.0 * south.2) * metre,
            -(east.0 * south.1 - east.1 * south.0) * metre
        )
        up = (k * v.0 + mx * v.2, k * v.1 + my * v.2, v.2)
    }

    /// nil: behind the camera of a tilted map, or right beside it.
    /// - Parameter height: metres above the map's plane
    func point(_ p: CLLocationCoordinate2D, height: Double = 0) -> CGPoint? {
        let u = (Self.x(p.longitude) - x0) / step, v = (MapFit.mercatorY(p.latitude) - y0) / step,
            w = g * u + h * v + 1 + height * up.w
        guard w > nearest else { return nil }
        return CGPoint(x: (a * u + b * v + c + height * up.x) / w, y: (d * u + e * v + f + height * up.y) / w)
    }

    /// How the ground lies where the camera looks straight at it, the middle of the whole view: degrees it is tilted by, and
    /// how many points across the whole world would be.
    func view(at p: CGPoint) -> (pitch: Double, world: Double)? {
        // (the place under it, then how far a small step there goes on the screen: longest across, shortest along)
        let xu = a - g * p.x, xv = b - h * p.x, yu = d - g * p.y, yv = e - h * p.y, det = xu * yv - xv * yu
        guard abs(det) > 1e-12 else { return nil }
        let u = ((p.x - c) * yv - xv * (p.y - f)) / det, v = (xu * (p.y - f) - (p.x - c) * yu) / det,
            w = g * u + h * v + 1
        guard w > nearest else { return nil }
        let sum = (xu * xu + xv * xv + yu * yu + yv * yv) / (w * w), area = abs(det) / (w * w)
        let across = ((sum + max(0, sum * sum - 4 * area * area).squareRoot()) / 2).squareRoot()
        let tilt = acos(min(1, area / (across * across))) * 180 / .pi
        return (tilt < 0.3 ? 0 : tilt, across / step)
    }
}
