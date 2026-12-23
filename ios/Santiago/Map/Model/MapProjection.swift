import CoreGraphics
import CoreLocation
import Foundation

/// From places to points of the screen for one frame, tilted or not: where four places lie says where all do, and hundreds
/// of points cost next to nothing. It is measured, as MapKit's `camera` already says in a move where that will end.
nonisolated struct MapProjection: Sendable {
    /// The first of the four places on Mercator's square (0…1), and how far the others are from it.
    private let x0: Double, y0: Double, step: Double
    /// The screen's x is (a·u + b·v + c) / w, its y (d·u + e·v + f) / w, with w = g·u + h·v + 1: how far something is in front of the camera.
    private let a: Double, b: Double, c: Double, d: Double, e: Double, f: Double, g: Double, h: Double
    private let nearest: Double

    private static func x(_ longitude: Double) -> Double { (longitude + 180) / 360 }

    /// - Parameters:
    ///   - middle: a place in the middle of the screen
    ///   - reach: metres from there to the four places
    ///   - point: where the map has a place
    init?(round middle: CLLocationCoordinate2D, reach: Double, point: (CLLocationCoordinate2D) -> CGPoint) {
        step = 2 * reach / (MapZoom.equatorM * cos(middle.latitude * .pi / 180))
        x0 = Self.x(middle.longitude) - step / 2
        y0 = MapFit.mercatorY(middle.latitude) - step / 2
        let (west, north, size) = (x0, y0, step)
        func at(_ u: Double, _ v: Double) -> CGPoint {
            point(CLLocationCoordinate2D(latitude: MapFit.latitude(mercatorY: north + v * size), longitude: (west + u * size) * 360 - 180))
        }
        let p = at(0, 0), q = at(1, 0), r = at(1, 1), s = at(0, 1)
        let x1 = q.x - r.x, x2 = s.x - r.x, xs = p.x - q.x + r.x - s.x, y1 = q.y - r.y, y2 = s.y - r.y, ys = p.y - q.y + r.y - s.y, det = x1 * y2 - x2 * y1
        guard det.isFinite, abs(det) > 1e-9 else { return nil }
        g = (xs * y2 - x2 * ys) / det
        h = (x1 * ys - xs * y1) / det
        (a, b, c) = (q.x - p.x + g * q.x, s.x - p.x + h * s.x, p.x)
        (d, e, f) = (q.y - p.y + g * q.y, s.y - p.y + h * s.y, p.y)
        nearest = 0.02 * (1 + (g + h) / 2)
    }

    /// nil: behind the camera of a tilted map, or right beside it.
    func point(_ p: CLLocationCoordinate2D) -> CGPoint? {
        let u = (Self.x(p.longitude) - x0) / step, v = (MapFit.mercatorY(p.latitude) - y0) / step, w = g * u + h * v + 1
        guard w > nearest else { return nil }
        return CGPoint(x: (a * u + b * v + c) / w, y: (d * u + e * v + f) / w)
    }

    /// How the ground lies where the camera looks straight at it, the middle of the whole view: degrees it is tilted by, and
    /// how many points across the whole world would be.
    func view(at p: CGPoint) -> (pitch: Double, world: Double)? {
        // (the place under it, then how far a small step there goes on the screen: longest across, shortest along)
        let xu = a - g * p.x, xv = b - h * p.x, yu = d - g * p.y, yv = e - h * p.y, det = xu * yv - xv * yu
        guard abs(det) > 1e-12 else { return nil }
        let u = ((p.x - c) * yv - xv * (p.y - f)) / det, v = (xu * (p.y - f) - (p.x - c) * yu) / det, w = g * u + h * v + 1
        guard w > nearest else { return nil }
        let sum = (xu * xu + xv * xv + yu * yu + yv * yv) / (w * w), area = abs(det) / (w * w)
        let across = ((sum + max(0, sum * sum - 4 * area * area).squareRoot()) / 2).squareRoot()
        let tilt = acos(min(1, area / (across * across))) * 180 / .pi
        return (tilt < 0.3 ? 0 : tilt, across / step)
    }
}
