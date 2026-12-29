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
    /// The platform it sends them to, and when their ride leaves from there: with another platform by then it is told again.
    var platform: String?
    var leaves: Double?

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
    /// "Get off now" is said only so long before the arrival: any sooner they might get off at the stop before (`GetOffNow.leadS`).
    static let offS = 8.0
    /// Their stop is told again where the arrival is so much later than was said (`TripReminders.againS`).
    static let againS = 300.0
    /// Out of reach for so long, with the watch in hand, the iPhone is away. (The line needs a moment once the app has come to the front.)
    static let aloneS = 10.0
    /// What is booked is booked again once the clock it went by was wrong by more than this.
    static let clockS = 5.0
    /// The iPhone's sign for "Off the route" (`Guidance.symbol`).
    static let offRoute = "arrow.triangle.turn.up.right.diamond"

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

    /// It says that the trip does not work any more, and that stays. (Off the route they are only until they have taken the next steps.)
    static func isBroken(_ n: TripNow) -> Bool {
        n.tone == .trouble && n.symbol != offRoute
    }
    /// Until when what the iPhone said holds without another word from it: while their place counts less long than on board, and never past the moment it counts
    /// down to, for then it would say something else. That a trip no longer works, and that they have arrived, stays; that they are off the route is over with the
    /// next steps they take.
    /// - Parameter from: when it was said
    static func holds(_ n: TripNow, from: Double) -> Double {
        switch n.tone {
        case .trouble: return isBroken(n) ? .infinity : from + footS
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
        guard n.tone != .trouble, !j.rides.isEmpty, let clock = n.clock else { return 0 }
        // (nothing to count down to any more: at the end, and not known to be there)
        guard let until = n.until else { return clock == .arrival ? j.rides.count * 2 + (n.tone == .walk ? 1 : 0) : 0 }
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
        return was.flatMap { j.rides.indices.contains($0) && j.rides[$0].off != nil ? $0 : nil }
    }
    /// What keeps the trip from being made, and a moment at which the journey itself says so. (By the times alone it says so until that ride should have arrived,
    /// `OutsideJourney.off`; what was known by then is not over after that.)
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
            guard let why = r.off else { continue }
            let off = OutsideJourney.Off.ride(why, i)
            guard matters(off) else { continue }
            if why.counts(until: r.arr, now: now) { return (i, off, now) }
            // (`lost` names the first: they may be past that one, and this one does not run either)
            if let lost, lost <= i { return (i, off, r.arr - 1) }
        }
        for i in j.rides.indices.dropFirst() where j.isMissed(i, now: now) {
            let off = OutsideJourney.Off.missed(i)
            guard matters(off) else { continue }
            return (i, off, j.rides[i].dep > now ? now : j.rides[i].dep - 1)
        }
        return nil
    }

    // MARK: What it says by the times

    /// Whether the last ride was heard of when it was about to arrive, or runs by its timetable alone. Else it may be late, however late it is.
    static func isHeard(_ j: OutsideJourney) -> Bool {
        j.rides.last.map { $0.ask == nil || j.asOf ?? 0 >= $0.arr - againS } ?? true
    }

    /// As `OutsideJourney.said`, and what somebody who is on the way needs beyond that: "Get off now", "Arrived", and that it does not work any more. "Arrived" is said
    /// only where the last ride was heard of: until then what came before it stays, without a clock.
    /// - Parameter step: they were seen to be as far as this: it never goes back before it
    static func said(_ j: OutsideJourney, lost: Int?, step: Int = 0, isGetOff: Bool = false, _ t: WatchTexts,
                     now: Double) -> TripNow
    {
        let bound = floor(step, j)
        var at = max(now, bound.at)
        if let bad = trouble(j, lost: lost, step: step, now: at) {
            return j.said(t.words, isRightToLeft: t.isRightToLeft, fromRide: bound.fromRide, checkOff: false,
                          forcedOff: bad.off, now: bad.at)
        }
        let isThere = at >= j.arrive && (isHeard(j) || step > j.rides.count * 2), waits = at >= j.arrive && !isThere
        if waits { at = j.arrive - 1 }
        var n = j.said(t.words, isRightToLeft: t.isRightToLeft, fromRide: bound.fromRide, checkOff: false, now: at)
        if isThere {
            (n.tone, n.symbol, n.title) = (.arrived, "flag.checkered", "\(t.watch.arrived), \(j.destination)")
            (n.verb, n.place) = (t.watch.arrived, j.destination)
            (n.until, n.clock, n.untilText, n.untilLabel, n.untilLate) = (nil, nil, nil, nil, nil)
            (n.badge, n.detail, n.isThen, n.warning, n.sign) = (nil, nil, nil, nil, nil)
        } else if let i = j.rides.indices.dropFirst(bound.fromRide).first(where: { j.rides[$0].arr > at }),
                  at >= j.rides[i].dep,
                  case let isNow = j.rides[i].arr - at <= offS || (isGetOff && i == bound.fromRide),
                  isNow || j.rides[i].arr - at <= soonS
        {
            let r = j.rides[i]
            (n.tone, n.symbol) = (.getOff, "figure.walk.departure")
            if isNow, !waits {
                n.isNow = true
                (n.verb, n.verbShort, n.title) = (t.watch.getOffNow, n.verb, "\(t.watch.getOffNow), \(r.to)")
            }
        }
        if waits { n.until = nil }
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
        /// Destination of the iPhone's trip that this took over while the iPhone was away (so ending or replacing here still tells the iPhone), and when it was begun there.
        var tookOver: String?, tookSince: Double?
        /// Of when the latest answer about its rides was.
        var last: Double?
        /// By which clock `started` is (`putRight`); nil: by the one of now.
        var clock: Double?
    }
    /// What the iPhone follows.
    struct Phones: Codable, Equatable, Sendable {
        var destination: String
        /// nil: it has said something of a trip whose rides are not here yet. As new as its `asOf` its times are.
        var journey: OutsideJourney?
        var word: WatchTrip?
        /// When it was said, not later than it was heard here: the iPhone's clock may be ahead.
        var from: Double
        /// When following it began.
        var since: Double
        var lost: Int?
        /// The iPhone's own timestamp of the last letter or word heard, so re-reading the same kept one never makes it younger; and of the letter its rides are from.
        var newsAt: Double?, letterAt: Double?
        /// Of when the latest answer about its rides was that the watch has had itself.
        var last: Double?
        /// The iPhone is away, and the watch tells what that would (`takeOver`).
        var tells: Bool?
        /// The rides of the letter show the trouble that its word speaks of: the watch can hear itself when that is over.
        var isShown: Bool?

        var known: Double { journey?.asOf ?? 0 }
    }
    /// A trip of the iPhone's that was ended on the watch: the iPhone may not know yet. `at` is never before the trip was begun, whatever the two clocks say.
    struct Ended: Codable, Equatable, Sendable {
        var destination: String
        var at: Double
        /// When following it was begun on the iPhone.
        var since: Double?
        /// By which clock `at` is (`putRight`); nil: by the one of now.
        var clock: Double?
    }

    private(set) var own: Own?
    private(set) var phones: Phones?
    private(set) var ended: Ended?
    /// What is booked with watchOS, and what has come of it.
    private(set) var booked: [String: WatchNotice] = [:]
    /// Of the trip before: to be taken back.
    private var dropped: [String] = []
    /// What has come last of each notice id of the current trip, so a shrinking delay never fires a duplicate.
    private var told: [String: WatchNotice]?
    /// What was behind them when it would have come, as it was then: they know it from the page, and only another platform is news.
    private var seen: [String: WatchNotice]?
    /// The clock by which it was booked (`rebook`); nil: nothing is.
    private var bookedBy: Double?
    /// How long the watch had been on when this was kept last (`stamp`).
    private var steady: Double?
    /// How new the trip's times were when the complication was drawn last: watchOS draws it only so often a day, and starts the app anew each time it wakes it.
    var drawn: Double?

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
        // What the watch knows of the same rides itself, and whether it is the one that tells.
        var mine = old
        if let own {
            let isSame = journey
                .map { WatchTripRules.isSame($0, own.journey) } ?? (destination == own.journey.destination)
            if !isSame, since <= own.started { // (they went on with another one here)
                (phones, ended) = (nil, Ended(destination: destination, at: own.started, since: since))
                return true
            }
            guard !isSame || at > own.started else { return false }
            mine = Phones(destination: destination, journey: own.journey, from: at, since: since, lost: own.lost,
                          last: own.last, tells: true)
            self.own = nil
        }
        var p = Phones(destination: destination, word: word, from: at, since: since, newsAt: rawAt, letterAt: news.at)
        if let w = word { p.from = min(w.at, now) }
        // (the same letter is read again at each start: what is in it does not get younger by that)
        let isKept = old != nil && (old!.newsAt ?? old!.from) >= rawAt
        if let w = old?.word, w.at >= word?.at ?? 0 { (p.word, p.from) = (w, old!.from) }
        else if word == nil, isKept { p.from = old!.from }
        if isKept { p.newsAt = old!.newsAt ?? rawAt }
        if var j = journey {
            // (by the watch's own reckoning from here on: its answers follow each other)
            (j.asOf, j.newest) = (Self.known(j, in: news, now: now), nil)
            if let o = mine, let k = o.journey, WatchTripRules.isSame(k, j) {
                // What the watch has heard of the rides itself meanwhile stays, where that is newer. And a word of the trip says nothing of them: they are of the same
                // letter as before, and no younger.
                if o.letterAt == news.at || o.known > j.asOf ?? 0 { (j.rides, j.asOf) = (k.rides, k.asOf) }
                (p.lost, p.last) = (o.lost, o.last)
                // (nor is the iPhone back with something that had run out long before it came: then the watch goes on telling)
                if o.tells == true, now >= Self.runsOut(p) { p.tells = true }
            }
            p.lost = WatchTripRules.lost(j, was: p.lost, at: j.asOf ?? now)
            p.journey = j
        }
        p.isShown = Self.isShown(p.word?.now, in: journey, news.state.words, at: p.from) ? true : nil
        if p.tells != true { letGo() }
        phones = p
        return false
    }

    /// How new the times in a letter are; nil: they are the timetable's. Counted back from when it came, for the iPhone's clock may be ahead. (An app that does not say it to the second
    /// has it in steps of ten minutes, never too late.)
    private static func known(_ j: OutsideJourney, in news: WatchNews, now: Double) -> Double? {
        (news.heard ?? j.asOf).map { min(news.at, now) - max(0, news.at - $0) }
    }
    /// Whether the rides say themselves what the iPhone says is wrong: a cancelled one, a change without enough time. (A train that was missed they do not know of.)
    private static func isShown(_ n: TripNow?, in j: OutsideJourney?, _ w: OutsideWords, at t: Double) -> Bool {
        guard let n, WatchTripRules.isBroken(n), let j,
              let bad = WatchTripRules.trouble(j, lost: WatchTripRules.lost(j, at: t), now: t) else { return false }
        return j.said(w, fromRide: 0, checkOff: false, forcedOff: bad.off, now: bad.at).title == n.title
    }
    /// The watch has heard of the rides since the iPhone said what they show to be wrong: it goes by them.
    private static func knows(_ p: Phones) -> Bool {
        p.isShown == true && p.last ?? 0 > p.from
    }
    /// What is wrong with the trip, where the watch has only the iPhone's word for it.
    var broken: TripNow? {
        guard own == nil, let p = phones, !Self.knows(p) else { return nil }
        return p.word.flatMap { WatchTripRules.isBroken($0.now) ? $0.now : nil }
    }
    /// Until when its word holds without another one; nil: it has said none.
    private static func holds(_ p: Phones) -> Double? {
        p.word.map { knows(p) ? p.from : WatchTripRules.holds($0.now, from: p.from) }
    }
    /// From when on the iPhone's word is no longer enough.
    private static func runsOut(_ p: Phones) -> Double {
        min(p.word.map { WatchTripRules.holds($0.now, from: p.from) } ?? .infinity, p.from + WatchTripRules.oldS)
    }
    /// Nothing that is booked is of use any more.
    private mutating func letGo() {
        (dropped, booked, told, seen) = (dropped + booked.keys.sorted(), [:], nil, nil)
    }

    // MARK: On the watch

    /// Follow this one. There is one trip at a time: what the iPhone follows is ended for it.
    /// - Parameter isPhoneNear: then the same trip on the iPhone is good enough, and better
    /// - Returns: whether the iPhone is to be told to end what it follows
    mutating func start(_ journey: OutsideJourney, isPhoneNear: Bool, now: Double) -> Bool {
        guard !journey.rides.isEmpty else { return false }
        if let own, WatchTripRules.isSame(own.journey, journey) { return false }
        var tells = false, tookOver: String?, tookSince: Double?
        if let oldOwn = own, let dest = oldOwn.tookOver {
            (ended, tells) = (Ended(destination: dest, at: max(now, oldOwn.tookSince ?? 0), since: oldOwn.tookSince),
                              true)
        }
        if let p = phones {
            if now < Self.gone(p) {
                let isSame = p.journey.map { WatchTripRules.isSame($0, journey) } ?? false
                if isSame, isPhoneNear { return false }
                if isSame { (tookOver, tookSince) = (p.destination, p.since) }
                else {
                    (ended, tells) = (Ended(destination: p.destination, at: max(now, p.since), since: p.since), true)
                }
            }
            phones = nil
        }
        var j = journey
        j.id = OutsideJourney.followed
        own = Own(journey: j, started: now, lost: WatchTripRules.lost(j, at: now), tookOver: tookOver,
                  tookSince: tookSince)
        letGo()
        return tells
    }
    /// Follow no more, wherever it was started.
    /// - Returns: whether the iPhone is to be told
    mutating func end(now: Double) -> Bool {
        let its = phones.flatMap { now < Self.gone($0) ? $0 : nil }, dest = its?.destination ?? own?.tookOver,
            since = its?.since ?? own?.tookSince ?? 0
        (own, phones, told, seen) = (nil, nil, nil, nil)
        guard let dest else { return false }
        ended = Ended(destination: dest, at: max(now, since), since: since)
        return true
    }
    /// A trip that is over goes by itself. And nothing is of later than now: where the clock was ahead and has been put right, no answer would be newer than those before.
    mutating func tidy(now: Double) {
        func past(_ t: Double?) -> Double? {
            t.map { min($0, now) }
        }
        if let o = own {
            own!.journey.asOf = past(o.journey.asOf)
            (own!.last, own!.started) = (past(o.last), min(o.started, now))
        }
        if let p = phones {
            phones!.journey?.asOf = past(p.journey?.asOf)
            phones!.last = past(p.last)
        }
        if let e = ended { ended!.at = max(min(e.at, now), e.since ?? e.at) }
        if let o = own, now >= Self.gone(o.journey) { (own, told, seen) = (nil, nil, nil) }
        if let p = phones, now >= Self.gone(p) { phones = nil }
    }

    /// The clock was ahead, and has been put right: a trip was started, or ended, so much earlier than was noted, and what was begun on the iPhone since then is another one. (One that
    /// was behind does no harm. After a restart of the watch `clock` is only ever higher.)
    /// - Parameter clock: the timetable's time less that of a clock that is never set
    /// - Returns: whether the iPhone may still get an "End" with the wrong time
    mutating func putRight(clock: Double) -> Bool {
        /// How much too late it was noted by `was`; nil: it was not.
        func late(_ was: Double?) -> Double? {
            was.flatMap { $0 - clock > WatchTripRules.clockS ? $0 - clock : nil }
        }
        if let o = own {
            if let s = late(o.clock) { (own!.started, own!.clock) = (o.started - s, clock) }
            else if o.clock == nil { own!.clock = clock }
        }
        guard let e = ended else { return false }
        guard let s = late(e.clock) else {
            if e.clock == nil { ended!.clock = clock }
            return false
        }
        (ended!.at, ended!.clock) = (max(e.at - s, e.since ?? 0), clock)
        return true
    }
    /// It is about to be kept.
    /// - Parameter steady: how long the watch has been on (`PhoneClock.steady`)
    mutating func stamp(steady: Double) {
        self.steady = steady
    }

    /// (one the last ride of which was not heard of when it should have arrived may still be on its way)
    private static func gone(_ j: OutsideJourney) -> Double {
        j.rides.isEmpty ? 0 : j.arrive + (WatchTripRules.isHeard(j) ? WatchTripRules.arrivedS : WatchTripRules.unheardS)
    }
    private static func gone(_ p: Phones) -> Double {
        if let n = p.word?.now, n.tone == .arrived { return p.from + WatchTripRules.arrivedS }
        let word = holds(p).flatMap { $0.isFinite ? $0 : nil } ?? 0
        guard let j = p.journey else {
            return max(word, (p.word?.now.end.timeIntervalSince1970 ?? 0) + WatchTripRules.unheardS)
        }
        return max(word, gone(j))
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
            guard now < Self.gone(o.journey) else { return nil }
            return Shown(
                now: WatchTripRules.said(o.journey, lost: o.lost, t, now: now),
                words: WatchTripRules.words(t, destination: o.journey.destination),
                journey: o.journey,
                isStale: Self.isOld(o.journey, now: now)
            )
        }
        guard let p = phones, now < Self.gone(p) else { return nil }
        if let w = p.word, let holds = Self.holds(p), now < holds || p.journey == nil {
            return Shown(
                now: w.now,
                words: w.words,
                journey: p.journey,
                isPhones: true,
                isStale: w.now.tone != .arrived && now >= p.from + WatchTripRules.oldS
            )
        }
        guard let j = p.journey else { return nil }
        // The same trip by the times alone, and not back to a step that was behind them already.
        let step = p.word.map { WatchTripRules.step(of: $0.now, in: j) } ?? 0
        return Shown(
            now: WatchTripRules.said(j, lost: p.lost, step: step, isGetOff: p.word?.now.tone == .getOff, t, now: now),
            words: p.word?.words ?? WatchTripRules.words(t, destination: j.destination),
            journey: j,
            isStale: Self.isOld(j, now: now)
        )
    }
    /// The live times are of a while ago, and matter by now.
    private static func isOld(_ j: OutsideJourney, now: Double) -> Bool {
        j.leave - now < 3600 && isOpen(j, now: now) && now - (j.asOf ?? 0) >= WatchTripRules.oldS
    }
    /// A ride is still to be heard of: it is ahead or under way, or should be over by now without a word of it.
    private static func isOpen(_ j: OutsideJourney, now: Double) -> Bool {
        j.rides.contains { $0.ask != nil && ($0.arr > now || j.asOf ?? 0 < $0.arr - WatchTripRules.againS) }
    }

    /// What the complications are told of: the trip that is followed, and not the iPhone's once that was ended here.
    func followed(now: Double) -> OutsideJourney? {
        if let own { return now < Self.gone(own.journey) ? own.journey : nil }
        return phones.flatMap { now < Self.gone($0) ? $0.journey : nil }
    }

    /// When it says something else by itself, after `now`.
    func turn(after now: Double) -> Double? {
        var all = booked.values.map(\.at)
        if let j = own?.journey ?? phones?.journey {
            all += j.turns + j.strides + [Self.gone(j), (j.asOf ?? 0) + WatchTripRules.oldS, j.leave - 3600]
            for t in [j.leave] + j.rides.flatMap({ [$0.dep, $0.arr] }) + [j.arrive] {
                all += [t - TripNow.countsS, t - TripNow.secondsS]
            }
            for r in j.rides { all += [
                r.arr - WatchTripRules.soonS,
                r.arr - WatchTripRules.offS,
                r.dep + OutsideJourney.grace
            ] }
        }
        if own == nil, let p = phones {
            all += [Self.gone(p), p.from + WatchTripRules.oldS]
            if let w = p.word, let holds = Self.holds(p) {
                all += [holds, Self.runsOut(p) - WatchTripRules.askPhoneS]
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
        guard Self.isOpen(j, now: now), now < Self.gone(j) else { return nil }
        for (i, r) in j.rides.enumerated()
            where r.arr <= now && j.asOf ?? 0 >= r.arr - WatchTripRules.againS { j.rides[i].ask = nil }
        return j
    }

    /// When to ask for the live times, with the app on screen; nil: not at all. Every minute under way and in the hour before, every half when somebody is about to get on
    /// or off, seldom before that; half as often on a dimmed display. What the iPhone has just said makes it needless.
    func nextAsk(_ a: Asked, _ sight: Sight, now: Double) -> Double? {
        guard sight != .away, let j = asking(now: now) else { return nil }
        let known = j.asOf ?? 0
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
        if own == nil, let p = phones, p.word != nil { next = max(next, Self.runsOut(p)) }
        return max(now, next)
    }
    /// The iPhone's word is about to be too old: a new one is asked for.
    func asksPhone(last: Double, now: Double) -> Bool {
        guard own == nil, let p = phones, now < Self.gone(p), let w = p.word, w.now.tone != .arrived, now - last >= 30
        else { return false }
        return now >= Self.runsOut(p) - WatchTripRules.askPhoneS
    }

    /// Live times have come, asked for by the app or by a complication. An older answer never takes the place of a newer one, nor does one for another trip.
    /// - Returns: whether they are news
    @discardableResult
    mutating func took(_ h: OutsideHeard) -> Bool {
        guard let at = h.at else { return false }
        if let o = own {
            guard at > o.last ?? 0, let j = Self.heard(h, of: o.journey) else { return false }
            (own!.journey, own!.lost, own!.last) = (j, WatchTripRules.lost(j, was: o.lost, at: at), at)
            return true
        }
        guard let p = phones, let old = p.journey, at > p.last ?? 0, let j = Self.heard(h, of: old)
        else { return false }
        (phones!.journey, phones!.lost, phones!.last) = (j, WatchTripRules.lost(j, was: p.lost, at: at), at)
        return true
    }
    /// Live data is at least so old where the engine no longer calls it live (engine/docs/LIVE-API.md, `STALE`).
    private static let agedS = 300.0
    /// It with what was heard of it; nil: nothing new.
    private static func heard(_ h: OutsideHeard, of old: OutsideJourney) -> OutsideJourney? {
        // (what it says nothing of is as old as it was. Its own answers follow each other, and each is heard to the second: none has to wait for the iPhone's step.)
        var h = h, isAged = false
        let at = h.at ?? 0
        // (where its live data has stopped the engine goes on by the timetable, which is no news: `Ride.news`. And what it still has of it after five minutes, a delay without the
        // word "live", is no younger than what was known.)
        for r in h.rides.compactMap(\.self) where r.isLive != true && r.trouble == nil && r.arr > at {
            isAged = isAged || r.late > 0 || r.lateArr > 0
        }
        if h.isPart != true, isAged || !old.isWhole(h.rides, now: at) {
            (h.isPart, h.since) = (true, old.asOf ?? (isAged ? at - agedS : nil))
        }
        var j = old.with(h, stepS: 0)
        // (its last ride should be over, and the engine has nothing of it: whether they are there nobody knows)
        if let last = old.rides.last, last.ask != nil, last.arr <= at, !WatchTripRules.isHeard(old),
           h.rides.last.map({ $0 == nil }) == true { j.asOf = old.asOf }
        return j == old ? nil : j
    }

    /// When watchOS is to wake the app for new live times while it is out of sight; nil: never. Only for a trip whose notifications are the watch's, which move with them. About four
    /// times an hour is what watchOS gives: from an hour before the start every quarter, and rather four minutes before the next notification, where that is near.
    func nextRefresh(now: Double) -> Double? {
        guard let leave = telling?.journey.leave, asking(now: now) != nil else { return nil }
        if leave - now > 4500 { return leave - 3600 }
        let next = booked.values.map { $0.at - 240 }.filter { $0 >= now + 600 }.min() ?? .infinity
        return next < now + 1500 ? next : now + 900
    }

    // MARK: Being told

    enum Order: Equatable, Sendable { case book(WatchNotice), cancel(String) }
    static let leaveID = "trip.leave", troubleID = "trip.trouble", prefix = "trip."
    static func offID(_ ride: Int) -> String {
        "trip.off.\(ride)"
    }

    /// The trip whose notifications are the watch's affair: its own. Of the iPhone's nothing, its notifications come to the wrist by themselves while it is locked; but where it
    /// is away, that one too, from the step on that it saw last.
    private var telling: (journey: OutsideJourney, lost: Int?, since: Double, step: Int)? {
        if let o = own { return (o.journey, o.lost, o.started, 0) }
        guard let p = phones, p.tells == true, let j = p.journey, !j.rides.isEmpty else { return nil }
        // (once it has said "Get off now", that is told)
        let step = p.word.map { WatchTripRules.step(of: $0.now, in: j) + ($0.now.tone == .getOff ? 1 : 0) } ?? 0
        return (j, p.lost, p.from, step)
    }
    var isTelling: Bool { telling != nil }

    /// From when on the watch tells of the iPhone's trip itself, if the iPhone stays out of reach; nil: it does not, or does so already.
    /// - Parameter alone: for how long the iPhone has been out of reach (s), as seen with the app in front; nil: it is near, or the app is not in front, where one in the
    ///   pocket counts as out of reach too, and both would tell
    func takesOver(alone: Double?, now: Double) -> Double? {
        guard let alone, let p = phones, p.tells != true, p.journey != nil, p.word?.now.tone != .arrived,
              now < Self.gone(p) else { return nil }
        return max(now + WatchTripRules.aloneS - alone, Self.runsOut(p))
    }
    /// The iPhone's word has run out and it is away: nobody would tell them to get off. The next word of it takes that back (`hear`).
    /// - Returns: whether the watch has just begun to tell
    mutating func takeOver(alone: Double?, now: Double) -> Bool {
        guard let from = takesOver(alone: alone, now: now), from <= now else { return false }
        phones!.tells = true
        return true
    }

    /// Whether a notice is only felt: its page is on show, and lit, and says the rest. (Where watchOS may not show any it is felt on the other pages too: better than nothing.)
    static func isFelt(_ sight: Sight, isOnPage: Bool, isDenied: Bool) -> Bool {
        sight == .front && (isOnPage || isDenied)
    }

    private static func hm(_ t: Double) -> String {
        OutsideClock.hm(Date(timeIntervalSince1970: t))
    }
    private static func line(_ parts: [String?], _ t: WatchTexts) -> String {
        LineOrder.line(
            parts.compactMap(\.self).filter { !$0.isEmpty }.joined(separator: " · "),
            isRightToLeft: t.isRightToLeft
        )
    }

    /// What is to be told of it.
    func notices(_ t: WatchTexts, now: Double) -> [WatchNotice] {
        guard let (j, lost, since, step) = telling, let first = j.rides.first else { return [] }
        let w = t.words, bad = WatchTripRules.trouble(j, lost: lost, step: step, now: now)
        /// (what is behind them, though not by the times, does not come; but where their next ride leaves from may still change)
        func when(_ at: Double, before last: Int) -> Double {
            step < last ? at : min(at, since)
        }
        var out: [WatchNotice] = []
        if let bad {
            let said = j.said(w, isRightToLeft: t.isRightToLeft, fromRide: 0, checkOff: false, forcedOff: bad.off,
                              now: bad.at)
            out.append(WatchNotice(
                id: Self.troubleID,
                kind: .trouble,
                title: said.title,
                body: Self.line([said.detail], t),
                at: now,
                about: j.rides[bad.ride].dep
            ))
        }
        // (the iPhone's last word stays on the page: they are not on that train, or do not reach it, and the rides show nothing of it)
        if let broken, broken.title != out.first?.title { return out }
        if bad == nil, step <= 1 {
            out.append(WatchNotice(
                id: Self.leaveID,
                kind: .leave,
                title: j.before > 0 ? t.watch.timeToLeave : t.watch.rideSoon,
                body: Self.line([first.label, Self.hm(first.dep), first.from, first.sign(w)], t),
                at: when(j.leave - WatchTripRules.leadS, before: 1),
                about: j.leave,
                platform: first.platform,
                leaves: first.dep
            ))
        }
        // (they get off where the next train is gone, too; from the ride that does not run on there is nothing to get off)
        let end = bad?.ride ?? j.rides.count
        for (i, r) in j.rides.enumerated().prefix(end) where step <= i * 2 + 3 {
            let next = i + 1 < end ? j.rides[i + 1] : nil
            out.append(WatchNotice(
                id: Self.offID(i),
                kind: next == nil ? .off : .change,
                title: OutsideWords.fill(next == nil ? t.watch.getOffAt : t.watch.changeAt, r.to),
                body: next.map { Self.line([$0.label, $0.sign(w), Self.hm($0.dep)], t) }
                    ?? Self.line([r.label, Self.hm(r.arr)], t),
                // (never while it has still to leave)
                at: when(max(r.arr - WatchTripRules.soonS, r.dep), before: i * 2 + 3),
                about: r.arr,
                platform: next?.platform,
                leaves: next?.dep
            ))
        }
        return out
    }
    /// "Platform 5, not 2", in place of what was told before; nil: it is the same, or the ride has left.
    private func moved(_ n: WatchNotice, from last: WatchNotice, _ t: WatchTexts, now: Double) -> WatchNotice? {
        guard let p = n.platform, let was = last.platform, p != was, let dep = n.leaves, dep > now,
              let r = telling?.journey.rides.first(where: { $0.dep == dep && $0.platform == p }) else { return nil }
        var n = n
        n.title = "\(t.words.noun(r.kind)) \(p), \(OutsideWords.fill(t.words.instead, was))"
        // (which arrival was told last stays: it is told again where that is much later)
        (n.body, n.at, n.about) = (Self.line([r.label, Self.hm(dep), r.from], t), now, last.about)
        return n
    }

    /// Books what has changed, moves it with the live times, and takes back what is of no use any more. What has come does not come again, but for a stop that is reached at
    /// least five minutes later than was said, and for another platform as long as the ride has not left. That one comes too where they set out before they started the trip.
    /// - Parameter clock: by which it is booked (`rebook`)
    mutating func sync(_ t: WatchTexts, now: Double, clock: Double? = nil) -> [Order] {
        var out = dropped.map(Order.cancel)
        dropped = []
        let since = telling?.since
        if since != nil {
            for (id, had) in booked where had.at <= now && id != Self.troubleID {
                told = (told ?? [:]).merging([id: had]) { $1 }
            }
        } else {
            (told, seen) = (nil, nil)
        }
        let want = notices(t, now: now), ids = Set(want.map(\.id))
        for (id, had) in booked.sorted(by: { $0.key < $1.key }) where !ids.contains(id) {
            // (of a trip that goes on, one that has come is remembered)
            if since != nil, had.at <= now, id != Self.troubleID { continue }
            booked[id] = nil
            out.append(.cancel(id))
        }
        for var n in want {
            let had = booked[n.id], last = told?[n.id], isAhead = had.map { $0.at > now } ?? false
            // (a delay that grew and shrank back under againS must not fire a second time for the same arrival)
            let isAgain = last.map { n.kind != .leave && n.about - $0.about >= WatchTripRules.againS } ?? true
            if n.kind == .trouble {
                if had?.title == n.title { continue }
                // (the iPhone has said it, before it went away)
                if had == nil, let said = phones?.word?.now, said.tone == .trouble, said.title == n.title {
                    booked[n.id] = n
                    continue
                }
            } else if had == n { continue }
            else if let was = last ?? seen?[n.id], !isAgain || !isAhead && n.at <= now,
                    let new = moved(n, from: was, t, now: now) { n = new }
            else if isAhead {
                // (sooner than was thought: now, as long as it is of use)
                if n.at <= now { n.at = now }
                if !isAgain || n.about <= now { booked[n.id] = nil; out.append(.cancel(n.id)); continue }
            } else if last != nil {
                if !isAgain || n.at <= now { continue }
            } else if n.at <= now {
                // (trouble cleared inside the lead window: still tell if the trip started before the reminder and the moment has not passed)
                guard let since, since < n.at, n.about > now else {
                    if seen?[n.id]?.platform == nil { seen = (seen ?? [:]).merging([n.id: n]) { $1 } }
                    continue
                }
                n.at = now
            }
            booked[n.id] = n
            out.append(.book(n))
        }
        bookedBy = booked.isEmpty ? nil : bookedBy ?? clock
        return out
    }

    /// What is booked comes after a while, not at a time of day. So where the clock it was counted by turns out to have been wrong, all that is still to come is counted again, and
    /// what should have come by now comes at once, as long as it is of use. After a restart of the watch that other clock begins anew and says nothing of what has come: then only what
    /// is ahead is booked.
    /// - Parameter clock: the timetable's time less that of a clock that is never set
    /// - Returns: nil: the clock is the same
    mutating func rebook(clock: Double, now: Double) -> [Order]? {
        guard let was = bookedBy, abs(clock - was) > WatchTripRules.clockS else { return nil }
        bookedBy = clock
        let isRestarted = steady.map { now - clock < $0 - 1 } ?? false
        /// What the time was held for until now: what is after that has not come.
        let then = isRestarted ? now : now - clock + was
        var out: [Order] = []
        // (trouble is told at once, and once is enough)
        for (id, had) in booked.sorted(by: { $0.key < $1.key }) where had.kind != .trouble && had.at > min(now, then) {
            let last = told?[id]?.at
            var n = had
            if had.at > now {
                // (it came too soon)
                if let last, last > now { told?[id] = nil }
            } else if last == had.at { continue }
            else if max(had.about, had.leaves ?? 0) > now { n.at = now }
            else { out.append(.cancel(id)); continue }
            booked[id] = n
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
