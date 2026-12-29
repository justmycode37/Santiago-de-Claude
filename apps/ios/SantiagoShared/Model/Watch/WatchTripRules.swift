import Foundation

// The trip on the watch, without a screen (docs/watch.md, "The trip"). It comes from the iPhone, which knows where one is, or was started on the watch and goes by
// its times. `WatchTrips` holds both and decides; `TripStore` does what it says. All times are Unix seconds of the timetable's clock (`PhoneClock`).

/// A notification of a trip that was started on the watch, booked ahead.
nonisolated struct WatchNotice: Codable, Equatable, Sendable {
    /// `trouble`: the trip cannot be made as it was planned.
    enum Kind: String, Codable, Sendable { case leave, change, off, trouble }
    var id: String
    var kind: Kind
    var title: String
    var body: String
    /// When it comes.
    var at: Double
    /// What it is about: when to leave, or the arrival.
    var about: Double

    /// How long until then, by the timetable's clock. It is booked by that and not by the time of day: a watch whose clock is off tells it at the right moment too.
    func wait(_ now: Double) -> Double {
        max(0, at - now)
    }
}

/// Words for what is said here, all written by the iPhone's app (or `own`).
nonisolated struct WatchTexts: Equatable, Sendable {
    var words = OutsideWords.own
    var watch = WatchWords.own
    var isRightToLeft = false
}

nonisolated enum WatchTripRules {
    /// Without news for this long it is said as of when it is: the same as on the iPhone's Live Activity (`ActivityPace.staleS`).
    static let oldS = 240.0
    /// On foot and at the platform it is their place that counts, and that is another one by then.
    static let footS = 120.0
    /// So long before its word is too old the iPhone is asked for a new one.
    static let askPhoneS = 20.0
    /// "Arrived" is said for this long, as on the iPhone. A trip whose last ride was not heard of again waits longer: it may be late.
    static let arrivedS = 600.0, unheardS = 1800.0
    /// The time to leave is told so long before it, their stop so long before the arrival (`TripReminders.leaveLead`, `Guidance.soonS`).
    static let leadS = 60.0, soonS = 90.0
    /// Their stop is told again where the arrival is so much later than was said (`TripReminders.againS`).
    static let againS = 300.0

    /// The same rides, whatever is heard of them.
    static func isSame(_ a: OutsideJourney, _ b: OutsideJourney) -> Bool {
        !a.rides.isEmpty && a.rides.count == b.rides.count && zip(a.rides, b.rides).allSatisfy { x, y in
            if let p = x.ask, let q = y.ask { return p == q }
            func planned(_ r: OutsideJourney.Ride) -> Double {
                r.dep - Double(r.late) * 60
            }
            return (x.label, x.from, x.to) == (y.label, y.from, y.to) && abs(planned(x) - planned(y)) < 120
        }
    }

    // MARK: The iPhone's word

    /// Until when what the iPhone said holds without another word from it: while their place counts less long than on board, and never past the moment it counts
    /// down to, for then it would say something else. That a trip no longer works, and that they have arrived, stays.
    /// - Parameter from: when it was said
    static func holds(_ n: TripNow, from: Double) -> Double {
        switch n.tone {
        case .trouble: return .infinity
        case .arrived: return from + arrivedS
        case .walk, .ride, .getOff: break
        }
        let old = from + (n.clock == .departure || n.tone == .walk && n.clock != .leave ? footS : oldS)
        guard let until = n.until?.timeIntervalSince1970 else { return old }
        return min(old, n.clock == .leave ? until : until + OutsideJourney.grace)
    }

    /// The steps of a trip by number: 0 before setting out, then for each ride the way to it (1, 3 …) and on board (2, 4 …), the last walk, and there.
    static func step(of n: TripNow, in j: OutsideJourney) -> Int {
        func nearest(_ all: [Double], _ t: Date) -> Int {
            all.indices.min { abs(all[$0] - t.timeIntervalSince1970) < abs(all[$1] - t.timeIntervalSince1970) } ?? 0
        }
        if n.tone == .arrived { return j.rides.count * 2 + 2 }
        guard n.tone != .trouble, !j.rides.isEmpty, let clock = n.clock, let until = n.until else { return 0 }
        switch clock {
        case .leave: return 0
        case .departure: return nearest(j.rides.map(\.dep), until) * 2 + 1
        case .arrival: return n.tone == .walk ? j.rides.count * 2 + 1 : nearest(j.rides.map(\.arr), until) * 2 + 2
        }
    }
    /// When a step begins by the times, and which ride index it is at or past.
    private static func floor(_ step: Int, _ j: OutsideJourney) -> (at: Double, fromRide: Int) {
        let n = j.rides.count
        if step <= 0 || n == 0 { return (-.infinity, 0) }
        // Without a walk before the first ride, step 1 ("Get on") already holds before `leave == rides[0].dep`.
        if step == 1 { return (j.before > 0 ? j.leave : -.infinity, 0) }
        if step > n * 2 + 1 { return (j.arrive, n) }
        if step == n * 2 + 1 { return (j.rides[n - 1].arr, n) }
        let ride = (step - 1) / 2
        if step.isMultiple(of: 2) {
            let r = j.rides[ride]
            let start = r.arr > r.dep ? min(r.dep + OutsideJourney.grace, r.arr - 1) : r.dep
            return (start, ride)
        }
        // Changing to `ride`: skip all earlier rides without jumping past `rides[ride].dep`.
        return (-.infinity, ride)
    }

    // MARK: What does not work

    /// The ride that does not run, known before it should have left: nobody is on it, also once its time is past.
    static func lost(_ j: OutsideJourney, was: Int? = nil, at t: Double) -> Int? {
        if case .ride(_, let i)? = j.off(t) { return i }
        return was.flatMap { j.rides.indices.contains($0) && j.rides[$0].trouble != nil ? $0 : nil }
    }
    /// What keeps the trip from being made, and a moment at which the journey itself says so. (A widget says it only until the ride has left, `OutsideJourney.off`: it
    /// does not know what was known before. Whoever is told on the way must not hear "Get off" of a train that never came.)
    /// - Parameter step: they were seen to be as far as this
    static func trouble(_ j: OutsideJourney, lost: Int?, step: Int = 0,
                        now: Double) -> (ride: Int, off: OutsideJourney.Off, at: Double)?
    {
        func matters(_ off: OutsideJourney.Off) -> Bool {
            switch off {
            case .ride(.to, let i): step <= i * 2 + 2
            case .ride(_, let i), .missed(let i): step <= i * 2 + 1
            }
        }
        for (i, r) in j.rides.enumerated() {
            guard let why = r.trouble else { continue }
            let off = OutsideJourney.Off.ride(why, i)
            guard matters(off) else { continue }
            let limit = why == .to ? r.arr : r.dep + OutsideJourney.grace
            if limit > now { return (i, off, now) }
            if lost == i { return (i, off, limit - 1) }
        }
        for i in j.rides.indices.dropFirst() where j.rides[i].dep < j.rides[i - 1].arr {
            let off = OutsideJourney.Off.missed(i)
            guard matters(off) else { continue }
            return (i, off, j.rides[i].dep > now ? now : j.rides[i].dep - 1)
        }
        return nil
    }

    // MARK: What it says by the times

    /// As `OutsideJourney.said`, and what somebody who is on the way needs beyond that: "Get off now", "Arrived", and that it does not work any more.
    /// - Parameter step: they were seen to be as far as this: it never goes back before it
    static func said(_ j: OutsideJourney, lost: Int?, step: Int = 0, isGetOff: Bool = false, _ t: WatchTexts,
                     now: Double) -> TripNow
    {
        let bound = floor(step, j), at = max(now, bound.at)
        if let bad = trouble(j, lost: lost, step: step, now: at) {
            return j.said(t.words, isRightToLeft: t.isRightToLeft, fromRide: bound.fromRide, checkOff: false,
                          forcedOff: bad.off, now: bad.at)
        }
        var n = j.said(t.words, isRightToLeft: t.isRightToLeft, fromRide: bound.fromRide, checkOff: false, now: at)
        if at >= j.arrive {
            (n.tone, n.symbol, n.title) = (.arrived, "flag.checkered", "\(t.watch.arrived), \(j.destination)")
            (n.verb, n.place) = (t.watch.arrived, j.destination)
            (n.until, n.clock, n.untilText, n.untilLabel, n.untilLate) = (nil, nil, nil, nil, nil)
            (n.badge, n.detail, n.isThen, n.warning, n.sign) = (nil, nil, nil, nil, nil)
        } else if let i = j.rides.indices.dropFirst(bound.fromRide).first(where: { j.rides[$0].arr > at }),
                  at >= j.rides[i].dep,
                  j.rides[i].arr - at <= soonS || (isGetOff && i == bound.fromRide)
        {
            let r = j.rides[i]
            (n.tone, n.symbol, n.isNow) = (.getOff, "figure.walk.departure", true)
            (n.verb, n.verbShort, n.title) = (t.watch.getOffNow, n.verb, "\(t.watch.getOffNow), \(r.to)")
        }
        return n
    }

    static func words(_ t: WatchTexts, destination: String) -> TripNowWords {
        TripNowWords(
            destination: destination,
            next: t.watch.steps,
            end: t.watch.end,
            stale: t.words.offline,
            arrival: t.words.arrival,
            isRightToLeft: t.isRightToLeft,
            then: t.words.then,
            minutes: t.words.minutes,
            leaveAt: t.words.leaveAt,
            leaveIn: t.words.leaveIn
        )
    }

    // MARK: The clock

    /// How far the watch's clock is behind the engine's, by the `Date` header of an answer; nil: it does not say. The same measure as the iPhone's (`AppClock`): what
    /// took over 5 s says nothing, and up to 20 s it is believed.
    static func clockError(date: String?, sent: Double, received: Double, was: Double) -> Double? {
        guard let date, received >= sent, received - sent <= 5 else { return nil }
        let f = DateFormatter()
        (f.locale, f.timeZone, f.dateFormat) = (
            Locale(identifier: "en_US_POSIX"),
            .gmt,
            "EEE, dd MMM yyyy HH:mm:ss zzz"
        )
        guard let engine = f.date(from: date) else { return nil }
        let e = engine.timeIntervalSince1970 - received
        if abs(e) <= 20 { return 0 }
        return abs(e - was) < 5 ? was : e
    }
}

/// The followed trip as the watch keeps it, over a restart too: the iPhone's or its own, never both.
nonisolated struct WatchTrips: Codable, Equatable, Sendable {
    /// One that was started on the watch.
    struct Own: Codable, Equatable, Sendable {
        var journey: OutsideJourney
        var started: Double
        /// `WatchTripRules.lost`
        var lost: Int?
        /// Destination of the iPhone's trip that this took over while the iPhone was away (so ending or replacing here still tells the iPhone).
        var tookOver: String?
    }
    /// What the iPhone follows.
    struct Phones: Codable, Equatable, Sendable {
        var destination: String
        /// nil: it has said something of a trip whose rides are not here yet.
        var journey: OutsideJourney?
        var word: WatchTrip?
        /// When it was said, not later than it was heard here: the iPhone's clock may be ahead.
        var from: Double
        /// When following it began.
        var since: Double
        /// As new as this the journey's times are. (Its own `asOf` is in steps of ten minutes.)
        var known: Double
        var lost: Int?
        /// The iPhone's own timestamp of the last letter heard, so re-reading the same kept letter never makes it younger.
        var newsAt: Double?
    }
    /// A trip of the iPhone's that was ended on the watch: the iPhone may not know yet.
    struct Ended: Codable, Equatable, Sendable { var destination: String; var at: Double }

    private(set) var own: Own?
    private(set) var phones: Phones?
    private(set) var ended: Ended?
    /// What is booked with watchOS, and what has come of it.
    private(set) var booked: [String: WatchNotice] = [:]
    /// Of the trip before: to be taken back.
    private var dropped: [String] = []
    /// Last `about` that was already told for each notice id of the current watch trip, so a shrinking delay never fires a duplicate.
    private var told: [String: Double]?

    init() {}

    // MARK: From the iPhone

    /// The iPhone's letter. Its trip takes the place of the watch's own where it was started later, or is the same one: the iPhone knows where they are.
    /// - Returns: whether the iPhone is to be told (again) to end what it follows
    mutating func hear(_ news: WatchNews, now: Double) -> Bool {
        let word = news.trip.flatMap { $0.now.isAhead ? nil : $0 }
        // (a word that is newer than the letter may be of another trip than the journey in it)
        let journey = news.journeys.first(where: { $0.isFollowed && !$0.rides.isEmpty })
            .flatMap { j in word.map { $0.at > news.at && $0.words.destination != j.destination } == true ? nil : j }
        guard let destination = word?.words.destination ?? journey?.destination else {
            if news.trip == nil { (phones, ended) = (nil, nil) }
            return false
        }
        let rawAt = max(news.at, word?.at ?? 0), at = min(rawAt, now),
            old = phones.flatMap { $0.destination == destination ? $0 : nil }
        let since = word?.since ?? old?.since ?? at
        if let e = ended {
            // (without its beginning nobody knows whether it was begun again: a letter of a while later is believed)
            let isStill = word?.since.map { $0 <= e.at } ?? (e.destination == destination && at < e.at + 60)
            guard !isStill else { phones = nil; return word?.since != nil && at > e.at + 5 }
            ended = nil
        }
        if let own {
            let isSame = journey
                .map { WatchTripRules.isSame($0, own.journey) } ?? (destination == own.journey.destination)
            if !isSame, since <= own.started { // (they went on with another one here)
                (phones, ended) = (nil, Ended(destination: destination, at: own.started))
                return true
            }
            guard !isSame || at > own.started else { return false }
            (self.own, told) = (nil, nil)
        }
        var p = Phones(destination: destination, journey: journey, word: word, from: at, since: since, known: 0,
                       newsAt: rawAt)
        if let w = word { p.from = min(w.at, now) }
        // (the same letter is read again at each start: what is in it does not get younger by that)
        let isKept = old != nil && (old!.newsAt ?? old!.from) >= rawAt
        if let w = old?.word, w.at >= word?.at ?? 0 { (p.word, p.from) = (w, old!.from) }
        else if word == nil, isKept { p.from = old!.from }
        if isKept { p.newsAt = old!.newsAt ?? rawAt }
        if let j = journey {
            let newsCap = isKept ? min(old!.from, now) : min(news.at, now)
            let cap = max(newsCap, p.word != nil ? p.from : 0)
            p.known = j.asOf.map { min(now, max($0, min($0 + 599, cap))) } ?? 0
            // What the watch has heard of the rides itself meanwhile stays, where that is newer.
            if let o = old, let mine = o.journey, o.known > p.known, WatchTripRules.isSame(mine, j) {
                (p.journey!.rides, p.journey!.asOf, p.known) = (mine.rides, mine.asOf, o.known)
            }
            p.lost = WatchTripRules.lost(p.journey!, was: old?.lost, at: p.known > 0 ? min(p.known, now) : now)
        }
        phones = p
        return false
    }

    // MARK: On the watch

    /// Follow this one. There is one trip at a time: what the iPhone follows is ended for it.
    /// - Parameter isPhoneNear: then the same trip on the iPhone is good enough, and better
    /// - Returns: whether the iPhone is to be told to end what it follows
    mutating func start(_ journey: OutsideJourney, isPhoneNear: Bool, now: Double) -> Bool {
        guard !journey.rides.isEmpty else { return false }
        if let own, WatchTripRules.isSame(own.journey, journey) { return false }
        var tells = false, tookOver: String?
        if let oldOwn = own, let dest = oldOwn.tookOver {
            (ended, tells) = (Ended(destination: dest, at: now), true)
        }
        if let p = phones {
            if now < Self.gone(p) {
                let isSame = p.journey.map { WatchTripRules.isSame($0, journey) } ?? false
                if isSame, isPhoneNear { return false }
                if isSame { tookOver = p.destination }
                else { (ended, tells) = (Ended(destination: p.destination, at: now), true) }
            }
            phones = nil
        }
        var j = journey
        j.id = OutsideJourney.followed
        own = Own(journey: j, started: now, lost: WatchTripRules.lost(j, at: now), tookOver: tookOver)
        (dropped, booked, told) = (dropped + booked.keys, [:], nil)
        return tells
    }
    /// Follow no more, wherever it was started.
    /// - Returns: whether the iPhone is to be told
    mutating func end(now: Double) -> Bool {
        let dest = phones.flatMap { now < Self.gone($0) ? $0.destination : nil } ?? own?.tookOver
        (own, phones, told) = (nil, nil, nil)
        guard let dest else { return false }
        ended = Ended(destination: dest, at: now)
        return true
    }
    /// A trip that is over goes by itself.
    mutating func tidy(now: Double) {
        if let o = own, now >= Self.gone(o.journey, known: o.journey.asOf ?? 0) { (own, told) = (nil, nil) }
        if let p = phones, now >= Self.gone(p) { phones = nil }
    }

    /// (one the last ride of which was not heard of when it should have arrived may still be on its way)
    private static func gone(_ j: OutsideJourney, known: Double) -> Double {
        guard let last = j.rides.last else { return 0 }
        return j
            .arrive +
            (last.ask == nil || known >= last.arr - WatchTripRules.againS ? WatchTripRules.arrivedS : WatchTripRules
                .unheardS)
    }
    private static func gone(_ p: Phones) -> Double {
        if let n = p.word?.now, n.tone == .arrived { return p.from + WatchTripRules.arrivedS }
        let word = p.word.map { WatchTripRules.holds($0.now, from: p.from) }.flatMap { $0.isFinite ? $0 : nil } ?? 0
        guard let j = p.journey else {
            return max(word, (p.word?.now.end.timeIntervalSince1970 ?? 0) + WatchTripRules.unheardS)
        }
        return max(word, gone(j, known: p.known))
    }

    // MARK: What is shown

    struct Shown: Equatable, Sendable {
        var now: TripNow
        var words: TripNowWords
        var journey: OutsideJourney?
        /// It is the iPhone's word, which knows where they are.
        var isPhones = false
        var isStale = false
    }

    func shown(_ t: WatchTexts, now: Double) -> Shown? {
        if let o = own {
            let known = o.journey.asOf ?? 0
            guard now < Self.gone(o.journey, known: known) else { return nil }
            return Shown(
                now: WatchTripRules.said(o.journey, lost: o.lost, t, now: now),
                words: WatchTripRules.words(t, destination: o.journey.destination),
                journey: o.journey,
                isStale: Self.isOld(o.journey, known: known, now: now)
            )
        }
        guard let p = phones, now < Self.gone(p) else { return nil }
        if let w = p.word, now < WatchTripRules.holds(w.now, from: p.from) || p.journey == nil {
            return Shown(
                now: w.now,
                words: w.words,
                journey: p.journey,
                isPhones: true,
                isStale: w.now.tone != .arrived && now >= p.from + WatchTripRules.oldS
            )
        }
        guard var j = p.journey else { return nil }
        // The same trip by the times alone, and not back to a step that was behind them already.
        let step = p.word.map { WatchTripRules.step(of: $0.now, in: j) } ?? 0
        if p.known > 0 { j.asOf = p.known }
        return Shown(
            now: WatchTripRules.said(j, lost: p.lost, step: step, isGetOff: p.word?.now.tone == .getOff, t, now: now),
            words: p.word?.words ?? WatchTripRules.words(t, destination: j.destination),
            journey: j,
            isStale: Self.isOld(j, known: p.known, now: now)
        )
    }
    /// The live times are of a while ago, and matter by now.
    private static func isOld(_ j: OutsideJourney, known: Double, now: Double) -> Bool {
        j.leave - now < 3600 && isOpen(j, known: known, now: now) && now - known >= WatchTripRules.oldS
    }
    /// A ride is still to be heard of: it is ahead or under way, or should be over by now without a word of it.
    private static func isOpen(_ j: OutsideJourney, known: Double, now: Double) -> Bool {
        j.rides.contains { $0.ask != nil && ($0.arr > now || known < $0.arr - WatchTripRules.againS) }
    }

    /// What the complications are told of: the trip that is followed, and not the iPhone's once that was ended here.
    func followed(now: Double) -> OutsideJourney? {
        if let own { return now < Self.gone(own.journey, known: own.journey.asOf ?? 0) ? own.journey : nil }
        return phones.flatMap { now < Self.gone($0) ? $0.journey : nil }
    }

    /// When it says something else by itself, after `now`.
    func turn(after now: Double) -> Double? {
        var all = booked.values.map(\.at)
        if let j = own?.journey ?? phones?.journey {
            let known = own.map { $0.journey.asOf ?? 0 } ?? phones?.known ?? 0
            all += j.turns + j.strides + [Self.gone(j, known: known), known + WatchTripRules.oldS, j.leave - 3600]
            for t in [j.leave] + j.rides.flatMap({ [$0.dep, $0.arr] }) + [j.arrive] {
                all += [t - TripNow.countsS, t - TripNow.secondsS]
            }
            for r in j.rides { all += [r.arr - WatchTripRules.soonS, r.dep + OutsideJourney.grace] }
        }
        if own == nil, let p = phones {
            all += [Self.gone(p), p.from + WatchTripRules.oldS]
            if let w = p.word {
                let holds = WatchTripRules.holds(w.now, from: p.from)
                let freshEnd = min(holds, p.from + WatchTripRules.oldS)
                all += [holds, freshEnd - WatchTripRules.askPhoneS]
                if let until = w.now.until?.timeIntervalSince1970 {
                    all += [until, until - TripNow.countsS, until - TripNow.secondsS]
                }
            }
        }
        return all.filter { $0 > now && $0.isFinite }.min()
    }

    // MARK: Asking

    /// How the app is seen: a wrist that is down shows it dimmed.
    enum Sight: Sendable { case front, dimmed, away }
    /// How the asks have gone.
    struct Asked: Equatable, Sendable {
        /// When there was an answer, or a failure, last.
        var last: Double?
        var fails = 0
        /// It has just come to the front: at once, whatever the pause was.
        var isHasty = false
    }

    /// The journey to ask for, without the rides that are behind them and were heard of; nil: there is nothing to ask.
    func asking(now: Double) -> OutsideJourney? {
        guard own != nil || phones?.word?.now.tone != .arrived, var j = followed(now: now) else { return nil }
        let known = own == nil ? phones?.known ?? 0 : j.asOf ?? 0
        guard Self.isOpen(j, known: known, now: now), now < Self.gone(j, known: known) else { return nil }
        for (i, r) in j.rides.enumerated()
            where r.arr <= now && known >= r.arr - WatchTripRules.againS { j.rides[i].ask = nil }
        return j
    }

    /// When to ask for the live times, with the app on screen; nil: not at all. Every minute under way and in the hour before, every half when somebody is about to get on
    /// or off, seldom before that; half as often on a dimmed display. What the iPhone has just said makes it needless.
    func nextAsk(_ a: Asked, _ sight: Sight, now: Double) -> Double? {
        guard sight != .away, let j = asking(now: now) else { return nil }
        let known = own == nil ? phones?.known ?? 0 : j.asOf ?? 0
        var next: Double
        if a.isHasty {
            next = max(known, a.last ?? 0) + 20 // (what is of just now is good enough)
        } else if a.fails > 0 {
            next = (a.last ?? now) + min(15 * pow(2, Double(min(a.fails, 6) - 1)), 300)
        } else {
            let left = j.leave - now
            let soon = j.rides.flatMap { [$0.dep, $0.arr] }.filter { $0 > now }.min() ?? .infinity
            let mult = sight == .dimmed ? 2.0 : 1.0
            let every = left > 6 * 3600 ? 3600.0 : left > 3600 ? 900 : soon - now < 300 ? 30 : 60
            next = max(known, a.last ?? 0) + every * mult
            if left > 6 * 3600 { next = min(next, j.leave - 6 * 3600 + 900 * mult) }
            else if left > 3600 { next = min(next, j.leave - 3600 + 60 * mult) }
            else if soon - now >= 300, soon.isFinite { next = min(next, soon - 300 + 30 * mult) }
        }
        if own == nil, let p = phones, let w = p.word {
            next = max(next, min(WatchTripRules.holds(w.now, from: p.from), p.from + WatchTripRules.oldS))
        }
        return max(now, next)
    }
    /// The iPhone's word is about to be too old: a new one is asked for.
    func asksPhone(last: Double, now: Double) -> Bool {
        guard own == nil, let p = phones, now < Self.gone(p), let w = p.word, w.now.tone != .arrived, now - last >= 30
        else { return false }
        return now >= min(WatchTripRules.holds(w.now, from: p.from), p.from + WatchTripRules.oldS) - WatchTripRules
            .askPhoneS
    }

    /// Live times have come, asked for by the app or by a complication. An older answer never takes the place of a newer one, nor does one for another trip.
    /// - Returns: whether they are news
    @discardableResult
    mutating func took(_ h: OutsideHeard) -> Bool {
        guard let at = h.at else { return false }
        if let o = own {
            let j = o.journey.with(h)
            guard j.asOf != o.journey.asOf else { return false }
            own = Own(journey: j, started: o.started, lost: WatchTripRules.lost(j, was: o.lost, at: at),
                      tookOver: o.tookOver)
            return true
        }
        guard let p = phones, let old = p.journey, at > p.known else { return false }
        let j = old.with(h)
        guard j.asOf != old.asOf else { return false }
        (phones!.journey, phones!.known, phones!.lost) = (j, at, WatchTripRules.lost(j, was: p.lost, at: at))
        return true
    }

    /// When watchOS is to wake the app for new live times while it is out of sight; nil: never. Only for a trip of the watch's own, whose notifications move with them. About four
    /// times an hour is what watchOS gives: from an hour before the start every quarter, and rather four minutes before the next notification, where that is near.
    func nextRefresh(now: Double) -> Double? {
        guard let own, asking(now: now) != nil else { return nil }
        if own.journey.leave - now > 4500 { return own.journey.leave - 3600 }
        let next = booked.values.map { $0.at - 240 }.filter { $0 >= now + 600 }.min() ?? .infinity
        return next < now + 1500 ? next : now + 900
    }

    // MARK: Being told

    enum Order: Equatable, Sendable { case book(WatchNotice), cancel(String) }
    static let leaveID = "trip.leave", troubleID = "trip.trouble", prefix = "trip."
    static func offID(_ ride: Int) -> String {
        "trip.off.\(ride)"
    }

    /// What is to be told of a trip of the watch's own. Of the iPhone's nothing: its notifications come to the wrist by themselves while it is locked.
    func notices(_ t: WatchTexts, now: Double) -> [WatchNotice] {
        guard let own, let first = own.journey.rides.first else { return [] }
        let j = own.journey, w = t.words, bad = WatchTripRules.trouble(j, lost: own.lost, now: now)
        func hm(_ t: Double) -> String {
            OutsideClock.hm(Date(timeIntervalSince1970: t))
        }
        func line(_ parts: [String?]) -> String {
            LineOrder.line(
                parts.compactMap(\.self).filter { !$0.isEmpty }.joined(separator: " · "),
                isRightToLeft: t.isRightToLeft
            )
        }
        var out: [WatchNotice] = []
        if let bad {
            let said = j.said(w, isRightToLeft: t.isRightToLeft, fromRide: 0, checkOff: false, forcedOff: bad.off,
                              now: bad.at)
            out.append(WatchNotice(
                id: Self.troubleID,
                kind: .trouble,
                title: said.title,
                body: line([said.detail]),
                at: now,
                about: j.rides[bad.ride].dep
            ))
        } else {
            out.append(WatchNotice(
                id: Self.leaveID,
                kind: .leave,
                title: j.before > 0 ? t.watch.timeToLeave : t.watch.rideSoon,
                body: line([first.label, hm(first.dep), first.from, first.sign(w)]),
                at: j.leave - WatchTripRules.leadS,
                about: j.leave
            ))
        }
        // (they get off where the next train is gone, too; from the ride that does not run on there is nothing to get off)
        let end = bad?.ride ?? j.rides.count
        for (i, r) in j.rides.enumerated().prefix(end) {
            let next = i + 1 < end ? j.rides[i + 1] : nil
            out.append(WatchNotice(
                id: Self.offID(i),
                kind: next == nil ? .off : .change,
                title: OutsideWords.fill(next == nil ? t.watch.getOffAt : t.watch.changeAt, r.to),
                body: next.map { line([$0.label, $0.sign(w), hm($0.dep)]) } ?? line([r.label, hm(r.arr)]),
                // (never while it has still to leave)
                at: max(r.arr - WatchTripRules.soonS, r.dep),
                about: r.arr
            ))
        }
        return out
    }

    /// Books what has changed, moves it with the live times, and takes back what is of no use any more. What has come does not come again, but for a stop that is reached at
    /// least five minutes later than was said.
    mutating func sync(_ t: WatchTexts, now: Double) -> [Order] {
        var out = dropped.map(Order.cancel)
        dropped = []
        if own != nil {
            for (id, had) in booked where had.at <= now && id != Self.troubleID {
                var map = told ?? [:]
                map[id] = had.about
                told = map
            }
        } else {
            told = nil
        }
        let want = notices(t, now: now), ids = Set(want.map(\.id))
        for (id, had) in booked.sorted(by: { $0.key < $1.key }) where !ids.contains(id) {
            // (of a trip that goes on, one that has come is remembered)
            if own != nil, had.at <= now, id != Self.troubleID { continue }
            booked[id] = nil
            out.append(.cancel(id))
        }
        for var n in want {
            if let had = booked[n.id] {
                if n.kind == .trouble { if had.title == n.title { continue } }
                else if had == n { continue }
                else if had.at > now {
                    // (a delay that grew and shrank back under againS must not fire a second time for the same arrival)
                    if let prev = told?[n.id], n.kind == .leave || n.about - prev < WatchTripRules.againS {
                        booked[n.id] = nil
                        out.append(.cancel(n.id))
                        continue
                    }
                    // (sooner than was thought: now, as long as it is of use)
                    if n.at <= now { n.at = now }
                    if n.about <= now { booked[n.id] = nil; out.append(.cancel(n.id)); continue }
                } else if n.kind == .leave || n.about - had.about < WatchTripRules.againS || n.at <= now { continue }
            } else if n.kind != .trouble {
                if let prev = told?[n.id] {
                    if n.kind == .leave || n.about - prev < WatchTripRules.againS || n.at <= now { continue }
                } else if n.at <= now {
                    // (trouble cleared inside the lead window: still tell if the trip started before the reminder and the moment has not passed)
                    guard let started = own?.started, started < n.at, n.about > now else { continue }
                    n.at = now
                }
            }
            booked[n.id] = n
            out.append(.book(n))
        }
        return out
    }

    /// Those that come after `from` and by `now`: on screen they are felt.
    func due(after from: Double, by now: Double) -> [WatchNotice] {
        booked.values.filter { $0.at > from && $0.at <= now }.sorted { $0.at < $1.at }
    }
    /// Those that are still to come.
    func ahead(now: Double) -> [WatchNotice] {
        booked.values.filter { $0.at > now }.sorted { $0.at < $1.at }
    }
}

nonisolated extension OutsideStore {
    private static let tripsKey = "watch.trips.v1"
    var watchTrips: WatchTrips { read(Self.tripsKey) ?? WatchTrips() }
    func keep(_ t: WatchTrips) {
        write(t, Self.tripsKey)
    }
}
