import Foundation

/// A ride as shown on a bookmark. Times are Unix seconds.
nonisolated struct SavedRide: Hashable, Sendable {
    var label: String, from: String, to: String
    var dep: Double, arr: Double
    var late = 0
    var category: String?
    var quay: NowOption.Quay?
}

nonisolated extension SavedRide {
    init(_ ride: JourneyRide, in t: JourneyTimeline) {
        let q = QuayInfo(ride, arrival: false)
        self.init(
            label: ride.line.label,
            from: ride.from.stopName,
            to: ride.to.stopName,
            dep: ride.from.live(arrival: false) ?? t.start,
            arr: ride.to.live(arrival: true) ?? t.end,
            late: Int(ride.said?.board.lateMin ?? 0),
            category: ride.line.category,
            quay: q.label.isEmpty ? nil : .init(kind: q.kind, label: q.label, planned: q.planned)
        )
    }
}

/// What the card of a saved journey says: its own rides and times, with what is known of them now.
nonisolated struct SavedSays: Hashable, Sendable {
    /// `gone`: its first ride has left, not where that one is cancelled or leaves out their stop. `there`: it has arrived.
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
    var tight = false
    var written: String?

    init(_ s: SavedJourney, timeline: JourneyTimeline?, now: Double) {
        let said = timeline?.journey.api.said ?? Kante_V1_JourneySaid()
        leave = said.leave > 0 ? Double(said.leave) : Double(s.dep)
        arrive = said.arrive > 0 ? Double(said.arrive) : Double(s.arr)
        isWalk = timeline?.steps.first?.kind == .walk
        rides = timeline.map { t in t.rides.map { SavedRide($0, in: t) } } ?? []
        let stays = timeline?.rides.first?.trouble()?.takesNobody == true
        stage = arrive <= now ? .there : !stays && (rides.first?.dep ?? leave) <= now - NowOption.grace ? .gone : .ahead
        guard let t = timeline else { written = s.j.description; return }
        guard stage != .there else { return }
        for (i, ride) in t.rides.enumerated() {
            let r = rides[i]
            // (without its first ride the whole of it cannot be made, also later on)
            if let why = ride.trouble(), why.counts(until: r.arr, now: now) || (i == 0 && stays) {
                off = .ride(why, r)
                return
            }
        }
        for i in rides.indices where rides[i].dep > now {
            let change: Kante_V1_SaidChange? = i == 0 ? said.first : t.journey.saidChange(to: i)
            if change?.level == .missed { off = .missed(rides[i]); return }
            if change?.level == .tight { tight = true }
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
    var goes: [Double] {
        [leave - SavedCard.soonS, (rides.first?.dep ?? leave) + NowOption.grace] + rides.map(\.arr) + [arrive]
    }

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
