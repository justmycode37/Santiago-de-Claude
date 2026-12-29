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
    /// The first ride leaves this many minutes late.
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
    /// Further than this from where it was asked it has to be asked again: "Leave in" counts the walk to the stop.
    static let movedM = 200.0

    /// On foot all the way: it leaves whenever you do.
    var isWalk: Bool { line == nil }
    /// Seen at `now`: a walk starts then and arrives later by as much.
    private func seen(at now: Double) -> NowOption {
        guard isWalk, leave < now else { return self }
        var o = self
        (o.leave, o.arrive) = (now, now + arrive - leave)
        return o
    }

    /// The one to take now: of those that can still be reached the first to arrive, and of two that arrive together the later start.
    static func next(_ all: [NowOption], now: Double) -> NowOption? {
        all.map { $0.seen(at: now) }.filter { $0.leave >= now - grace }.min { ($0.arrive, -$0.leave) < (
            $1.arrive,
            -$1.leave
        ) }
    }

    /// Whole minutes until it is time to leave, rounded down: nobody is told a minute they do not have. Counted to the minute it is in, so
    /// that every countdown steps as the clock does (`MinuteTicks`). nil an hour or more before, when the time of day says more.
    static func minutes(_ leave: Double, now: Double) -> Int? {
        let s = (leave / 60).rounded(.down) * 60 - now
        return s >= 3600 ? nil : max(0, Int((s / 60).rounded(.down)))
    }

    /// The day of a time of day that is not today's: "tomorrow".
    static func otherDay(_ t: Double, now: Double) -> String? {
        let day = Date(timeIntervalSince1970: t), now = Date(timeIntervalSince1970: now)
        return SwissTime.date(day) == SwissTime.date(now) ? nil : SwissTime.dayLabel(day, now: now, inSentence: true)
    }

    /// Asked again after this long, and at once when none can be reached any more.
    static let freshS = 90.0
    /// After no answer it is tried again after this long; on the way somewhere, where "here" is always another place, too.
    static let restS = 20.0, movingRestS = 15.0

    /// Whether a card is asked for now. `asked`: when its last answer came, `tried`: when it was last asked for, `moved`: how far you are
    /// from where the answer was for.
    static func isDue(_ all: [NowOption], asked: Double?, tried: Double?, moved: Double?, now: Double) -> Bool {
        if let moved, moved > movedM, tried.map({ abs(now - $0) >= movingRestS }) ?? true { return true }
        if let tried, abs(now - tried) < restS { return false }
        return isDue(all, asked: asked, now: now)
    }
    static func isDue(_ all: [NowOption], asked: Double?, now: Double) -> Bool {
        guard let asked else { return true }
        // (the clock can be set back; and where there was no way at all, not at every look)
        return abs(now - asked) >= freshS || (!all.isEmpty && next(all, now: now) == nil && now - asked >= 5)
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
        late = max(0, t.journey.saidLate)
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
