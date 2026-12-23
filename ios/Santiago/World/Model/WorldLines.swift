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

    static func == (a: Self, b: Self) -> Bool {
        a.trim == b.trim && a.tunnels == b.tunnels && a.on == b.on && a.ways.count == b.ways.count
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
        /// The tunnel it is in (`tunnels`).
        var tunnel: Int?
    }
    /// From where to where along the line, metres.
    struct Tunnel: Sendable, Equatable { var from: Double, to: Double }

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
        tunnels += line.tunnels.map { Tunnel(from: $0.lowerBound * all, to: $0.upperBound * all) }
        /// Portals and the ends of the drawn part are corners whatever the distance.
        let fixed = ([from, to] + tunnels[first...].flatMap { [$0.from, $0.to] }).filter { $0 >= from && $0 <= to }.sorted()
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

    /// Metres of rock over a line in a tunnel, and how far from the portal it is that deep.
    static let cover = 4.0, ramp = 60.0

    /// The line's heights from the land's: on the land outside, in a tunnel straight from one portal's height to the other's, and under
    /// whatever valley lies between. nil: the land is not known there.
    func heights(_ land: [Double?]) -> [Double?] {
        var out = land, i = 0
        while i < corners.count {
            guard let t = corners[i].tunnel else { i += 1; continue }
            var e = i
            while e + 1 < corners.count, !corners[e + 1].starts, corners[e + 1].tunnel == t { e += 1 }
            let tunnel = tunnels[t], a = land[i], b = land[e]
            for k in i...e {
                let s = corners[k].along, share = corners[e].along > corners[i].along ? (s - corners[i].along) / (corners[e].along - corners[i].along) : 0
                guard let from = a ?? b, let to = b ?? a else { break }
                let straight = from + (to - from) * share, deep = min(1, max(0, min(s - tunnel.from, tunnel.to - s) / Self.ramp)) * Self.cover
                out[k] = min(straight, (land[k] ?? straight) - deep)
            }
            i = e + 1
        }
        return out
    }
}
