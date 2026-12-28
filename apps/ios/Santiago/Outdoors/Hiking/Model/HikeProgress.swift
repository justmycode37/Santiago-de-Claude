import CoreLocation
import Foundation

// Where you are along a hike (apps/web/src/extensions/hiking/progress.ts): fixes matched to a trail that may pass one place twice, be walked either
// way or be joined midway.

/// A hike's trail, measured once: how far each point is along it, without the gaps between its parts.
nonisolated struct HikeLine: Sendable {
    let points: [CLLocationCoordinate2D]
    let cum: [Double]
    private let starts: Set<Int>
    /// A loop's ends may lie some metres apart.
    let isLoop: Bool
    /// There and back by the same way: walked from either end it is the same walk.
    let isThereAndBack: Bool
    var km: Double { cum.last ?? 0 }
    /// The length the hike is given with, for each kilometre of the line.
    private(set) var scale = 1.0
    private let box: SportBox

    init(points: [CLLocationCoordinate2D], cum: [Double]? = nil, starts: [Int] = []) {
        self.points = points
        let cum = cum ?? LiveGeo.cumKm(points)
        self.cum = cum
        self.starts = Set(starts)
        let lon = points.map(\.longitude), lat = points.map(\.latitude)
        box = SportBox(lon.min() ?? 0, lat.min() ?? 0, lon.max() ?? 0, lat.max() ?? 0)
        isLoop = LiveGeo.distM(points[0], points[points.count - 1]) < HikeWalk.loopM
        func at(_ share: Double) -> CLLocationCoordinate2D {
            LiveGeo.pointAt(points, cum, km: share * (cum.last ?? 0))
        }
        isThereAndBack = (0 ..< 50).allSatisfy { LiveGeo.distM(at(Double($0) / 100), at(1 - Double($0) / 100)) < 40 }
    }

    /// nil for one kept before the app wrote down where its gaps are, when they make up much of it: what is left is not known then.
    init?(_ hike: Hike) {
        guard hike.points.count > 1 else { return nil }
        var line = HikeLine(points: hike.coordinates, cum: hike.walkedKm, starts: hike.starts)
        guard line.km > 0, !hike.starts.isEmpty || hike.gapKm <= Self.maxGap * line.km else { return nil }
        line.scale = hike.km / line.km
        self = line
    }
    private static let maxGap = 0.05

    /// On the trail or on the way to it: worth asking for the exact position.
    func isAround(_ p: CLLocationCoordinate2D) -> Bool {
        box.contains(
            SportPoint(p.longitude, p.latitude),
            margin: 1000 / SportGeo.mPerDeg
        )
    }

    /// How far a place is from where the trail is at `km`: at a gap, from the nearer of its two sides.
    func metres(_ p: CLLocationCoordinate2D, from km: Double) -> Double {
        starts.filter { cum[$0] == km }.map { LiveGeo.distM(p, points[$0]) }.reduce(
            LiveGeo.distM(p, LiveGeo.pointAt(points, cum, km: km)),
            min
        )
    }

    /// The places within `within` metres where the trail comes nearest: one for each time it passes, also between the legs of a zigzag.
    func nearby(_ p: CLLocationCoordinate2D, within: Double) -> [(km: Double, d: Double)] {
        // (a hair more than `within`, in degrees: a signed route may have 10,000 points, and nearly all of them are farther than that)
        let ns = within * 1.01 / LiveGeo.mPerDeg, we = within * 1.01 / LiveGeo.kx(at: p.latitude)
        let west = p.longitude - we, east = p.longitude + we, south = p.latitude - ns, north = p.latitude + ns
        guard box.west <= east, box.east >= west, box.south <= north, box.north >= south else { return [] }
        var out: [(km: Double, d: Double)] = [], isOpen = false, peak = 0.0
        for j in 0 ..< (points.count - 1) {
            let a = points[j], b = points[j + 1]
            if (a.latitude < south && b.latitude < south) || (a.latitude > north && b.latitude > north)
                || (a.longitude < west && b.longitude < west) ||
                (a.longitude > east && b.longitude > east) { isOpen = false; continue }
            if isOpen { peak = max(peak, LiveGeo.distM(p, a)) }
            if starts.contains(j + 1) { continue } // (nobody walked there)
            let (d, t) = LiveGeo.project(p, onSegment: a, b)
            guard d <= within else { isOpen = false; continue }
            let at = (km: cum[j] + t * (cum[j + 1] - cum[j]), d: d)
            if !isOpen || peak > within || peak - max(out[out.count - 1].d, d) > 1 {
                out.append(at)
                (isOpen, peak) = (true, d)
            } else if d < out[out.count - 1].d {
                out[out.count - 1] = at
                peak = d
            }
        }
        return out
    }
}

/// What the fixes so far say of a walk along a trail.
nonisolated struct HikeWalk: Sendable {
    /// 1: to the trail's end, -1: to its start.
    typealias Way = Int
    /// A place you may be at, and the way you may be going; `cost`: how badly it fits the fixes so far.
    struct Place: Sendable { var km: Double, way: Way, cost: Double }

    private(set) var places: [Place]
    /// 0: not known.
    private(set) var way: Way
    /// When you were last on the trail (ms).
    private(set) var time: Double
    /// The last fix that was matched.
    private(set) var at: (place: CLLocationCoordinate2D, time: Double)
    /// The last fix, also one off the trail.
    private(set) var seen: Double
    /// Now off the trail: metres to where you left it.
    private(set) var off: Double?
    /// Milliseconds of that without a fix: you may have been elsewhere since.
    private(set) var unseen = 0.0

    static let maxAccuracy = 60.0, loopM = 100.0
    private static let unseenMs = 90_000.0, wobbleM = 30.0
    // What a place costs: started afresh, at the start but going the other way, the same elsewhere, not at the start, turning round; what it
    // takes to be sure; from where on a place is left out.
    private static let afresh = 8.0, fromStart = 4.0, otherWay = 2.0, notStart = 5.0, turn = 6.0, sure = 3.0,
                       prune = 16.0
    private static let backKm = 0.02, fastKm = 0.05, walkKmS = 0.0025, endKm = 0.05, sameKm = 0.15

    private static func left(_ line: HikeLine, _ p: Place) -> Double {
        p.way > 0 ? line.km - p.km : p.km
    }
    private static func cheapest(_ places: [Place],
                                 _ way: Way? = nil) -> Place?
    {
        places.filter { way == nil || $0.way == way }.min { $0.cost < $1.cost }
    }

    /// As far from where each is going; halfway along, not for the two ways from one place, which differ in all else.
    private static func isSameLeft(_ line: HikeLine, _ a: Place, _ b: Place) -> Bool {
        abs(left(line, a) - left(line, b)) < sameKm && (a.way == b.way || abs(a.km - b.km) >= sameKm)
    }

    /// The walk after one more fix; nil while you have not been on the trail.
    static func follow(_ line: HikeLine, _ walk: HikeWalk?, _ fix: LiveFix) -> HikeWalk? {
        let p = fix.coordinate, acc = fix.accuracy
        guard acc <= maxAccuracy, walk.map({ fix.time > $0.seen }) ?? true else { return walk }
        let gap = walk.map { fix.time - $0.seen } ?? 0
        // (a rest: fixes that only wobble would add up to a way walked; not when back at the same place after a time unseen)
        if var walk, walk.off == nil, gap <= unseenMs, LiveGeo.distM(walk.at.place, p) < min(acc, wobbleM) {
            (walk.time, walk.seen) = (fix.time, fix.time)
            return walk
        }
        var found = line.nearby(p, within: max(40, acc + 25))
        guard !found.isEmpty else {
            guard var walk, let place = cheapest(walk.places) else { return nil }
            walk.off = line.metres(p, from: place.km)
            walk.seen = fix.time
            walk.unseen += gap > unseenMs ? gap : 0
            return walk
        }
        // (at one end of a loop you may as well be at the other)
        if line.isLoop {
            let first = found.firstIndex { $0.km < endKm }, last = found.firstIndex { line.km - $0.km < endKm }
            switch (first, last) {
            case (let i?, nil): found.append((line.km, found[i].d))
            case (nil, let i?): found.insert((0, found[i].d), at: 0)
            case (let i?, let k?): (found[i].d, found[k].d) = (min(found[i].d, found[k].d), min(found[i].d, found[k].d))
            default: break
            }
        }
        let passed = walk.map { (fix.time - $0.at.time) / 1000 }, atStart = found.contains { $0.km < endKm },
            setsOffAgain = atStart && !line.isThereAndBack
        // As far as you may have come: on foot while unseen, and off the trail (seen) not much farther than straight across.
        let reach = 0.03 + acc / 1000 +
            (walk.map { walkKmS * ($0.unseen + gap) / 1000 + ($0.off == nil ? 0 : LiveGeo.distM(
                $0.at.place,
                p
            ) / 500) } ?? 0)
        let places = found.flatMap { f in
            [1, -1].map { way in
                // Afresh: at the start rather than at the end of a loop (unless about to walk it the other way), and rather towards the end,
                // unless you are standing at it.
                let isBack = way < 0 && line.km - f.km < 2 * endKm
                var cost = (walk == nil ? 0 : afresh) +
                    (way > 0 || (isBack && !atStart) ? 0 : f.km < endKm ? fromStart : otherWay)
                    + (atStart && f.km >= endKm && !(isBack && setsOffAgain) ? notStart : 0)
                for was in walk?.places ?? [] {
                    let moved = f.km - was.km, tooFast = max(0, abs(moved) - reach) / fastKm
                    let turned = was.way == way || left(line, was) < endKm ? 0 : turn
                    cost = min(
                        cost,
                        was.cost + turned + max(0, -moved * Double(way)) / max(backKm, acc / 1000) + tooFast
                    )
                }
                // (fixes a second apart are off by the same: they count together as one; no single one is enough to be sure)
                let beside = f.d / max(10, acc)
                return Place(
                    km: f.km,
                    way: way,
                    cost: cost + (passed.map { min(1, $0 / 10) } ?? 1) * min(2, beside * beside / 2)
                )
            }
        }
        let least = cheapest(places)?.cost ?? 0
        let kept = places.map { Place(km: $0.km, way: $0.way, cost: $0.cost - least) }.filter { $0.cost < prune }
        return HikeWalk(
            places: kept,
            way: way(line, kept, after: walk),
            time: fix.time,
            at: (p, fix.time),
            seen: fix.time
        )
    }

    /// The way you go: once clear, and then until the other way is clearer still; not carried over to another part of the trail, nor back
    /// from its end.
    private static func way(_ line: HikeLine, _ kept: [Place], after walk: HikeWalk?) -> Way {
        let lead = (cheapest(kept, -1)?.cost ?? prune) - (cheapest(kept, 1)?.cost ?? prune)
        let was = walk.flatMap { $0.way == 0 ? nil : cheapest($0.places, $0.way) }, now = was.flatMap { cheapest(
            kept,
            $0.way
        ) }
        var hasTurned = false, goesOn = false // (back from the end; the same way on, a little farther)
        if let was, let now {
            hasTurned = left(line, was) < 2 * endKm && left(line, now) >= 2 * endKm
            goesOn = !hasTurned && abs(now.km - was.km) < sameKm
        }
        let isAgainst = !hasTurned && Double(walk?.way ?? 0) * lead < 0
        if abs(lead) >= (isAgainst ? 2 * sure : sure) { return lead > 0 ? 1 : -1 }
        if goesOn, let was { return was.way }
        guard let top = cheapest(kept) else { return 0 }
        return kept.allSatisfy { $0.cost >= sure || isSameLeft(line, $0, top) } ? top.way : 0
    }

    /// How far you are; nil while the fixes fit places with different ways left.
    func progress(on line: HikeLine) -> HikeProgress? {
        guard way != 0, let best = Self.cheapest(places, way) else { return nil }
        guard places.allSatisfy({ $0.cost >= Self.sure || abs($0.km - best.km) < Self.sameKm || Self.isSameLeft(
            line,
            $0,
            best
        ) }) else { return nil }
        let left = Self.left(line, best)
        return HikeProgress(km: best.km, left: left, isToEnd: best.way > 0, hasArrived: left < Self.endKm)
    }
}

nonisolated struct HikeProgress: Hashable, Sendable {
    /// From the trail's start.
    var km: Double
    var left: Double
    /// Walked as the trail goes; else back to its start.
    var isToEnd: Bool
    var hasArrived: Bool
}

nonisolated extension HikeProfile {
    /// The heights still ahead, in the order you walk them, the one where you are first.
    func ahead(km: Double, isToEnd: Bool) -> HikeProfile {
        guard samples.count > 1 else { return self }
        // (where a part ends the next one begins, as far along the way but at another height: going on, you are at its beginning)
        if isToEnd, let k = starts.last(where: { abs(samples[$0].km - km) < 1e-6 }) {
            return HikeProfile(samples: Array(samples[k...]), starts: starts.filter { $0 > k }.map { $0 - k })
        }
        let i = LiveGeo.segAt(samples.map(\.km), km), a = samples[i - 1], b = samples[i]
        var here = isToEnd ? b : a // (in a gap: where you go on)
        if !starts.contains(i) {
            let t = b.km > a.km ? min(1, max(0, (km - a.km) / (b.km - a.km))) : 0
            here = Sample(
                km: km,
                height: a.height + (b.height - a.height) * t,
                at: SportPoint(a.at.lon + (b.at.lon - a.at.lon) * t, a.at.lat + (b.at.lat - a.at.lat) * t)
            )
        }
        if isToEnd {
            let next = samples.firstIndex { $0.km > km } ?? samples.count
            return HikeProfile(
                samples: [here] + samples[next...],
                starts: starts.filter { $0 > next }.map { $0 - next + 1 }
            )
        }
        let next = samples.lastIndex { $0.km < km } ?? -1
        return HikeProfile(
            samples: [here] + samples[..<(next + 1)].reversed(),
            starts: starts.filter { $0 <= next }.map { next - $0 + 2 }.reversed()
        )
    }

    /// The profile at a distance along the way: you, on the curve.
    func sample(at km: Double) -> Sample? {
        samples.count > 1 ? ahead(km: km, isToEnd: true).samples.first : samples
            .first
    }
}

/// What a hike's page says while you walk it.
nonisolated enum HikeNow: Hashable, Sendable {
    case waiting
    case off
    /// On the trail, but not yet clear where or which way.
    case unsure
    case arrived(atEnd: Bool, km: Double)
    case underway(Ahead)

    struct Ahead: Hashable, Sendable {
        /// Where you are along the profile.
        var at: Double
        var isToEnd: Bool
        /// Beside the trail for a while.
        var isOff: Bool
        var km: Double
        /// From where you set off.
        var gone: Double
        /// nil: the heights are not known (yet).
        var up: Int?, down: Int?
        var minutes: Int?
        /// To five minutes; nil also where it would be another day.
        var arrival: Date?
    }

    /// Where the profile marks you.
    var at: Double? {
        switch self {
        case .arrived(_, let km): km
        case .underway(let a): a.at
        default: nil
        }
    }

    var ahead: Ahead? { if case .underway(let a) = self { a } else { nil } }

    private static let staleMs = 90_000.0, offMs = 20_000.0, farM = 1000.0, nearM = 300.0, step = 300.0
    /// "Normal" of the walking speeds of Settings: what the estimate is made for.
    static let normalKmh = 4.7

    /// nil: you have not been on the trail, or are far from it.
    /// - Parameter walkKmh: the walking speed of Settings; its "Normal" is the estimate as it is
    static func of(_ line: HikeLine, _ walk: HikeWalk, profile: HikeProfile?, walkKmh: Double, now: Date) -> HikeNow? {
        let away = walk.off ?? 0, ms = now.timeIntervalSince1970 * 1000
        guard away <= farM else { return nil }
        guard ms - walk.seen <= staleMs else { return .waiting }
        guard away <= nearM, walk.unseen == 0 else { return .off }
        let isOff = away > 0 && walk.seen - walk.time >= offMs
        guard let p = walk.progress(on: line) else { return isOff ? .off : .unsure }
        if p.hasArrived { return .arrived(atEnd: p.isToEnd, km: p.km) }
        let km = p.left * line.scale, climb = profile?.ahead(km: p.km, isToEnd: p.isToEnd).climb
        let minutes = climb.map { Double(Hike.minutes(km: km, up: $0.up, down: $0.down)) * normalKmh / walkKmh }
        let there = minutes
            .map { Date(timeIntervalSince1970: ((now.timeIntervalSince1970 + $0 * 60) / step).rounded(.up) * step) }
        return .underway(Ahead(
            at: p.km,
            isToEnd: p.isToEnd,
            isOff: isOff,
            km: km,
            gone: (line.km - p.left) * line.scale,
            up: climb?.up,
            down: climb?.down,
            minutes: minutes.map { Int($0.rounded()) },
            arrival: there.flatMap { SwissTime.date($0) == SwissTime.date(now) ? $0 : nil }
        ))
    }
}
