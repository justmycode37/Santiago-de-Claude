import CoreLocation
import Foundation

/// The first seconds of a ride: whoever stood at a stop where a vehicle is due, and goes off along its way faster than anybody walks, is in it. `OwnDetect` needs a minute of the way to tell one vehicle from the next with nothing else to go by; here the stop and the time say most of it.
/// It may be wrong all the same (somebody runs along the platform): until `OwnDetect` says so too the ride is on trial, and is given up at once where they stand or walk again (`Trial`).
nonisolated struct OwnStart: Sendable {
    /// They went off: since when, from where, and where they are now.
    struct Go: Sendable {
        var since: Double, from: CLLocationCoordinate2D, now: LiveFix, rough: Double
        /// They had come there on foot, and stood for a while.
        var hasWaited: Bool
    }

    enum Tuning {
        /// Seconds of fixes that are kept, and how accurate they have to be (m).
        static let backS = 60.0, good = 65.0
        /// Slower than this they stand, and for so long they have to have stood (m/s, s).
        static let stands = (speed: 0.9, seconds: 3.5, waited: 15.0)
        /// Two speeds one after the other that nobody on foot has without a run-up, and how far they are by then (m).
        static let goes = (first: 2.7, then: 3.3, metres: 8.0)
        /// No tram and no bus sets off harder than this for some seconds, as people stand in it (m/s²; real ones have been seen at 1.1).
        static let hardest = 1.45
        /// Without a speed: so many fixes, each further on at such a pace (m/s), and so far (m, or times the accuracy).
        static let rough = (count: 4, pace: 3.5, metres: 40.0, accuracy: 1.6)
        /// So long before and after its time a vehicle may leave (s): the ride of their journey, and any other.
        static let planned = -120.0 ... 600.0, other = -60.0 ... 180.0
        /// So much has to speak for it, and more than for any other (`OwnDetect.odds`).
        static let least = 1.0, margin = 2.0
        /// So far beyond a stop (m) one may have stood once more, at a light.
        static let beyond = 120.0
    }

    private var fixes: [LiveFix] = []
    /// How fast they went by each of them (m/s). A phone at rest says no speed at all, and one below ground never does: only beside others that have one does that mean something.
    private var speeds: [Double?] = []
    /// When they last went on foot for some seconds, and when faster than that.
    private var walked = -Double.infinity, rode = -Double.infinity, pace: (since: Double, last: Double)?
    /// When the phone said a speed last (ms).
    private var speaksAt = -Double.infinity
    /// When they stood last, and which fixes say so (`Fix.stands`).
    private var stood = -Double.infinity
    /// How hard they have set off since then (m/s²).
    private(set) var pull = 0.0

    /// - Returns: they have just gone off
    mutating func take(_ f: LiveFix) -> Go? {
        guard f.accuracy <= Tuning.good, f.time > (fixes.last?.time ?? 0) else { return nil }
        if f.speed != nil { speaksAt = f.time }
        speeds.append(f.speed ?? pace(to: f))
        fixes.append(f)
        let old = fixes.prefix { $0.time < f.time - Tuning.backS * 1000 }.count
        fixes.removeFirst(old)
        speeds.removeFirst(old)
        let t = f.time / 1000
        if let v = speeds.last!, v < Tuning.stands.speed { (stood, pull) = (t, 0) } else if let p = Self.pull(
            f,
            since: stood
        ) { pull = max(pull, p) }
        let go = f.speed == nil ? byPlaces : bySpeeds
        if let v = f.speed {
            if v > 0.7, v < 2.3 {
                pace = pace.map { t - $0.last < 5 ? ($0.since, t) : (t, t) } ?? (t, t)
                if t - pace!.since >= 4 { walked = t }
            } else { pace = nil }
            if v > 3.5, t - stood > 15 { rode = t }
        }
        return go
    }
    /// How hard they have set off by this fix (m/s²): by the speed that the phone says, some seconds after they stood.
    static func pull(_ f: LiveFix, since stood: Double) -> Double? {
        guard let v = f.speed, f.accuracy < 25, f.speedAccuracy ?? 0 < 2, case let dt = f.time / 1000 - stood, dt >= 4,
              dt < 7 else { return nil }
        return (v - 0.5) / dt
    }
    /// So a car sets off, and nothing of the street's that people stand in.
    static func isTooHard(_ pull: Double, _ mode: Kante_V1_Mode) -> Bool {
        (mode == .tram || mode == .bus || mode == .onDemand) && pull > Tuning.hardest
    }
    /// The fixes since they stood there: they begin a ride with where they sit in it.
    func since(_ t: Double) -> [LiveFix] {
        fixes.filter { $0.time / 1000 > t - 20 }
    }

    /// By the places of the last seconds, where a fix says nothing itself.
    private func pace(to f: LiveFix) -> Double? {
        guard let a = fixes.last(where: { $0.time <= f.time - 2500 }), f.time - a.time < 8000 else { return nil }
        let d = LiveGeo.distM(a.coordinate, f.coordinate)
        // (who has a speed as they go and none now rests, however the fixes wander)
        return d < (speaksAt > f.time - 600_000 ? 0.8 : 0.3) * f.accuracy ? 0 : d / (f.time - a.time) * 1000
    }
    private var bySpeeds: Go? {
        guard let z = fixes.last, let v = z.speed, fixes.count > 3, v >= Tuning.goes.then,
              let before = fixes.dropLast().last, (before.speed ?? 0) >= Tuning.goes.first,
              let k = speeds.lastIndex(where: { ($0 ?? 9) < Tuning.stands.speed }),
              case let since = fixes[k].time / 1000, z.time / 1000 - since < 15 else { return nil }
        let n = speeds[...k].reversed().prefix { ($0 ?? 0) < Tuning.stands.speed }.count,
            stood = fixes[(k + 1 - n) ... k].reversed()
        guard let first = stood.last, since - first.time / 1000 >= Tuning.stands.seconds else { return nil }
        let from = Self.mean(stood.prefix { $0.time / 1000 > since - 8 })
        guard LiveGeo.distM(from, z.coordinate) > max(Tuning.goes.metres, 0.6 * z.accuracy) else { return nil }
        return Go(since: since, from: from, now: z, rough: fixes[k].accuracy,
                  hasWaited: walked > rode && since - first.time / 1000 >= Tuning.stands.waited)
    }
    /// Below ground most phones say no speed, and one place may be a hundred metres off: only what goes on and on counts.
    private var byPlaces: Go? {
        guard let z = fixes.last, fixes.count > Tuning.rough.count + 3 else { return nil }
        for n in Tuning.rough.count ... min(8, fixes.count - 3) {
            let on = Array(fixes.suffix(n)), t = on[0].time / 1000, all = fixes.dropLast(n),
                stood = all.filter { $0.time / 1000 > t - 25 }
            guard stood.count >= 3, let a = stood.first, let b = stood.last, b.time - a.time > 6000,
                  t - b.time / 1000 < 12 else { continue }
            let from = Self.mean(stood), rough = stood.map(\.accuracy).reduce(0, +) / Double(stood.count),
                far = on.map { LiveGeo.distM(from, $0.coordinate) }
            guard stood.allSatisfy({ LiveGeo.distM(from, $0.coordinate) < max(12, 0.8 * rough) }),
                  far.last! > max(Tuning.rough.metres, Tuning.rough.accuracy * max(z.accuracy, rough)),
                  zip(on.indices.dropFirst(), on.indices).allSatisfy({ k, j in
                      far[k] - far[j] > 0.6 * Tuning.rough.pace * (on[k].time - on[j].time) / 1000
                  }),
                  far.last! - far[0] > Tuning.rough.pace * (z.time - on[0].time) / 1000 else { continue }
            return Go(since: b.time / 1000, from: from, now: z, rough: rough, hasWaited: false)
        }
        return nil
    }
    private static func mean(_ all: some Collection<LiveFix>) -> CLLocationCoordinate2D {
        let n = Double(max(1, all.count))
        return .init(
            latitude: all.reduce(0) { $0 + $1.coordinate.latitude } / n,
            longitude: all.reduce(0) { $0 + $1.coordinate.longitude } / n
        )
    }

    // MARK: Which one it is

    /// The one that they went off with: it was due at the stop where they stood, and goes where they go. nil: none, or it may be another one as well.
    /// - Parameter from: the stop where they get on, on the ride of their journey
    static func which(_ go: Go, _ all: [OwnDetect.Candidate], from: Int?) -> (c: OwnDetect.Candidate, run: Int)? {
        let some = all.compactMap { c in fits(go, c, from: c.isPlanned ? from : nil).map { (
            c: c,
            run: $0.run,
            odds: $0.odds
        ) } }
        .sorted { $0.odds != $1.odds ? $0.odds > $1.odds : $0.c.id < $1.c.id }
        // (theirs is it where another one is hardly likelier: it is only on trial, and the others are still looked at)
        let theirs = some.first { $0.c.isPlanned }
        if let theirs, theirs.odds >= Tuning.least, some [0].odds - theirs.odds < Tuning.margin { return (
            theirs.c,
            theirs.run
        ) }
        guard let best = some.first, best.odds >= Tuning.least, go.hasWaited,
              // (two coupled ones are one until they part)
              some.dropFirst().allSatisfy({
                  best.odds - $0.odds >= Tuning.margin || OwnDetect.isSame($0.c, best.c, go.since)
              }) else { return nil }
        let same = some.first { $0.c.isPlanned && OwnDetect.isSame($0.c, best.c, go.since) } ?? best
        return (same.c, same.run)
    }
    private static func fits(_ go: Go, _ c: OwnDetect.Candidate, from: Int?) -> (run: Int, odds: Double)? {
        let reach = c.length / 2 + 25 + go.rough, wide = max(30, 1.5 * go.rough),
            gone = LiveGeo.distM(go.from, go.now.coordinate)
        var best: (run: Int, odds: Double)?
        for h in c.way.halts where from.map({ h.seq >= $0 }) ?? true {
            guard let dep = c.way.when(at: h.at)?.upperBound, dep < .infinity,
                  case let late = go.since - dep, (c.isPlanned ? Tuning.planned : Tuning.other).contains(late)
            else { continue }
            // (where it turns round at a stop it goes on in the next run)
            for n in 0 ..< c.way.runCount where c.way.bounds(ofRun: n).upperBound > h.at + 1 && c.way.bounds(ofRun: n)
                .lowerBound < h.at + 1
            {
                guard let a = c.way.project(go.from, run: n, in: (h.at - reach) ... (h.at + reach + Tuning.beyond)),
                      abs(a.right) < wide,
                      let b = c.way.project(go.now.coordinate, run: n, in: a.s ... (a.s + 2 * gone + 40)),
                      abs(b.right) < wide, b.s - a.s > 0.75 * gone,
                      go.now.course.map({ LiveGeo.turn($0, b.course) < 50 }) != false else { continue }
                // (the train on the next track goes at the same time: beside which one they stood and go now)
                let off = (a.right + b.right) / 2 / (3 + 0.4 * (go.rough + go.now.accuracy) / 2)
                let odds = OwnDetect.odds(late, c) + (c.isPlanned ? OwnDetect.Tuning.planned : 0) - min(
                    4,
                    off * off / 2
                )
                if odds > best?.odds ?? -.infinity { best = (n, odds) }
            }
        }
        return best
    }

    // MARK: Whether it is so

    /// A ride that nothing but its first metres speak for.
    struct Trial: Sendable {
        private let from: CLLocationCoordinate2D, length: Double
        private var fastest = 0.0, slow: Double?, last: LiveFix, mark: LiveFix
        /// Nobody runs so fast, nor so far: a tram that halts at the first light is one.
        private(set) var isRide = false
        private var speaks: Bool

        init(from: CLLocationCoordinate2D, now f: LiveFix, length: Double) {
            (self.from, self.length, last, mark) = (from, length, f, f)
            speaks = f.speed != nil
        }
        /// - Returns: false: they stand or walk again, and nobody has left with them
        mutating func holds(_ f: LiveFix) -> Bool {
            guard f.accuracy <= Tuning.good, f.time > last.time else { return true }
            last = f
            // (without a speed by the places, some seconds apart)
            let t = f.time / 1000, dt = t - mark.time / 1000, d = LiveGeo.distM(mark.coordinate, f.coordinate)
            speaks = speaks || f.speed != nil
            guard let v = f.speed ?? (dt < 2.5 ? nil : d > f.accuracy * (speaks ? 1.5 : 0.5) ? d / dt : 0)
            else { return true }
            mark = f
            // (fixes that wander go as fast as a train)
            if f.speed != nil || !speaks { fastest = max(fastest, v) }
            if v < 2.3 { slow = slow ?? t } else { slow = nil }
            isRide = isRide || fastest > 7 || LiveGeo.distM(from, f.coordinate) > max(80, length / 2 + 40) + f.accuracy
            return isRide || slow.map { t - $0 < (f.accuracy > 25 ? 8 : 2) } ?? true
        }
    }
}
