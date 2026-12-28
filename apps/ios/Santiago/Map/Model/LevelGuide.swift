import CoreLocation
import Foundation

/// A walk by its levels: on which it starts, and where along it another one is reached (docs/world-levels.md, "Which level").
nonisolated struct LevelWay: Sendable, Equatable {
    /// Stairs, an escalator, a ramp or a lift: metres along the walk, and the levels they join. (A lift goes nowhere: both places are one.)
    struct Change: Sendable, Equatable { var from: Double, to: Double, down: Double, up: Double
        /// Where one comes from and where one gets to.
        var start: Double, end: Double
        init(from: Double, to: Double, start: Double, end: Double) {
            (
                self.from,
                self.to,
                self.start,
                self.end,
                down,
                up
            ) = (from, to, start, end, min(start, end), max(start, end))
        }
    }
    var start: Double
    var changes: [Change]
    var end: Double { changes.last?.end ?? start }

    init(start: Double, changes: [Change]) {
        (self.start, self.changes) = (start, changes)
    }

    /// - Parameter levels: of each point, those between two levels in shares; nil: as before it, at first the street
    init(_ line: [CLLocationCoordinate2D], levels: [Double?]) {
        var last = levels.lazy.compactMap { $0 }.first ?? 0, m = 0.0, open: Change?, all: [Change] = []
        start = last
        for i in line.indices.dropFirst() {
            let d = OutsideModel.distanceM(line[i - 1], line[i]),
                l = (levels.indices.contains(i) ? levels[i] : nil) ?? last
            if l != last {
                if var c = open, (c.end > c.start) == (l > last) { (c.to, c.end) = (m + d, l); open = c } else {
                    if let open { all.append(open) }
                    open = Change(from: m, to: m + d, start: last, end: l)
                }
                // (one flight after another: a level that is one, and not a place on the stairs)
                if let c = open, l == l.rounded() { all.append(Change(
                    from: c.from,
                    to: c.to,
                    start: c.start,
                    end: c.end
                )); open = nil }
            } else if let c = open { all.append(c); open = nil }
            (last, m) = (l, m + d)
        }
        if let open { all.append(open) }
        changes = all
    }

    /// The level so many metres along it; on stairs that of their nearer end.
    func level(at m: Double) -> Double {
        level(after: changes.count { m >= ($0.from + $0.to) / 2 })
    }
    /// The level one is on after so many of its changes.
    func level(after n: Int) -> Double {
        n <= 0 ? start : changes[min(n, changes.count) - 1].end
    }
}

/// Chooses the level of a station that the map shows: by itself, where the traveller is or is about to be, or by hand. It has no clock and no sensors of its own, and says the same for the same news.
nonisolated struct LevelGuide: Sendable, Equatable {
    /// What the traveller does at the station now.
    struct Play: Sendable, Equatable {
        /// The step of the journey: another one, and what was chosen by hand is over.
        var step: Int
        /// Its walk, and how far along it they are, metres; nil: they are not on their way, and only look at it.
        var way: LevelWay?, metres: Double?
        /// Without a walk: where they wait, or what is to be seen of the step.
        var level: Double?
    }

    /// So much of a flight is behind one when the map goes to its other end; so many metres before it one has to be again until it goes back.
    static let share = 0.3, back = 6.0
    /// So long the sensors have to say another level than the walk does, and so long it holds after they said it last, seconds.
    static let sure = 2.0, keeps = 20.0

    /// Chosen by hand; `hand` nil: the station as it is seen from outside.
    private(set) var isByHand = false, hand: Double?
    /// Where the map would be by itself.
    private(set) var own: Double?
    /// The level to be shown; nil: the station as it is seen from outside.
    var level: Double? { isByHand ? hand : own }

    /// The step and its walk, and how many of the walk's changes are behind them.
    private var step: Int?, way: LevelWay?, done = 0
    /// What the sensors say, and since when.
    private var heard: Double?, since = 0.0
    /// What they were sure of last, when that was, and how many of the walk's changes were behind them then.
    private var known: (level: Double, at: Double, done: Int)?

    /// - Parameters:
    ///   - play: nil: nothing of the journey is at this station now
    ///   - indoor: the level the phone's sensors are sure of
    ///   - isMatched: it is that of their place on the station's own ways (`StationProgress`), which has waited long enough itself
    /// - Returns: whether another level is to be shown
    @discardableResult mutating func go(_ play: Play?, indoor: Double? = nil, isMatched: Bool = false,
                                        now: Double = 0) -> Bool
    {
        let was = level
        // (what was chosen by hand holds: nothing new has begun)
        guard let play else {
            (own, heard, known) = (nil, nil, nil)
            return level != was
        }
        if play.step != step { (step, done, heard, known, isByHand, hand) = (play.step, 0, nil, nil, false, nil) }
        // (a new walk at the same step, from where they are: what was behind them on the old one is not on this one)
        let isNew = play.way != way
        if isNew { (way, done) = (play.way, 0) }
        if let way = play.way {
            if let m = play.metres { follow(way, m); own = way.level(after: done) } else { own = play.level ?? way.end }
        } else { own = play.level }
        if isNew { known?.done = done }
        listen(play, indoor, isMatched, now)
        return level != was
    }

    private mutating func follow(_ way: LevelWay, _ m: Double) {
        let c = way.changes
        done = min(done, c.count)
        while done < c.count,
              m >= c[done].from + (c[done].to - c[done].from) * Self
                  .share - (c[done].to > c[done].from ? 0 : 1) { done += 1 }
        while done > 0, m < c[done - 1].from - Self.back { done -= 1 }
    }

    /// The sensors know better, once they have said it for a while. On stairs and between two levels they are sure of nothing for some seconds: then what they were sure of last holds, until the walk itself comes to
    /// another level.
    private mutating func listen(_ play: Play, _ indoor: Double?, _ isMatched: Bool, _ now: Double) {
        guard play.way == nil || play.metres != nil else { (heard, known) = (nil, nil); return }
        if isMatched, let indoor { (heard, since, known, own) = (indoor, now, (indoor, now, done), indoor); return }
        if heard != indoor { (heard, since) = (indoor, now) }
        if let indoor, indoor == own || now - since >= Self.sure { known = (indoor, now, done) }
        if let k = known, k.done != done || now - k.at > Self.keeps { known = nil }
        if let known { own = known.level }
    }

    /// The traveller has chosen a level. The one the map would show anyway: it goes by itself again.
    mutating func choose(_ l: Double?) {
        (isByHand, hand) = l == own ? (false, nil) : (true, l)
    }
    /// The map has left the station.
    mutating func leave() {
        self = LevelGuide()
    }

    static func == (a: Self, b: Self) -> Bool {
        a.isByHand == b.isByHand && a.hand == b.hand && a.own == b.own && a.step == b.step && a.way == b.way && a
            .done == b.done && a.heard == b.heard && a.known?.level == b.known?.level
    }
}
