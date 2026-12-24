import CoreLocation
import Foundation

/// Where you are along a hike: GPS fixes matched to a trail that may pass one place twice, be walked either way or joined midway
/// (`follow` of src/extensions/hiking/progress.ts).
nonisolated struct HikeWalk: Sendable {
    enum Way: Double, Sendable, CaseIterable { case toEnd = 1, toStart = -1 }

    /// A place you may be at, and the way you may be going; `cost`: how badly it fits the fixes so far.
    private struct Place { var km: Double, way: Way, cost: Double }
    private var places: [Place]
    /// The way you go; nil: not known yet.
    private var way: Way?
    /// The last fix matched to the trail.
    private(set) var matched: (at: CLLocationCoordinate2D, time: Double)
    /// When the last fix on the trail was (ms), and the last one of all.
    private(set) var time: Double
    private(set) var seen: Double
    /// Now off the trail: metres to where you left it.
    private(set) var offM: Double?
    /// ... and milliseconds of it without GPS: you may have been elsewhere since.
    private(set) var unseenMs = 0.0

    /// Rougher fixes say nothing (m).
    static let maxAccuracyM = 60.0
    private static let unseenLimitMs = 90_000.0, wobbleM = 30.0
    // What a place costs: started afresh, at the start but going the other way, the same elsewhere, not at the start, turning round; and what it takes to be sure.
    private static let afresh = 8.0, fromStart = 4.0, otherWay = 2.0, notStart = 5.0, turn = 6.0, sure = 3.0, prune = 16.0
    private static let backKm = 0.02, fastKm = 0.05, walkKmS = 0.0025, endKm = 0.05, sameKm = 0.15, loopM = 100.0

    /// How far you are.
    struct Progress: Hashable, Sendable {
        /// Along the trail, and still to go (km).
        var km: Double, left: Double
        var way: Way
        var hasArrived: Bool
    }

    // MARK: One more fix

    /// The walk after one more fix; nil while you have not been on the trail.
    static func after(_ walk: HikeWalk?, _ fix: LiveFix, on line: LiveLine) -> HikeWalk? {
        guard fix.accuracy <= maxAccuracyM, walk.map({ fix.time > $0.seen }) ?? true else { return walk }
        let gap = walk.map { fix.time - $0.seen } ?? 0
        // (a rest: fixes that only wobble would add up to a way walked; not when back at the same place after a time unseen)
        if var walk, walk.offM == nil, gap <= unseenLimitMs, LiveGeo.distM(walk.matched.at, fix.coordinate) < min(fix.accuracy, wobbleM) {
            (walk.time, walk.seen) = (fix.time, fix.time)
            return walk
        }
        var found = nearby(line, fix.coordinate, within: max(40, fix.accuracy + 25))
        guard !found.isEmpty else {
            guard var walk else { return nil }
            walk.offM = cheapest(walk.places).flatMap { line.point(atKm: $0.km) }.map { LiveGeo.distM(fix.coordinate, $0) }
            walk.seen = fix.time
            if gap > unseenLimitMs { walk.unseenMs += gap }
            return walk
        }
        let whole = line.lengthKm
        joinEnds(of: line, &found)
        let dt = walk.map { (fix.time - $0.matched.time) / 1000 } ?? 0
        let atStart = found.contains { $0.km < endKm }, isLoop = atStart && !isThereAndBack(line)
        // As far as you may have come: on foot while unseen, and off the trail (seen) not much farther than straight across.
        var reach = 0.03 + fix.accuracy / 1000
        if let walk { reach += walkKmS * (walk.unseenMs + gap) / 1000 + (walk.offM == nil ? 0 : LiveGeo.distM(walk.matched.at, fix.coordinate) / 500) }
        let places = found.flatMap { f in Way.allCases.map { way -> Place in
            // Afresh: at the start rather than at the end of a loop (unless about to walk it the other way), and rather towards the end, unless you are standing at it.
            let back = way == .toStart && whole - f.km < 2 * endKm
            var cost = walk == nil ? 0 : afresh
            if way == .toStart, !back || atStart { cost += f.km < endKm ? fromStart : otherWay }
            if atStart, f.km >= endKm, !(back && isLoop) { cost += notStart }
            for p in walk?.places ?? [] {
                let moved = f.km - p.km, tooFast = max(0, abs(moved) - reach) / fastKm
                cost = min(cost, p.cost + (p.way == way || left(line, p) < endKm ? 0 : turn) + max(0, -moved * way.rawValue) / max(backKm, fix.accuracy / 1000) + tooFast)
            }
            // (fixes a second apart are off by the same: they count together as one; no single one is enough to be sure)
            return Place(km: f.km, way: way, cost: cost + (walk == nil ? 1 : min(1, dt / 10)) * min(2, pow(f.d / max(10, fix.accuracy), 2) / 2))
        } }
        let least = places.map(\.cost).min() ?? 0
        let kept = places.map { Place(km: $0.km, way: $0.way, cost: $0.cost - least) }.filter { $0.cost < prune }
        return HikeWalk(places: kept, way: way(of: kept, after: walk, on: line), matched: (fix.coordinate, fix.time), time: fix.time, seen: fix.time)
    }

    /// The way you go: once clear, and then until the other way is clearer still; not carried over to another part of the trail, nor back from its end.
    private static func way(of kept: [Place], after walk: HikeWalk?, on line: LiveLine) -> Way? {
        let lead = (cheapest(kept, .toStart)?.cost ?? prune) - (cheapest(kept, .toEnd)?.cost ?? prune)
        let was = walk?.way.flatMap { way in walk.flatMap { cheapest($0.places, way) } }, now = was.flatMap { cheapest(kept, $0.way) }
        var hasTurned = false
        if let was, let now { hasTurned = left(line, was) < 2 * endKm && left(line, now) >= 2 * endKm } // (back from the end)
        let isAgainst = !hasTurned && (walk?.way?.rawValue ?? 0) * lead < 0
        if abs(lead) >= (isAgainst ? 2 * sure : sure) { return lead > 0 ? .toEnd : .toStart }
        if let was, let now, abs(now.km - was.km) < sameKm, !hasTurned { return was.way }
        guard let top = cheapest(kept) else { return nil }
        return kept.allSatisfy { $0.cost >= sure || hasSameLeft(line, $0, top) } ? top.way : nil
    }

    /// How far you are; nil while the fixes fit places with different ways left.
    func progress(on line: LiveLine) -> Progress? {
        guard let best = way.flatMap({ Self.cheapest(places, $0) }) else { return nil }
        guard places.allSatisfy({ $0.cost >= Self.sure || abs($0.km - best.km) < Self.sameKm || Self.hasSameLeft(line, $0, best) }) else { return nil }
        let left = Self.left(line, best)
        return Progress(km: best.km, left: left, way: best.way, hasArrived: left < Self.endKm)
    }

    // MARK: The trail

    private typealias Near = (km: Double, d: Double)

    /// The places within `tolerance` metres where the trail comes nearest: one for each time it passes, also between the legs of a zigzag.
    private static func nearby(_ line: LiveLine, _ p: CLLocationCoordinate2D, within tolerance: Double) -> [Near] {
        var out: [Near] = [], isOpen = false, peak = 0.0
        for (j, (a, b)) in zip(line.points, line.points.dropFirst()).enumerated() {
            peak = max(peak, LiveGeo.distM(p, a))
            let (d, t) = LiveGeo.project(p, onSegment: a, b)
            guard d <= tolerance else { isOpen = false; continue }
            let at = (km: line.cum[j] + t * (line.cum[j + 1] - line.cum[j]), d: d)
            if !isOpen || peak > tolerance || peak - max(out[out.count - 1].d, d) > 1 {
                out.append(at)
                (isOpen, peak) = (true, d)
            } else if d < out[out.count - 1].d {
                out[out.count - 1] = at
                peak = d
            }
        }
        return out
    }

    /// A loop may end some metres from its start: at one of them you may as well be at the other.
    private static func joinEnds(of line: LiveLine, _ found: inout [Near]) {
        guard let a = line.points.first, let b = line.points.last, LiveGeo.distM(a, b) < loopM else { return }
        let whole = line.lengthKm, first = found.firstIndex { $0.km < endKm }, last = found.firstIndex { whole - $0.km < endKm }
        switch (first, last) {
        case (let i?, nil): found.append((whole, found[i].d))
        case (nil, let i?): found.insert((0, found[i].d), at: 0)
        case (let i?, let j?): (found[i].d, found[j].d) = (min(found[i].d, found[j].d), min(found[i].d, found[j].d))
        case (nil, nil): break
        }
    }

    /// There and back by the same way: walked from either end it is the same walk.
    private static func isThereAndBack(_ line: LiveLine) -> Bool {
        (0..<50).allSatisfy { i in
            let share = Double(i) / 100
            guard let a = line.point(atShare: share), let b = line.point(atShare: 1 - share) else { return false }
            return LiveGeo.distM(a, b) < 40
        }
    }

    private static func left(_ line: LiveLine, _ p: Place) -> Double { p.way == .toEnd ? line.lengthKm - p.km : p.km }
    /// As far from where each is going; halfway along, not for the two ways from one place, which differ in all else.
    private static func hasSameLeft(_ line: LiveLine, _ a: Place, _ b: Place) -> Bool {
        abs(left(line, a) - left(line, b)) < sameKm && (a.way == b.way || abs(a.km - b.km) >= sameKm)
    }
    private static func cheapest(_ places: [Place], _ way: Way? = nil) -> Place? { places.filter { way == nil || $0.way == way }.min { $0.cost < $1.cost } }
}

/// What the card of a hike says while you walk it (`nowOn` of src/extensions/hiking/index.ts).
nonisolated struct HikeNow: Hashable, Sendable {
    /// "Off the trail", "3.1 km from the start", "1 h 20 min to go".
    var notes: [String]
    /// Where you are on the height profile (km along the way); nil: not known.
    var km: Double?
    /// The figures in place of the whole hike's.
    var ahead: Ahead?

    struct Ahead: Hashable, Sendable {
        var km: Double
        /// Metres up and down; nil without heights.
        var up: Int?, down: Int?
        /// When you will be there, to five minutes; nil without heights, or when that is another day.
        var arrival: Date?
        /// "Arrival", else "At the start".
        var way: HikeWalk.Way
    }

    /// Without a good fix for so long, one is waited for; off the trail for so long, it is said; farther than `farM` from where you left it
    /// nothing is said any more, and beyond `nearM` no figures.
    static let staleMs = 90_000.0, offMs = 20_000.0, farM = 1000.0, nearM = 300.0
    /// A file whose gaps nobody walks make up more of it than this: what is left is not known, where they are was not kept.
    static let mostGap = 0.05
    /// The walking speed the time of a hike is for: "Normal" in the settings.
    static let usualKmh = 4.7

    /// The trail to match fixes to; nil: `mostGap`.
    static func line(of hike: Hike) -> LiveLine? {
        var line = LiveLine(hike.coordinates)
        line.cum = hike.walkedKm
        return line.lengthKm - hike.km > mostGap * line.lengthKm ? nil : line
    }

    /// - Parameters:
    ///   - lastFix: when the last fix was that the phone took for true (ms)
    ///   - walkKmh: your walking speed; the hike's own time is for the usual one
    init?(_ hike: Hike, on line: LiveLine, _ walk: HikeWalk, profile: HikeProfile?, lastFix: Double, walkKmh: Double, now: Date) {
        let away = walk.offM ?? 0
        guard away <= Self.farM else { return nil }
        if now.timeIntervalSince1970 * 1000 - lastFix >= Self.staleMs || lastFix - walk.seen > Self.staleMs {
            notes = [String(localized: "Waiting for GPS…")]
            return
        }
        let isLost = away > Self.nearM || walk.unseenMs > 0, isOff = isLost || (away > 0 && walk.seen - walk.time >= Self.offMs)
        guard !isLost, let p = walk.progress(on: line) else {
            notes = [isOff ? String(localized: "Off the trail") : String(localized: "Walk on a little to see how far is left.")]
            return
        }
        km = p.km
        if p.hasArrived {
            notes = [p.way == .toEnd ? String(localized: "You have reached the end.") : String(localized: "You have reached the start.")]
            return
        }
        let whole = line.lengthKm, scale = whole > 0 ? hike.km / whole : 1, left = p.left * scale, climb = profile?.ahead(from: p.km, p.way).climb
        let gone = String(format: "%.1f", (whole - p.left) * scale)
        notes = (isOff ? [String(localized: "Off the trail")] : []) + [p.way == .toEnd ? String(localized: "\(gone) km from the start") : String(localized: "\(gone) km from the end")]
        var arrival: Date?
        if let climb {
            let minutes = Double(Hike.minutes(km: left, up: climb.up, down: climb.down)) * Self.usualKmh / walkKmh
            notes.append(String(localized: "\(Hike.duration(Int(minutes.rounded()))) to go"))
            let there = Date(timeIntervalSince1970: ((now.timeIntervalSince1970 + minutes * 60) / 300).rounded(.up) * 300)
            arrival = SwissTime.date(there) == SwissTime.date(now) ? there : nil
        }
        ahead = Ahead(km: left, up: climb?.up, down: climb?.down, arrival: arrival, way: p.way)
    }
}

nonisolated extension HikeProfile {
    /// The height at a place along the way, and what is still ahead from there, in the order you walk it.
    func ahead(from km: Double, _ way: HikeWalk.Way) -> HikeProfile {
        guard samples.count > 1 else { return self }
        guard way == .toEnd else { return reversed.ahead(from: (samples.last?.km ?? 0) - km, .toEnd) }
        let i = LiveGeo.segAt(samples.map(\.km), km), a = samples[i - 1], b = samples[i], span = b.km - a.km
        // (between two parts: still at the end of the first one)
        let isBetween = starts.contains(i), t = span > 0 && !isBetween ? min(1, max(0, (km - a.km) / span)) : 0
        let next = isBetween || b.km > km ? i : i + 1
        let here = Sample(km: km, height: a.height + (b.height - a.height) * t, at: SportGeo.point([a.at, b.at], 1, t))
        return HikeProfile(samples: [here] + samples[next...], starts: starts.filter { $0 >= next }.map { $0 - next + 1 })
    }
}
