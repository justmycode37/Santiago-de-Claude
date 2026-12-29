import CoreLocation
import Foundation
import simd

/// Lays a whole way on the surveyed tracks. The engine's ways are OpenStreetMap's tracks rounded to a metre: beside the rails the map draws, which are the survey's, by 30 cm mostly, by more than a metre
/// every 25 metres, and by up to some 30 m in tunnels. Here the way goes over the survey's own lines from one end to the other: from one to the next only where they lead on into each other. Where
/// there are none (abroad, a line newer than the survey) it stays the engine's, and comes over softly.
nonisolated extension TrackNet {
    /// Metres from one look to the next, and how far beside the way its track may lie: in a tunnel, where no aerial picture shows it, two maps are tens of metres apart.
    private static let look = (rail: 20.0, tram: 10.0), beside = 9.0, besideUnder = 45.0
    /// What it costs, at each look, to be on no track, and once to go over to one that does not lead on from the last. In the open the first is a little less than a track over 3 m aside costs (`aside`): that is
    /// another one, and where the survey lacks its own both directions would go on it, towards each other.
    private static let none = 3.9, noneUnder = 5.0, leap = 120.0, leapUnder = 250.0, aside = 4.0
    /// Metres of a way over which it comes from one line over to another that does not lead on from it; and how far from it at most the lines go that it is led over where it is on none itself.
    private static let soft = 60.0, astray = 60.0
    /// How much faster or slower than the engine has it a train may be seen to go.
    private static let hurry = 0.25

    /// A line gone through one way.
    struct Course: Hashable, Sendable { var line: Int32, isBack: Bool }
    private struct State {
        /// nil: on no track.
        var on: Course?
        /// Metres along the line, the way it is gone.
        var at = 0.0, left = 0.0, isUnder = false, cost: Double, from: Int32 = -1
        /// The lines in between, from the one it was on to this; nil: it came over from one that does not lead here.
        var via: [Course]? = []
    }

    /// The lines as far as they were asked for, measured, and what leads on from them.
    private final class Measured {
        /// A line's metres from its first point to each: from `from` on in `cum`.
        struct Line { var from: Int, count: Int, length: Double }
        /// A line that is reached beyond the end of another: metres from that end to its own beginning, over `via`.
        struct Lead { var to: Course, metres: Double, via: [Course], cost: Double }
        let net: TrackNet, zero: CLLocationCoordinate2D, most: Double
        private(set) var cum: [Double] = []
        private var lines: [Int32: Line] = [:], leads: [Course: [Lead]] = [:], last: (Int32, Line)?
        init(_ net: TrackNet, _ zero: CLLocationCoordinate2D, most: Double) {
            (self.net, self.zero, self.most) = (
                net,
                zero,
                most
            )
        }

        func line(_ l: Int32) -> Line {
            if let last, last.0 == l { return last.1 }
            if let hit = lines[l] { last = (l, hit); return hit }
            let p = net.tracks.points(of: l), from = cum.count
            // (by its own latitude: a way goes through half the country)
            let m = SIMD2(LiveGeo.kx(at: Double(p[p.startIndex].y) / 1e6), LiveGeo.mPerDeg) / 1e6
            var sum = 0.0
            cum.append(0)
            for (a, b) in zip(p, p.dropFirst()) {
                sum += simd_length(SIMD2(Double(b.x &- a.x), Double(b.y &- a.y)) * m); cum.append(sum)
            }
            let new = Line(from: from, count: p.count, length: sum)
            lines[l] = new
            last = (l, new)
            return new
        }

        /// The lines that lead on from the end of one within `most` metres.
        func on(from c: Course) -> [Lead] {
            if let hit = leads[c] { return hit }
            var out: [Lead] = []
            func look(_ c: Course, _ metres: Double, _ via: [Course], _ cost: Double) {
                for (next, slip) in net.after(c) where !via.contains(next) {
                    out.append(Lead(to: next, metres: metres, via: via, cost: cost + slip))
                    let l = line(next.line).length
                    if metres + l < most, via.count < 6 { look(next, metres + l, via + [next], cost + slip) }
                }
            }
            look(c, 0, [], 0)
            leads[c] = out
            return out
        }

        /// A place on a line, metres along it the way it is gone.
        func place(_ c: Course, _ at: Double) -> CLLocationCoordinate2D {
            let l = line(c.line), p = net.tracks.points(of: c.line), d = c.isBack ? l.length - at : at
            var low = 1, up = l.count - 1
            while low < up { let i = (low + up) / 2; if cum[l.from + i] < d { low = i + 1 } else { up = i } }
            let from = cum[l.from + low - 1], long = cum[l.from + low] - from, t = long > 0 ? min(
                1,
                max(0, (d - from) / long)
            ) : 0, a = p[p.startIndex + low - 1], b = p[p.startIndex + low]
            return CLLocationCoordinate2D(
                latitude: (Double(a.y) + Double(b.y &- a.y) * t) / 1e6,
                longitude: (Double(a.x) + Double(b.x &- a.x) * t) / 1e6
            )
        }
        /// Its points between two places on it, the way it is gone, and how far along they are.
        func points(_ c: Course, _ from: Double, _ to: Double, _ body: (CLLocationCoordinate2D, Double) -> Void) {
            let l = line(c.line), p = net.tracks.points(of: c.line)
            var low = 0, up = l.count
            let least = c.isBack ? l.length - to : from, most = c.isBack ? l.length - from : to
            while low < up { let i = (low + up) / 2; if cum[l.from + i] < least { low = i + 1 } else { up = i } }
            var end = low
            while end < l.count, cum[l.from + end] <= most { end += 1 }
            for i in low ..<
                end
            { let k = c.isBack ? end - 1 - (i - low) : i, q = p[p.startIndex + k], d = cum[l.from + k]; body(
                CLLocationCoordinate2D(latitude: Double(q.y) / 1e6, longitude: Double(q.x) / 1e6),
                c.isBack ? l.length - d : d
            ) }
        }
    }

    /// The way on the tracks, measured as it was: each place is as far along as before. nil: none of it is on a track.
    /// - Parameter from: where the way before it ended: it goes on from there, if a track there leads on
    func match(_ way: LiveLine, _ mode: Kante_V1_Mode, from start: CLLocationCoordinate2D? = nil) -> LiveLine? {
        let isTram = mode == .tram, isFunicular = mode == .funicular
        let length = way.lengthKm * 1000
        guard way.points.count > 1, length > 1, length < 500_000 else { return nil }
        let n = max(1, Int((length / (isTram ? Self.look.tram : Self.look.rail)).rounded(.up))),
            step = length / Double(n)
        let long = step * 2.5, measured = Measured(self, way.points[0], most: long)
        var states: [State] = [], ranges: [Range<Int>] = [], places: [CLLocationCoordinate2D] = []
        states.reserveCapacity(n * 3)
        places.reserveCapacity(n + 1)
        var k = 1
        for i in 0 ... n {
            let km = min(length, Double(i) * step) / 1000
            while k < way.points.count - 1, way.cum[k] < km { k += 1 }
            let a = way.points[k - 1], b = way.points[k], l = way.cum[k] - way.cum[k - 1], t = l > 0 ? min(
                1,
                max(0, (km - way.cum[k - 1]) / l)
            ) : 0
            places.append(CLLocationCoordinate2D(
                latitude: a.latitude + (b.latitude - a.latitude) * t,
                longitude: a.longitude + (b.longitude - a.longitude) * t
            ))
        }
        for i in 0 ... n {
            let a = LiveGeo.xy(places[min(n, i + 1)], from: places[max(0, i - 1)]), toward = SIMD2(a.x, a.y) / max(
                0.01,
                hypot(a.x, a.y)
            )
            let last = ranges.last ?? 0 ..< 0, first = states.count, wasUnder = last.contains { states[$0].isUnder }
            var near = tracks.places(near: places[i], room: Self.beside)
            if near
                .isEmpty ||
                wasUnder
            { near += tracks.places(near: places[i], room: Self.besideUnder).filter { p in
                tracks.kind(of: p.line).contains(.under) && !near.contains { $0.line == p.line }
            } }
            let cheapest = last.min { states[$0].cost < states[$1].cost }
            for p in near {
                let along = simd_dot(p.toward, toward), kind = tracks.kind(of: p.line), isUnder = kind.contains(.under)
                // (some that the timetable calls funiculars are rack railways, as the Dolderbahn)
                guard abs(along) > 0.85,
                      isFunicular ? !kind.isDisjoint(with: [.funicular, .rack]) : !kind.contains(.funicular)
                else { continue }
                let c = Course(line: p.line, isBack: along < 0), l = measured.line(p.line),
                    from = measured.cum[l.from + p.point],
                    at = from + (measured.cum[l.from + p.point + 1] - from) * p.t,
                    own = c.isBack ? l.length - at : at
                // (beyond an end of it the way is on the next one)
                if at <= 0 || at >= l.length, case let e = LiveGeo.xy(places[i], from: place(p)), abs(simd_dot(
                    SIMD2(e.x, e.y),
                    p.toward
                )) > max(3, p.away * 0.3) { continue }
                let d = p.away / (isUnder ? 6 : 1.5), scale = step / 10
                let cost =
                    (min(isUnder ? 0.25 : Self.aside, d * d * (isUnder ? 0.25 : 1)) + (1 - abs(along)) * 10 +
                        (kind.contains(.tram) == isTram ? 0 : 0.1)) * scale
                var best = State(
                    on: c,
                    at: own,
                    left: l.length - own,
                    isUnder: isUnder,
                    cost: last
                        .isEmpty ? cost + (start.map { LiveGeo.distM($0, place(p)) < 0.5 } ?? true ? 0 : 1000) :
                        .infinity
                )
                for j in last {
                    let s = states[j]
                    guard let was = s.on, s.cost + cost < best.cost else { continue }
                    if was == c, case let gone = own - s.at, gone > -3, gone < long { (
                        best.at,
                        best.left,
                        best.cost,
                        best.from,
                        best.via
                    ) = (max(own, s.at), l.length - max(own, s.at), s.cost + cost, Int32(j), []) }
                    // (over the points at its end)
                    guard s.left + own < long else { continue }
                    for o in measured.on(from: was)
                        where o.to == c && s.left + o.metres + own < long && s.cost + cost + o.cost + 0.05 < best.cost
                    {
                        (best.at, best.left, best.cost, best.from, best.via) = (
                            own,
                            l.length - own,
                            s.cost + cost + o.cost + 0.05,
                            Int32(j),
                            o.via
                        )
                    }
                }
                if let j = cheapest, case let sum = states[j].cost + cost + (isUnder ? Self.leapUnder : Self.leap),
                   sum < best.cost
                {
                    (best.at, best.left, best.cost, best.from, best.via) = (own, l.length - own, sum, Int32(j), nil)
                }
                states.append(best)
            }
            // (where a tunnel is near, two maps may be far apart, and the way is on its track all the same)
            let none = (near.contains { tracks.kind(of: $0.line).contains(.under) } ? Self.noneUnder : Self.none) *
                step / 10
            var out = State(on: nil, cost: none + (start == nil ? 0 : 1000))
            if let j = cheapest { (out.cost, out.from) = (states[j].cost + none, Int32(j)) }
            states.append(out)
            ranges.append(first ..< states.count)
        }
        guard var at = ranges[n].min(by: { states[$0].cost < states[$1].cost }) else { return nil }
        var chosen: [State] = []
        while true { chosen.append(states[at]); if states[at].from < 0 { break }; at = Int(states[at].from) }
        chosen.reverse()
        guard chosen.count == n + 1, chosen.contains(where: { $0.on != nil }) else { return nil }
        return draw(way, bridged(chosen, places, step, measured), places, step, measured)
    }

    /// Where the way is on no track for a while, but the ones before and after it lead on into each other and are as long: it only has a corner cut off there, or is an older survey's. It goes on by them.
    /// - Returns: what is left, each with the number of its look.
    private func bridged(_ all: [State], _ places: [CLLocationCoordinate2D], _ step: Double, _ measured: Measured) -> [(
        look: Int,
        state: State
    )] {
        var out: [(look: Int, state: State)] = []
        out.reserveCapacity(all.count)
        for (i, s) in all.enumerated() {
            guard let to = s.on, s.via == nil, let a = out.last(where: { $0.state.on != nil }), let from = a.state.on,
                  i - a.look > 1, case let gone = Double(i - a.look) * step, gone < 3000
            else { out.append((
                i,
                s
            )); continue }
            var best: [Course]?, near = gone * 0.08 + 20, looked = 0
            func look(_ c: Course, _ metres: Double, _ via: [Course]) {
                // (never far from the way, nor through all of a station)
                let on = Int((metres / step).rounded()) + a.look
                guard looked < 300, on < places.count, LiveGeo.distM(
                    measured.place(c, measured.line(c.line).length),
                    places[on]
                ) < Self.astray else { return }
                looked += 1
                for (next, _) in after(c) where !via.contains(next) {
                    if next == to, abs(metres + s.at - gone) < near { (best, near) = (via, abs(metres + s.at - gone)) }
                    let l = measured.line(next.line).length
                    if metres + l < gone * 1.08 + 20, via.count < 12 { look(next, metres + l, via + [next]) }
                }
            }
            if from == to, abs(s.at - a.state.at - gone) < near { best = [] } else { look(from, a.state.left, []) }
            guard let best else { out.append((i, s)); continue }
            while let last = out.last, last.look > a.look { out.removeLast() }
            var new = s
            new.via = best
            out.append((i, new))
        }
        return out
    }

    /// Where the survey goes round a corner that the engine cuts off, a few metres of the one stand for many of the other, and a train would go through it in a hurry (1.6 times as fast in the tunnel before Klosters): there it goes
    /// evenly over 150 m before and after it. Everywhere else each place is as far along as it was.
    private func even(_ km: inout [Double], _ points: [CLLocationCoordinate2D], _ step: Double) {
        guard points.count > 2, let first = km.first, let last = km.last, last > first else { return }
        let own = LiveGeo.cumKm(points), n = max(1, Int(((last - first) * 1000 / step).rounded())), far = max(
            1,
            Int((150 / step).rounded())
        )
        var k = 1, at: [Double] = []
        for i in 0 ... n {
            let x = first + (last - first) * Double(i) / Double(n)
            while k < km.count - 1, km[k] < x { k += 1 }
            at.append(own[k - 1] + (own[k] - own[k - 1]) * min(
                1,
                max(0, (x - km[k - 1]) / max(1e-9, km[k] - km[k - 1]))
            ))
        }
        var parts: [ClosedRange<Double>] = []
        for i in 0 ..< n where abs((at[i + 1] - at[i]) * 1000 / step - 1) > Self.hurry {
            let a = at[max(0, i - far)], b = at[min(n, i + 1 + far)]
            if let l = parts.last,
               l.upperBound >= a { parts[parts.count - 1] = l.lowerBound ... b } else { parts.append(a ... b) }
        }
        for part in parts {
            // (its ends stay as far along as they are, all between them goes by its length)
            let ends = [part.lowerBound, part.upperBound].map { s -> Double in
                let k = max(1, own.firstIndex { $0 >= s } ?? own.count - 1), l = own[k] - own[k - 1]
                return km[k - 1] + (km[k] - km[k - 1]) * (l > 0 ? min(1, max(0, (s - own[k - 1]) / l)) : 0)
            }
            for k in km.indices where own[k] > part.lowerBound && own[k] < part.upperBound {
                km[k] = ends[0] + (ends[1] - ends[0]) * (own[k] - part.lowerBound) / (part.upperBound - part.lowerBound)
            }
        }
    }

    /// What was chosen as one line.
    private func draw(
        _ way: LiveLine,
        _ all: [(look: Int, state: State)],
        _ places: [CLLocationCoordinate2D],
        _ step: Double,
        _ measured: Measured
    ) -> LiveLine {
        /// A part of it on one line of tracks, or on none.
        struct Run { var points: [CLLocationCoordinate2D] = [], km: [Double] = [], isTrack: Bool }
        var runs: [Run] = []
        func km(_ i: Int) -> Double {
            min(way.lengthKm, Double(i) * step / 1000)
        }
        func add(_ p: CLLocationCoordinate2D, _ at: Double) {
            guard let last = runs[runs.count - 1].km.last,
                  at <= last + 1e-6
            else { runs[runs.count - 1].points.append(p); runs[runs.count - 1].km.append(at); return }
        }
        /// The points of a line between two places on it, which is part of what was gone between the looks at `a` and `b`: `gone` metres of `whole` before it.
        func pass(_ c: Course, _ from: Double, _ to: Double, gone: Double, whole: Double, _ a: Double, _ b: Double) {
            measured.points(c, from, to) { p, at in add(
                p,
                a + (b - a) * min(1, max(0, (gone + at - from) / max(0.01, whole)))
            ) }
        }
        var own = 0
        for (n, (i, s)) in all.enumerated() {
            let was = n > 0 ? all[n - 1] : nil
            guard let c = s.on else {
                if let was, was.state.on == nil {
                    // (the engine's way with all of its points)
                    while own < way.points.count, way.cum[own] < km(i) { if way.cum[own] > km(was.look) { add(
                        way.points[own],
                        way.cum[own]
                    ) }; own += 1 }
                } else { runs.append(Run(isTrack: false)) }
                add(places[i], km(i))
                continue
            }
            guard let was, let from = was.state.on, let via = s.via else {
                runs.append(Run(isTrack: true))
                add(measured.place(c, s.at), km(i))
                continue
            }
            let a = km(was.look), b = km(i)
            if from == c, via.isEmpty, s.at >= was.state.at { pass(
                c,
                was.state.at,
                s.at,
                gone: 0,
                whole: s.at - was.state.at,
                a,
                b
            ) } else {
                let left = was.state.left, between = via.map { measured.line($0.line).length },
                    whole = left + between.reduce(
                        0,
                        +
                    ) + s.at
                pass(from, was.state.at, was.state.at + left, gone: 0, whole: whole, a, b)
                var gone = left
                for (v, l) in zip(via, between) { pass(v, 0, l, gone: gone, whole: whole, a, b); gone += l }
                pass(c, 0, s.at, gone: gone, whole: whole, a, b)
            }
            // (its last place, and now and then one: a long straight line has no points of its own)
            if n == all.count - 1 || all[n + 1].state.on == nil || all[n + 1].state.via == nil || i % 10 == 0 { add(
                measured.place(c, s.at),
                b
            ) }
        }
        for r in runs.indices where runs[r].isTrack { even(&runs[r].km, runs[r].points, step) }
        // From one part to the next softly: what is on no track comes over, of two tracks both do.
        for r in runs.indices.dropLast() {
            guard let p = runs[r].points.last, let q = runs[r + 1].points.first else { continue }
            let i = Int((runs[r + 1].km[0] * 1000 / step).rounded()), own = LiveGeo.xy(
                places[min(places.count - 1, i)],
                from: places[max(0, i - 1)]
            ), v = LiveGeo.xy(q, from: p), off = SIMD2(v.x - own.x, v.y - own.y)
            guard simd_length(off) > 0.05 else { continue }
            let share = runs[r].isTrack == runs[r + 1].isTrack ? 0.5 : runs[r].isTrack ? 0 : 1, long = max(
                Self.soft,
                simd_length(off) * 10
            )
            func bend(_ run: inout Run, _ by: SIMD2<Double>, atEnd: Bool) {
                guard simd_length(by) > 0.01, let a = run.km.first, let b = run.km.last, b > a else { return }
                let far = min(long / 1000, (b - a) * (run.isTrack ? 1 : 0.5)), line = LiveLine(
                    run.points,
                    cum: run.km.map { $0 - a }
                )
                let marks = Set(run.km + (0 ... 12)
                    .map { atEnd ? b - far * Double($0) / 12 : a + far * Double($0) / 12 }).sorted()
                run.points = marks.map { m in
                    let x = max(0, 1 - (atEnd ? b - m : m - a) / far), k = x * x * (3 - 2 * x)
                    return LiveGeo.offset(
                        LiveGeo.pointAt(line.points, line.cum, km: m - a),
                        east: by.x * k,
                        north: by.y * k
                    )
                }
                run.km = marks
            }
            bend(&runs[r], off * share, atEnd: true)
            bend(&runs[r + 1], -off * (1 - share), atEnd: false)
        }
        return LiveLine(runs.flatMap(\.points), cum: runs.flatMap(\.km))
    }
}
