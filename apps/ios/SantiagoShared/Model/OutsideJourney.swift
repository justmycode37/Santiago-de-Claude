import Foundation

/// A journey you saved, or the one that is followed, as the widget "Next trip" has it: its rides and their times, by the timetable or as they were
/// heard last. The app writes them down (`OutsideJourneys`); the widget asks for the live times itself (`OutsideTrip`). Times are Unix seconds.
nonisolated struct OutsideJourney: Codable, Hashable, Identifiable, Sendable {
    struct Ride: Codable, Hashable, Sendable {
        /// What live data has taken from it: it does not run, or leaves out the stop where they get on or off.
        enum Trouble: String, Codable, Sendable { case cancelled, from, to }

        /// "IC 8", as it was saved.
        var label: String
        /// Of the timetable, for its colour; empty before it was heard of.
        var category = "", number = "", `operator` = "", toward = ""
        var from: String
        var to: String
        var dep: Double
        var arr: Double
        /// It leaves, and arrives, this many minutes late.
        var late = 0, lateArr = 0
        /// Where it leaves from, where that is known, and where it was to, where that is another one today.
        var platform: String?
        var planned: String?
        var kind = OutsideDeparture.Kind.platform
        var trouble: Trouble?
        /// What to ask the engine for: how the ride is named (docs/shared-trips.md). nil: it cannot be asked for.
        var ask: String?
        /// The engine says that the change to it takes longer than there is, whatever the two times look like. nil: it does not say.
        var isMissed: Bool?
    }

    /// The saved journey's, or `followed`.
    var id: String
    static let followed = "followed"
    var rides: [Ride]
    /// How long the walks to the first ride and from the last take (s); 0: none.
    var before = 0.0, after = 0.0
    var destination: String
    /// "Thu 31 Dec", said while it is not today or tomorrow.
    var day: String
    /// When its live times were heard last; nil: never yet, they are the timetable's.
    var asOf: Double?
    /// When to set out to the second, where that is known: the times above are cut to the minute (`goesAt`).
    var exact: Double?

    var isFollowed: Bool { id == Self.followed }
    /// When to set out; without a walk when the first ride leaves.
    var leave: Double { (rides.first?.dep ?? 0) - before }
    var arrive: Double { (rides.last?.arr ?? 0) + after }
    func isOver(_ now: Double) -> Bool {
        rides.isEmpty || arrive <= now
    }

    // MARK: Which one

    /// Another one that leaves within this time goes before a saved one that has left: nobody knows whether they are on that.
    static let soonS = 1800.0
    /// The one to show: the one that is followed, else the next to set out for, or under way.
    static func next(of all: [OutsideJourney], now: Double) -> OutsideJourney? {
        let there = all.filter { !$0.isOver(now) }
            .sorted { ($0.leave, $0.arrive, $0.id) < ($1.leave, $1.arrive, $1.id) }
        if let own = there.first(where: \.isFollowed) { return own }
        return there.first { $0.leave > now && $0.leave - now < soonS } ?? there.first
    }

    // MARK: What cannot be made

    /// Under this many seconds late a ride can still be reached.
    static let grace = 30.0
    enum Off: Hashable, Sendable { case ride(Ride.Trouble, Int), missed(Int) }
    /// (a ride that has left took them along, whatever is heard of it now; where they get off matters until then)
    func off(_ now: Double) -> Off? {
        if let i = rides
            .firstIndex(where: { r in r.trouble.map { ($0 == .to ? r.arr : r.dep + Self.grace) > now } ?? false }),
           let why = rides[i].trouble
        { return .ride(
            why,
            i
        ) }
        return rides.indices.dropFirst().first { rides[$0].dep > now && isMissed($0) }.map { .missed($0) }
    }

    /// The change to this ride cannot be made: by the times, or as the engine says it, which knows how long the way there is.
    func isMissed(_ i: Int) -> Bool {
        i > 0 && (rides[i].dep < rides[i - 1].arr || rides[i].isMissed == true)
    }

    // MARK: When

    /// Its live times are of a while ago, and matter by now: that is said.
    func isOld(_ now: Double) -> Bool {
        !rides.allSatisfy { $0.ask == nil } && leave - now < 3600 && asOf
            .map { now - $0 > 1800 } ?? true
    }

    /// When it says something else by itself: what to do, how the time left is shown, and what day it is.
    var turns: [Double] {
        var out = [leave, arrive, SwissMidnight.before(leave), SwissMidnight.dayBefore(leave)]
        for t in [leave] + rides.flatMap({ [$0.dep, $0.arr] }) + [arrive] { out += [
            t,
            t - TripNow.countsS + 1,
            t - TripNow.secondsS + 1
        ] }
        if let asOf { out.append(asOf + 1801) }
        return out
    }
    /// Under way they go along on their line, in at most ten steps.
    var strides: [Double] { Array(stride(from: leave, to: arrive, by: max(300, (arrive - leave) / 10))) }

    /// The most pictures made ahead, and how far they are apart at least.
    static let maxEntries = 48, apartS = 60.0
    /// When the picture changes, from `now` on. The last one is drawn without a journey: nothing that is over stays, however late iOS asks again. Of many
    /// journeys only the first ones are looked at, and that is when the one after them leaves.
    static func dates(of all: [OutsideJourney], from now: Double) -> [Double] {
        var left = all.filter { !$0.isOver(now) }, turns: Set<Double> = [], strides: Set<Double> = []
        while let j = next(of: left, now: now), turns.count < maxEntries / 2 {
            turns.formUnion(j.turns)
            strides.formUnion(j.strides)
            left.removeAll { $0.id == j.id }
        }
        if let after = left.min(by: { $0.leave < $1.leave }) {
            // (until it leaves only its day changes)
            turns = turns.union([SwissMidnight.before(after.leave), SwissMidnight.dayBefore(after.leave)])
                .filter { $0 < after.leave }.union([after.leave])
            strides = strides.filter { $0 < after.leave }
        }
        func spaced(_ all: Set<Double>) -> [Double] {
            all.sorted().reduce(into: [now]) { out, d in if d > out[out.count - 1] { out.append(max(
                d,
                out[out.count - 1] + apartS
            )) } }
        }
        let every = spaced(turns.union(strides))
        return every.count <= maxEntries ? every : Array(spaced(turns).prefix(maxEntries))
    }

    /// When to ask again: every quarter of an hour from an hour before and on the way, else an hour and six hours before; at once where it was never heard of.
    /// After a failure in 5, 10, 20, 30 minutes.
    /// - Parameter fails: how often in a row there was no answer
    func nextAsk(_ now: Double, fails: Int) -> Double? {
        guard !isOver(now), rides.contains(where: { $0.ask != nil && $0.arr > now }) else { return nil }
        if fails > 0 { return now + min(5 * pow(2, Double(min(fails, 4) - 1)), 30) * 60 }
        let left = leave - now
        return left <= 3600 ? now + 900 : left <= 6 * 3600 ? leave - 3600 : leave - 6 * 3600
    }
    /// Whether what is known of it is too old to go by now.
    func isDue(_ now: Double, tried: Double?, fails: Int = 0) -> Bool {
        guard !isOver(now), rides.contains(where: { $0.ask != nil }) else { return false }
        if fails > 0, let tried { return now - tried >= 240 }
        guard let last = [asOf, tried].compactMap(\.self).max() else { return true }
        let left = leave - now
        return now - last >= (left <= 3600 ? 600 : left <= 6 * 3600 ? 3600 : 24 * 3600)
    }

    /// The one shown and the one after it: only these are asked for.
    private static func ahead(_ all: [OutsideJourney], _ now: Double) -> [OutsideJourney] {
        guard let one = next(of: all, now: now) else { return [] }
        return [one, next(of: all.filter { $0.id != one.id }, now: now)].compactMap(\.self)
    }
    static func due(of all: [OutsideJourney], heard: [String: OutsideHeard], now: Double) -> [OutsideJourney] {
        ahead(all, now).filter { $0.isDue(now, tried: heard[$0.id]?.tried, fails: heard[$0.id]?.fails ?? 0) }
    }
    /// When iOS is to have the widget made again: with the next ask, or once the first one is over. nil: never, the app says when there is another one.
    static func nextAsk(of all: [OutsideJourney], heard: [String: OutsideHeard], now: Double) -> Double? {
        let there = ahead(all, now)
        return (there.compactMap { $0.nextAsk(now, fails: heard[$0.id]?.fails ?? 0) } + there.prefix(1).map(\.arrive))
            .min().map { max(
                $0,
                now + 300
            ) }
    }
}

/// Midnight in Switzerland.
nonisolated enum SwissMidnight {
    static let calendar: Calendar = {
        var c = Calendar(identifier: .gregorian)
        c.timeZone = TimeZone(identifier: "Europe/Zurich") ?? .gmt
        return c
    }()
    static func before(_ t: Double) -> Double {
        calendar.startOfDay(for: Date(timeIntervalSince1970: t))
            .timeIntervalSince1970
    }
    /// Midnight of the Swiss calendar day before `t` (holds over 23-hour and 25-hour DST days).
    static func dayBefore(_ t: Double) -> Double {
        before(before(t) - 1)
    }
    /// How many days from the one to the other: 0 is today.
    static func days(_ t: Double, from now: Double) -> Int {
        Int(((before(t) - before(now)) / 86_400).rounded())
    }
}

// MARK: - What it says

nonisolated extension OutsideJourney {
    /// The same as the Live Activity says, at the same places (`TripNow`), but by the times alone: where they are nobody knows here.
    func said(_ w: OutsideWords, isRightToLeft: Bool = false, now: Double) -> TripNow {
        said(w, isRightToLeft: isRightToLeft, fromRide: 0, checkOff: true, now: now)
    }

    /// `fromRide`: never fall back to an earlier ride that the traveller is already past; `forcedOff`: show this trouble directly.
    func said(
        _ w: OutsideWords,
        isRightToLeft: Bool = false,
        fromRide: Int,
        checkOff: Bool,
        forcedOff: Off? = nil,
        now: Double
    ) -> TripNow {
        var n = TripNow(
            tone: .ride,
            symbol: "tram",
            title: "",
            start: Self.date(leave),
            end: Self.date(arrive),
            arrival: Self.hm(arrive)
        )
        n.legs = legs
        if let last = rides.last, last.lateArr > 0 { n.late = SignedNumber.text(
            last.lateArr,
            isRightToLeft: isRightToLeft
        ) }
        if let asOf { n.asOf = Self.date(asOf) }
        n.asOfText = asOf.map { OutsideWords.fill(w.asOf, Self.hm($0)) } ?? w.offline
        if let off = forcedOff ?? (checkOff ? off(now) : nil) { trouble(&n, off, w) }
        else if fromRide == 0, now < rides[0].dep { ahead(&n, w, isRightToLeft, now: now) } else { underWay(
            &n,
            w,
            isRightToLeft,
            fromRide: fromRide,
            now: now
        ) }
        if n.title
            .isEmpty
        { n.title = [n.verb, n.place.map { p in
            n.sign.map { "\(p) \($0)" } ?? p
        }].compactMap(\.self).joined(separator: ", ") }
        return n
    }

    private func trouble(_ n: inout TripNow, _ off: Off, _ w: OutsideWords) {
        (n.tone, n.symbol) = (.trouble, "exclamationmark.triangle")
        let r: Ride
        switch off {
        case .ride(.cancelled, let i): r = rides[i]; n.title = OutsideWords.fill(w.isOff, r.label)
        case .ride(.from, let i): r = rides[i]; n.title = OutsideWords.fill(w.skips, r.label, r.from)
        case .ride(.to, let i): r = rides[i]; n.title = OutsideWords.fill(w.skips, r.label, r.to)
        case .missed(let i): r = rides[i]; n.title = OutsideWords.fill(w.noTime, r.from)
        }
        n.badge = r.badge(w)
        n.detail = "\(Self.hm(r.dep)) · \(r.from)"
    }

    /// Before the first ride: from where, and when to set out.
    private func ahead(_ n: inout TripNow, _ w: OutsideWords, _ isRightToLeft: Bool, now: Double) {
        let r = rides[0], isWalk = before > 0 && now < leave
        n.place = r.from
        n.badge = r.badge(w)
        if isWalk {
            (n.tone, n.symbol, n.verb, n.clock, n.until, n.untilText) = (
                .walk,
                "figure.walk",
                w.walk,
                .leave,
                Self.date(leave),
                Self.hm(leave)
            )
            n.detail = [Self.hm(r.dep), r.sign(w)].compactMap(\.self).joined(separator: " · ")
        } else {
            (n.symbol, n.verb) = (r.line.mode.symbol, w.getOn)
            count(&n, to: r.dep, .departure, late: r.late, w, isRightToLeft)
            n.detail = r.sign(w)
        }
        moved(&n, r, w)
        n.day = isWalk || now < leave ? Self.day(leave, now: now, day, w) : nil
    }

    private func underWay(_ n: inout TripNow, _ w: OutsideWords, _ isRightToLeft: Bool, fromRide: Int, now: Double) {
        guard let i = rides.indices.dropFirst(fromRide).first(where: { rides[$0].arr > now }) else {
            (n.tone, n.symbol, n.verb, n.place) = (.walk, "figure.walk", w.walk, destination)
            return count(&n, to: arrive, .arrival, late: 0, w, isRightToLeft)
        }
        let r = rides[i]
        if now < r.dep {
            // Between two rides: from where the next one leaves.
            (n.symbol, n.verb, n.badge) = ("figure.walk", w.change, r.badge(w))
            (n.place, n.sign) = r.platform.map { (w.noun(r.kind), $0) } ?? (r.from, nil)
            n.detail = [r.platform == nil ? nil : r.from, r.toward.isEmpty ? nil : OutsideWords.fill(w.to, r.toward)]
                .compactMap(\.self).joined(separator: " · ")
            count(&n, to: r.dep, .departure, late: r.late, w, isRightToLeft)
            return moved(&n, r, w)
        }
        (n.symbol, n.verb, n.place, n.badge) = (r.line.mode.symbol, w.getOff, r.to, r.badge(w))
        count(&n, to: r.arr, .arrival, late: r.lateArr, w, isRightToLeft)
        guard rides.indices.contains(i + 1) else { return n.detail = r.toward.isEmpty ? nil : OutsideWords.fill(
            w.to,
            r.toward
        ) }
        let next = rides[i + 1]
        (n.isThen, n.badge) = (true, next.badge(w))
        n.detail = [next.sign(w), Self.hm(next.dep)].compactMap(\.self).joined(separator: " · ")
    }

    private func count(
        _ n: inout TripNow,
        to t: Double,
        _ what: TripNow.Clock,
        late: Int,
        _ w: OutsideWords,
        _ isRightToLeft: Bool
    ) {
        let text = Self.hm(t)
        (n.until, n.untilText, n.clock) = (Self.date(t), text, what)
        n.untilLabel = what == .departure ? OutsideWords.fill(w.leaves, text) : "\(w.arrival) \(text)"
        n.untilLate = late > 0 ? SignedNumber.text(late, isRightToLeft: isRightToLeft) : nil
    }
    /// "Platform 4, not 2" in place of the rest.
    private func moved(_ n: inout TripNow, _ r: Ride, _ w: OutsideWords) {
        guard let p = r.platform, let was = r.planned else { return }
        (n.warning, n.warningLevel) = ("\(w.noun(r.kind)) \(p), \(OutsideWords.fill(w.instead, was))", .late)
    }

    /// The trip's line: the walks and the changes short, the rides as long as they take beside each other.
    private var legs: [TripNow.Leg] {
        var parts: [(color: LineColor?, length: Double, ends: Double)] = []
        func foot(_ s: Double, _ ends: Double) {
            parts.append((nil, min(max(s, 180), 900), ends))
        }
        if before > 0 { foot(before, rides[0].dep) }
        for (i, r) in rides.enumerated() {
            if i > 0 { foot(r.dep - rides[i - 1].arr, r.dep) }
            parts.append((LineColors.color(for: r.line), max(r.arr - r.dep, 420), r.arr))
        }
        if after > 0 { foot(after, arrive) }
        let whole = parts.reduce(0) { $0 + $1.length }
        var at = 0.0
        return parts.map { p in
            at += p.length
            return TripNow.Leg(
                color: p.color?.line,
                dark: p.color?.darkLine,
                to: Int((at / whole * 1000).rounded()),
                ends: Int((p.ends - leave).rounded())
            )
        }
    }

    /// "Tomorrow", "Thu 31 Dec"; nil today.
    private static func day(_ t: Double, now: Double, _ day: String, _ w: OutsideWords) -> String? {
        switch SwissMidnight.days(t, from: now) {
        case ...0: nil
        case 1: w.tomorrow
        default: day
        }
    }
    private static func date(_ t: Double) -> Date {
        Date(timeIntervalSince1970: t)
    }
    private static func hm(_ t: Double) -> String {
        OutsideClock.hm(date(t))
    }
}

nonisolated extension OutsideJourney {
    /// The stop it is about now, and the platform they leave from there or, `isThen`, change to after this ride.
    struct Stop: Hashable, Sendable { var name: String; var sign: String?; var isChanged = false; var isThen = false }
    func stop(now: Double) -> Stop {
        guard let i = rides.firstIndex(where: { $0.arr > now }) else { return Stop(name: destination) }
        let r = now < rides[i].dep ? rides[i] : i + 1 < rides.count ? rides[i + 1] : nil, isThen = now >= rides[i].dep
        return Stop(
            name: isThen ? rides[i].to : rides[i].from,
            sign: r?.platform,
            isChanged: r?.planned != nil && r?.platform != nil,
            isThen: isThen
        )
    }
}

nonisolated extension OutsideJourney.Ride {
    /// For its colour: what the timetable calls it, else what its label tells.
    var line: ShownLine {
        if !category.isEmpty { return ShownLine(category: category, number: number, operator: `operator`, to: toward) }
        guard let m = label.wholeMatch(of: #/([A-Za-z]+) ?(\d.*)?/#)
        else { return ShownLine(category: "", number: label) }
        return ShownLine(category: String(m.1), number: m.2.map(String.init) ?? "")
    }
    func badge(_ w: OutsideWords) -> TripNow.Badge {
        TripNow.Badge(line, label: label, word: w.mode(line.mode))
    }
    /// "Platform 7".
    func sign(_ w: OutsideWords) -> String? {
        platform.map { "\(w.noun(kind)) \($0)" }
    }
}

// MARK: - Kept

/// What the widget has heard of a journey's rides itself. Apart from what the app writes: neither overwrites the other.
nonisolated struct OutsideHeard: Codable, Equatable, Sendable {
    /// nil: the engine does not know that ride.
    var rides: [OutsideJourney.Ride?] = []
    var at: Double?
    var tried: Double
    var fails = 0
    /// The ride (its `ask`) that was known not to run before it should have left. Only the watch's complication remembers it (`WatchFaceTrips`).
    var lost: String?
}

nonisolated extension OutsideJourney {
    /// It with what was heard of it, where that is newer than what the app knew. The names stay as they were saved. It is as new as the oldest of what is still to come:
    /// with a ride the engine has just not known, no newer than it was. (Where it was never heard of, there is nothing older to say.)
    func with(_ heard: OutsideHeard?) -> OutsideJourney {
        guard let heard, let at = heard.at, at > asOf ?? 0, heard.rides.count == rides.count,
              heard.rides.contains(where: { $0 != nil }) else { return self }
        var j = self
        if asOf == nil || !zip(rides, heard.rides)
            .contains(where: { $0.ask != nil && $0.arr > at && $1 == nil }) { j.asOf = at }
        for (i, r) in heard.rides.enumerated() {
            guard var r else { continue }
            guard let ask = r.ask, ask == rides[i].ask else { return self }
            (r.label, r.from, r.to, r.ask) = (rides[i].label, rides[i].from, rides[i].to, rides[i].ask)
            j.rides[i] = r
        }
        // (what is heard of a ride says nothing of the change to it: that stays missed until there is a minute more for it than when the engine said so)
        for i in rides.indices.dropFirst() where rides[i].isMissed == true {
            func room(_ j: OutsideJourney) -> Double {
                j.rides[i].dep - j.rides[i - 1].arr
            }
            j.rides[i].isMissed = room(j) < room(self) + 60 ? true : nil
        }
        return j
    }
}

nonisolated extension OutsideStore {
    private static let journeysKey = "outside.journeys.v1", heardKey = "outside.heard.v1"
    /// So many are told: the widget shows the next one, then the one after.
    static let maxJourneys = 6

    /// The followed one and the next of the saved ones, as the app wrote them down.
    var journeys: [OutsideJourney] { read(Self.journeysKey) ?? [] }
    /// Whether it is news.
    @discardableResult
    func tell(_ all: [OutsideJourney]) -> Bool {
        let all = Array(all.prefix(Self.maxJourneys))
        guard isOpen, journeys != all else { return false }
        write(all.isEmpty ? nil : all, Self.journeysKey)
        let ids = Set(all.map(\.id)), old = heard, left = old.filter { ids.contains($0.key) }
        if left.count < old.count { write(left.isEmpty ? nil : left, Self.heardKey) }
        return true
    }

    /// What the widget heard, by the journey.
    var heard: [String: OutsideHeard] { read(Self.heardKey) ?? [:] }
    func keep(_ h: OutsideHeard, of id: String) {
        guard journeys.contains(where: { $0.id == id }) else { return } // (removed meanwhile: nothing of it stays)
        var all = heard
        all[id] = h
        write(all, Self.heardKey)
    }
}

// (Reading.swift)
/// (read only where it need not be there: an unknown trouble is none, and the watch asks for the ride's times itself)
nonisolated extension OutsideJourney.Ride.Trouble: OpenCases { static var other: Self { .cancelled } }
