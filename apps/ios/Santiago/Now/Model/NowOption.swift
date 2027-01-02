import Foundation

/// One way to a card's place: when to leave, and what with. Times are Unix seconds, with what is known live.
nonisolated struct NowOption: Hashable, Codable, Sendable {
    /// When to set off: the walk to the stop counts.
    var leave: Double
    var arrive: Double
    /// The first ride, "Bus 107"; nil on foot all the way.
    var line: Line?
    /// Where and when that leaves; nil in an answer kept by an earlier version.
    var stop: String?
    var dep: Double?
    /// Where the first ride leaves from, where that is known.
    var quay: Quay?
    /// The first ride leaves this many minutes late (below zero: early).
    var late = 0
    var changes = 0
    /// A walk of it is only estimated: `leave` or `arrive` may be some minutes off. (nil: not, also in an answer kept by an earlier version.)
    var guess: Bool?
    /// Few stairs or none were asked for, and a walk of it was not checked for them.
    var unchecked: Bool?

    struct Line: Hashable, Codable,
        Sendable { var category: String; var number: String; var `operator`: String; var to: String }

    /// Platform 7, bay T. The word is looked up where it is shown: an answer is kept, and the language can change meanwhile.
    struct Quay: Hashable, Codable, Sendable {
        var kind: QuayText.Kind
        var label: String
        /// The one the timetable had, where it is another today.
        var planned: String?

        /// "Bay T", in the words of the departures below the cards.
        var title: String { "\(kind.word) \(label)" }
        /// "Bay T"; where it is another one today, "Bay U, not T".
        var text: String { planned.map { "\(title), \(String(localized: "not \($0)"))" } ?? title }
    }

    /// Under this many seconds late it can still be reached.
    static let grace = 30.0
    /// On foot all the way: it leaves whenever you do.
    var isWalk: Bool { line == nil }

    struct Context: Encodable {
        let place: String
        let known, precise: Bool
        let offset, within: Double?
        let online, failed: Bool
    }

    struct Decision: Decodable {
        struct Choice: Decodable {
            let index: Int
            let leave, arrive: Double
        }
        enum Says: String, Decodable { case finding, notFound, rough, searching, option, noWay, offline, failed }
        let choice: Choice?
        let due, dim: Bool?
        let says: Says?
        let why: NowShown.Note.Why?

        func option(_ all: [NowOption]) -> NowOption? {
            guard let choice, all.indices.contains(choice.index) else { return nil }
            var o = all[choice.index]
            (o.leave, o.arrive) = (choice.leave, choice.arrive)
            return o
        }
    }

    static func read(_ all: [NowOption], now: Double, asked: Double? = nil, tried: Double? = nil,
                     moved: Double? = nil, shown: Context? = nil) -> Decision?
    {
        struct Times: Encodable { let leave, arrive: Double, walk: Bool }
        struct Query: Encodable {
            let ways: [Times]
            let now: Double
            let asked, tried, moved: Double?
            let shown: Context?
        }
        let ways = all.map { Times(leave: $0.leave, arrive: $0.arrive, walk: $0.isWalk) }
        let query = Query(ways: ways, now: now, asked: asked, tried: tried, moved: moved, shown: shown)
        return Rules.ask(.now, ["options": query])
    }

    static func next(_ all: [NowOption], now: Double) -> NowOption? {
        read(all, now: now)?.option(all)
    }

    /// Whole minutes until it is time to leave, rounded down: nobody is told a minute they do not have. Counted to the minute it is in, so
    /// that every countdown steps as the clock does (`MinuteTicks`). nil an hour or more before, when the time of day says more.
    static func minutes(_ leave: Double, now: Double) -> Int? {
        Rules.ask(.reminders, ["minutes": ["leave": leave, "now": now]])
    }

    /// The day of a time of day that is not today's: "tomorrow".
    static func otherDay(_ t: Double, now: Double) -> String? {
        let day = Date(timeIntervalSince1970: t), now = Date(timeIntervalSince1970: now)
        return SwissTime.date(day) == SwissTime.date(now) ? nil : SwissTime.dayLabel(day, now: now, inSentence: true)
    }

    /// Also used by saved journey cards.
    static let restS = 20.0

    static func isDue(_ all: [NowOption], asked: Double?, tried: Double? = nil, moved: Double? = nil,
                      now: Double) -> Bool
    {
        read(all, now: now, asked: asked, tried: tried, moved: moved)?.due == true
    }
}

nonisolated extension NowOption {
    /// A journey of the engine; nil for one that cannot be made (cancelled, a stop that is left out, a change that is missed).
    /// - Parameter avoidsStairs: few stairs or none were asked for
    init?(_ t: JourneyTimeline, avoidsStairs: Bool = false) {
        guard t.journey.canBeMade, !t.isBroken(now: t.start) else { return nil }
        let first = t.rides.first
        leave = t.steps.first?.kind == .walk ? t.start : first?.from.live(arrival: false) ?? t.start
        arrive = t.end
        guess = t.steps.contains(where: \.isGuess) ? true : nil
        unchecked = avoidsStairs && t.steps.contains(where: \.isWayUnknown) ? true : nil
        guard let first else { return }
        line = Line(
            category: first.line.category,
            number: first.line.number,
            operator: first.line.operator,
            to: first.line.to
        )
        (stop, dep) = (first.from.stopName, first.from.live(arrival: false))
        let q = QuayInfo(first, arrival: false)
        if !q.label.isEmpty { quay = Quay(kind: q.kind, label: q.label, planned: q.planned) }
        late = t.journey.saidLate
        changes = t.rides.count - 1
    }
}

nonisolated extension NowOption {
    /// "walk estimated", and that its stairs were not looked at.
    static func note(guess: Bool?, unchecked: Bool?) -> String? {
        let all = [
            guess == true ? JourneyNotes.guessText : nil,
            unchecked == true ? JourneyNotes.stairsUnknownText : nil
        ]
        .compactMap(\.self)
        return all.isEmpty ? nil : all.joined(separator: " · ")
    }
    var walkNote: String? { Self.note(guess: guess, unchecked: unchecked) }
}
