import CoreLocation
import Foundation

/// Where the traveller is on a line: which share of its length on the map lies behind them, and metres they are beyond its end (below 0: still before its start).
nonisolated struct LinePassed: Equatable, Sendable {
    var share: Double, over = 0.0
    static let all = LinePassed(share: 1, over: 1e7), none = LinePassed(share: 0, over: -1e7)
}

/// How far the traveller has come on the journey's lines, as it is seen in this very frame: where their dot is, wherever it glides or is carried; where that is beside the way, or there is none, where
/// the journey has them, evenly from one of its steps to the next. Whoever draws the lines asks in each frame: the pale part ends at the dot, and nothing of the line is made anew for it.
final class JourneyLead {
    typealias Progress = JourneyMapParts.Progress

    /// Where the dot is seen this moment.
    var dot: () -> CLLocationCoordinate2D? = { nil }
    /// Reduce Motion: nothing glides by itself. (Where the dot goes, the line goes.)
    var isCalm: () -> Bool = { false }
    /// Whoever draws the lines hears of it: they have gone on by enough to be seen.
    var went: (Progress) -> Void = { _ in }

    private var lines: [JourneyMapParts.Line] = [], lengths: [Int: Double] = [:]
    private var target: Progress?, from = 0.0, began = -Double.infinity
    /// What was seen last, and how far off what is known now it still is.
    private var seen: Progress?, seenAt = -Double.infinity, known = 0.0, isOnDot = false
    private var gap = 0.0, gapBegan = -Double.infinity
    /// Where the dot last was on the way, when, and where the journey had them then.
    private var on: (at: Progress, had: Double, time: Double)?

    /// Seconds from one word of the journey to the next, and those another place takes to come in.
    static let glide = 1.0, settle = 0.6
    /// Metres beside a ride's way and a walk's at which the dot is still on it, and how far from where the journey has them, km.
    private static let beside = (ride: 60.0, walk: 30.0), reach = (ride: 3.0, walk: 0.4)
    /// What a metre along the way from where they must be weighs beside one of distance: in a spiral the way comes by the same place twice, and the nearest piece may be the other time round.
    private static let astray = 0.1
    /// Kilometres a second nobody goes faster than.
    private static let fastest = 0.06
    /// Metres in one frame that are another place, and not the way there.
    private static let leap = 60.0

    func show(_ new: [JourneyMapParts.Line]) {
        lines = new
        lengths = new.reduce(into: [:]) { $0[$1.step] = max($0[$1.step] ?? 0, $1.from + ($1.measure.cum.last ?? 0)) }
    }

    /// The journey has them there.
    func go(to p: Progress?, now: Double) {
        guard p != target else { return }
        if let p, let was = target, was.step == p.step,
           abs(p.km - was.km) < 1 { from = glided(now)?.km ?? p.km } else { from = p?.km ?? 0 }
        (target, began) = (p, now)
        if p == nil { (seen, gap, on) = (nil, 0, nil) }
    }

    private func glided(_ now: Double) -> Progress? {
        target.map { t in Progress(
            step: t.step,
            km: isCalm() ? t.km : from + (t.km - from) * min(1, max(0, (now - began) / Self.glide))
        ) }
    }

    /// Where they are now. The same all through a frame, however many ask.
    func at(_ now: Double) -> Progress? {
        guard let g = glided(now) else { return nil }
        if now == seenAt, let seen { return seen }
        let place = dot().flatMap { spot($0, g, now, within: nil)?.km }, km = place ?? g.km
        if let was = seen, was.step == g.step, !isCalm() {
            // (the dot comes back to the way, leaves it, or is elsewhere at once: the line goes there softly)
            if isOnDot != (place != nil) || abs(km - known) * 1000 > Self.leap { (gap, gapBegan) = (was.km - km, now) }
        } else { gap = 0 }
        let t = min(1, max(0, (now - gapBegan) / Self.settle))
        (known, isOnDot, seenAt) = (km, place != nil, now)
        if let place { on = (Progress(step: g.step, km: place), g.km, now) }
        let new = Progress(step: g.step, km: km + gap * (1 - t * t * (3 - 2 * t)))
        seen = new
        return new
    }

    /// It goes on by itself, whether the dot does or not.
    func isMoving(_ now: Double) -> Bool {
        target != nil && !isCalm() &&
            (now - began < Self.glide || gap != 0 && now - gapBegan < Self.settle)
    }

    /// About how far they must be: where they last were, and by as much on as the journey has them go since; without that where the journey has them.
    private func expected(_ g: Progress, _ now: Double) -> Double {
        guard let on, on.at.step == g.step else { return g.km }
        return on.at.km + min(max(0, g.km - on.had), max(0, now - on.time) * Self.fastest)
    }

    /// A place of one of the lines: after its point `point`, `part` of the way to the next one.
    struct Spot { var line: JourneyMapParts.Line, point: Int, part: Double, km: Double, metres: Double
        var at: CLLocationCoordinate2D {
            let a = line.coordinates[point], b = line.coordinates[point + 1]
            return CLLocationCoordinate2D(
                latitude: a.latitude + (b.latitude - a.latitude) * part,
                longitude: a.longitude + (b.longitude - a.longitude) * part
            )
        }
        /// Where the line goes there, metres east and north.
        var toward: SIMD2<Double> { LocalFrame(line.coordinates[point]).metres(line.coordinates[point + 1]) }
    }
    /// Where on the journey's way a place is, near where the journey has them; nil: it is beside it.
    func spot(_ c: CLLocationCoordinate2D, now: Double, within metres: Double) -> Spot? {
        glided(now).flatMap { spot(
            c,
            $0,
            now,
            within: metres
        ) }
    }

    private func spot(_ c: CLLocationCoordinate2D, _ g: Progress, _ now: Double, within metres: Double?) -> Spot? {
        var best: Spot?, least = Double.infinity
        let there = expected(g, now)
        for l in lines where l.step == g.step && l.kind != .covered {
            let isRide = l.kind == .ride, reach = isRide ? Self.reach.ride : Self.reach.walk, cum = l.measure.cum,
                room = metres ?? (isRide ? Self.beside.ride : Self.beside.walk)
            guard cum.count == l.coordinates.count, cum.count > 1, g.km + reach > l.from,
                  g.km - reach < l.from + cum[cum.count - 1] else { continue }
            func at(_ j: Int) -> Spot {
                let (d, t) = LiveGeo.project(c, onSegment: l.coordinates[j - 1], l.coordinates[j])
                return Spot(
                    line: l,
                    point: j - 1,
                    part: t,
                    km: l.from + cum[j - 1] + (cum[j] - cum[j - 1]) * t,
                    metres: d
                )
            }
            var j = max(1, LiveGeo.segAt(cum, max(0, g.km - reach - l.from))), found: Int?
            while j < cum.count, cum[j - 1] <= g.km + reach - l.from {
                let s = at(j)
                if s.metres < room, case let cost = s.metres + abs(s.km - there) * 1000 * Self.astray, cost < least { (
                    least,
                    best,
                    found
                ) = (cost, s, j) }
                j += 1
            }
            // (which time round that says; where on it they are only the distance does. It pulls no further than this: at a terminus the way back is the next piece)
            guard let found, let first = best else { continue }
            for way in [1, -1] {
                var j = found + way
                while j > 0, j < cum.count, case let s = at(j), s.metres < best!.metres,
                      abs(s.km - first.km) * 1000 <= Self.beside.ride * Self.astray * 2
                { (
                    best,
                    j
                ) = (s, j + way) }
            }
        }
        return best
    }

    /// The same for one of its lines.
    func passed(_ l: JourneyMapParts.Line, now: Double) -> LinePassed? {
        at(now).map { Self.passed(l, $0, lengths) }
    }

    static func passed(_ l: JourneyMapParts.Line, _ p: Progress, _ lengths: [Int: Double]) -> LinePassed {
        let long = l.measure.cum.last ?? 0
        // (from one step to the next the soft part goes over both)
        let km = switch p.step - l.step {
        case 0: p.km - l.from
        case 1: (lengths[l.step] ?? 0) + p.km - l.from
        case -1: p.km - (lengths[p.step] ?? 0) - l.from
        default: p.step > l.step ? Double.infinity : -.infinity
        }
        if km == .infinity { return .all }
        if km == -.infinity { return .none }
        return km <= 0 ? LinePassed(share: 0, over: km * 1000) : km >= long ? LinePassed(
            share: 1,
            over: (km - long) * 1000
        ) : LinePassed(share: l.measure.share(atKm: km))
    }
}

/// What a line of the map asks in each frame.
struct MapPassed: Equatable {
    let lead: JourneyLead, line: JourneyMapParts.Line
    /// How strong it is behind the traveller.
    var pale = JourneyMapParts.pale
    func now(_ time: Double) -> LinePassed? {
        lead.passed(line, now: time)
    }
    // (how far it says they are is not what it is)
    static func == (a: Self,
                    b: Self) -> Bool
    {
        a.lead === b.lead && a.line.id == b.line.id && a.line.from == b.line.from && a.pale == b
            .pale
    }
}
