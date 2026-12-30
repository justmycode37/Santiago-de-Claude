import CoreLocation
import Foundation

// The last way home of the evening (apps/web/src/app/last-way-home.ts): when it is asked for, what the line says, and when it is told. Unix seconds, in the app's clock.

/// The last connection home, as it was last heard of.
nonisolated struct LastWay: Codable, Equatable, Sendable {
    /// When to set off, and when its first ride leaves.
    var leave: Double
    var ride: Double
    /// Where from, and when that was asked.
    var from: LatLon
    var asked: Double
    /// Home, as it was then.
    var to: LatLon?
    /// The first ride: "S3", "Bern".
    var line = ""
    var stop = ""
    /// A walk of it is only estimated; it was not checked for stairs, though few or none were asked for (`NowOption`).
    var guess: Bool?
    var unchecked: Bool?

    init(
        leave: Double,
        ride: Double,
        from: LatLon,
        to: LatLon? = nil,
        asked: Double,
        line: String = "",
        stop: String = ""
    ) {
        (self.leave, self.ride, self.from, self.to, self.asked, self.line, self.stop) = (
            leave,
            ride,
            from,
            to,
            asked,
            line,
            stop
        )
    }
    init(_ j: Journey, from: LatLon, to: LatLon, asked: Double, avoidsStairs: Bool = false) {
        self.init(
            leave: Double(j.dep),
            ride: LastConnection.rides(j).timeIntervalSince1970,
            from: from,
            to: to,
            asked: asked,
            line: j.rides.first?.line.label ?? "",
            stop: j.rides.first?.from.stopName ?? ""
        )
        let unknown = j.parts.compactMap(\.walk).filter(\.approximate)
        guess = unknown.contains { $0.kind != .transfer } ? true : nil
        unchecked = avoidsStairs && !unknown.isEmpty ? true : nil
    }

    /// This near to Home (m) there is no way home to speak of; so far away from where it was asked for, it is asked for anew.
    static let nearM = 500.0
    /// Faster than this (m/s) they are on board of something.
    static let ridingMps = 5.0
    /// The fixes that count for that (s).
    static let freshS = 90.0

    /// Only times and distances go to the on-device rule. The way, locations and labels stay with the host.
    struct Times: Codable, Equatable, Sendable {
        var leave = 0.0, ride = 0.0
    }
    struct Decision: Decodable {
        enum News: String, Decodable { case by, left }
        enum Order: String, Decodable { case keep, cancel, book }
        let gone, offer: Bool
        let minutes: Int?
        let start: Double?
        let comes, refresh: Double
        let news: News?
        let told: Times
        let order: Order
    }
    var times: Times { Times(leave: leave, ride: ride) }
    func decision(now: Double, told: Times? = nil, booked: LastWay? = nil, moved: Double? = nil) -> Decision? {
        struct Query: Encodable {
            let now, leave, ride: Double
            let told, booked: Times?
            let changed: Bool
            let moved: Double?
        }
        let query = Query(now: now, leave: leave, ride: ride, told: told, booked: booked?.times,
                          changed: booked != self, moved: moved)
        return Rules.ask(.reminders, ["home": query])
    }
    enum Says: Equatable { case leaveBy(Double), leaveIn(Int), leaveNow, left(Double) }
    func says(now: Double) -> Says {
        let answer = decision(now: now)
        if answer?.gone == true { return .left(ride) }
        guard let m = answer?.minutes else { return .leaveBy(leave) }
        return m == 0 ? .leaveNow : .leaveIn(m)
    }
    /// When it says something else by itself, besides the minutes: its ride has left.
    var goes: Date { Date(timeIntervalSince1970: ride) }

    /// Home is where they are, or where they are going, or they are on the way somewhere: nothing to say.
    /// - Parameter destination: of the trip that is planned; `isUnderWay`: it is followed, and they are not there yet
    static func isQuiet(here: LatLon, home: LatLon, destination: LatLon?, isUnderWay: Bool, speed: Double?) -> Bool {
        struct Query: Encodable {
            let metres: Double
            let destination, speed: Double?
            let following: Bool
        }
        let query = Query(metres: here.metres(to: home), destination: destination?.metres(to: home),
                          speed: speed, following: isUnderWay)
        return Rules.ask(.reminders, ["quiet": query]) ?? true
    }

    /// How fast they go by the positions alone: the phone's own speed is 0 at each stop of a tram.
    static func speed(_ fixes: [LiveFix], now: Double) -> Double? {
        GpsFilter.speedOf(fixes.filter { now - $0.time / 1000 < freshS }.map {
            var f = $0
            f.speed = nil
            return f
        })
    }

    /// When to plan it for: a few streets further on since, that much earlier (a slow 1 m/s), or it would be missed; nil: now.
    func departure(from here: LatLon?, now: Double) -> Date? {
        decision(now: now, moved: here.map { from.metres(to: $0) })?.start.map { Date(timeIntervalSince1970: $0) }
    }
}

/// When the last way home is asked for, from one place at a time.
nonisolated struct LastWayAsks: Sendable {
    /// What else the answer depends on.
    struct Key: Equatable, Sendable {
        var date: String
        var home: LatLon
        var options: Kante_V1_PlanOptions
        var preferences = Kante_V1_Choose()
    }
    /// Asked again after this long, and from the warning on, for the delays, or when the engine was down, after the shorter time.
    static let againS = 600.0, soonS = 60.0

    private(set) var last: LastWay?
    /// Why there is none, as answered for here: near enough to walk, or nothing goes.
    enum None: Equatable, Sendable { case walk, nothingGoes }
    private(set) var none: None?
    private var from: LatLon?
    private var key: Key?
    private var at = -Double.infinity
    private var isDown = false
    /// The last question had no answer.
    private var hasFailed = false
    private var turn = 0

    /// Whether it is to be asked now: which time that is, for `answered`.
    mutating func ask(from: LatLon, key: Key, now: Double) -> Int? {
        let isSame = key == self.key && self.from.map { $0.metres(to: from) < LastWay.nearM } == true
        let rest = isDown ? Self.soonS : last?.decision(now: now)?.refresh ?? Self.againS
        if isSame, abs(now - at) < rest { return nil }
        // (of another evening, or to another Home)
        if key != self.key { last = nil }
        if !isSame { none = nil }
        (self.from, self.key, at, isDown, hasFailed) = (from, key, now, false, false)
        turn += 1
        return turn
    }
    /// What is known for there: not what was heard of another place, which `last` is until the answer comes.
    func last(from place: LatLon) -> LastWay? {
        last.flatMap { $0.from.metres(to: place) < LastWay.nearM ? $0 : nil }
    }

    enum Answer: Sendable { case found(LastWay?), walk, failed(isDown: Bool) }
    /// False for one that comes too late: another has been asked for since.
    @discardableResult
    mutating func answered(_ turn: Int, _ answer: Answer) -> Bool {
        guard turn == self.turn else { return false }
        none = nil
        switch answer {
        case .found(let l): (last, none) = (l, l == nil ? .nothingGoes : nil)
        case .walk: (last, none) = (nil, .walk)
        case .failed(let down):
            (isDown, hasFailed) = (down, true)
            // (what was known holds where they were, not here)
            if let from { last = last(from: from) }
        }
        return true
    }
    /// The engine on this device has opened: what had no answer is asked again at once, and what is known stays until then.
    mutating func engineOpened() {
        if hasFailed { at = -.infinity }
    }
    /// The question was given up: it is asked again at once.
    mutating func gaveUp(_ turn: Int) {
        if turn == self.turn { at = -.infinity }
    }
    /// Nothing to ask any more: what comes is not wanted.
    mutating func forget() {
        (last, none, from, key, at, isDown, hasFailed) = (nil, nil, nil, nil, -.infinity, false, false)
        turn += 1
    }
}

/// What has been said of the last way home, so that it is said once.
nonisolated struct LastWayTold: Equatable, Sendable {
    /// When to leave, as told; and when the ride of it leaves, or that of one known since.
    private var told = LastWay.Times()
    /// The reminder that was counted in.
    private var counted: LastWay?

    enum News: Equatable { case leaveBy(Double), hasLeft(Double) }
    /// The notification for it has come: that says it too.
    mutating func hasCome(_ r: LastWayReminder) {
        guard counted != r.way else { return }
        (counted, told) = (r.way, .init(leave: r.way.leave, ride: max(told.ride, r.way.ride)))
    }
    /// - Parameter booked: what a reminder that has not come yet is set for. Where it is too late for one now, the reminder goes, and they
    ///   hear at once that it is sooner or gone, as if it had been said.
    mutating func news(_ last: LastWay?, now: Double, booked: LastWay? = nil) -> News? {
        guard let last, let decision = last.decision(now: now, told: told, booked: booked) else { return nil }
        told = decision.told
        switch decision.news {
        case .by: return .leaveBy(last.leave)
        case .left: return .hasLeft(last.ride)
        case nil: return nil
        }
    }
}

/// "Remind me" of tonight's last way home: a notification half an hour before it is time to leave, which also comes with the app closed.
/// The app hears of nothing then: it says from which stop, and as of when that was known. While the app is open it moves with what is heard.
nonisolated struct LastWayReminder: Codable, Equatable, Sendable {
    var way: LastWay
    static let id = "santiago.lastway"

    /// When it comes.
    var comes: Double { way.decision(now: 0)?.comes ?? way.leave }
    /// What it says holds until then.
    func isOver(now: Double) -> Bool {
        way.decision(now: now)?.gone == true
    }

    var notice: TripNotice {
        let leave = Guidance.clock(way.leave), asked = Guidance.clock(way.asked)
        let body = way.line.isEmpty || way.stop
            .isEmpty ? String(localized: "Leave by \(leave). As of \(asked).")
            :
            String(
                localized: "Leave by \(leave) for the \(way.line) at \(Guidance.clock(way.ride)) from \(way.stop). As of \(asked)."
            )
        return .init(id: Self.id, kind: .home,
                     title: String(localized: "Last way home"),
                     body: NowOption.note(guess: way.guess, unchecked: way.unchecked).map { "\(body) (\($0))" } ?? body,
                     at: comes)
    }

    static func isOffered(_ l: LastWay, now: Double) -> Bool {
        l.decision(now: now)?.offer == true
    }

    /// The reminder once `last` was heard of, and what is to be booked for it. One that has come stays as it is.
    func moved(to last: LastWay, now: Double) -> (reminder: LastWayReminder?, orders: [NoticeOrder]) {
        switch last.decision(now: now, booked: way)?.order {
        case .cancel: return (nil, [.cancel(Self.id)])
        case .book:
            let new = LastWayReminder(way: last)
            return (new, [.book(new.notice)])
        default: return (self, [])
        }
    }
}
