import CoreLocation
import Foundation
import Synchronization

// When the watch's pages ask the engine again, and what they still say of the last answer (docs/watch.md). As the iPhone's Now page has it (docs/now.md): often
// while somebody looks at the page, and not at all while nobody does.

nonisolated enum WatchAsks {
    /// So long after an answer (s): a stop's departures, the ways to a place, a saved journey that leaves soon.
    static let boardS = 30.0, waysS = 90.0
    /// Where nothing leaves within half an hour the departures can wait.
    static let quietS = 1800.0, quietBoardS = 120.0
    /// After the first and the second time without an answer. From then on as if there had been one.
    static let pausesS = [2.0, 6.0]
    /// Never the same twice within this time, but for a pull (s).
    static let leastS = 15.0
    /// A stop that the engine does not know may be known by then: as the widgets have it (`KeptBoard.nextAsk`).
    static let unknownS = 6 * 3600.0
    /// So far on, the ways are others (m), and so far away the earlier ones say nothing any more.
    static let movedM = 200.0, goneM = 1000.0
    /// This near to a place they are there.
    static let thereM = 250.0
    /// From this age on (s) it is said as of when it is.
    static let freshS = 180.0

    /// (one that was asked for later than now was not: the clock has been put right since)
    static func next(tried: Double?, fails: Int, every: Double, now: Double) -> Double {
        guard let tried, tried <= now else { return 0 }
        return tried + (pausesS.indices.contains(fails - 1) ? pausesS[fails - 1] : every)
    }

    /// A stop's departures.
    static func next(_ b: KeptBoard?, now: Double) -> Double {
        guard let b else { return 0 }
        let tried = b.tried.timeIntervalSince1970,
            first = b.upcoming(Date(timeIntervalSince1970: now)).first?.date.timeIntervalSince1970
        // (one that has departures was known a moment ago: it is asked for as after any failure)
        if b.isUnknown, first == nil { return next(tried: tried, fails: 0, every: unknownS, now: now) }
        let isQuiet = b.fails == 0 && first.map { $0 - now > quietS } ?? false
        return next(tried: tried, fails: b.fails, every: isQuiet ? quietBoardS : boardS, now: now)
    }

    /// The rides of a saved journey: often only where their live times matter, as the iPhone's card of it (`SavedCard.restS`).
    static func next(_ j: OutsideJourney, _ heard: OutsideHeard?, now: Double) -> Double {
        guard j.rides.contains(where: { $0.ask != nil }), !j.isOver(now) else { return .infinity }
        guard let heard else { return 0 }
        let left = j.leave - now, every = heard.fails > 0 || left < 3600 ? waysS : left < 6 * 3600 ? 600 : 3600
        return next(tried: heard.tried, fails: heard.fails, every: every, now: now)
    }

    static func metres(_ a: WatchSpot, _ b: WatchSpot) -> Double {
        CLLocation(latitude: a.latitude, longitude: a.longitude)
            .distance(from: CLLocation(latitude: b.latitude, longitude: b.longitude))
    }
    /// They are at this place already: nobody looks for a way there.
    static func isThere(_ here: WatchSpot?, _ spot: WatchSpot) -> Bool {
        here.map { metres($0, spot) <= thereM } ?? false
    }

    // MARK: The line

    typealias Send = @Sendable (URLRequest) async throws -> (Data, URLResponse)
    /// The app's one line to the engine, which it keeps (`WatchLine`), set as it starts.
    static let line = Mutex<Send?>(nil)
    /// Over the app's line; without one over a line of its own.
    static func send(_ request: URLRequest) async throws -> (Data, URLResponse) {
        if let line = line.withLock({ $0 }) { return try await line(request) }
        let own = OutsideLine()
        defer { own.close() }
        return try await own.send(request)
    }

    // MARK: What is said of an ask

    /// It is said that there is no answer: once is not worth a word, as it is asked again two seconds later, and a failure of a while ago neither, as it is asked again now.
    static func isFailing(_ fails: Int, tried: Double?, now: Double) -> Bool {
        fails >= pausesS.count && tried.map { abs(now - $0) < freshS } ?? false
    }
    /// Whether it was the network. (A server that takes too long is there all the same.)
    static func isOffline(_ e: Error) -> Bool {
        (e as? URLError).map { $0.code != .timedOut } ?? false
    }

    /// "As of 14:05", "No connection · as of 14:05"; nil while it is fresh. The same for all that is asked for.
    /// - Parameters:
    ///   - at: when it came; nil: never yet
    ///   - isOther: it is of somewhere else, or not in the newest answer: said at once
    ///   - failed: what is said where nothing ever came and it is not the network; nil: the page says that itself
    static func age(_ at: Double?, isFailing: Bool, isOffline: Bool, isOther: Bool = false, failed: String? = nil,
                    _ w: OutsideWords, now: Double) -> String?
    {
        guard let at else { return !isFailing ? nil : isOffline ? w.offline : failed }
        let time = OutsideClock.hm(Date(timeIntervalSince1970: at))
        if isFailing, isOffline { return OutsideWords.fill(w.offlineAsOf, time) }
        return isFailing || isOther || abs(now - at) >= freshS ? OutsideWords.fill(w.asOf, time) : nil
    }
}

/// Does what there is to do for each key one at a time, however many pages want it: whoever comes second waits until that is over.
final class OneAtATime<Key: Hashable> {
    private var doing: Set<Key> = []
    /// (s)
    private static var restS: Double { 0.3 }

    /// Once, now.
    func once(_ key: Key, _ ask: () async -> Void) async {
        guard doing.insert(key).inserted else {
            while doing.contains(key), !Task.isCancelled { try? await Task.sleep(for: .seconds(Self.restS)) }
            return
        }
        defer { doing.remove(key) }
        await ask()
    }

    /// As often as it is due, until the task ends: the page has gone, or nobody looks at it.
    /// - Parameter left: how long until it is due (s)
    func keep(_ key: Key, left: () -> Double, ask: () async -> Void) async {
        while !Task.isCancelled {
            if left() <= 0 { await once(key, ask) }
            // (a rest each time, whatever came of it: the others on the main thread have their turn)
            try? await Task.sleep(for: .seconds(min(3600, max(Self.restS, left()))))
        }
    }
}

/// Somewhere to go to: a saved place, or a stop that was searched for.
nonisolated struct WatchPlace: Codable, Hashable, Sendable {
    var title: String
    var symbol: String
    var spot: WatchSpot
    /// The stop from which a trip that does not work any more goes on; nil: they go there from where they are.
    var from: Start?

    struct Start: Codable, Hashable, Sendable {
        var name: String
        var spot: WatchSpot
        /// When they are there; nil: they are there already.
        var at: Double?
        /// They are on the way there on board: where the train is now says nothing.
        var isAboard = false
    }

    /// By what its ways are kept: a place that has moved has none, and those from a stop on the way are not those from here.
    struct Key: Hashable, Sendable {
        var to: WatchSpot
        var from: WatchSpot?
    }
    var key: Key { Key(to: spot, from: from?.spot) }

    /// From where to ask for the ways there, and for when (nil: now); nil: it is not known from where.
    func start(here: WatchSpot?, now: Double) -> (spot: WatchSpot, time: Double?)? {
        let ahead = from?.at.flatMap { $0 > now ? $0 : nil }
        if let from, here == nil || (from.isAboard && ahead != nil) { return (from.spot, ahead) }
        guard let here else { return nil }
        return (here, nil)
    }
}

/// What is known of where they are, as far as the ways from there need it.
nonisolated enum WatchWhere: Equatable, Sendable {
    /// `when`: they are there only then, on the way with a trip; nil: now.
    case at(WatchSpot, when: Double? = nil)
    case looking
    /// It was looked for long enough.
    case missing
    /// It may not be known, or only roughly: nothing of before is shown either.
    case refused

    /// When they can set out from there at the earliest.
    func earliest(_ now: Double) -> Double {
        if case .at(_, let when?) = self { max(now, when) } else { now }
    }
}

/// What each page shows of the ways to a place (Home, all of them, one of them): the ways there are and how old they are, or why there is none.
nonisolated struct WaysShown: Equatable, Sendable {
    /// In place of ways. `noWay`: the last answer itself had none.
    enum Why: Equatable, Sendable { case noWay, offline, failed, refused, missing, locating, asking }
    /// The one to take now first.
    var ways: [OutsideJourney] = []
    var why: Why?
    /// "As of 14:05"; nil while they are fresh.
    var age: String?
    /// They have gone on since it was asked: the minutes are others.
    var isPale = false
    /// By the timetable alone: there was no live data.
    var isPlan = false

    /// The one to take now; nil where none works.
    func best(_ now: Double) -> OutsideJourney? {
        ways.first.flatMap { $0.off(now) == nil ? $0 : nil }
    }
}

/// One way that is on show by itself, as it was heard of last: it stays, also once the newest answer does not have it any more.
nonisolated struct WayHeard: Equatable, Sendable {
    var journey: OutsideJourney
    /// When that was; nil: never.
    var at: Double?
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
    /// They are by the timetable alone: there was no live data.
    var isPlan: Bool?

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
                tried: now,
                isPlan: all.isLive || all.ways.isEmpty ? nil : true
            )
        case .failure(let e):
            var k = self
            (k.tried, k.fails, k.isOffline) = (now, fails + 1, WatchAsks.isOffline(e))
            return k
        }
    }

    /// Those one can still be in time for. The one to take now first: the engine's choice, and once that has gone as the iPhone picks it: the first to arrive, and of two that arrive together the later
    /// start. Then the others as they leave; those that do not work come where their time is, for they may be the train somebody waits for. After three hours, and far from where it was asked, none is
    /// left, and a walk only while it is known where they are: it never leaves, and is right from there alone. Where they are there only later, that is when they set out.
    func left(_ now: Double, _ here: WatchWhere) -> [OutsideJourney] {
        guard here != .refused, let at, abs(now - at) < OutsideWays.maxS, metres(here) <= WatchAsks.goneM
        else { return [] }
        let isKnown = if case .at = here { true } else { false }
        let t = here.earliest(now)
        let there = ways.filter { $0.isOnFoot ? isKnown : !$0.hasLeft(t) }
            .sorted { ($0.start(t), $0.end(t), $0.id) < ($1.start(t), $1.end(t), $1.id) }
        let work = there.filter { $0.off(now) == nil }
        guard let best = work.first(where: { $0.id == chosen }) ?? work
            .min(by: { ($0.end(t), -$0.start(t)) < ($1.end(t), -$1.start(t)) }) else { return there }
        return [best] + there.filter { $0.id != best.id }
    }

    /// How far they are from where it was asked; 0 where that is not known.
    private func metres(_ here: WatchWhere) -> Double {
        guard case .at(let spot, _) = here, let from else { return 0 }
        return WatchAsks.metres(spot, from)
    }
    /// They have gone on since: "Leave in" counts the walk to the stop.
    func isAway(_ here: WatchWhere) -> Bool {
        metres(here) > WatchAsks.movedM
    }

    /// The same rides as they were heard of last.
    func latest(_ j: OutsideJourney) -> OutsideJourney? {
        ways.first { j.isOnFoot ? $0.isOnFoot : WatchTripRules.isSame($0, j) }
    }
    func heard(_ last: WayHeard) -> WayHeard {
        latest(last.journey).map { WayHeard(journey: $0, at: at) } ?? last
    }

    /// - Parameter when: they are there only then; nil: now
    func nextAsk(_ now: Double, here: WatchSpot, when: Double? = nil) -> Double {
        let due = WatchAsks.next(tried: tried, fails: fails, every: WatchAsks.waysS, now: now)
        guard let tried, fails == 0 else { return due }
        let worked = ways.filter { $0.off(tried) == nil },
            t = max(now, when ?? now), isGone = !worked.isEmpty && worked.allSatisfy { $0.hasLeft(t) }
        // (where there was no way at all there is none in 15 s either)
        return isAway(.at(here)) || isGone ? min(due, tried + WatchAsks.leastS) : due
    }

    // MARK: What is said

    func isFailing(_ now: Double) -> Bool {
        WatchAsks.isFailing(fails, tried: tried, now: now)
    }

    func shown(_ w: OutsideWords, _ here: WatchWhere, now: Double) -> WaysShown {
        let there = left(now, here)
        guard there.isEmpty else {
            return WaysShown(
                ways: there, age: age(at, isOther: isAway(here), w, now: now), isPale: isAway(here),
                isPlan: isPlan == true && there.contains { !$0.isOnFoot }
            )
        }
        return WaysShown(why: why(here, now: now))
    }
    private func why(_ here: WatchWhere, now: Double) -> WaysShown.Why {
        if here == .refused { return .refused }
        let isLost = isFailing(now)
        // (an answer for here and now, not one of before)
        if ways.isEmpty, !isLost, !isAway(here), at.map({ abs(now - $0) < WatchAsks.freshS }) ?? false {
            return .noWay
        }
        switch here {
        case .missing: return .missing
        case .looking: return .locating
        case .at, .refused: return !isLost ? .asking : isOffline ? .offline : .failed
        }
    }

    /// One of them that is on show by itself is by the timetable alone.
    func isPlan(_ way: WayHeard) -> Bool {
        isPlan == true && way.at == at && !way.journey.isOnFoot
    }
    /// How old one of them is that is on show by itself.
    func age(_ way: WayHeard, _ here: WatchWhere, _ w: OutsideWords, now: Double) -> String? {
        age(way.at, isOther: isAway(here) || way.at != at, w, now: now)
    }
    private func age(_ at: Double?, isOther: Bool, _ w: OutsideWords, now: Double) -> String? {
        WatchAsks.age(at, isFailing: isFailing(now), isOffline: isOffline, isOther: isOther, w, now: now)
    }
}

nonisolated extension OutsideJourney {
    /// On foot all the way: it leaves whenever they do.
    var isOnFoot: Bool { rides.isEmpty }
    /// Minutes of a way on foot.
    var walkMin: Int { max(1, Int(((before + after) / 60).rounded(.up))) }
    /// When to set out, to the second where that is known. (Once its rides were heard of anew it may be of before: the minute then says more.)
    var goesAt: Double {
        exact.flatMap { (leave ..< leave + 60).contains($0) ? $0 : nil } ?? leave
    }
    /// Too late to set out for it: from then on nothing counts down to it, and it cannot be started.
    func hasLeft(_ now: Double) -> Bool {
        !isOnFoot && goesAt < now - Self.grace
    }
    func start(_ now: Double) -> Double {
        isOnFoot ? now : leave
    }
    func end(_ now: Double) -> Double {
        isOnFoot ? now + before + after : arrive
    }
    /// The day of a time that stands there by itself: "Tomorrow", "Thu 31 Dec"; nil today, and while the minutes are counted.
    func otherDay(_ w: OutsideWords, _ now: Double) -> String? {
        guard !isOnFoot, !WatchMinutes.counts(leave, now) else { return nil }
        let days = SwissMidnight.days(leave, from: now)
        return days < 1 ? nil : days == 1 ? w.tomorrow : day
    }

    /// The engine's id of one of its stops, as a ride is asked for ("station|departure|station|line"); nil: none of them has it.
    func station(of name: String) -> String? {
        for r in rides {
            let ask = (r.ask ?? "").split(separator: "|", omittingEmptySubsequences: false).map(String.init)
            guard ask.count >= 3 else { continue }
            if r.from == name { return ask[0] }
            if r.to == name { return ask[2] }
        }
        return nil
    }

    /// As it is read out in a list, with what each time is the time of: "Leave at 14:32, S-Bahn S15, Arrival 15:05".
    /// - Parameter start: when they can set out at the earliest
    func spoken(_ w: OutsideWords, now: Double, start: Double) -> String {
        func hm(_ t: Double) -> String {
            OutsideClock.hm(Date(timeIntervalSince1970: t))
        }
        func late(_ minutes: Int) -> String? {
            minutes > 0 ? SignedNumber.text(minutes, isRightToLeft: false) : nil
        }
        let way: [String?] = isOnFoot ? ["\(w.walk) \(walkMin) \(w.minutes)"]
            : [otherDay(w, now), "\(w.leaveAt) \(hm(leave))"] + rides.map { "\(w.mode($0.line.mode)) \($0.line.label)" }
        let there: [String?] = [
            "\(w.arrival) \(hm(end(start)))", late(rides.last?.lateArr ?? 0),
            off(now) == nil ? nil : said(w, now: now).title
        ]
        return (way + there).compactMap(\.self).joined(separator: ", ")
    }

    /// Where somebody goes on from whose trip does not work any more.
    struct GoesOn: Equatable, Sendable {
        var stop: String
        /// When they are there; nil: they are there already.
        var at: Double?
        var isAboard = false
    }
    /// The stop they get off at next, or the one where the ride that does not take them along was to leave from. nil: its times do not tell, and only where they are counts.
    /// - Parameter isBroken: it is said that the trip does not work. Where its rides show nothing of it, that is the iPhone's word, which knows where they are: they have missed
    ///   a train that runs, or have left the way.
    func goesOn(_ now: Double, isBroken: Bool = false) -> GoesOn? {
        func isLost(_ i: Int) -> Bool {
            rides[i].off?.takesNobody == true || isMissed(i, now: now)
        }
        if isBroken, rides.indices.allSatisfy({ rides[$0].off == nil && !isMissed($0, now: now) }) { return nil }
        let i = rides.indices.first { rides[$0].arr > now || isLost($0) } ?? rides.endIndex
        // (at a stop that a train leaves out nobody has got off, and nobody goes on from there)
        guard !rides[..<i].contains(where: { $0.off == .to }) else { return nil }
        guard i < rides.endIndex else { return rides.last.map { GoesOn(stop: $0.to) } }
        let r = rides[i]
        if r.dep <= now, !isLost(i) {
            return r.off == .to ? nil : GoesOn(stop: r.to, at: r.arr, isAboard: true)
        }
        // (at a change they are there; before the first ride they walk there, now or already)
        let there = i > 0 || before == 0 ? now : now < leave ? now + before : r.dep
        return GoesOn(stop: r.from, at: there > now ? there : nil)
    }
}

/// The trip that "Find another way" was tapped for. While it is followed its times go on changing, and they go on along it: from which stop to go on, and for when, is worked
/// out anew each time.
nonisolated struct BrokenTrip: Equatable, Sendable {
    /// As it was then: for when it is not followed any more.
    var journey: OutsideJourney
    /// Where its stops are, by their names.
    var stops: [String: WatchSpot] = [:]

    /// The names of its stops, each once.
    var names: Set<String> { Set(journey.rides.flatMap { [$0.from, $0.to] }) }

    /// The way to a place from where the trip goes on: from where they are, where that is not known or is the place itself.
    /// - Parameters:
    ///   - trip: the same trip as it is by now
    ///   - isBroken: as `goesOn`
    func place(_ place: WatchPlace, as trip: OutsideJourney? = nil, isBroken: Bool = false,
               now: Double) -> WatchPlace
    {
        var out = place
        out.from = nil
        if let next = (trip ?? journey).goesOn(now, isBroken: isBroken), let spot = stops[next.stop],
           spot != place.spot
        {
            out.from = WatchPlace.Start(name: next.stop, spot: spot, at: next.at, isAboard: next.isAboard)
        }
        return out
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
    func isFailing(_ now: Double) -> Bool {
        WatchAsks.isFailing(fails, tried: tried.timeIntervalSince1970, now: now)
    }
    /// (what the newest answer did not know the stop for is said at once)
    func age(_ w: OutsideWords, now: Double) -> String? {
        WatchAsks.age(
            at?.timeIntervalSince1970,
            isFailing: isFailing(now),
            isOffline: isOffline,
            isOther: isUnknown,
            w,
            now: now
        )
    }
    /// In place of departures; nil: they are being asked for. (A page asks by itself: the widget's "Tap for new departures." is nothing for it.)
    func nothing(_ w: OutsideWords, now: Double) -> String? {
        if isUnknown { return abs(now - tried.timeIntervalSince1970) < WatchAsks.unknownS ? w.unknown : nil }
        if isFailing(now) { return isOffline ? w.offline : w.failed }
        guard let at, abs(now - at.timeIntervalSince1970) < WatchAsks.freshS, upcoming(at).isEmpty else { return nil }
        return w.noDepartures
    }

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
