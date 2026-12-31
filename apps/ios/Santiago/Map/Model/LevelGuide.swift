import Foundation

/// Which level of a station the map shows: by itself, where the traveller is or is about to be, or by hand (docs/world-levels.md, "Which level"). The shared rules decide; it has no clock and no sensors of its own, and
/// says the same for the same news.
nonisolated struct LevelGuide: Sendable, Equatable {
    /// A walk by its levels: on which it starts, and where along it another one is reached.
    struct Way: Codable, Sendable, Equatable {
        /// Stairs, an escalator, a ramp or a lift: metres along the walk, and the levels they join. (A lift goes nowhere: both places are one.)
        struct Change: Codable, Sendable, Equatable { var from: Double, to: Double, start: Double, end: Double }
        var start: Double, changes: [Change]

        private struct Along: Encodable { let way: Way, metres: Double }
        /// The level so many metres along it; on stairs that of their nearer end.
        func level(at metres: Double) -> Double {
            LevelRules.ask("level", Along(way: self, metres: metres)) ?? start
        }
    }
    /// A walk's part in the station.
    struct Walk: Codable, Sendable, Equatable {
        var way: Way
        /// From where to where of it is in the station, metres.
        var span: [Double]
        /// Its last level, if that is at this station.
        var end: Double?
    }
    /// What the traveller does at the station now.
    struct Play: Encodable, Sendable, Equatable {
        /// The step of the journey: another one, and what was chosen by hand is over.
        var step: String
        /// The traveller is on it; else it is only looked at.
        var followed = true
        /// Its walk, and how far along it they are, metres.
        var walk: Walk?, metres = 0.0
        /// Without a walk: where they wait.
        var level: Double?
    }

    private struct Shown: Decodable, Equatable {
        var state = "", level: Double?, here: Double?, byHand = false
    }
    private var shown = Shown()
    /// The level to be shown; nil: the station as it is seen from outside.
    var level: Double? { shown.level }
    /// The one the traveller is on; nil: they are not at the station yet, or have left it.
    var here: Double? { shown.here }
    var isByHand: Bool { shown.byHand }

    private struct Go: Encodable {
        let state: String, floors: [Double], play: Play?, indoor: Double?, matched: Bool, now: Double
    }
    /// - Parameters:
    ///   - play: nil: nothing of the journey is at this station now
    ///   - floors: the levels one can look at
    ///   - indoor: the level the phone's sensors are sure of
    ///   - isMatched: it is that of their place on the station's own ways (`StationProgress`), which has waited long enough itself
    /// - Returns: whether another level is to be shown
    @discardableResult mutating func go(_ play: Play?, floors: [Double], indoor: Double? = nil, isMatched: Bool = false,
                                        now: Double = 0) -> Bool
    {
        take(LevelRules.ask("go", Go(
            state: shown.state,
            floors: floors,
            play: play,
            indoor: indoor,
            matched: isMatched,
            now: now
        )))
    }

    private struct Choose: Encodable { let state: String, level: Double? }
    /// The traveller has chosen a level. The one the map would show anyway: it goes by itself again.
    mutating func choose(_ level: Double?) {
        take(LevelRules.ask("choose", Choose(state: shown.state, level: level)))
    }
    @discardableResult private mutating func take(_ new: Shown?) -> Bool {
        guard let new else { return false }
        defer { shown = new }
        return new.level != shown.level
    }

    /// Which station the map is at: distances are metres from the middle of the map to the box round a station's floors.
    struct Near: Encodable {
        var zoom: Double
        /// Of the station whose levels can be chosen now, and of another one that is ready.
        var standing: Double?, other: Double?

        struct Answer: Decodable {
            /// The station there is to be made ready, the one whose levels can be chosen goes on to be there, and the other one takes its place.
            var asks = false, stays = false, comes = false
        }
        var answer: Answer { LevelRules.ask("near", self) ?? Answer() }
    }
}
