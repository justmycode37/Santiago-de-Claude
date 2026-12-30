import CoreLocation
import Foundation

/// A walk inside a station as a journey shows it: its line on the map, its real time, what to do on the way and the
/// changes of floor (the web app's routing.ts, `stationWalk`).
nonisolated struct StationWalk: Sendable {
    struct Direction: Sendable {
        enum Kind: String, Sendable { case depart, walk, stairsUp = "stairs-up", stairsDown = "stairs-down" }
        var kind: Kind
        var text: String
        var coordinates: [CLLocationCoordinate2D]
        /// Of a change of floor: "stairs", "escalator", "ramp" or "lift", and the numbers of the two floors (`LevelNumbers`).
        var connector: String?
        var from: Double?
        var to: Double?
    }
    struct FloorChange: Sendable {
        var at: CLLocationCoordinate2D; var from: Double; var to: Double; var connector: String
    }

    var coordinates: [CLLocationCoordinate2D]
    /// The floor at each point, by the number it is called by (`LevelNumbers`), as the engine's walks have it.
    var levels: [Double]
    /// Metres and seconds, at the traveller's walking speed, with the time stairs, escalators and lifts take.
    var length: Int
    var seconds: Int
    var directions: [Direction]
    var floors: [FloorChange]
    /// Whether each end is a platform of the station. Where it is not, the walk ends at the edge of the station, and the
    /// rest of the way is the street's.
    var startsAtPlatform: Bool
    var endsAtPlatform: Bool
    /// What to say about it: closed stairs, or no way with your access settings.
    var notice: String?
}

/// Walks through the stations that have a 3D model, for journeys: times, directions and floors.
///
///     let walk = await StationWalks.shared.walk(at: "8507000", from: .platform(uic: "8507000", ref: "7"),
///                                               to: .entrance("Bahnhofplatz"), prefs: settings.stationPrefs(day: "2026-12-23"))
///
/// Nil: the station has no model, it could not be loaded, or the model knows no way; the engine's walk stands then.
nonisolated final class StationWalks: Sendable {
    static let shared = StationWalks()
    private let load: @Sendable (String) async throws -> Station3D.Model
    private let answers = AnswerCache<StationWalk?>()

    init(load: @escaping @Sendable (String) async throws -> Station3D
        .Model = { try await Station3DLoader.shared.model($0) })
    {
        self.load = load
    }

    /// Lets go of the walks worked out so far.
    func letGo() async {
        await answers.letGo()
    }

    /// `station`: its engine id, UIC number or model key.
    func walk(at station: String, from: Station3DPoint, to: Station3DPoint,
              prefs: StationRouter.Prefs) async -> StationWalk?
    {
        guard let key = Station3DCatalog.modelKey(for: station) else { return nil }
        let id = "\(key)|\(from.id)|\(to.id)|\(prefs.hashValue)|\(AppText.language.code)"
        return await answers.value(id, keep: { $0 == nil ? 5 : 3600 }) { [self] in
            guard let model = try? await load(key) else { return nil }
            return Self.walk(in: model, from: from, to: to, prefs: prefs)
        }
    }

    private struct Path: Encodable {
        var blocked: Bool, same: Bool, points: Int, relaxed: Bool, withNotice: Bool
    }

    static func walk(in model: Station3D.Model, from: Station3DPoint, to: Station3DPoint,
                     prefs: StationRouter.Prefs) -> StationWalk?
    {
        guard let r = StationRouter.route(
            model,
            from: from.endpoint(in: model),
            to: to.endpoint(in: model),
            prefs: prefs
        ) else { return nil }
        let path = Path(blocked: r.blocked, same: r.same, points: r.points.count,
                        relaxed: !r.relaxed.isEmpty, withNotice: r.notice != nil)
        guard Rules.ask(.ways, ["path": path], as: String.self) == "walk" else { return nil }
        return walk(in: model, route: r)
    }

    static func walk(in model: Station3D.Model, route r: StationRouter.Route) -> StationWalk {
        let line = r.points.map { model.toCoordinate(Station3D.XY($0.x, $0.y)) }
        let directions = r.steps.filter { $0.kind != .arrive }.enumerated().map { k, s -> StationWalk.Direction in
            let part = Array(line[s.from ... max(s.from, s.to)])
            guard s.kind != .walk, s.toLevel != s.level else {
                return .init(kind: k == 0 && r.fromStop != nil ? .depart : .walk, text: s.text, coordinates: part)
            }
            return .init(kind: s.toLevel < s.level ? .stairsDown : .stairsUp, text: s.text, coordinates: part,
                         connector: s.kind == .elevator ? "lift" : s.kind.rawValue, from: model.levels.number(s.level),
                         to: model.levels.number(s.toLevel))
        }
        let floors = directions.compactMap { d -> StationWalk.FloorChange? in
            guard let from = d.from, let to = d.to, let c = d.connector,
                  let at = d.coordinates.first else { return nil }
            return .init(at: at, from: from, to: to, connector: c)
        }
        return StationWalk(
            coordinates: line,
            levels: r.points.map { model.levels.number($0.level) },
            length: r.length,
            seconds: r.seconds,
            directions: directions,
            floors: floors,
            startsAtPlatform: r.fromStop != nil,
            endsAtPlatform: r.toStop != nil,
            notice: r.notice
        )
    }

    /// Loads a station and prepares its graph, so that the first walk is quick (once a journey through it is planned).
    @concurrent
    func warm(_ station: String) async {
        guard let key = Station3DCatalog.modelKey(for: station), let model = try? await load(key) else { return }
        StationRouter.warm(model)
    }
}
