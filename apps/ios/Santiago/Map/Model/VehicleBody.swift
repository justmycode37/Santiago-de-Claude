import CoreLocation
import Foundation

/// Where a vehicle's whole length lies (apps/web/src/live.ts `bodyAt`): along its way, its rear end still on the way it came, its
/// front already on the way it goes on.
nonisolated final class VehicleBodies {
    let paths: HopPaths
    /// Where the front of a line's tram halts at an edge (`PlatformPack.detail.tramMarks`), by the edge and the line's name.
    var stopMark: ((CLLocationCoordinate2D, String) -> CLLocationCoordinate2D?)? {
        didSet { (marks, joined) = ([:], [:]) }
    }
    /// What it said (each is asked for several times a frame), and the ways with their ends laid on the marks.
    private var marks: [Halt: CLLocationCoordinate2D?] = [:]
    private var joined: [Joined: LiveLine] = [:]
    private var seams: [Seam: LiveLine?] = [:]
    private struct Seam: Hashable { var path: EncodedPath, x: Int, y: Int, isNext: Bool }

    private struct Spot: Hashable {
        var latitude: Double, longitude: Double
        init(_ c: CLLocationCoordinate2D) {
            (latitude, longitude) = (c.latitude, c.longitude)
        }
    }
    private struct Halt: Hashable { var quay: Spot, line: String }
    private struct Joined: Hashable { var path: EncodedPath, from: Spot?, to: Spot? }

    init(paths: HopPaths = HopPaths(capacity: 3000)) {
        self.paths = paths
    }

    private struct Place {
        var line: LiveLine; var middle: Double; var half: Double; var next: LiveLine?; var behind: LiveLine?; var rail: Bool; var ride: RideWay?
    }

    private static func isRail(_ v: VehicleHop) -> Bool {
        switch v.mode { case .rail, .tram, .metro, .funicular, .rack: true; default: false }
    }

    /// Never below 0, but softly: the end of a line without a next one is reached gently.
    private static func ease(_ x: Double, _ half: Double) -> Double {
        if half <= 0 { return max(0, x) }
        let u = 3 * x / half
        return u > 30 ? x : half / 3 * log1p(exp(u))
    }

    private func mark(_ v: VehicleHop, at quay: CLLocationCoordinate2D) -> CLLocationCoordinate2D? {
        guard v.mode == .tram, let stopMark else { return nil }
        let key = Halt(quay: Spot(quay), line: v.lineName)
        if let hit = marks[key] { return hit }
        let m = stopMark(quay, v.lineName).flatMap { LiveGeo.distKm($0, quay) <= 0.005 ? $0 : nil }
        if marks.count > 1000 { marks = [:] }
        marks[key] = .some(m)
        return m
    }

    /// Metres its middle lies behind where it is said to be: near a stop with a mark the front halts at the mark.
    func inset(_ v: VehicleHop, share f: Double, length: Double) -> Double {
        guard length > 0, stopMark != nil, v.mode == .tram else { return 0 }
        if v.standing { return mark(v, at: v.to) != nil ? length / 2 : 0 }
        let len = VehicleMotion.wayLenM(v, paths: paths)
        func weight(_ d: Double,
                    _ quay: CLLocationCoordinate2D) -> Double
        {
            d < 100 && mark(v, at: quay) != nil ? (
                1 + cos(.pi * d / 100)
            ) /
                2 : 0
        }
        return length / 2 * min(1, weight(f * len, v.from) + weight((1 - f) * len, v.to))
    }

    /// The way's line, its ends laid on the marks where the trams of this line halt.
    private func line(_ path: EncodedPath, from: CLLocationCoordinate2D? = nil,
                      to: CLLocationCoordinate2D? = nil) -> LiveLine?
    {
        let l = paths.line(path)
        guard l.points.count >= 2 else { return nil }
        guard from != nil || to != nil else { return l }
        let key = Joined(path: path, from: from.map(Spot.init), to: to.map(Spot.init))
        if let hit = joined[key] { return hit }
        // The marks are OpenStreetMap's, a little beside the drawn rails: the way begins and ends as far along them as the mark is.
        // (all else of it stays as far along as it was: `TrackNet.match`)
        func ends(_ way: LiveLine, at mark: CLLocationCoordinate2D) -> LiveLine {
            guard LiveGeo.distKm(mark, way.points[way.points.count - 1]) <= 0.005 else { return way }
            var left = way.points
            while left.count > 1 {
                let n = left.count, a = left[n - 2], b = left[n - 1], m = LiveGeo.xy(mark, from: a), d = LiveGeo.xy(
                    b,
                    from: a
                ), l = d.x * d.x + d.y * d.y, k = l > 0 ? (m.x * d.x + m.y * d.y) / l : -1
                // (beyond its last point it goes on straight)
                if k > 0, k < 1 || n == way.points.count { return LiveLine(
                    left.dropLast() + [LiveGeo.offset(a, east: d.x * k, north: d.y * k)],
                    cum: way.cum[..<(n - 1)] + [way.cum[n - 2] + (way.cum[n - 1] - way.cum[n - 2]) * k]
                ) }
                left.removeLast()
            }
            return way
        }
        func turned(_ l: LiveLine) -> LiveLine {
            LiveLine(
                l.points.reversed(),
                cum: l.cum.reversed().map { l.lengthKm - $0 }
            )
        }
        var made = l
        if let from { made = turned(ends(turned(made), at: from)) }
        if let to { made = ends(made, at: to) }
        if joined.count > 600 { joined = [:] }
        joined[key] = made
        return made
    }

    /// The way before or after another one, up to where that begins or ends: a platform may have moved some metres along its track since the one was sent, and the train would lie in folds there.
    /// nil: it is on another track there, as where the engine has two platforms for one stop. The train is not on it before it has gone over (`Shown.change`).
    private func seam(_ line: LiveLine, _ path: EncodedPath, at end: CLLocationCoordinate2D,
                      isNext: Bool) -> LiveLine?
    {
        guard let own = isNext ? line.points.first : line.points.last, case let off = LiveGeo.distM(own, end),
              off > 0.5 else { return line }
        let key = Seam(path: path, x: Int(end.longitude * 1e6), y: Int(end.latitude * 1e6), isNext: isNext)
        if let hit = seams[key] { return hit }
        var out: LiveLine? = off < 5 ? line : nil
        if let p = line.project(end), p.d < 3, p.km > 0.0005, p.km < line.lengthKm - 0.0005,
           abs((isNext ? p.km : line.lengthKm - p.km) * 1000 - off) < 5
        {
            let k = LiveGeo.segAt(line.cum, p.km), at = LiveGeo.pointAt(line.points, line.cum, km: p.km)
            out = isNext ? LiveLine([at] + line.points[k...], cum: [0] + line.cum[k...].map { $0 - p.km }) : LiveLine(
                line.points[..<k] + [at],
                cum: line.cum[..<k] + [p.km]
            )
        }
        if seams.count > 300 { seams = [:] }
        seams[key] = .some(out)
        return out
    }

    private func place(_ v: VehicleHop, share f: Double, length: Double, before: VehicleHop?, back: Double) -> Place? {
        let half = length / 2000, rail = Self.isRail(v), stand = v.standing
        var nextPath = v.onward.flatMap { $0.way.start <= 0 ? $0.way.path : nil }
        let came = before?.way?.path != nil ? before?.way : v.behind,
            camePath = came.flatMap { $0.end >= 1 ? $0.path : nil }
        let start = mark(v, at: v.from), end = mark(v, at: v.to), (a, b) = VehicleMotion.span(v.way)
        var next = nextPath.flatMap { line($0, from: end) }, behind = camePath.flatMap { line($0, to: start) }
        let now = stand ? nil : v.way?.path.flatMap { line($0, from: a == 0 ? start : nil, to: b == 1 ? end : nil) }
        // (a train that turns round stands along the way it came, and leaves with its rear on what lay before its front)
        if let n = next, let l = stand ? behind : now, Self.turnsBack(l, n) { next = nil }
        // (nor does it lie on the way it came where only a later part of this one is known: that one ended further back)
        if let l = behind, let now, a > 0 || Self.turnsBack(l, now) { behind = nil }
        guard let h = stand ? next ?? behind : now else { return nil }
        if v.mode == .rail {
            if let now, b == 1, let n = next, let path = nextPath, let end = now.points.last { next = seam(
                n,
                path,
                at: end,
                isNext: true
            ) }
            if let now, a == 0, let l = behind, let path = camePath, let from = now.points.first { behind = seam(
                l,
                path,
                at: from,
                isNext: false
            ) }
            if stand, let n = next, let l = behind, let path = camePath, let from = n.points.first { behind = seam(
                l,
                path,
                at: from,
                isNext: false
            ) }
        }
        let onBehind = stand && next == nil, total = h.lengthKm,
            path = stand ? (onBehind ? camePath : nextPath) : v.way?.path
        var onward = !stand && b >= 1 ? next : nil, rear = onBehind ? nil : behind, behindPath = camePath
        // Where none leads on, its front or its rear is on the tracks beyond the way.
        let on = stand ? (onBehind ? came : v.onward?.way) : v.way
        if onward == nil { nextPath = on?.beyond?.end; onward = nextPath.flatMap { line($0) } }
        if rear == nil { behindPath = on?.beyond?.start; rear = behindPath.flatMap { line($0) } }
        let km = stand ? (onBehind ? total : 0) :
            (b > a ? (VehicleMotion.onRope(VehicleMotion.clamp01(f), v.way, h) - a) / (b - a) : 0) * total
        // (what keeps it back does so on its way: taken off afterwards it would push it back where it goes slower than its times say. Two buses that begin at one stop stand in a row before it; two trains do not, for which there is no track there)
        var c = km - (inset(v, share: f, length: length) + back) / 1000
        if !rail, rear == nil, !onBehind { c = half + Self.ease(max(0, c) - half, half) + min(0, c) }
        if !rail, onward == nil, !v.goesOn { let last = max(half, total - half); c = last - Self.ease(last - c, half) }
        // A train stands before the end of its track, with its front or its rear at the buffer: some stations' boarding points are there, not in the middle of the platform.
        if v.mode == .rail {
            // (between two stops near each other the buffer may be beyond the way before this one, or the next: so it lies at the end of one as at the start of the other)
            func beyond(_ own: Double?, _ way: HopWayData?, _ line: LiveLine?, _ isOther: Bool,
                        _ further: Double?) -> Double
            {
                guard isOther, let line else { return Self.missing(own, half) }
                guard let way, way.start <= 0, way.end >= 1 else { return 0 }
                return Self.missing(further.map { $0 + line.lengthKm * 1000 }, half)
            }
            c = Self.within(
                c,
                total,
                before: beyond(
                    on?.beyond?.before,
                    came,
                    rear,
                    rear != nil && behindPath != on?.beyond?.start,
                    came?.beyond?.before
                ),
                after: beyond(
                    on?.beyond?.after,
                    v.onward?.way,
                    onward,
                    onward != nil && nextPath != on?.beyond?.end,
                    v.onward?.way.beyond?.after
                )
            )
        }
        let ride = path.map { RideWay(
            behind: rear == nil ? nil : behindPath,
            now: $0,
            next: onward == nil ? nil : nextPath,
            mode: v.mode,
            length: total * 1000,
            back: (rear?.lengthKm ?? 0) * 1000
        ) }
        return Place(line: h, middle: c, half: half, next: onward, behind: rear, rail: rail, ride: ride)
    }

    /// Kilometres of half a train for which there is no track beyond its way.
    private static func missing(_ track: Double?,
                                _ half: Double) -> Double
    {
        track.map { half - $0 / 1000 }.flatMap { $0 > 0.0001 ? $0 : nil } ?? 0
    }
    /// A place on a way `total` long, led so that it begins `before` further on and ends `after` earlier. From the stop it goes at half the pace its times have and comes to all of it within three times
    /// that length, or on a shorter way as far as there is room: so it leaves and halts when its times say, without a jerk, and never goes faster.
    private static func within(_ c: Double, _ total: Double, before: Double, after: Double) -> Double {
        let short = before + after
        guard short > 0 else { return c }
        // (longer than all the track there is: as much of it is beyond one end as beyond the other. Of a way shorter than what is missing at one end it stands beyond the other, until it has track enough)
        guard short < total
        else { return before > 0 && after > 0 ? (before + total - after) / 2 : before > 0 ? before : total - after }
        let far = min(3, total / short), mean = 1 - 1 / far, least = 0.75 * mean, n = 4 / mean - 4
        func led(_ x: Double, _ s: Double) -> Double {
            let x = max(0, x), long = far * s
            return x >= long ? x : s + x * (least + (1 - least) * pow(x / long, n) / (n + 1))
        }
        if before > 0, c < far * before { return led(c, before) }
        if after > 0, total - c < far * after { return total - led(total - c, after) }
        return c
    }
    /// Whether it may stand elsewhere than its times say, as the track ends there. - Parameter before: the hop it came with
    func isShort(_ v: VehicleHop, length: Double, before: VehicleHop?) -> Bool {
        func ends(_ w: HopWayData?) -> Bool {
            w?.beyond
                .map { min($0.before ?? .infinity, $0.after ?? .infinity) < length / 2 } ?? false
        }
        return v.mode == .rail && (ends(v.way) || ends(v.behind) || ends(v.onward?.way) || ends(before?.way))
    }

    /// One way ends where the next begins, back the way it came.
    private static func turnsBack(_ a: LiveLine, _ b: LiveLine) -> Bool {
        let p = a.points[a.points.count - 1]
        guard let q = a.point(atKm: a.lengthKm - 0.03), let r = b.point(atKm: 0.03) else { return false }
        let u = LiveGeo.xy(p, from: q), v = LiveGeo.xy(r, from: b.points[0])
        return u.x * v.x + u.y * v.y < -0.5 * hypot(u.x, u.y) * hypot(v.x, v.y)
    }

    /// Past the end of a way (or before its start), a point every 25 m and the last `km` on: rails go on in the curve they were in. (Of a train the tracks there are known, `HopWayData.beyond`.)
    private static func beyond(_ h: LiveLine, start: Bool, km: Double, rail: Bool) -> [CLLocationCoordinate2D] {
        let total = h.lengthKm, zero = start ? h.points[0] : h.points[h.points.count - 1]
        func back(_ d: Double) -> (x: Double, y: Double) {
            LiveGeo.xy(
                LiveGeo.pointAt(h.points, h.cum, km: start ? d : total - d),
                from: zero
            )
        }
        let chord = min(0.08, total / 2), a = back(chord), b = back(2 * chord), l = max(hypot(a.x, a.y), 0.01)
        let first = atan2(-a.y, -a.x), before = atan2(a.y - b.y, a.x - b.x)
        var bend = rail && chord > 0.04 ? remainder(first - before, 2 * .pi) / l : 0
        bend = min(max(bend, -1 / 250), 1 / 250)
        let way = first + bend * l / 2, m = km * 1000, n = max(1, bend == 0 ? 1 : Int((m / 25).rounded(.up)))
        return (1 ... n).map { k in
            let d = m * Double(k) / Double(n), t = way + bend * d / 2
            return LiveGeo.offset(zero, east: cos(t) * d, north: sin(t) * d)
        }
    }

    /// The point km along a line, straight on beyond its ends.
    private static func point(on h: LiveLine, km: Double) -> CLLocationCoordinate2D {
        let t = h.lengthKm, n = h.points.count
        if km > 0, km < t { return LiveGeo.pointAt(h.points, h.cum, km: km) }
        let end = km >= t && t > 0, p = h.points[end ? n - 2 : 0], q = h.points[end ? n - 1 : 1]
        let d = LiveGeo.distKm(p, q), u = (end ? km - t : km) / (d > 0 ? d : 1e-9) + (end ? 1 : 0)
        return CLLocationCoordinate2D(
            latitude: p.latitude + (q.latitude - p.latitude) * u,
            longitude: p.longitude + (q.longitude - p.longitude) * u
        )
    }

    private static func stretch(_ h: LiveLine, _ a: Double, _ b: Double, next: LiveLine?, behind: LiveLine?,
                                rail: Bool) -> [CLLocationCoordinate2D]
    {
        let total = h.lengthKm
        if b < 0, let behind { return stretch(
            behind,
            behind.lengthKm + a,
            behind.lengthKm + b,
            next: h,
            behind: nil,
            rail: rail
        ) }
        if a > total, let next { return stretch(next, a - total, b - total, next: nil, behind: h, rail: rail) }
        var out: [CLLocationCoordinate2D] = []
        func span(_ line: LiveLine, _ from: Double, _ to: Double, end: CLLocationCoordinate2D?) {
            var k = LiveGeo.segAt(line.cum, from)
            while k < line.points.count - 1, line.cum[k] < to {
                if line.cum[k] > from { out.append(line.points[k]) }
                k += 1
            }
            if let end { out.append(end) }
        }
        if a < 0, let behind {
            out.append(point(on: behind, km: behind.lengthKm + a))
            span(behind, behind.lengthKm + a, .infinity, end: h.points[0])
        } else if a < 0, b > 0 {
            out = beyond(h, start: true, km: -a, rail: rail).reversed()
            out.append(h.points[0])
        } else {
            out.append(point(on: h, km: a))
        }
        if b > total, let next {
            span(h, a, b, end: h.points.last)
            span(next, 0, b - total, end: point(on: next, km: b - total))
        } else if b > total, a < total {
            span(h, max(a, 0), total, end: h.points.last)
            out += beyond(h, start: false, km: b - total, rail: rail)
        } else {
            span(h, a, b, end: point(on: h, km: b))
        }
        return out
    }

    /// The line a vehicle `length` metres long lies along, from its rear to its front, `back` metres behind its place.
    /// `ahead`: and as many metres of its way past its front.
    func body(_ v: VehicleHop, share f: Double, length: Double, before: VehicleHop?, back: Double = 0,
              ahead: Double = 0) -> [CLLocationCoordinate2D]?
    {
        lie(v, share: f, length: length, before: before, back: back, ahead: ahead)?.points
    }

    /// The same, with the ways it lies on and how many metres along them its rear is.
    func lie(_ v: VehicleHop, share f: Double, length: Double, before: VehicleHop?, back: Double = 0,
             ahead: Double = 0) -> Lie?
    {
        place(v, share: f, length: length, before: before, back: back).map { p in
            Lie(
                points: Self
                    .stretch(p.line, p.middle - p.half, p.middle + p.half + ahead / 1000, next: p.next,
                             behind: p.behind,
                             rail: p.rail),
                ride: p.ride,
                rear: (p.middle - p.half) * 1000
            )
        }
    }
    /// Its middle, a place on its way 5 m further on, and how many metres along the ways it lies on, which are these, the middle is.
    func middle(_ v: VehicleHop, share f: Double, length: Double, before: VehicleHop?,
                back: Double) -> (
        at: CLLocationCoordinate2D,
        toward: CLLocationCoordinate2D,
        metres: Double,
        ride: RideWay?
    )? {
        guard let p = place(v, share: f, length: length, before: before, back: back) else { return nil }
        let l = Self.stretch(p.line, p.middle, p.middle + 0.005, next: p.next, behind: p.behind, rail: p.rail)
        return l.first.flatMap { a in l.last.map { (a, $0, p.middle * 1000, p.ride) } }
    }
    struct Lie { var points: [CLLocationCoordinate2D], ride: RideWay?, rear: Double }
}
