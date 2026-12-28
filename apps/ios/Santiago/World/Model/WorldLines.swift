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
    /// What it goes on: over a valley the bridges for that carry it.
    var on = WorldWay.path
    /// Of a line of one way: metres above the sea of each of its points, where it does not go on the land but through a station's level; not a number: there it does.
    var heights: [Float] = []
    /// Of a ride's: what goes on it. It lies on the same tracks and decks as that does (`LineRide`).
    var ride: Kante_V1_Mode?
    /// The same way as it was before it got more points through a station's level (`LevelStretches.fine`): a ride is looked for by that, once. None: this one is it.
    var plain: [CLLocationCoordinate2D] = []
    var way: [CLLocationCoordinate2D] { plain.isEmpty ? ways.first ?? [] : plain }

    static func == (a: Self, b: Self) -> Bool {
        a.trim == b.trim && a.tunnels == b.tunnels && a.on == b.on && a.ride == b.ride && a.heights.count == b.heights
            .count && zip(
                a.heights,
                b.heights
            ).allSatisfy { $0.bitPattern == $1.bitPattern } && a.ways.count == b.ways.count
            && zip(a.ways, b.ways)
            .allSatisfy { p, q in
                p.count == q.count && zip(p, q)
                    .allSatisfy { $0.latitude == $1.latitude && $0.longitude == $1.longitude }
            }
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
        /// The tunnel it is in (`tunnels`).
        var tunnel: Int?
        /// Metres above the sea, where the line brings that itself (`WorldLine.heights`).
        var height: Double?
        /// The point of its way it comes after, and which share of the way to the next one it is on.
        var point = 0, part = 0.0
        /// How much it is under the ground, 0…1, and how much nearer to the eye it counts as being (`WorldContext.before`); of a ride (`LineRide`).
        var deep: Float = 0, before: Float?
        /// A level of a station says its height.
        var isLevel = false
    }
    /// From where to where along the line, metres, and its two portals, whether that part of the line is drawn or not.
    struct Tunnel: Sendable, Equatable { var from: Double, to: Double, line: Int, portals: [Portal] }
    /// The line a little outside of a portal, on Mercator's square, and where it goes there (`toward`). At the portal itself the land is often the
    /// top of the rock the tunnel begins in, far above the line, and a bridge may lead right up to it.
    struct Portal: Sendable, Equatable { var outside: SIMD2<Double>, toward: SIMD2<Double> }

    fileprivate(set) var corners: [Corner] = []
    private(set) var tunnels: [Tunnel] = []
    /// Metres of each line, all of it (as `Corner.along` counts them).
    private(set) var lengths: [Double] = []

    /// Metres between two corners at least, and the share of the distance from the eye they may be apart.
    static let nearest = 8.0, share = 0.02
    /// With more corners than this they lie further apart.
    static let most = 12_000

    /// - Parameters:
    ///   - eye: where it is over the ground
    ///   - up: metres it is above it
    init(_ lines: [WorldLine], eye: CLLocationCoordinate2D, up: Double, share: Double = WorldLines.share) {
        let frame = LocalFrame(eye)
        var share = share
        while true {
            (corners, tunnels, lengths) = ([], [], [Double](repeating: 0, count: lines.count))
            for (i, l) in lines.enumerated() { for w in l.ways { add(w, l, i, frame, max(up, 50), share) } }
            guard corners.count > Self.most, share < 1 else { return }
            share *= 2
        }
    }

    private mutating func add(
        _ way: [CLLocationCoordinate2D],
        _ line: WorldLine,
        _ index: Int,
        _ frame: LocalFrame,
        _ up: Double,
        _ share: Double
    ) {
        guard way.count > 1 else { return }
        let p = way.map { SIMD2(LocalFrame.x($0.longitude), LocalFrame.y($0.latitude)) }, eye = SIMD2(frame.x, frame.y)
        let lengths = zip(p, p.dropFirst()).map { simd_length($1 - $0) / frame.metre }, all = lengths.reduce(0, +)
        guard all > 0 else { return }
        self.lengths[index] = max(self.lengths[index], all)
        let from = (line.trim?.lowerBound ?? 0) * all, to = (line.trim?.upperBound ?? 1) * all
        guard to > from else { return }
        let first = tunnels.count
        func along(_ s: Double) -> SIMD2<Double> {
            var done = 0.0
            for (i, l) in lengths.enumerated() where l > 0 { if done + l >= s { return p[i] + (p[i + 1] - p[i]) * max(
                0,
                (s - done) / l
            ) }; done += l }
            return p[p.count - 1]
        }
        /// - Parameter room: metres to the line's end or to the next tunnel
        func portal(_ s: Double, _ way: Double, _ room: Double) -> Portal {
            let far = min(Self.outside, max(0, room)), here = along(s + way * far), there = along(s + way * (far / 2)),
                d = (here - there) * LocalFrame.equatorM
            return Portal(outside: here, toward: SIMD2(d.x, -d.y))
        }
        tunnels += line.tunnels.map { t in
            let a = t.lowerBound * all, b = t.upperBound * all
            // (between two tunnels: half way to the other)
            let before = line.tunnels.filter { $0.upperBound <= t.lowerBound && $0 != t }
                .map { (a - $0.upperBound * all) / 2 }.min() ?? a
            let after = line.tunnels.filter { $0.lowerBound >= t.upperBound && $0 != t }
                .map { ($0.lowerBound * all - b) / 2 }.min() ?? all - b
            return Tunnel(from: a, to: b, line: index, portals: [portal(a, -1, before), portal(b, 1, after)])
        }
        /// Portals and the ends of the drawn part are corners whatever the distance.
        let fixed = ([from, to] + tunnels[first...].flatMap { [$0.from, $0.to] }).filter { $0 >= from && $0 <= to }
            .sorted()
        var next = 0, done = 0.0, last = -Double.infinity, isFirst = true
        func step(_ q: SIMD2<Double>) -> Double {
            let d = simd_length(SIMD2(simd_length(q - eye) / frame.metre, up)) * share
            // (doubled each time, so that a corner stays where it is while the eye comes nearer)
            return Self.nearest * pow(2, max(0, (log2(d / Self.nearest)).rounded(.down)))
        }
        let heights = line.heights.count == way.count ? line.heights : []
        /// - Parameters:
        ///   - i: the point it is after, and which share of the way to the next one it is on
        func put(_ q: SIMD2<Double>, _ s: Double, _ i: Int, _ part: Double) {
            var h: Double?
            if !heights.isEmpty, case let a = Double(heights[i]), case let b = Double(heights[min(
                i + 1,
                heights.count - 1
            )]), !a.isNaN, part == 0 || !b.isNaN { h = part == 0 ? a : a + (b - a) * part }
            // (a lift: one place, and another height)
            guard s >= from, s <= to,
                  isFirst || s > last + 0.01 || h != nil && corners.last?.height != h else { return }
            let t = h == nil ? tunnels[first...].firstIndex { s >= $0.from && s <= $0.to } : nil
            var c = Corner(at: q, along: s, line: index, starts: isFirst, tunnel: t, height: h, point: i, part: part)
            if let t {
                let x = Float(min(1, max(0, min(s - tunnels[t].from, tunnels[t].to - s)) / LineRide.turns)); c
                    .deep = x * x * (3 - 2 * x)
            }
            corners.append(c)
            (last, isFirst) = (s, false)
        }
        for (i, l) in lengths.enumerated() {
            guard l > 0 else { if !heights.isEmpty { put(p[i], done, i, 0) }; continue }
            defer { done += l }
            guard done + l >= from, done <= to else { continue }
            func at(_ s: Double) -> SIMD2<Double> {
                p[i] + (p[i + 1] - p[i]) * min(1, max(0, (s - done) / l))
            }
            /// The corner of the line itself: where the steps would cut it off to the eye.
            var s = done
            let near = step(p[i])
            if i == 0 || near <= Self.nearest * 2 || !heights.isEmpty || Self.bend(p, i) / frame
                .metre > near * 0.1
            { put(
                p[i],
                done,
                i,
                0
            ) }
            while true {
                let k = step(at(s)), stop = (s / k + 1e-9).rounded(.down) * k + k,
                    mark = next < fixed.count ? fixed[next] : .infinity
                s = min(stop, mark)
                guard s <= done + l else { break }
                if s == mark { next += 1 }
                put(at(s), s, i, min(1, max(0, (s - done) / l)))
                if s >= to { return }
            }
        }
        if let e = p.last { put(e, min(all, to), p.count - 1, 0) }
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
    static func place(_ at: SIMD2<Double>) -> CLLocationCoordinate2D {
        CLLocationCoordinate2D(
            latitude: atan(sinh(.pi * (1 - 2 * at.y))) * 180 / .pi,
            longitude: at.x * 360 - 180
        )
    }

    /// Metres of rock over a line in a tunnel, and how far from the portal it is that deep.
    static let cover = 4.0, ramp = 60.0
    /// How steeply a line in a tunnel may go down to stay under a valley. Without it the line falls off a bridge's end where the known
    /// tunnel begins some metres before the real one, over the slope.
    static let dip = 0.15
    /// Metres outside of a portal where its height is taken.
    static let outside = 10.0

    /// The line's heights from the land's: on the land outside, in a tunnel straight from one portal's height to the other's, and under
    /// whatever valley lies between. nil: the land is not known there.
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
            let tunnel = tunnels[t], ends = tunnel.portals.map { way(Self.place($0.outside), $0.toward, tunnel.line) },
                a = ends[0], b = ends[1]
            for k in i ... e {
                let s = corners[k].along, share = min(1, max(0, (s - tunnel.from) / max(tunnel.to - tunnel.from, 1e-9)))
                // (a gap is better than a line over the mountain)
                guard let from = a ?? b, let to = b ?? a else { out[k] = nil; continue }
                let straight = from + (to - from) * share, inside = max(0, min(s - tunnel.from, tunnel.to - s)),
                    deep = min(
                        1,
                        inside / Self.ramp
                    ) * Self.cover
                out[k] = min(straight, max((land[k] ?? straight) - deep, straight - inside * Self.dip))
            }
            i = e + 1
        }
        return out
    }
}

nonisolated extension WorldLines {
    /// Lays one of the lines on its ride.
    /// - Parameter cum: metres of the line up to each of its points, where it has others than the ride's way
    mutating func ride(
        _ line: Int,
        _ r: LineRide,
        _ h: LineRide.Heights,
        cum: [Double]? = nil,
        land: (CLLocationCoordinate2D) -> (sea: Double, off: Double)?
    ) {
        /// Where a level of a station has it, and how much higher that is.
        var pins: [(along: Double, up: Double)] = []
        let own = corners.indices.filter { corners[$0].line == line }
        for c in own {
            let k = corners[c], l = land(Self.place(k.at)), at = r.at(k.point, k.part, h, cum: cum, land: l?.sea)
            corners[c].tunnel = nil
            corners[c].deep = 0
            if let sea = k.height {
                corners[c].isLevel = true
                if let at { pins.append((k.along, sea - at.sea)) }
                continue
            }
            (corners[c].height, corners[c].deep) = (at?.sea, at?.deep ?? 0)
            corners[c].before = Float(min(5, max(0.7, 1.3 * (l?.off ?? 4))))
        }
        guard !pins.isEmpty else { return }
        for c in own where !corners[c].isLevel {
            guard let sea = corners[c].height else { continue }
            let s = corners[c].along
            guard let pin = pins.min(by: { abs($0.along - s) < abs($1.along - s) }),
                  case let away = abs(pin.along - s) / LineRide.ramp, away < 1 else { continue }
            corners[c].height = sea + pin.up * (1 - away * away * (3 - 2 * away))
            // (nor is it in its tunnel at once)
            corners[c].deep *= Float(min(1, away * LineRide.ramp / LineRide.turns))
        }
    }
}
