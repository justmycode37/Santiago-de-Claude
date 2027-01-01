import Foundation
import Observation

/// The levels of the station the map is near: which there are, which one it shows, and whether somebody chose that (docs/world-levels.md). The map's engine
/// decides that and draws it; `LevelsMapLayer` brings its answers and tells it of the journey. The button beside the map chooses.
@Observable
final class MapLevels {
    nonisolated struct Floor: Identifiable, Equatable, Sendable, Decodable {
        var id: Double, tag: String
        private var name: LevelName
        var said: String { name.said }
    }
    nonisolated struct Station: Equatable, Sendable, Decodable {
        var key: String, name: String
        /// The uppermost first, as they lie.
        var floors: [Floor]
        func floor(_ id: Double?) -> Floor? {
            id.flatMap { id in floors.first { $0.id == id } }
        }
    }
    /// `levels.state` of the engine.
    private nonisolated struct State: Decodable { var station: Station?, level: Double?, here: Double?, byHand: Bool }
    /// `levels.choice`
    nonisolated struct Choice: Encodable, Equatable { var station: String, level: Double? }

    /// nil: the map is at no station that has several.
    private(set) var station: Station?
    /// The level that is shown; nil: the station as it is seen from outside.
    private(set) var level: Double?
    /// The one the traveller is on.
    private(set) var here: Double?
    /// Somebody chose it: the map does not go along until the next step.
    private(set) var isByHand = false
    /// All of them are open under their button: until one is chosen, or a tap on the map.
    var isListed = false

    /// Hears what somebody chose.
    @ObservationIgnored var chosen: (Choice) -> Void = { _ in }
    @ObservationIgnored private var last = ""

    /// What the engine says after a frame. (Who looks at it hears only what is new.)
    func take(_ said: String) {
        guard said != last, let s = try? JSONDecoder().decode(State.self, from: Data(said.utf8)) else { return }
        last = said
        if s.station != station { station = s.station }
        if s.station == nil, isListed { isListed = false }
        if s.level != level { level = s.level }
        if s.here != here { here = s.here }
        if s.byHand != isByHand { isByHand = s.byHand }
    }

    /// A tap on a level, or nil for the station from outside.
    func choose(_ l: Double?) {
        if let station { chosen(Choice(station: station.key, level: l)) }
    }
}

/// What a level is called in a list: by its platforms, which is what one looks for; else as the station calls it.
nonisolated struct LevelName: Decodable, Equatable, Sendable {
    enum Kind: String, Decodable, Sendable { case platform, platforms, place, level }
    let kind: Kind, text: String

    var said: String {
        switch kind {
        case .platform: String(localized: "Platform \(text)")
        case .platforms: String(localized: "Platforms \(text)")
        case .level: String(localized: "Level \(text)")
        case .place: StationRouter.placeName(text)
        }
    }
}
