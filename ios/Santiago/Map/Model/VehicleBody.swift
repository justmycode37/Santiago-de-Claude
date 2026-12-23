import CoreLocation
import Foundation

/// Where a vehicle's whole length lies (src/live.ts `bodyAt`): along its way, its rear end still on the way it came, its
/// front already on the way it goes on.
nonisolated final class VehicleBodies {
    let paths: HopPaths
    /// Where the front of a line's tram halts at an edge (`PlatformPack.detail.tramMarks`), by the edge and the line's name.
    var stopMark: (@Sendable (CLLocationCoordinate2D, String) -> CLLocationCoordinate2D?)? { didSet { (marks, joined) = ([:], [:]) } }
    /// What it said (each is asked for several times a frame), and the ways with their ends laid on the marks.
    private var marks: [Halt: CLLocationCoordinate2D?] = [:]
    private var joined: [Joined: LiveLine] = [:]

    private struct Spot: Hashable {
        var latitude: Double, longitude: Double
        init(_ c: CLLocationCoordinate2D) { (latitude, longitude) = (c.latitude, c.longitude) }
    }
    private struct Halt: Hashable { var quay: Spot, line: String }
    private struct Joined: Hashable { var path: EncodedPath, from: Spot?, to: Spot? }

    init(paths: HopPaths = HopPaths(capacity: 3000)) { self.paths = paths }

    private struct Place { var line: LiveLine; var middle: Double; var half: Double; var next: LiveLine?; var behind: LiveLine? }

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
        func weight(_ d: Double, _ quay: CLLocationCoordinate2D) -> Double { d < 100 && mark(v, at: quay) != nil ? (1 + cos(.pi * d / 100)) / 2 : 0 }
        return length / 2 * min(1, weight(f * len, v.from) + weight((1 - f) * len, v.to))
    }

    /// The way's line, its ends laid on the marks where the trams of this line halt.
    private func line(_ path: EncodedPath, from: CLLocationCoordinate2D? = nil, to: CLLocationCoordinate2D? = nil) -> LiveLine? {
        let l = paths.line(path)
        guard l.points.count >= 2 else { return nil }
        guard from != nil || to != nil else { return l }
        let key = Joined(path: path, from: from.map(Spot.init), to: to.map(Spot.init))
        if let hit = joined[key] { return hit }
        var pts = l.points
        if let from, LiveGeo.distKm(from, pts[0]) <= 0.005 { pts[0] = from }
        if let to, LiveGeo.distKm(to, pts[pts.count - 1]) <= 0.005 { pts[pts.count - 1] = to }
        if joined.count > 600 { joined = [:] }
        let made = LiveLine(pts)
        joined[key] = made
        return made
    }

    private func place(_ v: VehicleHop, share f: Double, length: Double, before: VehicleHop?, back: Double) -> Place? {
        let half = length / 2000, rail = Self.isRail(v), stand = v.standing
        let nextPath = v.onward.flatMap { $0.way.start <= 0 ? $0.way.path : nil }
        let came = before?.way?.path != nil ? before?.way : v.behind, behindPath = came.flatMap { $0.end >= 1 ? $0.path : nil }
        let start = mark(v, at: v.from), end = mark(v, at: v.to), (a, b) = VehicleMotion.span(v.way)
        let next = nextPath.flatMap { line($0, from: end) }, behind = behindPath.flatMap { line($0, to: start) }
        guard let h = stand ? next ?? behind : v.way?.path.flatMap({ line($0, from: a == 0 ? start : nil, to: b == 1 ? end : nil) }) else { return nil }
        let onBehind = stand && next == nil, onward = !stand && b >= 1 ? next : nil, rear = onBehind ? nil : behind, total = h.lengthKm
        let km = stand ? (onBehind ? total : 0) : (b > a ? (VehicleMotion.clamp01(f) - a) / (b - a) : 0) * total
        var c = km - (back + inset(v, share: f, length: length)) / 1000
        if !rail, rear == nil, !onBehind { c = half + Self.ease(c - half, half) }
        if !rail, onward == nil, !v.goesOn { let last = max(half, total - half); c = last - Self.ease(last - c, half) }
        return Place(line: h, middle: c, half: half, next: onward, behind: rear)
    }

    /// The point km along a line, straight on beyond its ends.
    private static func point(on h: LiveLine, km: Double) -> CLLocationCoordinate2D {
        let t = h.lengthKm, n = h.points.count
        if km > 0, km < t { return LiveGeo.pointAt(h.points, h.cum, km: km) }
        let end = km >= t && t > 0, p = h.points[end ? n - 2 : 0], q = h.points[end ? n - 1 : 1]
        let d = LiveGeo.distKm(p, q), u = (end ? km - t : km) / (d > 0 ? d : 1e-9) + (end ? 1 : 0)
        return CLLocationCoordinate2D(latitude: p.latitude + (q.latitude - p.latitude) * u, longitude: p.longitude + (q.longitude - p.longitude) * u)
    }

    private static func stretch(_ h: LiveLine, _ a: Double, _ b: Double, next: LiveLine?, behind: LiveLine?) -> [CLLocationCoordinate2D] {
        let total = h.lengthKm
        if b < 0, let behind { return stretch(behind, behind.lengthKm + a, behind.lengthKm + b, next: h, behind: nil) }
        if a > total, let next { return stretch(next, a - total, b - total, next: nil, behind: h) }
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
        } else {
            out.append(point(on: h, km: a))
        }
        if b > total, let next {
            span(h, a, b, end: h.points.last)
            span(next, 0, b - total, end: point(on: next, km: b - total))
        } else {
            span(h, a, b, end: point(on: h, km: b))
        }
        return out
    }

    /// The line a vehicle `length` metres long lies along, from its rear to its front, `back` metres behind its place.
    func body(_ v: VehicleHop, share f: Double, length: Double, before: VehicleHop?, back: Double = 0) -> [CLLocationCoordinate2D]? {
        place(v, share: f, length: length, before: before, back: back).map { p in
            Self.stretch(p.line, p.middle - p.half, p.middle + p.half, next: p.next, behind: p.behind)
        }
    }
}
