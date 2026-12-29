import CoreLocation
import Foundation

// When the watch's pages ask the engine again, and what they still say of the last answer (docs/watch.md). As the iPhone's Now page has it (docs/now.md): often
// while somebody looks at the page, and not at all while nobody does.

nonisolated enum WatchAsks {
    /// So long after an answer (s): a stop's departures, the ways to a place.
    static let boardS = 30.0, waysS = 90.0
    /// Where nothing leaves within half an hour the departures can wait.
    static let quietS = 1800.0, quietBoardS = 120.0
    /// After the first and the second time without an answer. From then on as if there had been one.
    static let pausesS = [2.0, 6.0]
    /// Never the same twice within this time, but for a pull (s).
    static let leastS = 15.0
    /// So far on, the ways are others (m), and so far away the earlier ones say nothing any more.
    static let movedM = 200.0, goneM = 1000.0

    static func next(tried: Double?, fails: Int, every: Double) -> Double {
        guard let tried else { return 0 }
        return tried + (pausesS.indices.contains(fails - 1) ? pausesS[fails - 1] : every)
    }

    /// A stop's departures; never again for a stop the engine does not know.
    static func next(_ b: KeptBoard?, now: Double) -> Double {
        guard let b else { return 0 }
        if b.isUnknown { return .infinity }
        let first = b.upcoming(Date(timeIntervalSince1970: now)).first?.date.timeIntervalSince1970,
            isQuiet = b.fails == 0 && first.map { $0 - now > quietS } ?? false
        return next(tried: b.tried.timeIntervalSince1970, fails: b.fails, every: isQuiet ? quietBoardS : boardS)
    }

    static func metres(_ a: WatchSpot, _ b: WatchSpot) -> Double {
        CLLocation(latitude: a.latitude, longitude: a.longitude)
            .distance(from: CLLocation(latitude: b.latitude, longitude: b.longitude))
    }
}

/// The last answer for the ways to a place, and what has gone wrong since.
nonisolated struct KeptWays: Codable, Equatable, Sendable {
    var ways: [OutsideJourney] = []
    /// The one the engine would take (its id), where it says so.
    var chosen: String?
    /// The id of the way on foot.
    static let walk = "walk"
    /// Where they were asked from.
    var from: WatchSpot?
    /// When they came; nil: never yet.
    var at: Double?
    var tried: Double?
    var fails = 0
    /// The last failure was the network's, not the engine's.
    var isOffline = false

    /// - Parameter name: what the place is called
    func after(_ answer: Result<OutsidePlan.Answer, Error>, to name: String, from: WatchSpot, now: Double) -> KeptWays {
        switch answer {
        case .success(let all):
            let walk = all.walk.map { OutsideJourney(
                id: Self.walk,
                rides: [],
                before: $0.arrive - $0.leave,
                destination: name,
                day: ""
            ) }
            // (where the engine would take none of the rides it would walk)
            return KeptWays(
                ways: all.ways + [walk].compactMap(\.self),
                chosen: all.best ?? walk?.id,
                from: from,
                at: now,
                tried: now
            )
        case .failure(let e):
            var k = self
            (k.tried, k.fails, k.isOffline) = (now, fails + 1, e is URLError)
            return k
        }
    }

    /// Those one can still be in time for. The one to take now first: the engine's choice, and once that has gone as the iPhone picks it: the first to arrive, and of two that arrive together the later
    /// start. Then the others as they leave; those that do not work come where their time is, for they may be the train somebody waits for.
    func left(_ now: Double, here: WatchSpot? = nil) -> [OutsideJourney] {
        if let here, let from, WatchAsks.metres(here, from) > WatchAsks.goneM { return [] }
        let there = ways.filter { $0.isOnFoot || $0.leave >= now - OutsideJourney.grace }
            .sorted { ($0.start(now), $0.end(now), $0.id) < ($1.start(now), $1.end(now), $1.id) }
        let work = there.filter { $0.off(now) == nil }
        guard let best = work.first(where: { $0.id == chosen }) ?? work
            .min(by: { ($0.end(now), -$0.start(now)) < ($1.end(now), -$1.start(now)) }) else { return there }
        return [best] + there.filter { $0.id != best.id }
    }
    /// The one to take now; nil where none works.
    func best(_ now: Double, here: WatchSpot? = nil) -> OutsideJourney? {
        left(now, here: here).first.flatMap { $0.off(now) == nil ? $0 : nil }
    }

    /// The same rides as they were heard of last.
    func latest(_ j: OutsideJourney) -> OutsideJourney? {
        guard !j.isOnFoot, j.rides.allSatisfy({ $0.ask != nil }) else { return nil }
        return ways.first { $0.rides.map(\.ask) == j.rides.map(\.ask) }
    }

    func nextAsk(_ now: Double, here: WatchSpot?) -> Double {
        let due = WatchAsks.next(tried: tried, fails: fails, every: WatchAsks.waysS)
        guard let tried, fails == 0 else { return due }
        let hasMoved = here.flatMap { h in from.map { WatchAsks.metres(h, $0) > WatchAsks.movedM } } ?? false
        // (where there is no way at all there is none in 15 s either)
        return hasMoved || (best(now) == nil && !ways.isEmpty) ? min(due, tried + WatchAsks.leastS) : due
    }

    /// From this age on (s) it is said as of when they are.
    static let freshS = 180.0
    /// "As of 14:05", "No connection · as of 14:05"; nil while they are fresh.
    func status(_ w: OutsideWords, now: Double) -> String? {
        // (once without an answer is not worth a word: it is asked again two seconds later)
        let isFailing = fails >= WatchAsks.pausesS.count
        guard let at else { return isFailing && isOffline ? w.offline : nil }
        let time = OutsideClock.hm(Date(timeIntervalSince1970: at))
        if isFailing, isOffline { return OutsideWords.fill(w.offlineAsOf, time) }
        return isFailing || now - at >= Self.freshS ? OutsideWords.fill(w.asOf, time) : nil
    }
}

nonisolated extension OutsideJourney {
    /// On foot all the way: it leaves whenever they do.
    var isOnFoot: Bool { rides.isEmpty }
    /// Where they come to next, by its name: the stop they get on at, or the one they get off at.
    func nextStop(_ now: Double) -> String? {
        rides.first { $0.arr > now }.map { $0.dep > now ? $0.from : $0.to } ?? rides.last?.to
    }
    func start(_ now: Double) -> Double {
        isOnFoot ? now : leave
    }
    func end(_ now: Double) -> Double {
        isOnFoot ? now + before + after : arrive
    }
}

/// Minutes as every page of the watch counts them: to the minute something leaves in, so that all of them step together with the clock at the top.
nonisolated enum WatchMinutes {
    static func left(_ until: Double, _ now: Double) -> Int {
        max(0, Int((until / 60).rounded(.down)) - Int((now / 60).rounded(.down)))
    }
    /// An hour and more before, the time itself says more.
    static func counts(_ until: Double, _ now: Double) -> Bool {
        left(until, now) < Int(TripNow.countsS / 60)
    }

    /// On foot, from how far it is as the crow flies: streets are a third longer, and 80 m of them take a minute.
    static func walk(_ metres: Double) -> Int {
        max(1, Int((metres * 1.3 / 80).rounded(.up)))
    }
    /// To a stop whose departures are looked at; nil where they are there already, or so far away that nobody is about to walk.
    static func walkThere(_ metres: Double) -> Int? {
        (60 ... 1500).contains(metres) ? walk(metres) : nil
    }
}

nonisolated extension KeptBoard {
    /// What the page of a stop has: a whole hour, for at a large station a dozen trains leave within five minutes, and at a small stop the next few whenever they are.
    static let aheadS = 3600.0, leastRows = 12, mostRows = 90
    func ahead(_ now: Double) -> [OutsideDeparture] {
        let all = upcoming(Date(timeIntervalSince1970: now)),
            soon = all.prefix { Double($0.dep) <= now + Self.aheadS }.count
        return Array(all.prefix(min(Self.mostRows, max(Self.leastRows, soon))))
    }
}

nonisolated extension OutsideDeparture {
    /// Nobody who is so many minutes away on foot still gets it.
    func isTooSoon(_ walk: Int?,
                   _ now: Double) -> Bool
    {
        walk.map { WatchMinutes.left(Double(dep), now) < $0 } ?? false
    }
}

nonisolated extension NearStop {
    /// "Hirschengraben" of "Bern, Hirschengraben": beside where they are nobody needs the town.
    var shortName: String {
        guard let comma = stop.name.range(of: ", ") else { return stop.name }
        let rest = String(stop.name[comma.upperBound...])
        return rest.count < 3 ? stop.name : rest
    }
}
