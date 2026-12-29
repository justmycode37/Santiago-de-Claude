import CoreLocation
import Foundation

/// The vehicle someone is in, where the phone says it is: moved on from fix to fix, smoothly and never back, by its own times where there is no signal, and with the phone always at the same place in it.
/// Times are Unix seconds on the engine's clock. A place is where the middle of the vehicle is, in metres of its way (`OwnWay`).
nonisolated struct OwnRide: Sendable {
    /// `tripID|serviceDate`
    let id: String
    private(set) var way: OwnWay
    /// Metres of the vehicle.
    let length: Double

    /// The phone along the way, by its fixes.
    private var filter: OwnFilter?
    /// The run of the way it is on: from one stop where the vehicle turns round to the next.
    private var run = 0
    /// Metres the phone is ahead of the middle of the vehicle, and how sure that is; `drawn`: as it is shown, which follows softly.
    private(set) var seat = 0.0
    private var seatVariance: Double
    private(set) var seatDrawn = 0.0
    /// The stop it stands at or stood at last, since when, from when on it stood at the same place, and what was known of the seat before that.
    private var halt: (stop: Double, from: Double, since: Double, seat: Double, variance: Double)?
    private var stoodSince: Double?
    /// It has not gone on from that stop yet; since when it should have, with somebody there.
    private var isAtHalt = false, overdue: Double?
    /// Since when it is surely at that stop, and not held before it.
    private var arrivedAt: Double?
    /// Since when it has stood too long further off for a signal, most of the time: that is no proof, and nobody is told to get off, or let off, for it alone.
    private var guessedAt: Double?
    /// …and nothing but the stop explains where it stands: a train held at a signal may have its last coaches as far before a platform as some halt there.
    private var isSure = false
    /// It has gone on since it stood there, by the speed the phone gives.
    private var hasGoneOn = false
    /// They were not to get off here yet: that it creeps in a jam is no walk, only going away from its way is.
    var needsProof = false
    /// It has not been faster than somebody on foot since it stood at a stop: that is no jam, they have got off there.
    private var isFromStop: Bool { halt != nil && !hasGoneOn }
    /// When a good fix said last that the phone itself stands still.
    private var stillAt = -Double.infinity
    /// What is shown.
    private var place: Double?, speed = 0.0, at: Double?
    /// Since when it is drawn far ahead of where it is.
    private var behind: Double?
    /// They have just got in: the vehicle comes to them, and the dot goes on from where it was (`enter`).
    private var entry: Entry?
    /// Metres the dot is ahead of its place in the vehicle, and beside the way, while that lasts.
    private(set) var ahead = 0.0, aside = (east: 0.0, north: 0.0)
    /// Without a signal: where it is by the last speed and its times.
    private var coast: Coast?
    /// How much later it is than its times say (s), and when that was seen last.
    private(set) var late: Double?
    private var lateAt = 0.0
    /// How late it left the last stop, to which one it goes since, and for how long it was held on the way there (s).
    private var left: (seq: Int, late: Double, held: Double)?
    /// How late it is likely to be at the next stop.
    private var lateNext: Double?
    /// Since when the fixes are beside the way, or somebody walks at the stop.
    private var off: [(t: Double, at: CLLocationCoordinate2D, beside: Double)] = [], walked: (
        since: Double,
        from: Double
    )?
    /// After a gap: a place far from where it is thought to be, until a second fix says the same.
    private var strange: (t: Double, s: Double)?
    /// The fixes are on its way, but far from where it is thought to be: since when and where, and the last of them.
    private var moved: (since: Double, s: Double, last: Double)?
    /// How many times likelier it is that they are out of it than in it (the logarithm), by the last fixes; and when that was weighed.
    private(set) var doubt = 0.0; private var weighedAt = 0.0, weighed: LiveFix?, isOdd = false, hasSpeeds = false
    /// Since when somebody goes on foot, and from where.
    private var foot: (since: Double, at: CLLocationCoordinate2D)?
    /// When a fix on its way came last.
    private(set) var fixedAt: Double
    /// What says that they are not in it any more.
    enum Out: Sendable { case beside, onFoot, platform, overdue, unlikely, forgotten }
    private(set) var out: Out?
    var isLeft: Bool { out != nil }

    private struct Coast: Sendable { var s: Double, v: Double, t: Double, since: Double, late: Double, extra: Double,
                                         arrived: Double?
    }

    /// How the map had both as it became known: the vehicle's middle, and the dot, along the way and beside it (m).
    struct Entry: Sendable {
        var body: Double?, dot: Double, east = 0.0, north = 0.0
        /// Since when it goes on, how far each was behind its place then, and where the dot was last: it never goes back.
        fileprivate var since: Double? = nil, last = -Double.infinity
        /// Since when the dot goes back to it all the same.
        fileprivate var returns: Double?
        init(body: Double?, dot: Double, east: Double, north: Double) {
            (self.body, self.dot, self.east, self.north) = (body, dot, east, north)
        }
        /// So long it takes (s), and as far as this the vehicle glides to them (m): from further off, and from ahead of them, it fades.
        fileprivate static let takesS = 1.2, glides = -60.0 ... 3.0
        /// So long the dot then waits where it was for the vehicle to come up, and in so long it goes back to it if that does not (s).
        fileprivate static let waitsS = 4.0, backS = 3.0
        /// Only from so far ahead (m): nearer than this it waits until its place has come.
        fileprivate static let hangs = 25.0
    }

    enum Tuning {
        /// A fix as accurate as this (m) says where the vehicle is.
        static let good = 65.0
        /// Seconds after the last fix from which it goes on by its times: while it goes or stands at a stop, and while it stands on the open track.
        static let blind = 4.0, blindStanding = 25.0
        /// In how many seconds the lateness it had goes over into what the engine says (what was measured holds for long: a train five minutes late is not in time at the end of a tunnel), and the speed it had into the usual one.
        static let backS = 3000.0, keepS = 180.0
        /// A fix as accurate as this (m) counts when they are beside the way, so many of them over so long (s); and so long they may be there however they move.
        static let sharp = 20.0, beside = (fixes: 3, seconds: 30.0, standing: 75.0, atMost: 150.0)
        /// A rougher one counts from so many times its accuracy on. And so long, and so far (m), somebody goes on foot who is not in it any more.
        static let clear = 4.0, onFoot = (seconds: 75.0, metres: 70.0)
        /// How far from the middle of the platform a train halts, and how far from its mark any other (m), more or less, and how much further off it is to be known at each stop.
        static let haltsOff = (rail: 25.0, other: 10.0), walksOff = 6.0
        /// Further from its stop than all that explains it is held before it, at the lights say, unless it stands there for longer than so (s). (A train before its time is held all the same, `isHeld`.)
        static let heldS = 60.0
        /// A train is surely at its stop within so many metres of where it halts, and once the place in it is known as well as this (m). Any other may be held at a signal before it.
        static let surely = (metres: 35.0, seat: 30.0)
        /// Unsure, but so long at a stand (s) and no more than so long before it was expected there: rather there than not.
        static let likely = (standsS: 8.0, earlyS: 5.0)
        /// From a signal it takes at least so long to the stop (s).
        static let movesUpS = 20.0
        /// So much doubt (`weigh`), and they are out of it.
        static let doubts = 5.0
        /// So long after a good fix has said that the phone stands still (s) it still does.
        static let stillS = 30.0
        /// For so long (s) they have to say that it is elsewhere on its way.
        static let movesS = 4.0
    }

    /// - Parameter shown: where the map has it now: it goes on from there
    init(
        id: String,
        way: OwnWay,
        length: Double,
        run: Int = 0,
        at fix: LiveFix,
        place s: Double,
        seat: Double? = nil,
        shown: Double? = nil,
        entry: Entry? = nil
    ) {
        (self.id, self.way, self.length, self.run) = (id, way, length, run)
        seatVariance = pow(length / 4, 2)
        let t = fix.time / 1000
        fixedAt = t
        filter = OwnFilter(
            at: s,
            speed: fix.speed ?? 0,
            t: t,
            sigma: max(5, fix.accuracy),
            speedSigma: fix.speed == nil ? 8 : 1.5,
            pull: Self.pull(way.mode)
        )
        if let seat { self.seat = room(seat); seatVariance = pow(12, 2) }
        seatDrawn = self.seat
        place = shown
        self.entry = entry
    }

    /// So far beside its way (m) a vehicle goes: over the water nobody has laid a track.
    static func wide(_ m: Kante_V1_Mode) -> Double {
        m == .boat ? 90 : 20
    }
    private static func pull(_ m: Kante_V1_Mode)
        -> Double
    {
        switch m { case .rail: 0.45; case .boat, .cableway, .lift, .funicular: 0.3; default: 0.8 }
    }
    private static func haltsOff(_ m: Kante_V1_Mode) -> Double {
        m == .rail ? Tuning.haltsOff.rail : Tuning.haltsOff.other
    }
    /// Nobody sits before the front or behind the rear.
    private func room(_ x: Double) -> Double {
        let most = max(0, length / 2 - 3); return min(most, max(-most, x))
    }

    // MARK: What comes in

    /// More of its way, or other times. false: it has nothing to do with the way it is on.
    @discardableResult mutating func take(_ hops: [VehicleHop], base: Int = 0) -> Bool {
        let marks = [filter?.s, place, coast?.s, halt?.stop].map { $0.flatMap { way.mark(at: $0) } }, was = way
        // (where it turns round two runs meet: it is on the one it was on)
        let on = way.isEmpty ? 0 : way.pieces[way.index(at: middle(filter?.t ?? 0)?.s ?? way.start)].seq
        let times = Dictionary(was.pieces.filter(\.isTimed).map { ($0.seq, $0.hop.arr) }) { a, _ in a }
        guard way.take(hops, base: base) else { way = was; return false }
        // (the same place on it: where more of its way is known, that is longer or shorter by some metres)
        func new(_ k: Int) -> Double? {
            guard let m = marks[k], let s = way.metres(of: m) else { return nil }
            guard k < 3, m.share > 0, m.share < 1, let old = was.metres(of: m), let p = was.point(at: old),
                  let hit = way.project(
                      p,
                      run: way.run(at: s),
                      in: (s - 150) ... (s + 150)
                  ), abs(hit.right) < 15 else { return s }
            return hit.s
        }
        // (the engine has it later than before: that is what was measured already, and not added to it. What it says beyond that is news)
        if case let p = way.pieces[way.index(at: new(1) ?? new(0) ?? way.start)], p.isTimed, let then = times[p.seq],
           case let more = p.hop.arr - then, abs(more) > 1
        {
            func told(_ l: Double) -> Double {
                l > 0 ? max(0, l - more) : min(0, l - more)
            }
            late = late.map(told)
            lateNext = lateNext.map(told)
            if let l = left {
                let known = min(l.held, max(0, more))
                left = (l.seq, l.late - (more - known), l.held - known)
            }
            if let c = coast { coast!.late = told(c.late) }
        }
        if let s = new(0), let was = filter?.s { filter?.move(by: s - was) }
        if let s = new(1) { place = s }
        if let s = new(2) { coast?.s = s }
        if let s = new(3) { halt?.stop = s }
        if let s = place { way.forget(behind: s) }
        run = way.run(ofStop: on) ?? min(run, way.runCount - 1)
        return true
    }

    /// The middle of the vehicle at `now` by the fixes alone.
    private func middle(_ now: Double) -> (s: Double, v: Double)? {
        filter.map { f in let x = f.ahead(to: now), b = way.bounds(ofRun: run); return (
            min(b.upperBound, max(b.lowerBound, x.s - seat)),
            x.v
        ) }
    }

    /// - Parameter stands: where the middle of the vehicle is when it stands at the stop at a metre of the way (some halt with their front at a mark)
    mutating func take(_ fix: LiveFix, stands: (Double) -> Double = { $0 }) {
        let t = fix.time / 1000
        guard fix.accuracy <= Tuning.good, t > (filter?.t ?? -.infinity) + 0.05 else { return }
        if turned(fix) { return }
        let goes = goes(fix), pace = fix.speed ?? (goes.v > 0 ? goes.v : nil)
        weigh(fix, t, goes.v, goes.course)
        let guess = filter?.ahead(to: t).s ?? 0, wide = 150 + 4 * fix.accuracy + 15 * min(60, t - (filter?.t ?? t))
        // (after a tunnel it may be anywhere on it)
        let isBlind = coast != nil, b = way.bounds(ofRun: run), gap = t - (filter?.t ?? t)
        let range = isBlind ? (min(guess, b.upperBound) - 3000 - 60 * gap) ... (b.upperBound + OwnWay.beyond) :
            (guess - wide) ... (guess + wide), most = max(Self.wide(way.mode) + 10, 2.5 * fix.accuracy)
        guard let hit = isBlind ? again(fix, range, most, gap) : way.project(fix.coordinate, run: run, in: range),
              abs(hit.right) < most
        else {
            // (on its way all the same, but far from where it is thought to be: what came before was wrong, once some seconds say so)
            guard !isBlind, fix.accuracy <= 25, let v = fix.speed, v > 3,
                  let there = way.project(fix.coordinate, run: run, in: (guess - 3000) ... (guess + 3000)),
                  abs(there.right) < Self.wide(way.mode) + 10,
                  fix.course.map({ LiveGeo.turn($0, there.course) < 40 }) != false
            else { return beside(fix, t, guess) }
            if let w = moved, t - w.last < 10, abs(there.s - w.s - v * (t - w.since)) < 40 + 4 * (t - w.since) {
                moved!.last = t
                guard t - w.since >= Tuning.movesS else { return beside(fix, t, guess) }
                filter = OwnFilter(
                    at: there.s,
                    speed: v,
                    t: t,
                    sigma: max(4, fix.accuracy),
                    speedSigma: 1.5,
                    pull: Self.pull(way.mode)
                )
                (off, moved, late, lateNext, fixedAt) = ([], nil, nil, nil, t)
            } else { moved = (t, there.s, t); beside(fix, t, guess) }
            return
        }
        (off, moved) = ([], nil)
        if t - fixedAt > 35 { (overdue, foot) = (nil, nil) }
        fixedAt = t
        goesOnFoot(fix, pace, t, beside: abs(hit.right))
        // (after a tunnel the first good fix says where it is)
        let before = filter
        if isBlind, let c = coast, case let miss = abs(hit.s - seat - c.s), miss > 40 || gap > 20 {
            let v = fix.speed ?? c.v
            if fix.accuracy > 25, miss > 600 { return }
            // (further off than it can have gone wrong in that time: a second one has to say the same)
            if miss > 60 + 8 * gap + fix.accuracy,
               strange
                   .map({ t - $0.t < 60 && abs(hit.s - $0.s - v * (t - $0.t)) < 60 + 6 * (t - $0.t) }) != true
            { strange = (
                t,
                hit.s
            ); return }
            filter = OwnFilter(
                at: hit.s,
                speed: v,
                t: t,
                sigma: max(4, fix.accuracy),
                speedSigma: fix.speed == nil ? 6 : 1.5,
                pull: Self.pull(way.mode)
            )
        } else if filter?.take(
            at: hit.s,
            accuracy: fix.accuracy,
            speed: fix.speed,
            speedAccuracy: fix.speedAccuracy,
            t: t
        ) == .off { return }
        strange = nil
        coast = nil
        stand(t, fix, pace, stands, before?.s)
        // (held before a stop: how late it is there nobody knows before it has come)
        if stop != nil, isHeld(t) {
            if (fix.speed ?? 0) < 0.7 { left?.held += min(30, max(0, t - lateAt)) }
            lateAt = t
            return
        }
        // (at a stop it is as late as the stop says, wherever at the platform it stands)
        if let at = standsAt {
            late = way.late(at: at, t) ?? late
            (lateNext, lateAt) = (late, t)
            left = way.pieces.first { $0.start > at - 1 }.map { ($0.seq, late ?? 0, 0) }
            return
        }
        guard let m = middle(t), let l = way.late(at: m.s, t) else { return }
        if (fix.speed ?? m.v) < 0.7, before != nil { left?.held += min(30, max(0, t - lateAt)) }
        late = late.map { $0 + (l - $0) * min(1, max(0, t - lateAt) / 10) } ?? l
        // (at a stop it may be early or in time: what counts is when it goes)
        if l == 0 { late = 0 }
        lateAt = t
        lateNext = late.map { arrives($0, m.s, t) }
    }

    /// How late it is likely to be at the next stop, being so late now: nobody knows how fast it goes where, and what it is behind in the middle of a long way is made up for before the next stop, but for what it was held for.
    private mutating func arrives(_ late: Double, _ s: Double, _ t: Double) -> Double {
        let p = way.pieces[way.index(at: s)], span = p.hop.arr - p.hop.dep
        guard p.isTimed, span > 1 else { return late }
        if left?.seq != p.seq { left = left.flatMap { $0.seq < p.seq ? (p.seq, late, 0) : nil } }
        // (one that they were found in on its way may have been as late all along)
        guard let l = left else { return late }
        let f = min(1, max(0, (t - late - p.hop.dep) / span)), odd = pow(0.2 * span, 2) * 4 * f * (1 - f),
            real = pow(20, 2) + pow(0.03 * span, 2), sure = l.late + l.held
        return sure + (late - sure) * real / (real + odd)
    }

    /// Where a fix after a gap is on the way: a line that crosses itself comes by there twice, and it is on the pass that lies in its direction and near where it should be by now.
    private func again(_ fix: LiveFix, _ range: ClosedRange<Double>, _ most: Double, _ gap: Double) -> OwnWay.Hit? {
        let to = (coast?.s ?? 0) + seat
        func odd(_ h: OwnWay.Hit) -> Double {
            let turned = (fix.speed ?? 0) > 2.5 ? fix.course.map { LiveGeo.turn($0, h.course) } ?? 0 : 0
            return pow(h.right / (4 + fix.accuracy), 2) / 2 + pow((h.s - to) / (80 + 6 * gap), 2) / 2 +
                (turned > 50 ? 20 : 0)
        }
        return way.passes(fix.coordinate, run: run, in: range, within: most).min { odd($0) < odd($1) }
    }

    /// A fix beside the way. Between houses it may be a hundred metres off for a minute and call itself good: they are out of the vehicle where they go on foot there, or stay there after a stop, or come away from its way, or stay beside it for long.
    private mutating func beside(_ fix: LiveFix, _ t: Double, _ guess: Double) {
        // (how fast they go is right all the same; but whoever is out of it may go on in another one)
        if let v = fix.speed, t - (off.first?.t ?? t) < 60 { filter?.go(on: v, fix.speedAccuracy, to: t) }
        guard let near = way.project(fix.coordinate, run: run, in: (guess - 1500) ... (guess + 1500)),
              fix.accuracy <= Tuning.sharp || abs(near.right) > Tuning.clear * fix.accuracy else { return }
        off.append((t, fix.coordinate, abs(near.right)))
        guard let a = off.first, off.count >= Tuning.beside.fixes, t - a.t >= Tuning.beside.seconds else { return }
        let gone = LiveGeo.distM(a.at, fix.coordinate), pace = gone / (t - a.t),
            isSlow = pace < 2.2 && (fix.speed ?? pace) < 2.3
        if isSlow && (gone > 25 + fix.accuracy / 2 || halt != nil && t - a.t > Tuning.beside.standing) ||
            abs(near.right) > max(
                300,
                a.beside + 150
            ) || t - a.t > Tuning.beside.atMost { out = .beside }
    }

    /// Each fix says a little of whether they are still in it: how far beside its way it is, measured by how wrong it may be, whether it goes another way, and whether they go on foot. What is wrong now is so for some 25 s: only
    /// what lasts counts, however rough the fixes are.
    private mutating func weigh(_ fix: LiveFix, _ t: Double, _ v: Double, _ course: Double?) {
        let guess = filter?.ahead(to: t).s ?? 0, since = t - weighedAt
        weighedAt = t
        var near = way.project(fix.coordinate, run: run, in: (guess - 1500) ... (guess + 1500))
        // (a road that it drives in and back out lies there twice: the pass on which they are thought to be counts while it fits, though the other one is nearer)
        if v > 3, let c = course, let n = near, LiveGeo.turn(c, n.course) > 55,
           case let r = 30 + 2 * fix.accuracy, let here = way.project(
               fix.coordinate,
               run: run,
               in: (guess - r) ... (guess + r)
           ), abs(here.right) < max(Self.wide(way.mode) + 10, 2.5 * fix.accuracy),
           LiveGeo.turn(c, here.course) <= 55 { near = here }
        let beside = max(0, abs(near?.right ?? 500) - Self.wide(way.mode) / 2) / (0.55 * fix.accuracy + 3)
        var says = min(2, beside * beside / 2 - 1)
        if v > 3, let c = course, let near, case let turn = LiveGeo.turn(c, near.course) {
            // (errors that stay for a while do not change where it goes)
            says = turn > 55 ? fix.speed == nil ? 1 : 6 : says > 0 ? says * 0.2 : -6
        } else if v > 3 { says = says > 0 ? says * 0.5 : -6 } else if v > 0.5,
                                                                      v <
                                                                      2.3
        {
            says += needsProof && !isFromStop && beside == 0 ?
                2 : 3
        }
        // (one alone may be a cell tower's, and so is one without a speed from a phone that gives speeds)
        let wasOdd = isOdd, isTower = hasSpeeds && fix.speed == nil
        if fix.speed != nil { hasSpeeds = true }
        if !isTower { isOdd = says > 0 }
        doubt = max(0, doubt + says * min(says > 0 && !wasOdd ? 2 : 15, since) / (isTower ? 100 : 25))
        if doubt > Tuning.doubts { out = v > 3 ? .beside : .onFoot }
    }

    /// How fast and where to somebody goes: what the phone says, else by the places of the last seconds, as far as they are further apart than they may be wrong.
    private mutating func goes(_ fix: LiveFix) -> (v: Double, course: Double?) {
        if weighed == nil || fix.time - weighed!.time > 40000 { weighed = fix }
        if let v = fix.speed { weighed = fix; return (v, fix.course) }
        guard let was = weighed, case let s = (fix.time - was.time) / 1000, s >= 8 else { return (0, nil) }
        let d = LiveGeo.distM(was.coordinate, fix.coordinate)
        if s > 15 { weighed = fix }
        return d > 1.5 * (was.accuracy + fix.accuracy) ? (d / s, LiveGeo.bearing(was.coordinate, fix.coordinate)) : (
            0,
            nil
        )
    }

    /// No vehicle goes at the pace of somebody on foot for more than a minute.
    private mutating func goesOnFoot(_ fix: LiveFix, _ pace: Double?, _ t: Double, beside: Double) {
        guard let v = pace, v < 2.3, v > 0.4 || foot != nil else { foot = nil; return }
        guard let a = foot else { foot = (t, fix.coordinate); return }
        let gone = LiveGeo.distM(a.at, fix.coordinate)
        // (but in a jam, past works or into a harbour: there it is no proof before their stop)
        let isProven = !needsProof || isFromStop || beside > Self.wide(way.mode) / 2 + fix.accuracy / 2
        if isProven, t - a.since > Tuning.onFoot.seconds,
           gone > Tuning.onFoot.metres + fix.accuracy { out = .onFoot }
        // (it stands, or they do)
        if t - a.since > 20, gone < 0.4 * (t - a.since) { foot = nil }
    }

    /// At the end of a run the train goes back the way it came, and who sat in front sits at the back.
    private mutating func turned(_ fix: LiveFix) -> Bool {
        guard run + 1 < way.runCount, let f = filter, case let end = way.bounds(ofRun: run).upperBound,
              case let isThere = halt?.stop == end, isThere || (coast?.s ?? f.s - seat) > end - 60,
              case let least = max(fix.speed == nil ? 25 : 12, 1.2 * fix.accuracy), (fix.speed ?? 2) > 1.5,
              let old = way.project(fix.coordinate, run: run, in: (end - 700) ... (end + OwnWay.beyond)),
              old.s < (isThere ? end + seat : f.s) - least,
              let hit = way.project(fix.coordinate, run: run + 1, in: (end - OwnWay.beyond) ... (end + 900)),
              abs(hit.right) < max(Self.wide(way.mode) + 10, 2.5 * fix.accuracy) else { return false }
        turn()
        fixedAt = fix.time / 1000
        filter = OwnFilter(
            at: hit.s,
            speed: fix.speed ?? 3,
            t: fixedAt,
            sigma: max(4, fix.accuracy),
            speedSigma: 1.5,
            pull: Self.pull(way.mode)
        )
        coast = nil
        place = max(place ?? end, end)
        return true
    }
    private mutating func turn() {
        run += 1
        (seat, seatDrawn) = (-seat, -seatDrawn)
        (halt, stoodSince, isAtHalt, foot, walked) = (nil, nil, false, nil, nil)
        (arrivedAt, guessedAt) = (nil, nil)
        (isSure, hasGoneOn) = (false, false)
    }

    /// Standing at a stop tells where in the vehicle the phone is: that stands at its place there. And who walks along the platform has got off.
    private mutating func stand(
        _ t: Double,
        _ fix: LiveFix,
        _ pace: Double?,
        _ stands: (Double) -> Double,
        _ was: Double?
    ) {
        guard let f = filter else { return }
        let u = fix.speed ?? f.v
        if let v = fix.speed, v < 0.5, fix.accuracy <= Tuning.sharp { stillAt = t }
        // (it has gone on without a signal)
        if let h = halt, abs(f.s - seat - h.stop) > length + 150 { isAtHalt = false }
        let stop = way.stops.map { ($0, abs(stands($0) + seat - f.s)) }.min { $0.1 < $1.1 },
            isThere = stop.map { $0.1 < length / 2 + 60 } ?? false
        // (through the standing train one walks as well: they are out of it once they are beyond its ends, or still go about there when it should be gone)
        if let u = pace, u > 0.5, u < 2.3, isThere, halt != nil, walked == nil { walked = (t, f.s) }
        if u >= 2.3 { walked = nil }
        if let w = walked, let (at, _) = stop, t - w.since > 14, abs(f.s - w.from) > max(14, fix.accuracy) {
            let gone = way.when(at: at).map(\.upperBound) ?? .infinity
            // (nobody knows for sure how long a train is)
            let end = (way.mode == .rail ? max(100, length) : length / 2) + 25 + fix.accuracy / 2
            if abs(f.s - stands(at)) > end || t - w.since > 40 && t > gone + max(0, late ?? 0) + 45 { out = .platform }
        }
        guard u < 0.5, f.v < 0.6 else {
            stoodSince = nil
            if u > 3 {
                if fix.speed != nil, halt != nil { hasGoneOn = true }
                // (one that was held before the stop is under way again at once)
                if let h = halt, hasGoneOn && isHeld(t) || abs(f.s - seat - h.stop) > 40 { isAtHalt = false }
                halt = halt.flatMap { abs($0.stop - f.s) > length + 200 ? nil : $0 }
            }
            return
        }
        if stoodSince == nil { stoodSince = t }
        guard t - stoodSince! >= 4, isThere, let s = stop?.0 else { return }
        // (what the place in it, where it halts and the fixes explain; further off it is held before the stop)
        func isNear() -> Bool {
            let gap = abs(stands(s) + seat - f.s), seats = min(length / 2, 2 * seatSigma),
                halts = 2 * (pow(Self.haltsOff(way.mode), 2) + pow(f.sigma, 2)).squareRoot()
            guard way.mode == .rail else {
                isSure = gap < max(25, (seats * seats + halts * halts).squareRoot())
                return isSure
            }
            // (in the last coach of a train that halts further back than others both add up. So they do at a signal: that much says only that it may be there)
            isSure = gap < Tuning.surely.metres && seatSigma < Tuning.surely.seat
            return gap < seats + halts
        }
        if halt?.stop != s {
            halt = (s, stoodSince!, stoodSince!, seat, seatVariance)
            (isAtHalt, arrivedAt, guessedAt) = (true, isNear() ? stoodSince : nil, nil)
            hasGoneOn = false
        } else if halt!.since != stoodSince! {
            // (it has moved up at the same stop: that is where it halts)
            (seat, seatVariance, halt!.since) = (halt!.seat, halt!.variance, stoodSince!)
            isAtHalt = true
            // (and it has come there only now, if it was held before it)
            if hasGoneOn, !isSure, expected.map { halt!.from < $0 - Tuning.likely.earlyS } ?? true { (
                halt!.from,
                arrivedAt,
                guessedAt,
                overdue
            ) = (stoodSince!, nil, nil, nil) }
            hasGoneOn = false
            if !isSure, isNear() { arrivedAt = arrivedAt ?? stoodSince }
        } else {
            // (so long nothing holds it before a stop, most of the time: that lies elsewhere than the map has it)
            if t - stoodSince! > Tuning.heldS {
                guessedAt = guessedAt ?? t
            }
            return
        }
        let seen = f.s - stands(s)
        guard abs(seen) < length / 2 + 40 else { return }
        let before = seatVariance + pow(Tuning.walksOff, 2),
            r = pow(Self.haltsOff(way.mode), 2) + pow(f.sigma, 2),
            g = before / (before + r)
        seat = room(seat + g * (seen - seat))
        seatVariance = before * (1 - g)
    }

    // MARK: Where it is

    struct Now: Sendable {
        /// Where it is shown, its speed, and where in it the phone is.
        var s: Double, v: Double, seat: Double
        /// It was put there, as it had been too far off to go there.
        var jumped = false
    }

    /// Moves what is shown on to `now`.
    /// - Parameter onTrial: that they are in it is not clear yet: the dot does not go back to it
    mutating func show(at now: Double, onTrial: Bool = false) -> Now {
        let isFirst = at == nil, since = at.map { now - $0 } ?? 0, dt = min(1, max(0, since))
        // (nobody has seen it for a while: it is where it is)
        if since > 2.5 { place = nil }
        at = max(at ?? now, now)
        let isStanding = filter.map { $0.v < 0.4 } ?? false, age = now - (filter?.t ?? -.infinity)
        var to: (s: Double, v: Double)
        if let m = middle(now), age <= (isStanding && (stop == nil || isUnsure) ? Tuning.blindStanding : Tuning.blind) {
            to = m
            to.s += seat - seatDrawn
        } else {
            goOn(to: now)
            to = coast.map { ($0.s, $0.v) } ?? (place ?? way.start, 0)
        }
        let b = way.bounds(ofRun: run)
        to.s = min(coast == nil ? b.upperBound : way.end, max(b.lowerBound, to.s))
        if entry != nil { return enter(to, now, onTrial: onTrial) }
        // (the place in the train is put right while it goes, a little of the way at a time: nobody sees that)
        let much = seat - seatDrawn, step = 0.04 * speed * dt
        guard let was = place else {
            seatDrawn = seat
            if let m = middle(now), coast == nil { to.s = m.s }
            (place, speed) = (to.s, max(0, to.v))
            return Now(s: to.s, v: speed, seat: seatDrawn, jumped: true)
        }
        let gap = to.s - was
        // (far behind where it is drawn: it waits there until the train has come, and goes back only where good fixes say so for a while, or rough ones for long)
        behind = gap < -max(45, 5 * to.v) ? behind ?? now : nil
        // (nor does it wait as they get in)
        if !isFirst, let b = behind, now - b < (gap > -300 && weighed.map { $0.accuracy > 25 } ?? true ? 45 : 4) {
            speed = max(0, speed - 4 * dt)
            place = was + speed * dt
            return Now(s: place!, v: speed, seat: seatDrawn)
        }
        if gap > max(80, 6 * to.v) || behind != nil {
            behind = nil
            seatDrawn = seat
            if let m = middle(now), coast == nil { to.s = m.s }
            (place, speed) = (to.s, max(0, to.v))
            return Now(s: to.s, v: speed, seat: seatDrawn, jumped: true)
        }
        seatDrawn += min(step, max(-step, much))
        // Standing, it stands: the fixes wander about by some metres.
        if to.v < 0.3, speed < 0.3, gap < 5 { speed = 0; return Now(s: was, v: 0, seat: seatDrawn) }
        // (ahead of its place it goes slower until that has come: it does not stand still while the train goes)
        let want = max(0, to.v > 3 ? 0.35 * to.v : 0, min(to.v + gap / 1.5, max(1.6 * to.v, to.v + 6))), pull = min(
            4,
            1.5 + abs(gap) / 20
        )
        speed = max(0, speed + min(pull * dt, max(-pull * dt, want - speed)))
        place = was + speed * dt
        return Now(s: place!, v: speed, seat: seatDrawn)
    }

    /// The first second of it: the vehicle goes to where they are, and never the dot to where the vehicle was drawn.
    private mutating func enter(_ to: (s: Double, v: Double), _ now: Double, onTrial: Bool) -> Now {
        // (what `show` has added for a seat that is not drawn yet)
        let s = to.s - (seat - seatDrawn), isFirst = entry!.since == nil
        seatDrawn = seat
        if isFirst {
            let gap = entry!.body.map { $0 - s }
            entry!.body = gap.flatMap { Entry.glides.contains($0) ? $0 : nil }
            entry!.last = entry!.dot
            entry!.dot -= s + seat
            entry!.since = now
        }
        let e = entry!, u = min(1, max(0, (now - e.since!) / Entry.takesS)), left = 1 - u * u * (3 - 2 * u)
        let on = s + (e.body ?? 0) * left, dot = s + seat + e.dot * left
        // (it waits there for the vehicle to come up, as a rough fix may have had it too far on: but not for long, or it would hang ahead of one that halts)
        let since = now - e.since! - Entry.takesS - Entry.waitsS, gap = e.last - dot
        if entry!.returns == nil, !onTrial, since > 0, gap > Entry.hangs { entry!.returns = now }
        var last = max(e.last, dot)
        if let r = entry!.returns { last = dot + max(0, gap) * max(0, 1 - (now - r) / Entry.backS) }
        else { entry!.last = last }
        (place, speed) = (on, max(0, to.v))
        (ahead, aside) = (last - on - seat, (e.east * left, e.north * left))
        if u >= 1, dot >= last { (entry, ahead, aside) = (nil, 0, (0, 0)) }
        return Now(s: on, v: speed, seat: seat, jumped: isFirst && e.body == nil)
    }

    /// Without a signal: on at the speed it had, which goes over into the usual one, and from as late as it was slowly back to what its times say. It halts at the stops.
    private mutating func goOn(to now: Double) {
        if coast == nil {
            guard let f = filter, let m = middle(f.t) else { return }
            // (one that was still speeding up goes on doing so, but no train that is fast already gets much faster; else it keeps its speed at first)
            let usual = profile(m.s, running: true), extra = usual.map { m.v < 1 || f.a > 0.3 ? max(
                m.v,
                min($0, max(m.v + 3, 28))
            ) - $0 : m.v - $0 } ?? 0
            var c = Coast(s: m.s, v: max(0, m.v), t: f.t, since: f.t, late: late ?? 0, extra: extra, arrived: nil)
            // (one that was about to halt at a stop does, though it may be a little beyond the place where they do)
            let halts = m.s + m.v * m.v / (2 * OwnMotion.of(way.mode).brake)
            if m.v < 1 || f.a < -0.15, let e = way.stops.min(by: { abs($0 - halts) < abs($1 - halts) }),
               abs(e - halts) < 70, e > m.s - 70
            {
                // (one at a signal has not come there yet; one that is past the stop's point is at no signal before it)
                if !(stop != nil && isUnsure && e > m.s + 1), m.v < 1 || e <= m.s + 1 { (c.s, c.v, c.arrived) = (
                    e,
                    0,
                    stop?.since ?? f.t
                ) }
                c.extra = 0
            }
            coast = c
        }
        guard var c = coast else { return }
        while c.t < now - 1e-6 {
            let dt = min(now - c.t > 30 ? 1 : 0.25, now - c.t), t = c.t + dt, k = way.index(at: c.s + 0.3),
                p = way.pieces[k], motion = p.hop.way?.motion
            c.t = t
            let own = OwnMotion.of(way.mode), up = motion?.accel ?? own.accel, down = motion?.brake ?? own.brake,
                late = c.late * exp(-(t - c.since) / Tuning.backS)
            if c.s >= way.end - 0.5 { (c.s, c.v, c.arrived) = (way.end, 0, c.arrived ?? t); continue }
            if c.s - p.start < 0.5, c.v < 0.5 {
                // At a stop, until it leaves.
                c.v = 0
                if c.arrived == nil { c.arrived = t }
                guard t >= p.hop.dep + max(0, late), k == 0 || t - c.arrived! >= min(own.dwell, 20) else { continue }
                // (clear of the stop, or it would be at it again with the next step)
                (c.arrived, c.v, c.s) = (nil, 0.5, p.start + min(0.6, p.length / 2))
            }
            let left = p.end - c.s, soon = (2 * down * max(0, left)).squareRoot()
            let usual = profile(c.s, running: true) ?? max(5, c.v), keeps = exp(-(t - c.since) / Tuning.keepS),
                extra = c.extra * keeps
            let behind = way.timed(at: t - late).map { ($0 - c.s) / 60 } ?? 0
            let want = min(
                soon,
                max(0.2 * usual, usual + extra + (1 - keeps) * min(0.25 * usual, max(-0.25 * usual, behind)))
            )
            c.v = max(0, c.v + min(up * dt, max(-1.4 * down * dt, want - c.v)))
            c.s = min(p.end, c.s + max(c.v, 0.2) * dt)
            if p.end - c.s < 0.3 { (c.s, c.v) = (p.end, 0) }
        }
        coast = c
        // (it has turned round)
        while run < way.run(at: c.s) { turn() }
    }

    /// How fast it goes there by its times; `running`: between speeding up and braking.
    private func profile(_ s: Double, running: Bool = false) -> Double? {
        let p = way.pieces[way.index(at: s + 0.3)]
        guard let m = p.hop.way?.motion, case let x = max(1, s - p.start),
              case let left = max(0, p.end - s) else { return nil }
        return running ? m.cruise : min(m.cruise, (2 * m.accel * x).squareRoot(), (2 * m.brake * left).squareRoot())
    }

    // MARK: What follows from it

    /// Whether the phone says where it is, or only the times do.
    func isSeen(_ now: Double) -> Bool {
        filter
            .map { now - $0.t <= ($0.v < 0.4 && (stop == nil || isUnsure) ? Tuning.blindStanding : Tuning.blind) } ??
            false
    }
    /// The place of the middle now, without moving anything.
    var middle: Double { place ?? (filter.map { $0.s - seat } ?? way.start) }
    var isStanding: Bool { speed < 0.3 }
    /// The last fixes are beside its way, or somebody walks about.
    var isAside: Bool { !off.isEmpty || foot.map { fixedAt - $0.since > 15 } == true }
    /// Nothing speaks for their being out of it: nobody goes on foot, the last fixes are on its way, and it has not stood longer at a stop than it should. Only then its times are theirs.
    /// - Parameter mayWait: it stands where they do not get off: that it has not gone yet is no more than that, as long as the phone is seen to stand still
    func isCertain(_ t: Double, mayWait: Bool = false) -> Bool {
        doubt < 1 && !isAside && walked.map { t - $0.since < 8 } != false &&
            (mayWait && t - stillAt < Tuning.stillS || overdue.map { t - $0 < 15 } != false)
    }
    /// The metre of the stop it stands at.
    private var standsAt: Double? { stoodSince.flatMap { since in halt.flatMap { $0.since == since ? $0.stop : nil } } }
    /// The stop from which it has not gone on, though somebody may walk about there: which, and since when.
    var waits: (seq: Int, since: Double)? { isAtHalt ? halt.flatMap { h in
        way.pieces.first { abs($0.end - h.stop) < 0.5 }.map { (
            $0.seq,
            h.from
        ) }
    } : nil }
    /// The same, but only once it is surely there: one at the lights before it is not, and nobody gets off there.
    var isAt: (seq: Int, since: Double)? { waits.flatMap { w in (arrivedAt ?? guessedAt).map { (w.seq, $0) } } }
    /// …and only because it has stood there for so long.
    var isGuess: Bool { arrivedAt == nil && guessedAt != nil }
    /// The same, where nothing else explains that it stands there: a train that is held at a signal before a platform is not.
    var isSurelyAt: (seq: Int, since: Double)? { isSure || way.mode != .rail ? isAt : nil }
    /// It stands at a stop or is held before it: nobody can tell.
    var isUnsure: Bool { waits != nil && isSurelyAt == nil }
    /// When it is expected at the stop where it stands or is held. (One that runs early and stands before the platform waits there: that it was early so far does not count.)
    var expected: Double? {
        waits.flatMap { w in way.pieces.first { $0.seq == w.seq } }
            .flatMap { $0.isTimed ? $0.hop.arr + max(0, lateNext ?? late ?? 0) : nil }
    }
    /// It is unsure, and too early to be there: rather held before it than there.
    func isHeld(_ now: Double) -> Bool {
        isUnsure && way.mode == .rail && (isAt == nil || expected.map { now < $0 - Tuning.likely.earlyS } ?? true)
    }
    /// The stop it stands at, surely, or as far as can be told by now: it has stood for some seconds, and was expected there by this time. (A notice a little early is better than none.)
    func standsLikely(at now: Double) -> Int? {
        if let s = isSurelyAt { return s.seq }
        guard let a = isAt, !isGuess, stop?.seq == a.seq, expected != nil else { return nil }
        return now - a.since >= Tuning.likely.standsS && !isHeld(now) ? a.seq : nil
    }
    /// How sure the place in it is (m).
    var seatSigma: Double { seatVariance.squareRoot() }
    /// The vehicle still comes to them.
    var isEntering: Bool { entry != nil }
    /// Without a signal: the stop it has come to by its times, and when.
    var coastedTo: (seq: Int, t: Double)? {
        coast.flatMap { c in c.arrived.flatMap { t in way.pieces.last { abs($0.end - c.s) < 1 }.map { ($0.seq, t) } } }
    }
    /// …and it is one where nobody knows for sure when it goes on: where a train turns round, or a boat lies at the pier.
    var waitsLong: Bool {
        way.mode == .boat || halt.map { h in
            run + 1 < way.runCount && abs(way.bounds(ofRun: run).upperBound - h.stop) < 0.5
        } == true
    }
    /// It stands at a stop: which, and since when.
    var stop: (seq: Int, since: Double)? {
        guard let since = stoodSince, let h = halt, h.since == since,
              let k = way.pieces.firstIndex(where: { abs($0.end - h.stop) < 0.5 }) else { return nil }
        return (way.pieces[k].seq, h.from)
    }

    /// Whether it should have gone long ago from the stop where they still are, for so long (s). It leaves none before its time, nor before it has stood there for a while.
    /// - Parameter isExit: they want to get off there: while it is held before it that says nothing of them
    mutating func isOver(_ t: Double, by most: Double, isExit: Bool) -> Bool {
        guard let w = waits,
              let k = way.pieces.firstIndex(where: { $0.seq == w.seq }) else { overdue = nil; return false }
        let isLast = k + 1 >= way.pieces.count || !way.pieces[k + 1].isTimed, goes = isLast ? w.since : max(
            w.since + 30,
            way.pieces[k + 1].hop.dep
        ), wait = isLast ? 60 : most
        guard t > goes, !(isExit && (isHeld(t) || isGuess)) else { overdue = nil; return false }
        overdue = overdue ?? t
        // (seen there for a while after that)
        return t - goes > wait && t - overdue! > min(30, wait / 2)
    }

    struct Times: Sendable, Equatable { var seq: Int, arr: Double, dep: Double? }
    /// When it is at the stops to come, as late as it is now: what it stands longer than it has to it makes up for, and it leaves none before its time.
    func times(at now: Double) -> [Times] {
        guard let late, !way.isEmpty else { return [] }
        let m = middle, soon = lateNext ?? late, l = isSeen(now) ? soon : soon * exp(-(now - lateAt) / Tuning.backS),
            least = OwnMotion.of(way.mode).dwell
        var on = l, out: [Times] = []
        // (without a signal it may have gone on from there by its times)
        let stop = stop.flatMap { s in
            coast.map { c in way.pieces.contains { $0.seq == s.seq && c.s <= $0.end + 0.5 } } ?? true ? s : nil
        }
        let at = stop.flatMap { s in way.pieces.firstIndex { $0.seq == s.seq } } ?? way.index(at: m)
        // (it may be held at a signal: it has not come to that stop, and nothing is said of when it did)
        let isHeld = stop != nil && isHeld(now) && coast?.arrived == nil
        for k in at ..< way.pieces.count {
            let p = way.pieces[k],
                next = way.pieces.indices.contains(k + 1) && way.pieces[k + 1].isTimed ? way.pieces[k + 1].hop.dep : nil
            if out.isEmpty, !isHeld, m >= p.end - 3 || stop?.seq == p.seq {
                // (it stands there)
                let there = coast?.arrived ?? stop?.since ?? p.hop.arr
                let dep = next.map { max($0, now) }
                out.append(Times(seq: p.seq, arr: min(there, dep ?? there), dep: dep))
                on = dep.map { $0 - next! } ?? on
                continue
            }
            guard p.isTimed else { continue }
            let arr = max(p.hop.arr + on, out.isEmpty ? now + (isHeld ? Tuning.movesUpS : 0) : (out.last?.dep ?? now))
            let dep = next.map { max($0, arr + min(least, max(0, $0 - p.hop.arr))) }
            out.append(Times(seq: p.seq, arr: arr, dep: dep))
            if let dep { on = dep - next! }
        }
        return out
    }
}
