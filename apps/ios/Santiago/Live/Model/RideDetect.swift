import CoreLocation
import Foundation

// Which vehicle you are on: GPS fixes matched against the trips around you (apps/web/src/app/ride-detect.ts, docs/journeys.md "Another
// vehicle than planned" and "Already on board"). While a journey is followed, the traveller may board another vehicle than
// the planned one; asked "Already on board?", they may be on any. This tells, from the last two minutes of fixes, whether
// they ride a public-transport vehicle, and which of the candidate trips it is:
//
// - moving like a vehicle (`motion`): far enough, fast enough, over long enough that GPS jitter at a stop, walking or running
//   for the bus do not count;
// - along a trip's way (`match`): every fix close to the way the trip takes, going forward along it, and where the trip's
//   vehicle is by its live stop times at that moment (the vehicle positions in Switzerland come from the live times, so that
//   is the same thing as being with the vehicle);
// - one answer only (`decide`): when a planned ride fits as well, nothing is said; when two lines fit as well, nothing yet.

/// A stop of a candidate trip: its seq, how far along the trip's way (km), and its live times (unix s).
nonisolated struct RideStop: Sendable, Equatable {
    var seq: Int
    var km: Double
    var arr: Double?
    var dep: Double?
}

/// A trip the traveller may be on.
nonisolated struct RideCandidate: Sendable {
    /// `tripID|serviceDate`
    var key: String
    /// The line as the badges read it ("B 12"): two trips of one line are not told apart by it.
    var line: String
    /// One of the journey's own rides.
    var planned = false
    /// Its times come from a live feed (else the timetable's: more slack).
    var live = false
    /// Its way on the roads or rails, and its stops along it (in order, km increasing).
    var path: LiveLine
    var stops: [RideStop]

    init(key: String, line: String, planned: Bool = false, live: Bool = false, path: LiveLine, stops: [RideStop]) {
        self.key = key; self.line = line; self.planned = planned; self.live = live; self.path = path; self.stops = stops
    }
}

/// `match`: how well the fixes fit a trip. `score`: the median seconds between you and its vehicle (lower is better);
/// `boardSeq`: the last stop behind the first fix (you boarded there or before); `lastSeq` / `nextSeq`: the stops behind and
/// ahead of the last fix; `km`: where the last fix is along the trip's way.
nonisolated struct RideMatch: Sendable, Equatable {
    var key: String
    var score: Double
    var boardSeq: Int
    var lastSeq: Int
    var nextSeq: Int?
    var km: Double
}

/// `decide`: what the fixes say.
nonisolated enum RideDecision: Sendable {
    /// Not moving like a vehicle.
    case still
    /// On one of the planned rides.
    case planned(key: String, score: Double)
    /// Moving, but on none of the trips.
    case none
    /// Another trip fits nearly as well.
    case unsure
    case ride(RideCandidate, RideMatch)
}

/// The thresholds (docs/journeys.md, "Another vehicle than planned").
nonisolated enum RideTuning {
    /// The fixes looked at: the last two minutes, of those within 60 m.
    static let windowMs = 120_000.0
    static let maxAcc = 60.0
    /// Moving like a vehicle, over fixes without a gap of more than 30 s (a tunnel, GPS lost: what came before does not
    /// count): 4 fixes over 40 s at least, 300 m from the first to the last, 3.5 m/s (12.6 km/h) on average (a tram in town,
    /// its stops and red lights included), and 6.5 m/s (23 km/h) over 15 s at some point (faster than anyone runs for that long).
    static let maxGapMs = 30_000.0
    static let minFixes = 4
    static let minSpanMs = 40_000.0
    static let minDispM = 300.0
    static let minSpeed = 3.5
    static let peakSpeed = 6.5
    static let peakMs = 15_000.0
    /// Standing still: 45 s within 40 m (longer than a vehicle stops on its way, as a rule).
    static let stillMs = 45_000.0
    static let stillM = 40.0
    /// The newest fix may be this old.
    static let maxAgeMs = 20_000.0
    /// On the way: within the fix's accuracy plus 30 m (40 to 90 m) for 80 % of fixes, and the last one.
    static let nearShare = 0.8
    /// Forward along it: at least 70 % of the distance covered, never more than 80 m back.
    static let forwardShare = 0.7
    static let maxBackKm = 0.08
    /// With the vehicle: the median and the largest gap to where its live times put it (s); timetable times: more.
    static let gapLive = (90.0, 180.0)
    static let gapTimetable = (150.0, 240.0)
    /// The stop you boarded at: its vehicle had left it by 90 s after the first fix on its way.
    static let boardSlackS = 90.0
    /// Another trip within this many seconds of the best one: unsure.
    static let rivalS = 40.0
    /// Confirmed by two answers on fixes at least this far apart (ms); answers further apart than that start again.
    static let confirmMs = 15_000.0
    static let confirmGapMs = 90_000.0
}

nonisolated enum RideDetect {
    typealias T = RideTuning

    // MARK: The fixes

    /// The fixes worth looking at, oldest first: of the last two minutes, those accurate enough, and of those only the ones
    /// since the last gap of more than 30 s, and since the last time you stood still for 45 s (waiting at the stop: from the
    /// last fix there, when the vehicle left; a vehicle's stop on the way is shorter).
    static func recentFixes(_ fixes: [LiveFix], now: Double) -> [LiveFix] {
        var win = fixes.filter { $0.time > now - T.windowMs && $0.time <= now + 5000 && $0.accuracy <= T.maxAcc }
            .sorted { $0.time < $1.time }
        var k = win.count - 1
        while k > 0, win[k].time - win[k - 1].time <= T.maxGapMs { k -= 1 }
        win = Array(win[max(0, k)...])
        win = win.enumerated().filter { i, f in i == 0 || f.time > win[i - 1].time }
            .map(\.element) // (one fix per moment)
        var z = win.count - 1
        while z > 0 {
            var j = z
            while j > 0, LiveGeo.distM(win[j - 1].coordinate, win[z].coordinate) <= T.stillM { j -= 1 }
            if win[z].time - win[j].time >= T.stillMs { return Array(win[z...]) }
            z -= 1
        }
        return win
    }

    struct Motion: Equatable { var dispM: Double; var speed: Double; var spanMs: Double }

    /// Moving like a vehicle → how far (m) and how fast (m/s, from the first fix to the last), else nil.
    static func motion(_ win: [LiveFix], now: Double) -> Motion? {
        guard win.count >= T.minFixes, let a = win.first, let z = win.last else { return nil }
        let spanMs = z.time - a.time
        if spanMs < T.minSpanMs || now - z.time > T.maxAgeMs { return nil }
        let dispM = LiveGeo.distM(a.coordinate, z.coordinate), speed = dispM / (spanMs / 1000)
        if dispM < T.minDispM || speed < T.minSpeed { return nil }
        // somewhere a stretch of 10 s or more at vehicle speed (over 10 s, GPS jitter of a few metres is no speed)
        var peak = 0.0
        var j = 0
        for i in win.indices {
            while j < win.count, win[j].time - win[i].time < T.peakMs { j += 1 }
            if j >= win.count { break }
            peak = max(peak, LiveGeo.distM(win[i].coordinate, win[j].coordinate) / ((win[j].time - win[i].time) / 1000))
        }
        return peak >= T.peakSpeed ? Motion(dispM: dispM, speed: speed, spanMs: spanMs) : nil
    }

    // MARK: One trip

    /// When a trip's vehicle is at `km` of its way, by its live times: [from, to] (unix s; a span while it stands at a stop),
    /// moving at an even pace between two stops. nil outside its stops.
    static func vehicleTime(_ stops: [RideStop], atKm km: Double) -> (Double, Double)? {
        let s = stops.filter { $0.arr != nil || $0.dep != nil }
        guard s.count >= 2, km >= s[0].km - 0.03, km <= s[s.count - 1].km + 0.03 else { return nil }
        func arr(_ x: RideStop) -> Double {
            x.arr ?? x.dep!
        }
        func dep(_ x: RideStop) -> Double {
            x.dep ?? x.arr!
        }
        if let at = s.first(where: { abs(km - $0.km) <= 0.03 }) { return (
            arr(at),
            dep(at)
        ) } // at a stop (also just before it)
        for i in s.indices {
            if i + 1 < s.count, km < s[i + 1].km {
                let n = s[i + 1]
                let f = n.km > s[i].km ? (km - s[i].km) / (n.km - s[i].km) : 0, t = dep(s[i]) + (arr(n) - dep(s[i])) * f
                return (t, t)
            }
        }
        return nil
    }

    /// Where a trip's vehicle is at `t` (unix s) by its live times: km along its way (at its first stop before it leaves, at its
    /// last for two minutes after it gets there). nil: it has no times, or its trip is over.
    static func vehicleKm(_ stops: [RideStop], at t: Double) -> Double? {
        let s = stops.filter { $0.arr != nil || $0.dep != nil }
        guard s.count >= 2 else { return nil }
        func arr(_ x: RideStop) -> Double {
            x.arr ?? x.dep!
        }
        func dep(_ x: RideStop) -> Double {
            x.dep ?? x.arr!
        }
        for i in 0 ..< (s.count - 1) {
            let a = s[i], b = s[i + 1]
            if t <= dep(a) { return a.km } // standing there (or not left its first stop yet)
            if t < arr(b) { return a.km + (b.km - a.km) * (t - dep(a)) / max(1, arr(b) - dep(a)) }
        }
        return t <= arr(s[s.count - 1]) + 120 ? s[s.count - 1].km : nil
    }

    /// Each pass of the way near p (within `tol` metres), in order along it: the nearest place of each stretch of the way that
    /// comes that near.
    static func passes(_ line: LiveLine, _ p: CLLocationCoordinate2D, tol: Double) -> [(km: Double, d: Double)] {
        var out: [(km: Double, d: Double)] = []
        var cur: (km: Double, d: Double)?
        let cs = line.points, cum = line.cum
        guard cs.count >= 2 else { return out }
        for j in 0 ..< (cs.count - 1) {
            let (d, t) = LiveGeo.project(p, onSegment: cs[j], cs[j + 1])
            if d <= tol {
                if cur == nil || d < cur!.d { cur = (cum[j] + t * (cum[j + 1] - cum[j]), d) }
            } else if let c = cur {
                out.append(c)
                cur = nil
            }
        }
        if let c = cur { out.append(c) }
        return out
    }

    static func median(_ xs: [Double]) -> Double {
        let s = xs.sorted(), m = s.count >> 1
        return s.count % 2 == 1 ? s[m] : (s[m - 1] + s[m]) / 2
    }

    private static func tol(_ f: LiveFix) -> Double {
        min(90, max(40, f.accuracy + 30))
    }

    /// Do the fixes (`recentFixes`, moving at `now`) fit this trip: along its way, forward, with its vehicle?
    static func match(_ all: [LiveFix], _ c: RideCandidate, now: Double) -> RideMatch? {
        guard c.path.points.count >= 2, c.stops.count >= 2, all.count >= 2 else { return nil }
        // the way to the stop (off the trip's way) is left out: from the first fix on it, if what is left still moves like
        // a vehicle
        guard let k0 = all.firstIndex(where: { f in c.path.project(f.coordinate).map { $0.d <= tol(f) } ?? false })
        else { return nil }
        let win = Array(all[k0...])
        if k0 > 0, motion(win, now: now) == nil { return nil }
        // along the way, each fix from where the one before was, unless that leaves it far off the way (it is then where it is
        // nearest, and the check for going forward fails). Where the way passes the first fix's place more than once (out and
        // back along one street, a loop), from each of those passes: the one that goes on forward.
        func chain(_ first: (km: Double, d: Double)) -> [(km: Double, d: Double)]? {
            var pr = [first]
            for f in win.dropFirst() {
                let prev = pr[pr.count - 1].km - T.maxBackKm
                var q = c.path.project(f.coordinate, from: prev).map { (km: $0.km, d: $0.d) }
                if q == nil || q!.d > tol(f), let any = c.path.project(f.coordinate), q == nil || any.d < q!.d { q = (
                    any.km,
                    any.d
                ) }
                guard let q else { return nil }
                pr.append(q)
            }
            return pr
        }
        let dispKm = LiveGeo.distM(win[0].coordinate, win[win.count - 1].coordinate) / 1000
        func fits(_ pr: [(km: Double, d: Double)]) -> Bool {
            let near = pr.enumerated().filter { k, q in q.d <= tol(win[k]) }.count
            if Double(near) < T.nearShare * Double(win.count) || pr[pr.count - 1]
                .d > tol(win[win.count - 1]) { return false }
            if pr[pr.count - 1].km - pr[0].km < T.forwardShare * dispKm { return false } // forward along the way
            var top = -Double.infinity
            for q in pr {
                if q.km < top - T.maxBackKm { return false }
                top = max(top, q.km)
            }
            return true
        }
        let chains = passes(c.path, win[0].coordinate, tol: tol(win[0])).compactMap(chain).filter(fits)
        let found = chains.compactMap { withVehicle(win, c, $0) }.sorted { $0.score < $1.score }
        return found.first
    }

    /// The fixes along the trip's way (`pr`): with its vehicle, where its live times put it when each fix was taken?
    private static func withVehicle(_ win: [LiveFix], _ c: RideCandidate,
                                    _ pr: [(km: Double, d: Double)]) -> RideMatch?
    {
        var gaps: [Double] = []
        for k in win.indices {
            if pr[k].d > tol(win[k]) { continue }
            guard let span = vehicleTime(c.stops, atKm: pr[k].km)
            else { return nil } // before its first stop or past its last: not on this trip
            let t = win[k].time / 1000
            gaps.append(t < span.0 ? span.0 - t : t > span.1 ? t - span.1 : 0)
        }
        let (medMax, maxMax) = c.live ? T.gapLive : T.gapTimetable
        guard !gaps.isEmpty else { return nil }
        let score = median(gaps)
        if score > medMax || gaps.max()! > maxMax { return nil }
        // the stop you boarded at: the last one behind the first fix; its vehicle had left it when you started moving
        let km0 = pr[0].km
        let board = c.stops.last { $0.km <= km0 + 0.05 } ?? c.stops[0]
        let left = board.dep ?? board.arr
        if let left, left > win[0].time / 1000 + T.boardSlackS { return nil }
        let kz = pr[pr.count - 1].km
        let next = c.stops.first { $0.km > kz + 0.03 }
        let last = c.stops.last { $0.km <= kz + 0.03 } ?? board
        return RideMatch(key: c.key, score: score, boardSeq: board.seq, lastSeq: last.seq, nextSeq: next?.seq, km: kz)
    }

    // MARK: All of them

    /// What the fixes say about the candidates (the journey's own rides marked `planned`).
    static func decide(_ fixes: [LiveFix], _ cands: [RideCandidate], now: Double) -> RideDecision {
        let win = recentFixes(fixes, now: now)
        guard motion(win, now: now) != nil else { return .still }
        var fits = cands.compactMap { c in match(win, c, now: now).map { (cand: c, match: $0) } }
        // a planned ride that fits, and the same trip found around you (all of it): the planned ride
        let plannedKeys = Set(fits.filter(\.cand.planned).map(\.cand.key))
        fits = fits.filter { $0.cand.planned || !plannedKeys.contains($0.cand.key) }
        if fits.isEmpty { return .none }
        fits.sort { $0.match.score < $1.match.score }
        let best = fits[0]
        // the best fit is a planned ride: you are on the plan
        if best.cand.planned { return .planned(key: best.cand.key, score: best.match.score) }
        // anything else that fits nearly as well (a planned ride, another line on the same road, another run of the same line
        // bunched with it): not sure which, so nothing is said yet
        if fits.dropFirst()
            .contains(where: { $0.cand.key != best.cand.key && $0.match.score - best.match.score < T.rivalS })
        {
            return .unsure
        }
        return .ride(best.cand, best.match)
    }

    /// The trip seen last, since when (its first fix's time, ms) and how many answers in a row named it.
    struct Seen: Sendable, Equatable { var key: String; var at: Double; var n: Int }

    /// Two answers in a row (the second on fixes at least `confirmMs` newer) that name the same trip: only then is it
    /// believed. → the state to keep, and whether it is confirmed now.
    static func confirm(_ seen: Seen?, _ d: RideDecision, fixAt: Double) -> (seen: Seen?, sure: Bool) {
        guard case .ride(let cand, _) = d else { return (nil, false) }
        let key = cand.key
        guard let seen, seen.key == key, fixAt - seen.at <= T.confirmGapMs else { return (
            Seen(key: key, at: fixAt, n: 1),
            false
        ) }
        if fixAt - seen.at < T.confirmMs { return (seen, seen.n >= 2) }
        let next = Seen(key: key, at: fixAt, n: seen.n + 1)
        return (next, next.n >= 2)
    }
}

// MARK: Asked: "I'm on board"

/// `rank`: a candidate the traveller may be on, and how sure that is. `track`: from fixes moving with it (`match`); else from
/// the newest fix alone (`nearby`: how close its vehicle is, and whether it goes your way). `score`: seconds, lower is better.
/// `distM`: metres from you to where its live times put its vehicle now; `turn`: degrees between the way you go and the way it
/// goes (when GPS tells which way you go); `toward`: it heads for your destination (when GPS does not tell which way you go).
nonisolated struct RideRanked: Sendable {
    var cand: RideCandidate
    var match: RideMatch
    var score: Double
    var track: Bool
    var distM: Double?
    var turn: Double?
    var toward: Bool?
}

/// How you move by the recent fixes: standing (or not known), at walking pace, or at a vehicle's.
nonisolated enum RidePace: Sendable { case still, walk, vehicle }

nonisolated struct RideRanking: Sendable {
    var ranked: [RideRanked]
    /// The first is the one beyond doubt.
    var sure: Bool
    var moving: Bool
    var pace: RidePace
}

nonisolated enum OnboardTuning {
    /// The newest fix may be this old, and this inaccurate (m).
    static let maxAgeMs = 30_000.0
    static let maxAcc = 100.0
    /// Off the trip's way: the fix's accuracy plus 30 m, between 40 and 100 m.
    static let tolMin = 40.0, tolMax = 100.0
    /// A metre off the way counts as this many seconds away from its vehicle.
    static let sPerM = 0.5
    /// Going the way the trip goes, when the fixes tell which way you go (over 30 m in the last 20 s, and more than both fixes'
    /// accuracy together, each within 50 m): within 70°.
    static let headingM = 30.0, headingAcc = 50.0, headingMs = 20_000.0, maxTurn = 70.0
    /// Sure: moving with it, and the best fit beats the next by this many seconds.
    static let rivalS = 40.0
    /// At most this many offered to choose from.
    static let offer = 8
    /// `nearby`, the wider look: the newest fix this old and this inaccurate at most (m)…
    static let nearAgeMs = 90_000.0, nearAcc = 400.0
    /// …a trip whose way passes this near (m; twice the fix's accuracy when that is more)…
    static let nearWayM = 800.0
    /// …and whose vehicle is this near by its live times (s).
    static let nearGapS = 420.0
    /// Going another way than you: (1 − cos of the angle) times this many seconds.
    static let turnS = 150.0
    /// Which way you go not known: one going away from your destination counts this many seconds further.
    static let awayS = 120.0
    /// It heads for your destination when, this far on along its way (km), it is this many metres nearer to it.
    static let aheadKm = 1.0, aheadM = 50.0
    /// The phone's own course counts while it moves this fast (m/s).
    static let courseMinV = 1.0
    /// How near its vehicle is to you: each metre counts this many seconds.
    static let vehSPerM = 0.05
    /// Walking pace (m/s), over the last minute of fixes within 50 m that moved more than both their accuracies.
    static let walkMin = 0.4, walkMax = 2.6, paceMs = 60_000.0
}

nonisolated extension RideDetect {
    typealias O = OnboardTuning

    /// The direction of the way at km (degrees), from the stretch of 40 m around it.
    static func wayBearing(_ line: LiveLine, atKm km: Double) -> Double? {
        guard let a = line.point(atKm: max(0, km - 0.02)),
              let b = line.point(atKm: min(line.lengthKm, km + 0.02)) else { return nil }
        return LiveGeo.distM(a, b) < 5 ? nil : LiveGeo.bearing(a, b)
    }

    /// From km on, the way takes you nearer to `dest` (over the next `aheadKm`, no further than dest is: a line that runs on past
    /// it is still heading for it): true, false, or nil where it ends.
    static func towards(_ line: LiveLine, km: Double, dest: CLLocationCoordinate2D) -> Bool? {
        guard let here0 = line.point(atKm: km) else { return nil }
        let here = LiveGeo.distM(here0, dest)
        let on = min(line.lengthKm, km + min(O.aheadKm, max(0.1, here / 1000)))
        if on - km < 0.1 { return nil }
        guard let there = line.point(atKm: on) else { return nil }
        return LiveGeo.distM(there, dest) < here - min(O.aheadM, here / 4)
    }

    /// Which way the fixes go now (degrees): the course the phone gives with the newest fix while it moves, else when they
    /// moved far enough over the last 20 s to tell; else nil.
    static func headingOf(_ win: [LiveFix]) -> Double? {
        Course.of(
            win,
            need: CourseNeed(withinMs: O.headingMs, maxAcc: O.headingAcc, minM: O.headingM, courseMinV: O.courseMinV)
        )?.degrees
    }

    private static func matchAt(_ c: RideCandidate, score: Double, km: Double) -> RideMatch {
        let next = c.stops.first { $0.km > km + 0.03 }
        let last = c.stops.last { $0.km <= km + 0.03 } ?? c.stops[0]
        return RideMatch(key: c.key, score: score, boardSeq: last.seq, lastSeq: last.seq, nextSeq: next?.seq, km: km)
    }

    struct Snapshot: Sendable { var match: RideMatch; var score: Double; var d: Double; var gap: Double }

    /// The newest fix alone against a trip: on its way, and where its vehicle is by its live times now (a vehicle that stands at a
    /// stop, or has only just left, has not moved far enough for `match`). Going its way, when the fixes say which way you go.
    static func snapshot(_ fixes: [LiveFix], _ c: RideCandidate, now: Double) -> Snapshot? {
        guard let z = fixes.last, c.path.points.count >= 2, c.stops.count >= 2, now - z.time <= O.maxAgeMs,
              z.accuracy <= O.maxAcc else { return nil }
        let tol = min(O.tolMax, max(O.tolMin, z.accuracy + 30))
        let head = headingOf(fixes)
        // each pass of its way near you (a way that comes back along the same street): the one its vehicle is at now
        var best: Snapshot?
        for q in passes(c.path, z.coordinate, tol: tol) {
            if let head, let w = wayBearing(c.path, atKm: q.km), LiveGeo.turn(w, head) > O.maxTurn { continue }
            guard let span = vehicleTime(c.stops, atKm: q.km) else { continue }
            let t = z.time / 1000, gap = t < span.0 ? span.0 - t : t > span.1 ? t - span.1 : 0
            if gap > (c.live ? RideTuning.gapLive : RideTuning.gapTimetable).1 { continue }
            let score = gap + q.d * O.sPerM
            if let b = best, b.score <= score { continue }
            best = Snapshot(match: matchAt(c, score: score, km: q.km), score: score, d: q.d, gap: gap)
        }
        return best
    }

    struct Near: Sendable {
        var match: RideMatch; var score: Double; var d: Double; var gap: Double; var distM: Double?; var turn: Double?; var toward: Bool?
    }

    /// The newest fix against a trip, widely: its way passes within `nearWayM` of you and its vehicle is within `nearGapS` of you by
    /// its live times. `score` (seconds, lower is better): how far its vehicle is from you in time, how far you are off its way,
    /// how far its vehicle is from you, and whether it goes your way: by GPS when the fixes tell which way you go, else whether it
    /// heads for your destination (`dest`). nil: it does not come near.
    static func nearby(_ fixes: [LiveFix], _ c: RideCandidate, now: Double,
                       dest: CLLocationCoordinate2D? = nil) -> Near?
    {
        guard let z = fixes.last, c.path.points.count >= 2, c.stops.count >= 2, now - z.time <= O.nearAgeMs,
              z.accuracy <= O.nearAcc else { return nil }
        let tol = max(O.nearWayM, 2 * z.accuracy)
        let head = headingOf(fixes)
        guard let vkm = vehicleKm(c.stops, at: now / 1000),
              let vehicle = c.path.point(atKm: vkm) else { return nil } // its trip is over
        let vehM = LiveGeo.distM(z.coordinate, vehicle).rounded()
        var best: Near?
        for q in passes(c.path, z.coordinate, tol: tol) {
            guard let span = vehicleTime(c.stops, atKm: q.km) else { continue }
            let t = z.time / 1000, gap = t < span.0 ? span.0 - t : t > span.1 ? t - span.1 : 0
            if gap > O.nearGapS { continue }
            let w = wayBearing(c.path, atKm: q.km)
            let turn = head != nil && w != nil ? LiveGeo.turn(w!, head!) : nil
            let toward = turn == nil ? dest.flatMap { towards(c.path, km: q.km, dest: $0) } : nil
            let away = turn.map { O.turnS * (1 - cos($0 * Double.pi / 180)) } ?? (toward == false ? O.awayS : 0)
            let score = gap + q.d * O.sPerM + vehM * O.vehSPerM + away
            if let b = best, b.score <= score { continue }
            best = Near(
                match: matchAt(c, score: score, km: q.km),
                score: score,
                d: q.d,
                gap: gap,
                distM: vehM,
                turn: turn,
                toward: toward
            )
        }
        return best
    }

    /// How you move over the last minute: at a vehicle's pace (`motion`), walking, or standing (also: not known).
    static func pace(_ win: [LiveFix], now: Double) -> RidePace {
        if motion(win, now: now) != nil { return .vehicle }
        guard let z = win.last, z.accuracy <= O.headingAcc, now - z.time <= O.maxAgeMs else { return .still }
        guard let a = win.first(where: { $0.time >= z.time - O.paceMs && $0.accuracy <= O.headingAcc }),
              z.time - a.time >= 10_000,
              LiveGeo.distM(a.coordinate, z.coordinate) > a.accuracy + z.accuracy else { return .still }
        let v = LiveGeo.distM(a.coordinate, z.coordinate) / ((z.time - a.time) / 1000)
        return v > O.walkMax ? .vehicle : v >= O.walkMin ? .walk : .still
    }

    /// Which of the trips around you you are on, when you say you are on one: moving with it (`match`: the surest), or else how
    /// near you its vehicle is and whether it goes your way (`nearby`: by GPS, else towards `dest`). Those moving with you first,
    /// then the rest, each best first; sure when the first moves with you and beats every other by `rivalS`.
    static func rank(_ fixes: [LiveFix], _ cands: [RideCandidate], now: Double,
                     dest: CLLocationCoordinate2D? = nil) -> RideRanking
    {
        let all = fixes.filter { $0.time <= now + 5000 }.sorted { $0.time < $1.time }
        let win = recentFixes(all, now: now), moving = motion(win, now: now) != nil
        var out: [RideRanked] = []
        var seen = Set<String>()
        for cand in cands {
            if !seen.insert(cand.key).inserted { continue }
            let m = moving ? match(win, cand, now: now) : nil
            let n = nearby(all, cand, now: now, dest: dest)
            if let m {
                out.append(RideRanked(
                    cand: cand,
                    match: m,
                    score: m.score,
                    track: true,
                    distM: n?.distM,
                    turn: n?.turn,
                    toward: n?.toward
                ))
                continue
            }
            // (moving, and not along this one: the newest fix alone still counts, but after every one that moves with you)
            if let n { out.append(RideRanked(
                cand: cand,
                match: n.match,
                score: n.score,
                track: false,
                distM: n.distM,
                turn: n.turn,
                toward: n.toward
            )) }
        }
        out.sort { a, b in a.track != b.track ? a.track : a.score < b.score }
        // sure: it moves with you, and nothing else (moving with you, or only near you) comes within 40 s of it
        let sure = out.first
            .map { first in first.track && out.dropFirst().allSatisfy { $0.score - first.score >= O.rivalS } } ?? false
        return RideRanking(
            ranked: Array(out.prefix(max(O.offer, 1))),
            sure: sure,
            moving: moving,
            pace: moving ? .vehicle : pace(win, now: now)
        )
    }
}
