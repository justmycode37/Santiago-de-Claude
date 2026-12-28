import CoreLocation
import Foundation

/// Where the two cars of a funicular go. The engine sends both over one line, right through each other in the middle: here each has a side of the loop for itself, the right one in the way it goes,
/// on the surveyed track (`Data/Map/funiculars.txt`, made by `apps/ios/scripts/make-funiculars.py` from swisstopo's swissTLM3D). Those without a loop, with one car or two tracks, stay as they are.
nonisolated struct FunicularTracks: Sendable {
    /// From one end to the other by the loop's right track, and by its left one.
    /// `middles`: how many metres along each the middle of the loop is.
    struct Line: Sendable { var right: [CLLocationCoordinate2D], left: [CLLocationCoordinate2D], middles: (
        right: Double,
        left: Double
    ) = (0, 0) }
    let lines: [Line]
    /// The lower and the upper end of every funicular, with a loop or without.
    let ends: [(low: CLLocationCoordinate2D, high: CLLocationCoordinate2D)]

    /// A line each: up to the loop, its right track, its left one, and on, as encoded polylines (precision 6) with spaces between; or one with both ends, the lower one first.
    init(text: String) {
        let all = text.split(separator: "\n").map { l in l.split(separator: " ").map { Polyline.decode(
            String($0),
            precision: 6
        ) } }
        ends = all.compactMap { p in p.count == 1 && p[0].count == 2 ? (p[0][0], p[0][1]) : nil }
        lines = all.compactMap { p in
            guard p.count == 4, p.allSatisfy({ $0.count > 1 }) else { return nil }
            let m = p.map { LiveGeo.lengthKm($0) * 1000 }
            return Line(
                right: p[0] + p[1].dropFirst() + p[3].dropFirst(),
                left: p[0] + p[2].dropFirst() + p[3].dropFirst(),
                middles: (m[0] + m[1] / 2, m[0] + m[2] / 2)
            )
        }
    }

    static let app: FunicularTracks = {
        var url = Bundle.main.url(forResource: "funiculars", withExtension: "txt") ?? Bundle.main.url(
            forResource: "funiculars",
            withExtension: "txt",
            subdirectory: "Data/Map"
        )
        // (the logic's tests have no app round them)
        if url == nil,
           let dir = ProcessInfo.processInfo
               .environment["SANTIAGO_RESOURCES"] { url = URL(fileURLWithPath: dir + "/Map/funiculars.txt") }
        return FunicularTracks(text: url.flatMap { try? String(contentsOf: $0, encoding: .utf8) } ?? "")
    }()

    /// How far beside the track a way of it may lie, metres; and how far beyond its end, where the survey leaves out the last metres in a station.
    private static let beside = 12.0, beyond = 40.0

    /// Whether one goes up that is on its way from `a` to `b`, a few metres or all of it; nil: there is no funicular here. For where no heights are known.
    func climbs(from a: CLLocationCoordinate2D, to b: CLLocationCoordinate2D) -> Bool? {
        var best = 300.0, up: Bool?
        for (low, high) in ends where abs(low.latitude - a.latitude) < 0.05 && abs(low.longitude - a.longitude) < 0.07 {
            let away = LiveGeo.project(a, onSegment: low, high).d
            guard away < best else { continue }
            let d = LiveGeo.xy(b, from: a), h = LiveGeo.xy(high, from: low), along = d.x * h.x + d.y * h.y
            best = away
            up = along == 0 ? nil : along > 0
        }
        return up
    }

    /// The way on the track of its own side; as it is where it is none of these.
    func lay(_ way: [CLLocationCoordinate2D]) -> [CLLocationCoordinate2D] {
        line(way).points
    }

    /// The same, and where on that track it is.
    func line(_ way: [CLLocationCoordinate2D]) -> LiveLine {
        guard let a = way.first, let b = way.last, way.count > 1 else { return LiveLine(way) }
        for l in lines {
            guard abs(l.right[0].latitude - a.latitude) < 0.05,
                  abs(l.right[0].longitude - a.longitude) < 0.07 else { continue }
            let from = Spot(a, l.right), to = Spot(b, l.right)
            guard from.isNear, to.isNear, abs(to.along - from.along) > 20, way.allSatisfy({ let s = Spot(
                $0,
                l.right
            ); return s.isNear || Spot($0, l.left).isNear }) else { continue }
            let isUp = to.along > from.along, track = isUp ? l.right : l.left.reversed(),
                length = LiveGeo.lengthKm(track) * 1000, s = Spot(
                    a,
                    track
                ), e = Spot(b, track)
            var out = s.isBeyond ? [a, s.place] : [s.place]
            out += track[s.next ..< max(s.next, e.next)]
            // (a point that is one of the track's own is not there twice)
            if LiveGeo.distM(out[out.count - 1], e.place) > 0.1 { out.append(e.place) }
            if e.isBeyond { out.append(b) }
            var line = LiveLine(out)
            // (beyond an end it is before the track begins, or after it)
            func along(_ s: Spot) -> Double {
                !s.isBeyond ? s.along : s.along < 1 ? -s.away : s.along + s.away
            }
            line.loop = LiveLine.Loop(
                from: along(s),
                to: along(e),
                middle: isUp ? l.middles.right : length - l.middles.left,
                length: length
            )
            return line
        }
        return LiveLine(way)
    }

    /// The nearest place of a line.
    private struct Spot {
        var place: CLLocationCoordinate2D, along = 0.0, away = Double.infinity
        /// The first point of the line after it.
        var next = 1, isEnd = false
        var isBeyond: Bool { isEnd && away > 1 }
        var isNear: Bool { away < (isEnd ? FunicularTracks.beyond : FunicularTracks.beside) }

        init(_ p: CLLocationCoordinate2D, _ line: [CLLocationCoordinate2D]) {
            place = line[0]
            var sum = 0.0
            for k in 1 ..< line.count {
                let a = LiveGeo.xy(line[k - 1], from: p), b = LiveGeo.xy(line[k], from: p), d = (
                    x: b.x - a.x,
                    y: b.y - a.y
                ), l2 = d.x * d.x + d.y * d.y
                let t = l2 > 0 ? min(1, max(0, -(a.x * d.x + a.y * d.y) / l2)) : 0, x = a.x + d.x * t,
                    y = a.y + d.y * t,
                    r = (x * x + y * y).squareRoot()
                if r < away {
                    (away, along, next) = (r, sum + l2.squareRoot() * t, k)
                    place = LiveGeo.offset(p, east: x, north: y)
                    isEnd = k == 1 && t == 0 || k == line.count - 1 && t == 1
                }
                sum += l2.squareRoot()
            }
        }
    }
}
