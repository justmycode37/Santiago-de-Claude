import Foundation

/// A way to a saved place, as the widget "When to leave" says it: when to set out, and with what. Without where the place is, and without where it was
/// asked from but for the name of the first stop. Times are Unix seconds.
nonisolated struct OutsideWay: Codable, Hashable, Sendable {
    /// When to set off: the walk to the stop counts.
    var leave: Double
    var arrive: Double
    /// The first ride; nil: on foot all the way.
    var ride: Ride?
    /// As `NowOption`: a walk of it is only estimated, or was not checked for stairs.
    var guess: Bool?
    var unchecked: Bool?

    struct Ride: Codable, Hashable, Sendable {
        var dep: Double
        var category: String
        var number: String
        var `operator`: String
        var toward: String
        var stop: String
        var late = 0
        var line: ShownLine { ShownLine(category: category, number: number, operator: `operator`, to: toward) }
    }
}

/// The last answer for a place.
nonisolated struct OutsideWays: Codable, Hashable, Sendable {
    var ways: [OutsideWay]
    /// When that was.
    var asked: Double
    /// The one the app has first, until it has left (the watch's app: the engine's choice); nil: the first to arrive.
    var first: OutsideWay?

    /// Not said any more after this long: they may be anywhere by then. (A walk never "leaves".)
    static let maxS = 3 * 3600.0
    /// From this age on it is said as of when it is.
    static let freshS = 300.0

    /// The one to take now: of those that can still be reached the first to arrive, and of two that arrive together the later start (as `NowOption.next`).
    func next(_ now: Double) -> OutsideWay? {
        guard now - asked < Self.maxS else { return nil }
        if let first, first.leave >= now - OutsideJourney.grace { return first }
        return ways.map { w in w.ride == nil && w.leave < now ? OutsideWay(
            leave: now,
            arrive: now + w.arrive - w.leave,
            guess: w.guess,
            unchecked: w.unchecked
        ) : w }
            .filter { $0.leave >= now - OutsideJourney.grace }.min { ($0.arrive, -$0.leave) < ($1.arrive, -$1.leave) }
    }

    /// When it says something else by itself: the last of these is when nothing of it is left.
    var turns: [Double] {
        var out: [Double] = [asked + Self.freshS, asked + Self.maxS]
        for w in ways where w.ride != nil { out += [
            w.leave + OutsideJourney.grace + 1,
            w.leave - TripNow.countsS + 1,
            w.leave - 599
        ] }
        return out
    }

    static let maxEntries = 48
    /// When a widget with these answers says something else by itself, from `now` on. At the last of them nothing is left to say but the places.
    static func dates(of all: [OutsideWays], from now: Double) -> [Double] {
        let turns = Set(all.filter { $0.next(now) != nil }.flatMap(\.turns)).filter { $0 > now }.sorted()
        return [now] + turns.prefix(maxEntries - 1)
    }
}

nonisolated extension OutsideStore {
    private static let waysKey = "outside.ways.v1"
    /// By the place's id (`OutsidePlace.home`).
    var ways: [String: OutsideWays] { read(Self.waysKey) ?? [:] }
    /// The app has new answers, or drops them (none). Whether it is news.
    @discardableResult
    func tell(ways: [String: OutsideWays]) -> Bool {
        guard isOpen, self.ways != ways else { return false }
        write(ways.isEmpty ? nil : ways, Self.waysKey)
        return true
    }
}

/// Where the widget has its answers from: the one place that would ask the engine itself, from where they are now, once it may know that and where the places are
/// (docs/outside.md, "When to leave"). Until then it is the last answer the app had.
nonisolated enum OutsideWaysSource {
    static func ways(of ids: [String],
                     _ store: OutsideStore) async -> [String: OutsideWays]
    {
        store.ways.filter { ids.contains($0.key) }
    }
}
