import Foundation

/// One way to a card's place: when to leave, and what with. Times are Unix seconds, with what is known live.
nonisolated struct NowOption: Hashable, Codable, Sendable {
    /// When to set off: the walk to the stop counts.
    var leave: Double
    var arrive: Double
    /// The first ride, "Bus 107"; nil on foot all the way.
    var line: Line?
    /// "Platform 7", "Bay T"; and the one the timetable had, where it is another.
    var platform: String?
    var insteadOf: String?
    /// The first ride leaves this many minutes late.
    var late = 0
    var changes = 0

    struct Line: Hashable, Codable, Sendable { var name: String; var category: String; var number: String; var `operator`: String; var to: String }

    /// Under this many seconds late it can still be reached.
    static let grace = 30.0

    /// The one to take now: of those that can still be reached the first to arrive, and of two that arrive together the later start.
    static func next(_ all: [NowOption], now: Double) -> NowOption? {
        all.filter { $0.leave >= now - grace }.min { ($0.arrive, -$0.leave) < ($1.arrive, -$1.leave) }
    }

    /// Whole minutes until it is time to leave, rounded down: nobody is told a minute they do not have. nil an hour or more before, when
    /// the time of day says more.
    static func minutes(_ leave: Double, now: Double) -> Int? {
        let s = leave - now
        return s >= 3600 ? nil : max(0, Int((s / 60).rounded(.down)))
    }

    /// Asked again after this long, and at once when none can be reached any more.
    static let freshS = 90.0
    static func isDue(_ all: [NowOption], asked: Double?, now: Double) -> Bool {
        guard let asked else { return true }
        // (the clock can be set back; and where there was no way at all, not at every look)
        return abs(now - asked) >= freshS || (!all.isEmpty && next(all, now: now) == nil && now - asked >= 5)
    }
}

nonisolated extension NowOption {
    /// A journey of the engine; nil for one that cannot be made (cancelled, a change that is missed).
    init?(_ t: JourneyTimeline) {
        guard !t.journey.missedConnection, !t.rides.contains(where: { $0.trouble() == .cancelled }) else { return nil }
        let first = t.rides.first
        leave = t.steps.first?.kind == .walk ? t.start : first?.from.live(arrival: false) ?? t.start
        arrive = t.end
        guard let first else { return }
        line = Line(name: first.line.name, category: first.line.category, number: first.line.number, operator: first.line.operator, to: first.line.to)
        let quay = QuayInfo(first, arrival: false)
        (platform, insteadOf) = (quay.title, quay.planned)
        late = max(0, first.from.lateMinutes(arrival: false) ?? 0)
        changes = t.rides.count - 1
    }
}
