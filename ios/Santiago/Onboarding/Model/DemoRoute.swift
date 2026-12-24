import CoreLocation
import Foundation

/// The journey the introduction plays: a walk across Hirschengraben to tram platform B, one stop on tram 9 to Bern, Bahnhof,
/// and a walk to the station's main entrance (src/onboarding.ts). A fixed script: no timetable request, the same at any time
/// of day. The points are in the metres of Bern's station model (x east, y north, around 7.4391 °E 46.9488 °N), as the web
/// app has them; `coordinate` turns them into positions.
nonisolated enum DemoRoute {
    typealias XY = (x: Double, y: Double)

    /// The station model's origin and its metres a degree (src/geo.ts `stationFrame`).
    static let origin = CLLocationCoordinate2D(latitude: 46.9488, longitude: 7.4391)
    static let metresPerDegreeLongitude = 111_320.0
    static let metresPerDegreeLatitude = 110_540.0

    static func coordinate(_ p: XY) -> CLLocationCoordinate2D {
        CLLocationCoordinate2D(latitude: origin.latitude + p.y / metresPerDegreeLatitude,
                               longitude: origin.longitude + p.x / (metresPerDegreeLongitude * cos(origin.latitude * .pi / 180)))
    }

    // The two walks as the station router finds them in stations3d/bern.js, and the tram track past platform B.
    static let walk1Points: [XY] = [(-68.8, -200.8), (-78.4, -198.5), (-85.7, -204.2), (-93, -202.3), (-94.1, -202.8), (-98.6, -207.9), (-99.9, -210.4)]
    static let walk3Points: [XY] = [(120.3, -126.7), (118.7, -120.3), (117.6, -116.1), (116.8, -113.1), (116.6, -112.4), (116.4, -108.7), (103.6, -104.1),
                                    (100, -93.2), (94.9, -84.9), (94.9, -83.1), (94.3, -81.3), (93.3, -80.1), (86, -66), (79.4, -53.1), (75.8, -38.9)]
    static let trackPoints: [XY] = [(-124.94, -292.28), (-101.92, -209.02), (-98.92, -201.22), (-96.81, -197.73), (-93.51, -193.85), (-88.1, -189.5),
                                    (-81.77, -185.81), (-68.47, -179.57), (-60.85, -176.88), (-51.79, -174.12), (-32.43, -169.1), (6.48, -159.55),
                                    (45.36, -150.04), (61.27, -145.76), (75.1, -141.14), (141.57, -117.85), (181.2, -104.6)]

    static let walk1 = Line(walk1Points)
    static let walk3 = Line(walk3Points)
    static let track = Line(trackPoints)
    /// Where the tram's front stops at Hirschengraben B (just past the end of the walk) and at Bern, Bahnhof B (just before the
    /// walk crosses the track).
    static let sHirschengraben = track.nearest(to: (-102.4, -207.2))
    static let sBahnhof = track.nearest(to: (113, -127.9))
    /// You at the tram's first door.
    static let rideStart = sHirschengraben - 9
    static let rideEnd = sBahnhof - 9

    /// A line measured along its length (metres).
    struct Line {
        let points: [XY]
        let cumulative: [Double]
        var total: Double { cumulative.last ?? 0 }

        init(_ points: [XY]) {
            self.points = points
            var c = [0.0]
            for i in 1..<points.count { c.append(c[i - 1] + hypot(points[i].x - points[i - 1].x, points[i].y - points[i - 1].y)) }
            cumulative = c
        }

        /// The point at `s` metres (clamped to the line).
        func at(_ s: Double) -> XY {
            let s = min(max(s, 0), total)
            var i = 1
            while i < points.count - 1, cumulative[i] < s { i += 1 }
            let (a, b) = (points[i - 1], points[i])
            let len = cumulative[i] - cumulative[i - 1]
            let u = len > 0 ? (s - cumulative[i - 1]) / len : 0
            return (a.x + (b.x - a.x) * u, a.y + (b.y - a.y) * u)
        }

        /// The compass bearing (degrees clockwise from north) at `s`, looking 4 m either side.
        func bearing(_ s: Double) -> Double {
            let (a, b) = (at(s - 4), at(s + 4))
            return atan2(b.x - a.x, b.y - a.y) * 180 / .pi
        }

        /// The length at which the line is nearest to a point.
        func nearest(to p: XY) -> Double {
            var best = (d: Double.infinity, s: 0.0)
            for i in 1..<points.count {
                let (a, b) = (points[i - 1], points[i])
                let (dx, dy) = (b.x - a.x, b.y - a.y)
                let len2 = dx * dx + dy * dy
                let u = len2 > 0 ? min(1, max(0, ((p.x - a.x) * dx + (p.y - a.y) * dy) / len2)) : 0
                let q = (x: a.x + dx * u, y: a.y + dy * u)
                let d = hypot(p.x - q.x, p.y - q.y)
                if d < best.d { best = (d, cumulative[i - 1] + sqrt(len2) * u) }
            }
            return best.s
        }

        func coordinates(from s0: Double = 0, to s1: Double? = nil, step: Double = 2) -> [CLLocationCoordinate2D] {
            let end = s1 ?? total
            var out: [CLLocationCoordinate2D] = []
            var s = s0
            while s < end { out.append(DemoRoute.coordinate(at(s))); s += step }
            out.append(DemoRoute.coordinate(at(end)))
            return out
        }
    }
}
