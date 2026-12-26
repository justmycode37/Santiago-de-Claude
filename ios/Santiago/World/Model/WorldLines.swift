import CoreLocation
import Foundation
import simd

/// A line of the map as the world draws it: the journey, a hike, a track.
nonisolated struct WorldLine: Sendable, Equatable {
    var ways: [[CLLocationCoordinate2D]]
    /// The part that is drawn, in shares of the length on the map; only for a line of one way.
    var trim: ClosedRange<Double>?
    /// The parts in a tunnel, in the same shares: they go straight from portal to portal, not over the hill.
    var tunnels: [ClosedRange<Double>] = []
    /// Where it goes over the floors of a station: so high over the ground at the ends of the stretch, or under it.
    var floors: [WalkFloors] = []
    /// Drawn instead of the line itself: these, on its floors.
    var marks: WalkFloors.Marks?
    /// What it goes on: over a valley the bridges for that carry it.
    var on = WorldWay.path

    static func == (a: Self, b: Self) -> Bool {
        a.trim == b.trim && a.tunnels == b.tunnels && a.floors == b.floors && a.marks == b.marks && a.on == b.on && a.ways.count == b.ways.count
            && zip(a.ways, b.ways).allSatisfy { p, q in p.count == q.count && zip(p, q).allSatisfy { $0.latitude == $1.latitude && $0.longitude == $1.longitude } }
    }
}

/// The corners of the lines that are drawn: as many as one sees from where the eye is, a few hundred for a journey across the country.
nonisolated struct WorldLines: Sendable {
    /// A corner. Its height is the caller's to look up.
    struct Corner: Sendable, Equatable {
        /// On Mercator's square, and metres along the whole line (as the map has them at the eye's latitude).
        var at: SIMD2<Double>, along: Double
        var line: Int
        /// A new way starts here: nothing joins it to the corner before.
        var starts = false
        /// The tunnel it is in, or the stretch over a station's floors (`tunnels`).
        var tunnel: Int?
    }
    /// From where to where along the line, metres, and its two portals, whether that part of the line is drawn or not.
    struct Tunnel: Sendable, Equatable {
        var from: Double, to: Double, line: Int, portals: [Portal]
        /// On floors: metres along the line, and those over the straight line between the portals. Empty in a mountain.
        var floors: [SIMD2<Double>] = []

        func rise(_ s: Double) -> Double {
            guard let i = floors.firstIndex(where: { $0.x >= s }) else { return floors.last?.y ?? 0 }
            guard i > 0 else { return floors[0].y }
            let a = floors[i - 1], b = floors[i]
            return a.y + (b.y - a.y) * (s - a.x) / max(b.x - a.x, 1e-9)
        }
    }
    /// The line a little outside of a portal, on Mercator's square, and where it goes there (`toward`). At the portal itself the land is often the
    /// top of the rock the tunnel begins in, far above the line, and a bridge may lead right up to it.
    /// One that is not on the ground says nothing of a height.
    struct Portal: Sendable, Equatable { var outside: SIMD2<Double>, toward: SIMD2<Double>, isOnGround = true }

    private(set) var corners: [Corner] = []
    private(set) var tunnels: [Tunnel] = []

    /// Metres between two corners at least, and the share of the distance from the eye they may be apart.
    static let nearest = 8.0, share = 0.02
    /// With more corners than this they lie further apart.
    static let most = 12_000

    /// - Parameters:
    ///   - eye: where it is over the ground
    ///   - up: metres it is above it
    init(_ lines: [WorldLine], eye: CLLocationCoordinate2D, up: Double) {
        let frame = LocalFrame(eye)
        var share = Self.share
        while true {
            (corners, tunnels) = ([], [])
            for (i, l) in lines.enumerated() { for w in l.ways { add(w, l, i, frame, max(up, 50), share) } }
            guard corners.count > Self.most, share < 1 else { return }
            share *= 2
        }
    }

    private mutating func add(_ way: [CLLocationCoordinate2D], _ line: WorldLine, _ index: Int, _ frame: LocalFrame, _ up: Double, _ share: Double) {
        guard way.count > 1 else { return }
        let p = way.map { SIMD2(LocalFrame.x($0.longitude), LocalFrame.y($0.latitude)) }, eye = SIMD2(frame.x, frame.y)
        let lengths = zip(p, p.dropFirst()).map { simd_length($1 - $0) / frame.metre }, all = lengths.reduce(0, +)
        guard all > 0 else { return }
        let from = (line.trim?.lowerBound ?? 0) * all, to = (line.trim?.upperBound ?? 1) * all
        guard to > from else { return }
        let first = tunnels.count
        func along(_ s: Double) -> SIMD2<Double> {
            var done = 0.0
            for (i, l) in lengths.enumerated() where l > 0 { if done + l >= s { return p[i] + (p[i + 1] - p[i]) * max(0, (s - done) / l) }; done += l }
            return p[p.count - 1]
        }
        /// - Parameter room: metres to the line's end or to the next tunnel
        func portal(_ s: Double, _ way: Double, _ room: Double) -> Portal {
            let far = min(Self.outside, max(0, room)), here = along(s + way * far), there = along(s + way * (far / 2)), d = (here - there) * LocalFrame.equatorM
            return Portal(outside: here, toward: SIMD2(d.x, -d.y))
        }
        tunnels += line.tunnels.map { t in
            let a = t.lowerBound * all, b = t.upperBound * all
            // (between two tunnels: half way to the other)
            let before = line.tunnels.filter { $0.upperBound <= t.lowerBound && $0 != t }.map { (a - $0.upperBound * all) / 2 }.min() ?? a
            let after = line.tunnels.filter { $0.lowerBound >= t.upperBound && $0 != t }.map { ($0.lowerBound * all - b) / 2 }.min() ?? all - b
            return Tunnel(from: a, to: b, line: index, portals: [portal(a, -1, before), portal(b, 1, after)])
        }
        tunnels += line.floors.map { f in
            var ends = [portal(f.range.lowerBound * all, -1, 0), portal(f.range.upperBound * all, 1, 0)]
            if f.starts || f.ends { (ends[0].isOnGround, ends[1].isOnGround) = (f.starts, f.ends) }
            return Tunnel(from: f.range.lowerBound * all, to: f.range.upperBound * all, line: index, portals: ends, floors: f.steps.map { SIMD2($0.x * all, $0.y) })
        }
        if let marks = line.marks {
            for (i, t) in tunnels.enumerated().dropFirst(first) { draw(marks, on: t, i, along, metre: frame.metre, drawn: from...to) }
            return
        }
        /// Portals and the ends of the drawn part are corners whatever the distance.
        let fixed = ([from, to] + tunnels[first...].flatMap { [$0.from, $0.to] + $0.floors.map(\.x) }).filter { $0 >= from && $0 <= to }.sorted()
        var next = 0, done = 0.0, last = -Double.infinity, isFirst = true
        func step(_ q: SIMD2<Double>) -> Double {
            let d = simd_length(SIMD2(simd_length(q - eye) / frame.metre, up)) * share
            // (doubled each time, so that a corner stays where it is while the eye comes nearer)
            return Self.nearest * pow(2, max(0, (log2(d / Self.nearest)).rounded(.down)))
        }
        func put(_ q: SIMD2<Double>, _ s: Double) {
            guard s >= from, s <= to, isFirst || s > last + 0.01 else { return }
            let t = tunnels[first...].firstIndex { s >= $0.from && s <= $0.to }
            corners.append(Corner(at: q, along: s, line: index, starts: isFirst, tunnel: t))
            (last, isFirst) = (s, false)
        }
        for (i, l) in lengths.enumerated() where l > 0 {
            defer { done += l }
            guard done + l >= from, done <= to else { continue }
            func at(_ s: Double) -> SIMD2<Double> { p[i] + (p[i + 1] - p[i]) * min(1, max(0, (s - done) / l)) }
            /// The corner of the line itself: where the steps would cut it off to the eye.
            var s = done
            let near = step(p[i])
            if i == 0 || near <= Self.nearest * 2 || Self.bend(p, i) / frame.metre > near * 0.1 { put(p[i], done) }
            while true {
                let k = step(at(s)), stop = (s / k + 1e-9).rounded(.down) * k + k, mark = next < fixed.count ? fixed[next] : .infinity
                s = min(stop, mark)
                guard s <= done + l else { break }
                if s == mark { next += 1 }
                put(at(s), s)
                if s >= to { return }
            }
        }
        if let e = p.last { put(e, min(all, to)) }
    }

    /// - Parameter t: a stretch over floors, the `tunnel`th
    private mutating func draw(_ marks: WalkFloors.Marks, on t: Tunnel, _ tunnel: Int, _ along: (Double) -> SIMD2<Double>, metre: Double, drawn: ClosedRange<Double>) {
        /// Points beside the line, ahead and to the right, metres.
        let places: [Double], points: [SIMD2<Double>]
        switch marks {
        case .treads(let half): (places, points) = (WalkFloors.treads(t.floors), [SIMD2(0, -half), SIMD2(0, half)])
        case .arrows(let every, let arm):
            let back = arm * (0.5 - cos(0.62)), side = arm * sin(0.62)
            (places, points) = (WalkFloors.arrows(t.floors, every: every), [SIMD2(back, -side), SIMD2(arm / 2, 0), SIMD2(back, side)])
        }
        for s in places where drawn.contains(s) {
            let at = along(s), d = along(min(s + 0.05, t.to)) - along(max(s - 0.05, t.from)), l = simd_length(d)
            guard l > 0 else { continue }
            for (n, p) in points.enumerated() {
                corners.append(Corner(at: at + (d * p.x + SIMD2(-d.y, d.x) * p.y) * (metre / l), along: s, line: t.line, starts: n == 0, tunnel: tunnel))
            }
        }
    }

    /// How far a corner is off the straight line between its neighbours.
    private static func bend(_ p: [SIMD2<Double>], _ i: Int) -> Double {
        guard i > 0, i + 1 < p.count else { return .infinity }
        let a = p[i - 1], b = p[i + 1] - a, l = simd_length(b)
        guard l > 0 else { return simd_length(p[i] - a) }
        return abs(b.x * (p[i].y - a.y) - b.y * (p[i].x - a.x)) / l
    }

    // MARK: Heights

    /// Where the line goes at a corner, east and north, of any length.
    func toward(_ i: Int) -> SIMD2<Double> {
        let goesOn = i + 1 < corners.count && !corners[i + 1].starts, a = goesOn ? i : i - 1
        guard goesOn || !corners[i].starts else { return .zero }
        let d = (corners[a + 1].at - corners[a].at) * LocalFrame.equatorM
        return SIMD2(d.x, -d.y)
    }

    /// A place on Mercator's square.
    static func place(_ at: SIMD2<Double>) -> CLLocationCoordinate2D { CLLocationCoordinate2D(latitude: atan(sinh(.pi * (1 - 2 * at.y))) * 180 / .pi, longitude: at.x * 360 - 180) }

    /// Whether it is under the ground at a corner.
    func isUnder(_ i: Int) -> Bool {
        guard let t = corners[i].tunnel.map({ tunnels[$0] }) else { return false }
        return t.floors.isEmpty || t.rise(corners[i].along) < -0.5
    }

    /// Whether it goes over a station's floors there: inside of a building, so it is drawn as if nothing were in front.
    func isOnFloors(_ i: Int) -> Bool { corners[i].tunnel.map { !tunnels[$0].floors.isEmpty } ?? false }

    /// Metres of rock over a line in a tunnel, and how far from the portal it is that deep.
    static let cover = 4.0, ramp = 60.0
    /// How steeply a line in a tunnel may go down to stay under a valley. Without it the line falls off a bridge's end where the known
    /// tunnel begins some metres before the real one, over the slope.
    static let dip = 0.15
    /// Metres outside of a portal where its height is taken.
    static let outside = 10.0

    /// The line's heights from the land's: on the land outside, in a tunnel straight from one portal's height to the other's, and under
    /// whatever valley lies between; on a station's floors so much higher or lower than that. nil: the land is not known there.
    /// - Parameters:
    ///   - land: at the corners
    ///   - way: the height of what a line goes on, outside of a portal: the place, where the line goes there, which line. It may begin or end
    ///     inside of the mountain (at the train), far from both portals.
    func heights(_ land: [Double?], way: (CLLocationCoordinate2D, SIMD2<Double>, Int) -> Double?) -> [Double?] {
        var out = land, i = 0
        while i < corners.count {
            guard let t = corners[i].tunnel else { i += 1; continue }
            var e = i
            while e + 1 < corners.count, !corners[e + 1].starts, corners[e + 1].tunnel == t { e += 1 }
            let tunnel = tunnels[t], ends = tunnel.portals.map { $0.isOnGround ? way(Self.place($0.outside), $0.toward, tunnel.line) : nil }, a = ends[0], b = ends[1]
            for k in i...e {
                let s = corners[k].along, share = min(1, max(0, (s - tunnel.from) / max(tunnel.to - tunnel.from, 1e-9)))
                // (a gap is better than a line over the mountain)
                guard let from = a ?? b, let to = b ?? a else { out[k] = nil; continue }
                let straight = from + (to - from) * share
                if !tunnel.floors.isEmpty { out[k] = straight + tunnel.rise(s); continue }
                let inside = max(0, min(s - tunnel.from, tunnel.to - s)), deep = min(1, inside / Self.ramp) * Self.cover
                out[k] = min(straight, max((land[k] ?? straight) - deep, straight - inside * Self.dip))
            }
            i = e + 1
        }
        return out
    }
}
