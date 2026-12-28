import CoreLocation
import Observation

/// The levels of the station the map is near: which there are, which one it shows, and whether somebody chose that (docs/world-levels.md). `LevelsMapLayer` brings the station and
/// says where the traveller is; the button beside the map chooses; the journey's line, its signs and the vehicles go by `level`.
@Observable
final class MapLevels {
    struct Floor: Identifiable, Equatable, Sendable { var id: Double, tag: String, name: String }
    struct Station: Equatable, Sendable {
        var key: String, name: String
        /// The uppermost first, as they lie.
        var floors: [Floor]
        func floor(_ id: Double?) -> Floor? {
            id.flatMap { id in floors.first { $0.id == id } }
        }
    }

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
    /// The platforms the journey has its own boards at here ("41/42"): they are not named twice.
    var boards: Set<String> = []
    /// What is drawn of it.
    @ObservationIgnored private(set) var scene: LevelScene?
    @ObservationIgnored private var guide = LevelGuide()
    /// Another level is shown, or another station.
    @ObservationIgnored var changed: () -> Void = {}

    func come(_ s: LevelScene) {
        guard s.key != scene?.key else { return }
        guide.leave()
        scene = s
        station = Station(
            key: s.key,
            name: s.name,
            floors: s.levels.indices.reversed().map { Floor(
                id: s.levels[$0].id,
                tag: s.levels.tag(s.levels[$0].id),
                name: s.names[$0]
            ) }
        )
        tell(always: true)
    }

    func leave() {
        guard scene != nil else { return }
        guide.leave()
        (scene, station, isListed) = (nil, nil, false)
        tell(always: true)
    }

    /// What the traveller does here, and what the phone's sensors are sure of.
    func go(_ play: LevelGuide.Play?, indoor: Double? = nil, isMatched: Bool = false, now: Double = 0) {
        guard scene != nil else { return }
        guide.go(play.map(snapped), indoor: indoor.flatMap(own), isMatched: isMatched, now: now)
        // (only looked at, nobody is there)
        let at = play.flatMap { $0.way == nil || $0.metres != nil ? guide.own : nil }
        if here != at { here = at }
        tell()
    }

    /// A tap on a level, or nil for the station from outside.
    func choose(_ l: Double?) {
        guide.choose(l)
        tell()
    }

    /// The level that is shown, among those of the scene.
    var floor: Int? { level.flatMap { l in scene?.levels.firstIndex { $0.id == l } } }

    /// How strongly something on a level of the model is seen: on the one shown fully, on the stairs from it too.
    func isOn(_ l: Double) -> Bool {
        level.map { abs($0 - l) < 0.999 } ?? true
    }

    /// What stands on the land there is not to be seen: one looks at a level under or over it.
    func covers(_ c: CLLocationCoordinate2D) -> Bool {
        guard let scene, let floor else { return false }
        return scene.mesh.floors[floor].field.contains(scene.frame.metres(c))
    }
    /// The same for what stands beside it, but before it as the eye has it.
    func hides(_ c: CLLocationCoordinate2D, land: Double?,
               eye: (place: CLLocationCoordinate2D, height: Double)?) -> Bool
    {
        land.map { sight(from: eye)?.hides(c, land: $0) ?? false } ?? covers(c)
    }
    /// What of the vehicles is seen; nil: all of them.
    func sight(from eye: (place: CLLocationCoordinate2D, height: Double)?) -> LevelSight? {
        scene.flatMap { s in
            floor.map { LevelSight(
                scene: s,
                floor: $0,
                eye: eye
            ) }
        }
    }
    /// How high the traveller stands in the station, metres above the sea; nil: on the land.
    func height(at c: CLLocationCoordinate2D) -> Double? {
        guard let scene, let here, level != nil, covers(c) else { return nil }
        return scene.height(ofLevel: here) + 0.2
    }

    /// (a journey's levels may be others than those one can choose: a gallery between two of them)
    private func own(_ l: Double) -> Double? {
        scene.map { $0.levels[$0.floor(of: l)].id }
    }
    private func snapped(_ p: LevelGuide.Play) -> LevelGuide.Play {
        var p = p
        p.level = p.level.flatMap(own)
        if let w = p.way {
            p.way = LevelWay(
                start: own(w.start) ?? w.start,
                changes: w.changes.map { .init(
                    from: $0.from,
                    to: $0.to,
                    start: own($0.start) ?? $0.start,
                    end: own($0.end) ?? $0.end
                ) }
            )
        }
        return p
    }

    private func tell(always: Bool = false) {
        let was = level, new = scene == nil ? nil : guide.level
        if new != was { level = new }
        if isByHand != guide.isByHand { isByHand = guide.isByHand }
        if new != was || always { changed() }
    }
}
