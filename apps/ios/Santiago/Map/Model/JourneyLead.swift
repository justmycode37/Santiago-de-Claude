import CoreLocation
import Foundation

/// How far the traveller has come on the journey's lines, as it is seen in this very frame: where their dot is, wherever it glides or is carried; where that is beside the way, or there is none, where
/// the journey has them, evenly from one of its steps to the next. The map asks in each frame: the pale part ends at the dot, and nothing of the line is made anew for it.
final class JourneyLead {
    typealias Progress = JourneyMapParts.Progress

    /// Where the dot is seen this moment.
    var dot: () -> CLLocationCoordinate2D? = { nil }
    /// Reduce Motion: nothing glides by itself. (Where the dot goes, the line goes.)
    var isCalm: () -> Bool = { false }
    /// Whoever draws the lines hears of it: they have gone on by enough to be seen.
    var went: (Progress) -> Void = { _ in }

    private var lines: [JourneyMapParts.Line] = []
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
        let place = dot().flatMap { spot($0, g, now)?.km }, km = place ?? g.km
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

    /// A place of the journey's way, and how many metres beside it one is.
    private struct Spot { var km: Double, metres: Double }
    /// Where on the journey's way a place is, near where the journey has them; nil: it is beside it.
    private func spot(_ c: CLLocationCoordinate2D, _ g: Progress, _ now: Double) -> Spot? {
        var best: Spot?, least = Double.infinity
        let there = expected(g, now)
        for l in lines where l.step == g.step {
            let isRide = l.kind == .ride, reach = isRide ? Self.reach.ride : Self.reach.walk, cum = l.measure.cum,
                room = isRide ? Self.beside.ride : Self.beside.walk
            guard cum.count == l.coordinates.count, cum.count > 1, g.km + reach > l.from,
                  g.km - reach < l.from + cum[cum.count - 1] else { continue }
            func at(_ j: Int) -> Spot {
                let (d, t) = LiveGeo.project(c, onSegment: l.coordinates[j - 1], l.coordinates[j])
                return Spot(km: l.from + cum[j - 1] + (cum[j] - cum[j - 1]) * t, metres: d)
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
}
