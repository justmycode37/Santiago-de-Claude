import Foundation

/// A ride of a saved journey: as it was written down when it was saved, or as its vehicle's trip has it now. Times are Unix seconds.
nonisolated struct SavedRide: Hashable, Sendable {
    /// "IC 8", "107".
    var label: String
    var from: String
    var to: String
    var dep: Double
    var arr: Double
    /// It leaves this many minutes late.
    var late = 0
    /// Of the timetable ("IC", "B"); nil before the first answer.
    var category: String?
    /// Where it leaves from, where that is known.
    var quay: NowOption.Quay?
    /// What live data has taken from it.
    var off: RideTrouble?
}

nonisolated extension SavedRide {
    /// What to ask the engine for: `SharedJourney.rides` names it.
    struct Ask: Hashable, Sendable { var trip: String; var date: String; var from: UInt32; var to: UInt32 }

    /// The rides to ask for; none of a journey that came with a short link, which has only their sum.
    static func asks(_ rides: String) -> [Ask] {
        rides.split(separator: " ").compactMap { r in
            let f = r.split(separator: "|", omittingEmptySubsequences: false), n = f.count
            guard n >= 4, let to = UInt32(f[n - 1]), let from = UInt32(f[n - 2]), !f[n - 3].isEmpty else { return nil }
            return Ask(trip: f[..<(n - 3)].joined(separator: "|"), date: String(f[n - 3]), from: from, to: to)
        }
    }

    /// nil where the trip does not make its two stops.
    init?(_ trip: Kante_V1_Trip, _ ask: Ask) {
        guard let a = trip.calls.first(where: { $0.seq == ask.from }),
              let b = trip.calls.first(where: { $0.seq == ask.to }),
              let dep = a.expectedDep ?? a.timetabledDep, let arr = b.expectedArr ?? b.timetabledArr else { return nil }
        let line = ShownLine(trip.line, to: trip.headsign)
        self.init(
            label: line.label,
            from: a.stopName,
            to: b.stopName,
            dep: Double(dep),
            arr: Double(arr),
            late: max(0, a.lateMinutes(arrival: false)),
            category: line.category,
            off: trip.cancelled ? .cancelled : a.skipped ? .from : b.skipped ? .to : nil
        )
        let now = QuayText.split(a.quay.label).num, plan = a.hasPlannedLabel ? QuayText.split(a.plannedLabel).num : ""
        if !now
            .isEmpty { quay = .init(kind: .init(line), label: now, planned: plan.isEmpty || plan == now ? nil : plan) }
    }
}

/// What was written down as it was saved ("14:05 – 15:10 · IC 8", then a line a ride): its rides, and how long the walks to the first and from the last take.
nonisolated struct SavedWritten: Equatable, Sendable {
    var rides: [SavedRide] = []
    var before = 0.0, after = 0.0

    init(_ s: SavedJourney) {
        let lines = (s.j.description ?? "").components(separatedBy: "\n"),
            ends = lines[0].components(separatedBy: " – ").map(Self.time)
        var first: Double?, last: Double?
        for line in lines.dropFirst() {
            guard let m = line.wholeMatch(of: #/(\d\d?:\d\d) (.*) → (\d\d?:\d\d) (.*) · (.*)/#) else { continue }
            let dep = Self.time(m.1), arr = Self.time(m.3), at = Double(s.dep) + Self.gap(ends.first ?? nil, dep)
            rides.append(SavedRide(
                label: String(m.5),
                from: String(m.2),
                to: String(m.4),
                dep: at,
                arr: at + Self.gap(dep, arr)
            ))
            (first, last) = (first ?? dep, arr)
        }
        guard !rides.isEmpty else { return }
        // (a minute is none: the ride was a little late as it was saved)
        let walk = Self.gap(ends.first ?? nil, first)
        before = walk < 120 ? 0 : walk
        after = ends.count > 1 ? Self.gap(last, ends[1]) : 0
    }

    private static func time(_ s: some StringProtocol) -> Double? {
        guard let m = String(s).firstMatch(of: #/(\d\d?):(\d\d)/#), let h = Double(m.1),
              let min = Double(m.2) else { return nil }
        return h * 3600 + min * 60
    }
    /// From one time of day to a later one, over midnight too.
    private static func gap(_ a: Double?, _ b: Double?) -> Double {
        guard let a, let b else { return 0 }
        return (b - a + 86_400).truncatingRemainder(dividingBy: 86_400)
    }
}

/// The rides as they were heard at `at`; nil for one the engine does not know (any more).
nonisolated struct SavedHeard: Hashable, Sendable {
    var rides: [SavedRide?]
    var at: Double
}

/// What the card of a saved journey says: its own rides and times, with what is known of them now.
nonisolated struct SavedSays: Hashable, Sendable {
    /// `gone`: its first ride has left. `there`: it has arrived.
    enum Stage: Hashable, Sendable { case ahead, gone, there }
    /// What it cannot be made for any more.
    enum Off: Hashable, Sendable {
        case ride(RideTrouble, SavedRide), missed(SavedRide)
    }
    var stage: Stage
    /// It begins on foot: it is you who leaves, not a vehicle.
    var isWalk: Bool
    var leave: Double
    var arrive: Double
    var rides: [SavedRide]
    var off: Off?

    init(_ s: SavedJourney, heard: SavedHeard?, now: Double) {
        let w = SavedWritten(s), n = max(w.rides.count, heard?.rides.count ?? 0)
        func told(_ i: Int) -> SavedRide? {
            heard.flatMap { $0.rides.indices.contains(i) ? $0.rides[i] : nil }
        }
        rides = (0 ..< n).compactMap { i in
            let was = w.rides.indices.contains(i) ? w.rides[i] : nil
            guard var ride = told(i) else { return was }
            // (a vehicle's trip may only say "S": the line keeps the name it was saved with)
            if let was, !was.label.isEmpty { ride.label = was.label }
            return ride
        }
        isWalk = w.before > 0
        let first = rides.first
        leave = first.map { $0.dep - w.before } ?? Double(s.dep)
        arrive = told(n - 1).map { $0.arr + w.after } ?? max(Double(s.arr), leave)
        stage = arrive <= now ? .there : (first?.dep ?? leave) <= now - NowOption.grace ? .gone : .ahead
        guard stage != .there else { return }
        // (a ride that has left took them along, whatever is heard of it now; where they get off matters until then)
        if let r = rides
            .first(where: { r in r.off.map { ($0 == .to ? r.arr : r.dep + NowOption.grace) > now } ?? false }),
           let why = r.off
        {
            off = .ride(why, r)
        } else if let i = rides.indices.dropFirst()
            .first(where: { rides[$0].off == nil && rides[$0].dep > now && rides[$0].dep < rides[$0 - 1].arr })
        {
            off = .missed(rides[i])
        }
    }

    // MARK: When

    /// What stands large on it, with the word above.
    enum When: Hashable, Sendable {
        /// "Leaves in 12 min"; none: it is time.
        case minutes(Int)
        /// An hour or more before, and where it cannot be made: "Leaves at 14:05"; `day`: "tomorrow", where it is not today.
        case at(Double, day: String?)
        case left(Double), arrived(Double)
    }
    func when(now: Double) -> When {
        switch stage {
        case .there: return .arrived(arrive)
        case .gone: return .left(rides.first?.dep ?? leave)
        case .ahead:
            // (one that cannot be made is not counted down to)
            if off == nil, let m = NowOption.minutes(leave, now: now) { return .minutes(m) }
            return .at(leave, day: NowOption.otherDay(leave, now: now))
        }
    }

    /// When the card says something else by itself.
    var goes: [Double] { [leave - SavedCard.soonS, (rides.first?.dep ?? leave) + NowOption.grace, arrive] }

    // MARK: Asking

    /// After how long its live times are asked for again: often only where they matter; long before, once is enough for the platform.
    func restS(now: Double) -> Double {
        let left = leave - now
        return stage == .there ? .infinity : left < 3600 ? 90 : left < 6 * 3600 ? 600 : left < 36 * 3600 ? 3600 :
            .infinity
    }
    /// - Parameters:
    ///   - asked: when it was last heard of
    ///   - tried: when it was last asked for
    func isDue(asked: Double?, tried: Double?, now: Double) -> Bool {
        guard stage != .there, tried.map({ abs(now - $0) >= NowOption.restS }) ?? true else { return false }
        return asked.map { abs(now - $0) >= restS(now: now) } ?? true
    }
    /// Its live times are of a while ago, and matter by now: that is said.
    func isOld(asked: Double?, now: Double) -> Bool {
        asked.map { stage == .ahead && leave - now < 3600 && abs(now - $0) > 180 } ?? false
    }
}

/// A saved journey on the Now page, and where it stands there.
nonisolated struct SavedCard: Identifiable, Hashable, Sendable {
    var saved: SavedJourney
    var says: SavedSays
    var isPinned = false
    /// (its own among the cards of the page: `CardSwipes`)
    var id: String { "journey:\(saved.id)" }

    /// How many there are without "Show all".
    static let most = 3
    /// From so long before it leaves one stands above Home and Work: before that they are what the page is opened for.
    static let soonS = 3 * 3600.0

    struct Placed: Equatable, Sendable {
        var above: [SavedCard] = [], below: [SavedCard] = []
        /// How many are not shown.
        var more = 0
        /// There is something to show less of.
        var isLong = false
        var all: [SavedCard] { above + below }
    }

    /// Above the places: the pinned ones and what leaves soon or is under way. Below them the others, those that have arrived last. Never more than three
    /// together, but for pinned ones, which are never left out.
    static func placed(_ cards: [SavedCard], now: Double, all: Bool = false) -> Placed {
        let pinned = cards.filter(\.isPinned), rest = cards.filter { !$0.isPinned }
        let order = rest.filter { $0.says.stage != .there } + rest.filter { $0.says.stage == .there }, room = max(
            0,
            most - pinned.count
        )
        let shown = all ? order : Array(order.prefix(room))
        func isSoon(_ c: SavedCard) -> Bool {
            c.says.stage != .there && c.says.leave - now < soonS
        }
        return Placed(
            above: pinned + shown.filter(isSoon),
            below: shown.filter { !isSoon($0) },
            more: order.count - shown.count,
            isLong: all && order.count > room
        )
    }
}

/// The pinned ones by their id, the last one pinned first: kept apart from the pinned places (`NowPins`), which go by what is there.
nonisolated struct JourneyPins: Equatable, Sendable {
    private struct Pin: Codable { var id: String }
    private(set) var ids: [String] = []

    static let key = "santiago.now-journey-pins.v1"

    static func read(_ defaults: UserDefaults) -> JourneyPins {
        var pins = JourneyPins()
        for p in Stored.read(Pin.self, defaults: defaults, key: key)
            where !p.id.isEmpty && p.id.count <= 40 && !pins.ids.contains(p.id) { pins.ids.append(p.id) }
        return pins
    }
    func write(_ defaults: UserDefaults) {
        if ids.isEmpty { defaults.removeObject(forKey: Self.key) } else { Stored.write(
            ids.map(Pin.init),
            defaults: defaults,
            key: Self.key
        ) }
    }

    /// - Parameter there: the journeys that are saved: the pin of one that is over goes with the next change
    mutating func set(_ id: String, pinned: Bool, among there: [String]) {
        ids = (pinned ? [id] : []) + ids.filter { $0 != id && there.contains($0) }
    }
}
