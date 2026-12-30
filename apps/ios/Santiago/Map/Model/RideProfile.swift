import CoreLocation
import Foundation
import simd

/// How high a way's rails or road are, from one end to the other, as one line: which surveyed track the way is on (`RideTrack`, once), then how far what is drawn there lies above or below the
/// survey (a station's rails, a bridge's deck, the land), led from one to the next without a step and no steeper than such vehicles climb.
nonisolated struct RideTrack: Sendable {
    /// Every `WayHeights.step` metres: the place, where it goes there, and the survey's height; not a number where no track is known.
    let places: [CLLocationCoordinate2D], toward: [SIMD2<Double>], sea: [Double], kinds: [RailTracks.Kind]
    /// The survey's point it lies after (`RailTracks.Spot`); −1: on no track.
    let points: [Int32]
    let mode: Kante_V1_Mode
    /// Metres.
    let length: Double

    static func runsOnRails(_ m: Kante_V1_Mode)
        -> Bool
    {
        TrackNet.lays(m)
    }

    init?(_ path: EncodedPath, _ mode: Kante_V1_Mode, _ tracks: RailTracks?, _ tunnels: RailTunnels? = nil) {
        self.init(path.line, mode, tracks, tunnels)
    }

    init?(
        _ line: LiveLine,
        _ mode: Kante_V1_Mode,
        _ tracks: RailTracks?,
        _ tunnels: RailTunnels? = nil,
        step: Double = WayHeights.step
    ) {
        struct Request: Encodable {
            var id: UInt32? = nil
            var line: RailLine, step: Double, mode: Int
            var tunnels: [Bool]? = nil, gaps: [Bool]? = nil
        }
        struct Profile: Decodable {
            var places: [RailPoint], toward: [SIMD2<Double>], sea: [Double?], kinds: [UInt8], points: [Int32]
        }
        var request = Request(line: RailLine(line), step: step, mode: mode.rawValue)
        if let tracks, Self.runsOnRails(mode) {
            if let tunnels {
                // The map owns the tunnel layer. Supply its visibility at the survey sample positions.
                guard let raw = Rules.ask(.railway, ["profile": request], as: Profile.self) else { return nil }
                let p = raw.places.map(\.coordinate)
                request.tunnels = p.indices
                    .map { tunnels.isUnder(p[max(0, $0 - 1)], p[min(p.count - 1, $0 + 1)], mode) }
                request.gaps = p.indices.map { tunnels.isUnder(p[$0], p[min(p.count - 1, $0 + 1)], mode) }
            }
            request.id = tracks.handle.id
        }
        guard let out = Rules.ask(.railway, ["profile": request], as: Profile.self) else { return nil }
        (places, toward, self.mode, length) = (out.places.map(\.coordinate), out.toward, mode, line.lengthKm * 1000)
        (sea, kinds, points) = (out.sea.map { $0 ?? .nan }, out.kinds.map(RailTracks.Kind.init(rawValue:)), out.points)
    }
}

/// What is drawn: all of it may be asked away from the main thread.
nonisolated struct RideGround: Sendable {
    /// Metres above the sea of the land, and how far off it may be; nil: not there.
    var land: @Sendable (CLLocationCoordinate2D) -> (sea: Double, off: Double)?
    /// Of a station's drawn rails.
    var rails: @Sendable (CLLocationCoordinate2D) -> Double?
    /// Of the decks this kind of way may be on here, and how many metres beside their middle it is.
    var decks: @Sendable (CLLocationCoordinate2D, SIMD2<Double>, Kante_V1_Mode, _ add: (Double, Double) -> Void) -> Void
    /// From where to where the road of the deck at this height reaches, metres to the right of the way.
    var road: @Sendable (CLLocationCoordinate2D, SIMD2<Double>, _ sea: Double) -> ClosedRange<Double>? = { _, _, _ in
        nil
    }
}

nonisolated enum RideProfile {
    /// Whether it goes on rails or a road: not what hangs from a rope, and no boat. These keep the heights they had (`MapWorld.height(at:toward:_:under:)`).
    static func isOnGround(_ m: Kante_V1_Mode)
        -> Bool
    {
        switch m { case .boat, .cableway, .lift: false; default: true }
    }
    /// How steep they climb at most, metres a metre, where the survey does not say that it is steeper.
    static func steepest(_ m: Kante_V1_Mode)
        -> Double
    {
        switch m { case .rail: 0.04; case .tram, .metro: 0.08; case .funicular, .rack: 0.5; default: 0.15 }
    }

    /// Land that is more metres off than this is rough: more than what vehicles count as nearer than they are makes good (`before`, 5 m at most, 1.3 times as much as it is off).
    private static let rough = 3.9

    /// The heights of a way on what is drawn in a part of it; beyond, the survey's own. nil: nothing is known.
    static func heights(_ t: RideTrack, _ g: RideGround,
                        in window: Range<Int>) -> (heights: [Float], under: [Bool], aside: [Int8])?
    {
        let n = t.places.count, step = WayHeights.step, onRails = RideTrack.runsOnRails(t.mode),
            window = window.clamped(to: 0 ..< n)
        // (a funicular goes from steep to flat within some metres, as at the Bürgenstock's upper station: evened over 40 m it would lie 2 m under its rails there)
        var base = smooth(t.sea, t.mode == .funicular ? 1 : 4)
        /// What it is to be, and how surely.
        var want = [Double](repeating: 0, count: n), sure = [Double](repeating: 0, count: n)
        var i = 0, aside: [Int8] = []
        while i < n {
            guard base[i].isNaN else {
                if window.contains(i) { (want[i], sure[i]) = drawn(t, g, i, base[i]) } else { sure[i] = 0.05 }
                i += 1
                continue
            }
            var j = i
            while j < n, base[j].isNaN { j += 1 }
            let part = (i ..< j).clamped(to: window)
            let (found, decks) = part.isEmpty ? ([], []) : free(t, g, part, onRails)
            if TrackSide.of(t.mode)?.right ?? 0 > 0 { aside = pulls(t, g, part, found, decks) }
            // (the survey's height, where one is, from both sides)
            let known = found.first { !$0.isNaN }, a = i > 0 ? base[i - 1] : j < n ? base[j] : known,
                b = j < n ? base[j] : a
            guard let a, let b else { return nil }
            for k in i ..< j {
                base[k] = a + (b - a) * Double(k - i + 1) / Double(j - i + 1)
                if part.contains(k), !found[k - part.lowerBound].isNaN { (want[k], sure[k]) = (
                    found[k - part.lowerBound] - base[k],
                    1
                ) }
            }
            i = j
        }
        let stiff = onRails ? 36.0 : 3.0
        // (what is sure by 1 lies on the land, or where no track is known on a deck, which knows its height)
        let isRough = want.indices
            .map { k in
                onRails && sure[k] == 1 && g.land(t.places[k])
                    .map { $0.off > rough && abs($0.sea - want[k] - base[k]) < 0.01 } == true
            }
        var h = zip(base, even(want, sure, stiff)).map(+)
        // As steep as the survey is over 200 m (a funicular's: over 40 m, its slope changes at once), and a little more; without one, as a good part of the land and decks it goes over near here is: a single step in them is none of the road's.
        let most = steepest(t.mode),
            slopes = h.indices.dropLast()
            .map { k in
                abs((t.sea[k].isNaN || t.sea[k + 1]
                        .isNaN ? want[k + 1] + base[k + 1] - want[k] - base[k] : base[k + 1] - base[k]) / step)
            }
        let steep = h.indices.map { k -> Double in
            guard onRails || window.contains(k), n > 1 else { return most }
            if !t.sea[k].isNaN, t.mode != .funicular { let a = max(0, k - 20), b = min(n - 1, k + 20); return min(
                1.3,
                max(most, abs(base[b] - base[a]) / (Double(b - a) * step) * 1.15)
            ) }
            let isSurveyed = !t.sea[k].isNaN, reach = isSurveyed ? 4 : 10, near = slopes[max(0, k - reach) ... min(
                n - 2,
                k + reach
            )]
            return min(1.3, max(most, (isSurveyed ? near.max()! : near.sorted()[near.count * 2 / 3]) * 1.15))
        }
        // Rough land is tens of metres off, and stays so where nobody looks: what lies on it goes there from what is sure, as steeply as it may, and moves nothing of that. (As one line the ramp between them reached 500 m into a station.)
        if isRough.contains(true) {
            // (also where fine land does not count, as in a cut: there it is the survey's height. Rough land that does not count, or none, says nothing)
            let isFirm = h.indices
                .map { k in
                    window
                        .contains(k) && sure[k] > 0 && !isRough[k] &&
                        (sure[k] >= 1 || g.land(t.places[k]).map { $0.off <= rough } == true)
                }
            let own = even(
                want.indices.map { isFirm[$0] ? want[$0] : 0 },
                sure.indices.map { isFirm[$0] ? sure[$0] : 0 },
                stiff
            )
            var low = [Double](repeating: -.infinity, count: n), high = [Double](repeating: .infinity, count: n)
            func lead(_ all: some Sequence<Int>) {
                var last: Int?
                for k in all {
                    if isFirm[k] { (low[k], high[k]) = (base[k] + own[k], base[k] + own[k]) } else if let last {
                        let most = min(steep[k], steep[last]) * step
                        (low[k], high[k]) = (max(low[k], low[last] - most), min(high[k], high[last] + most))
                    }
                    last = k
                }
            }
            lead(h.indices)
            lead(h.indices.reversed())
            // (between two that are nearer than it can climb: the middle)
            for k in h.indices { h[k] = low[k] > high[k] ? (low[k] + high[k]) / 2 : min(max(h[k], low[k]), high[k]) }
        }
        var up = h, down = h
        for k in 1 ..< max(1, n) { up[k] = min(up[k], up[k - 1] + min(steep[k], steep[k - 1]) * step); down[k] = max(
            down[k],
            down[k - 1] - min(steep[k], steep[k - 1]) * step
        ) }
        for k in stride(from: n - 2, through: 0, by: -1) { up[k] = min(
            up[k],
            up[k + 1] + min(steep[k], steep[k + 1]) * step
        ); down[k] = max(down[k], down[k + 1] - min(steep[k], steep[k + 1]) * step) }
        h = zip(up, down).map { ($0 + $1) / 2 }
        // (in a cut that the land knows nothing of it is under the ground as well)
        let under = h.indices.map { k in
            if t.kinds[k].contains(.under) { return !window.contains(k) || !isOpen(t, g, k, h[k]) }
            return !base[k].isNaN && onRails && window.contains(k) && isCovered(t, g, k, h[k])
        }
        return (h.map(Float.init), under, aside)
    }

    /// Half of a bus, and what it needs beside it; how wide a road is that has room for one only, and from how wide on for two.
    private static let half = 1.275, room = 0.2, single = 4.6, double = 6.0
    /// The most it is pulled from the engine's way, and over how many metres that much comes and goes.
    private static let most = 5.0, over = 30.0
    /// How much further off its deck it may come at a place for the sake of others, and how sharp a corner is that nothing goes round (the cosine, from one place to the next).
    private static let worse = 0.2, corner = 0.85

    /// How many metres to the right (to the left: below 0) of its way a bus drives, so that all of it is on its deck: ways and decks are of different maps, metres apart, and buses keep to the right of theirs
    /// (`TrackSide`). As little as it needs, but not on the side of those that come towards it; where there is room for one only, in the middle. Empty: nowhere.
    /// - Parameter decks: which of the places of `part` the height is of a deck at
    private static func pulls(_ t: RideTrack, _ g: RideGround, _ part: Range<Int>, _ sea: [Double],
                              _ decks: [Bool]) -> [Int8]
    {
        let n = part.count, lane = TrackSide.of(t.mode)?.right ?? 0, soft = 2, step = most / over * WayHeights.step
        // Between what and what all of it is on the deck; between what and what it is no further off it than on its way; and where its own half of the road begins.
        var need = Limits(n), bear = Limits(n), own = [Double](repeating: 0, count: n), i = 0
        while i < n {
            guard decks[i] else { i += 1; continue }
            var j = i, far = 0
            while j < n, decks[j] {
                if let r = g.road(t.places[part.lowerBound + j], t.toward[part.lowerBound + j], sea[j]) {
                    let wide = r.upperBound - r.lowerBound, middle = (r.lowerBound + r.upperBound) / 2,
                        side = half + room
                    (need.low[j], need.high[j]) = wide < single ? (middle, middle) : (
                        r.lowerBound + side,
                        r.upperBound - side
                    )
                    let off = max(0, r.lowerBound + half, half - r.upperBound) + worse
                    (bear.low[j], bear.high[j]) = (r.lowerBound + half - off, r.upperBound - half + off)
                    if abs(min(max(0, need.low[j]), need.high[j]) + lane) > most { far += 1; need.widen(j) }
                    else if need.low[j] > 0.05, wide >= double { own[j] = min(
                        middle + side,
                        most - lane
                    ) }
                }
                j += 1
            }
            // (further than that it is most likely another deck, which asks for nothing. A place or two are where a road goes over from one to the next)
            if far > soft { for k in i ..< j { need.widen(k); own[k] = 0 } }
            i = j
        }
        guard need.low.contains(where: { $0 > 0.05 }) || need.high.contains(where: { $0 < -0.05 }) else { return [] }
        var out = [Int8](repeating: 0, count: t.places.count), from = 0
        func isCorner(_ k: Int) -> Bool {
            simd_dot(
                simd_normalize(t.toward[part.lowerBound + k]),
                simd_normalize(t.toward[part.lowerBound + k - 1])
            ) < corner
        }
        while from < n {
            // Coming and going evenly, but not round a corner, where the right is another way.
            let to = (from + 1 ..< n).first(where: isCorner) ?? n, all = from ..< to
            func near(_ k: Int) -> ClosedRange<Int> {
                max(from, k - soft) ... min(to - 1, k + soft)
            }
            // (each holds for its neighbours too: the softening takes as much away)
            var held = need
            for k in all { (held.low[k], held.high[k]) = (need.low[near(k)].max()!, need.high[near(k)].min()!) }
            held.lead(all, step)
            bear.lead(all, step)
            for k in all.dropFirst() { own[k] = max(own[k], own[k - 1] - step) }
            for k in all.dropLast().reversed() { own[k] = max(own[k], own[k + 1] - step) }
            // Where the deck changes sooner than that, half way; and round the bends softly.
            let line = all.map { k in held.low[k] > held.high[k] ? (held.low[k] + held.high[k]) / 2 : min(
                max(own[k], held.low[k]),
                held.high[k]
            ) }
            for k in all {
                let some = line[near(k).lowerBound - from ... near(k).upperBound - from],
                    mean = some.reduce(0, +) / Double(some.count)
                out[part.lowerBound + k] = WayHeights.small(min(max(mean, bear.low[k]), bear.high[k]))
            }
            from = to
        }
        return out
    }
    /// Between what and what a bus is to be at each place, metres to the right.
    private struct Limits {
        var low: [Double], high: [Double]
        init(_ n: Int) {
            (low, high) = (
                [Double](repeating: -.infinity, count: n),
                [Double](repeating: .infinity, count: n)
            )
        }
        /// It may stay where it is, but not go the other way.
        mutating func widen(_ k: Int) {
            (low[k], high[k]) = (min(low[k], 0), max(high[k], 0))
        }
        /// So that it comes there from one place to the next.
        mutating func lead(_ all: Range<Int>, _ step: Double) {
            for k in all.dropFirst() { (low[k], high[k]) = (
                max(low[k], low[k - 1] - step),
                min(high[k], high[k - 1] + step)
            ) }
            for k in all.dropLast().reversed() { (low[k], high[k]) = (
                max(low[k], low[k + 1] - step),
                min(high[k], high[k + 1] + step)
            ) }
        }
    }

    /// How high each place of a part is by itself, as parts of vehicles are laid while their way is not known yet: on a station's rails, a deck, in a tunnel straight from portal to portal, else on the land; nil: not known.
    static func apart(
        _ t: RideTrack,
        _ g: RideGround,
        in part: Range<Int>,
        _ tunnels: RailTunnels?,
        _ deep: TunnelHeights?
    ) -> [Double?] {
        let onRails = RideTrack.runsOnRails(t.mode)
        var deep = deep
        func way(_ p: CLLocationCoordinate2D, _ toward: SIMD2<Double>) -> Double? {
            if onRails, let r = g.rails(p) { return r }
            var deck: (sea: Double, beside: Double)?
            g.decks(p, toward, t.mode) { h, beside in if beside < deck?.beside ?? .infinity { deck = (h, beside) } }
            return deck?.sea ?? g.land(p)?.sea
        }
        return part.map { k in
            let p = t.places[k]
            // (nil: the land at a far portal is not among what is here)
            if onRails,
               tunnels?
                   .isUnder(t.places[max(0, k - 2)], t.places[min(t.places.count - 1, k + 2)], t.mode) ==
                   true
            { return deep?.height(
                at: p,
                t.mode,
                version: 0,
                way: way
            ) }
            return way(p, t.toward[k])
        }
    }

    /// How far what is drawn at a place on a known track lies above the survey.
    private static func drawn(_ t: RideTrack, _ g: RideGround, _ i: Int, _ sea: Double) -> (Double, Double) {
        let kind = t.kinds[i], p = t.places[i]
        if kind.contains(.under) { return (0, 30) }
        if let r = g.rails(p), abs(r - sea) < 2.5 { return (r - sea, 30) }
        var deck: (up: Double, beside: Double)?
        g
            .decks(p, t.toward[i], t.mode) { h, beside in
                if abs(h - sea) < 2.5, beside < deck?.beside ?? .infinity { deck = (
                    h - sea,
                    beside
                ) }
            }
        if let deck { return (deck.up, 20) }
        // (a bridge that is not drawn, or a hall: the land is another thing's)
        if !kind.isDisjoint(with: [.bridge, .inside]) { return (0, 5) }
        // (a funicular lies on its own bed all the way, also over a street that no deck is drawn over, and climbs too steeply for land that is some metres off)
        if t.mode == .funicular { return (0, 5) }
        // (land above it is a cut or a portal the land knows nothing of. Land below it, for a long way, is what it is drawn on: the survey may know a newer dam; what is short counts little)
        guard let l = g.land(p), l.sea - sea < max(1.5, 2.5 * l.off), sea - l.sea < max(6, 2.5 * l.off) else { return (
            0,
            0.05
        ) }
        return (l.sea - sea, 1)
    }

    /// Whether the land that is drawn lies over a train, and nothing else that is drawn carries it there.
    private static func isCovered(_ t: RideTrack, _ g: RideGround, _ i: Int, _ h: Double) -> Bool {
        guard let l = g.land(t.places[i]), l.sea - h > max(3, 2.5 * l.off) else { return false }
        if let r = g.rails(t.places[i]), abs(r - h) < 1 { return false }
        return true
    }

    /// Whether a track that the survey has in a tunnel lies open in what is drawn: no train fits under land that is less than 3 m over its rails, as at a portal or in a cut. (Zürich Stadelhofen's track 3 is none of these: the drawn hill is 9 to 14 m over it.)
    private static func isOpen(_ t: RideTrack, _ g: RideGround, _ i: Int,
                               _ h: Double) -> Bool
    {
        g.land(t.places[i]).map { $0.off < 1.5 && $0.sea - h < 3 } ?? false
    }

    /// For how many places a street may be without its deck: 40 m. In less than that none comes down from a bridge and up to the next one.
    private static let gap = 8

    /// Without a survey: the land and the decks, as one line that takes the fewest steps. What goes under a bridge stays under it.
    private static func free(_ t: RideTrack, _ g: RideGround, _ part: Range<Int>,
                             _ onRails: Bool) -> (sea: [Double], isDeck: [Bool])
    {
        /// `held`: for how many places it has been without the deck it keeps the height of; nil: it lies on the land.
        struct State { var sea: Double, cost: Double, from: Int32, held: Int? }
        var states: [State] = [], ranges: [Range<Int>] = []
        let easy = steepest(t.mode) * WayHeights.step + 0.3
        for i in part {
            let from = ranges.last ?? 0 ..< 0, first = states.count
            func add(_ sea: Double, _ own: Double, held: Int? = nil) {
                var best = from.isEmpty ? own : .infinity, back: Int32 = -1
                for j in from {
                    let c = states[j].cost + own + 4 * max(0, abs(sea - states[j].sea) - easy); if c < best { (
                        best,
                        back
                    ) = (c, Int32(j)) }
                }
                states.append(State(sea: sea, cost: best, from: back, held: held))
            }
            var decks: [Double] = []
            // (a wide road's lanes lie metres beside its middle)
            g.decks(t.places[i], t.toward[i], t.mode) { h, beside in decks.append(h); add(
                h,
                min(0.6, beside * 0.06),
                held: 0
            ) }
            if let l = g.land(t.places[i]) { add(l.sea, decks.isEmpty ? 0 : 1.2) }
            // Where the drawn street leaves its deck for some metres it stays as high, also over a lower one. That costs more than the land, and more than to stay under a deck, so it is only for what comes to its own again: whoever goes down does so where the deck ends.
            for j in from { if let held = states[j].held, held < gap,
                               !decks.contains(where: { abs($0 - states[j].sea) <= easy })
                { states.append(State(
                    sea: states[j].sea,
                    cost: states[j].cost + 3,
                    from: Int32(j),
                    held: held + 1
                )) }
            }
            // (no land yet: what comes after does not hang on it)
            ranges.append(first ..< states.count)
        }
        var out = [Double](repeating: .nan, count: part.count), isDeck = [Bool](repeating: false, count: part.count),
            at: Int?
        for k in ranges.indices.reversed() where !ranges[k].isEmpty {
            // (no line ends without its deck: beyond its last one, where no land is known either, nothing is)
            guard let j = at ?? ranges[k].filter({ states[$0].held ?? 0 == 0 })
                .min(by: { states[$0].cost < states[$1].cost }) else { continue }
            (out[k], isDeck[k]) = (states[j].sea, states[j].held != nil)
            at = states[j].from < 0 ? nil : Int(states[j].from)
        }
        return (out, isDeck)
    }

    /// `solve`, but what lies far off from what is round it (the land over a portal, a wall, a hole the survey of the land has) counts less.
    private static func even(_ want: [Double], _ sure: [Double], _ stiff: Double) -> [Double] {
        var over = solve(want, sure, stiff)
        for _ in 0 ..< 3 { over = solve(
            want,
            sure.indices.map { sure[$0] < 5 ? sure[$0] * min(1, 0.4 / max(0.01, abs(want[$0] - over[$0]))) : sure[$0] },
            stiff
        ) }
        return over
    }

    /// The line that is nearest to what is wanted and bends the least: each height is pulled to its neighbours as `stiff` times as strongly as to a wanted one that is sure by 1.
    private static func solve(_ want: [Double], _ sure: [Double], _ stiff: Double) -> [Double] {
        let n = want.count
        guard n > 1 else { return want }
        var c = [Double](repeating: 0, count: n), d = c
        for i in 0 ..< n {
            let low = i > 0 ? stiff : 0, high = i < n - 1 ? stiff : 0,
                m = sure[i] + 1e-6 + low + high - low * (i > 0 ? c[i - 1] : 0)
            c[i] = high / m
            d[i] = (sure[i] * want[i] + low * (i > 0 ? d[i - 1] : 0)) / m
        }
        for i in stride(from: n - 2, through: 0, by: -1) { d[i] += c[i] * d[i + 1] }
        return d
    }

    /// The mean of so many heights on both sides, as many on one as on the other; what is not known stays so.
    private static func smooth(_ h: [Double], _ reach: Int) -> [Double] {
        h.indices.map { i in
            guard !h[i].isNaN else { return .nan }
            var r = 0
            while r < reach, i - r > 0, i + r < h.count - 1, !h[i - r - 1].isNaN, !h[i + r + 1].isNaN { r += 1 }
            return h[i - r ... i + r].reduce(0, +) / Double(2 * r + 1)
        }
    }
}
