import CoreLocation
import Foundation
import simd

/// A station whose levels can be looked at on the map, ready to be drawn: made once from the tour's model, away from the main thread.
nonisolated struct LevelScene: Sendable {
    let key: String, name: String
    /// Round the model's origin.
    let frame: LocalFrame
    /// Metres above the sea of its level 0.
    let sea: Double
    /// Those one can choose, the lowest first, as `mesh.floors`.
    let levels: [Station3D.Level]
    /// All the model has, the lowest first.
    private let heights: [Station3D.Level]
    let mesh: LevelMesh
    /// What the levels are called in a list, and what there is to read on them.
    let names: [String], signs: [LevelSign]
    private(set) var rails: LevelRails
    /// Each of them on the flat map.
    let plans: [LevelOutline]
    /// Which of them a level of the journey is.
    private let numbered: NumberedFloors
    /// The level of each platform trains stop at.
    private let platforms: [String: Double]
    /// Where everything else stops, a metro without a number too, in metres.
    private let others: [(mode: String, place: SIMD2<Double>, level: Double)]
    /// The numbers (UIC) of the stops whose platforms these are.
    let stops: Set<String>

    /// nil: it has no levels to choose from, or nobody knows how high it stands.
    /// - Parameters:
    ///   - cell: `LevelMesh.init`
    ///   - land: the height of the land
    init?(
        _ model: Station3D.Model,
        _ solid: Station3D.Solid,
        stations: StationFile?,
        cell: Double = LevelMesh.cell,
        land: (CLLocationCoordinate2D) -> Double?
    ) {
        let (model, solid) = StationLevels.placed(model, solid), some = StationLevels.offered(solid),
            origin = model.toCoordinate(.zero), f = LocalFrame(origin)
        guard !some.isEmpty else { return nil }
        let surveyed = (stations?.rows.indices.filter { n in
            simd_length(f.metres(stations!.rows[n].place)) < stations!.rows[n].reach + 400
        } ?? []).compactMap { n in
            (try? stations!.plan(n)).map { StationRails(
                $0.tracks,
                frame: stations!.rows[n].frame,
                level: stations!.rows[n].level
            ) }
        }
        guard let sea = StationLevels.street(
            model,
            solid,
            rail: { p in surveyed.lazy.compactMap { $0.height(at: p) }.first },
            land: land
        ) else { return nil }
        // (its metres are even over the station, and a little shorter than the map's)
        let scale = (f.metres(model.toCoordinate(SIMD2(100, 100))) - f.metres(origin)) / 100
        (key, name, frame, self.sea, levels) = (solid.key, solid.name, f, sea, some)
        heights = model.levels.sorted { $0.id < $1.id }
        numbered = NumberedFloors(model) { f.metres(model.toCoordinate($0)) }
        names = some.map { LevelWords.name($0, model) }
        rails = LevelRails(solid.tracks.filter { $0.kind != "tram" }.compactMap { t in
            // (a track lies up to a metre under its platforms)
            some.indices.filter { abs(some[$0].z - 0.5 - t.z) < 1.6 }
                .min { abs(some[$0].z - 0.5 - t.z) < abs(some[$1].z - 0.5 - t.z) }.map { (
                    t.line.map { f.metres(model.toCoordinate($0)) },
                    sea + t.z,
                    $0
                ) }
        })
        platforms = Dictionary(
            model.stops.filter { $0.mode == "train" && !$0.ref.isEmpty }.map { ($0.ref, $0.level) },
            uniquingKeysWith: { a, _ in a }
        )
        others = model.stops.filter { $0.mode != "train" || $0.ref.isEmpty }.map { (
            $0.mode,
            f.metres(model.toCoordinate($0.xy)),
            $0.level
        ) }
        stops = Set(model.stops.filter { $0.mode == "train" }.map(\.uic))
        mesh = LevelMesh(model, solid, floors: some.map(\.id), scale: scale, cell: cell)
        guard mesh.floors.count == some.count else { return nil }
        // (what lies beside it, a square in front of the station, has its name from the map)
        let floors = mesh.floors
        rails.lead { floors[$0].field.contains($1) }
        signs = LevelSign.all(model, solid) { l in some.firstIndex { $0.id == l } }
            .filter { floors[$0.floor].field.at(f.metres($0.place)) > ($0.kind == .exit ? -5 : 0) }
        plans = zip(some, mesh.floors).map { LevelOutline($0.0, solid, model, $0.1.field, frame: f) }
    }

    /// The level of a platform: "41", "41/42", "7 AB".
    func platform(_ label: String) -> Double? {
        platforms[label] ?? platforms[String(label.prefix { $0.isNumber })]
    }
    /// The level a ride is boarded or left at. A train's is that of its platform; is that not known, the one its walk has there, or that of all its trains. Any other's is that of the stop nearest to it, if one of its
    /// kind is there: on a bridge over the platforms, or the street in front of the doors. (They have a "1" and a "2" as well.)
    /// - Returns: nil: a train's that nobody knows
    func level(of mode: LineMode?, platform label: String, at c: CLLocationCoordinate2D,
               walk: Double? = nil) -> Double?
    {
        if mode == .train, let own = platform(label) ?? walk ?? trains { return own }
        let p = frame.metres(c),
            near = others.filter { simd_distance($0.place, p) < Self.beside }.sorted { simd_distance(
                $0.place,
                p
            ) < simd_distance($1.place, p) }
        return (near.first { $0.mode == mode?.rawValue } ?? near.first)?.level ?? (mode == .train ? nil : 0)
    }
    /// Metres a stop of the model may lie beside the timetable's.
    private static let beside = 60.0
    /// Where its trains stop, if all of them do so on one level.
    var trains: Double? { let all = Set(platforms.values); return all.count == 1 ? all.first : nil }
    /// Whether a place is in the station: on or beside one of its levels.
    func holds(_ c: CLLocationCoordinate2D) -> Bool {
        let p = frame.metres(c); return mesh.floors
            .contains { $0.field.contains(p) }
    }
    /// The model's level for a level of the journey (`LevelNumbers`), at a place on the way.
    func level(numbered n: Double, at c: CLLocationCoordinate2D) -> Double {
        numbered.isPlain ? n : numbered.floor(
            n,
            at: frame.metres(c)
        )
    }
    /// Metres above the sea of a level of the model, or of a place on the stairs between two.
    func height(ofLevel l: Double) -> Double {
        guard let up = heights.firstIndex(where: { $0.id >= l }) else { return sea + (heights.last?.z ?? 0) }
        guard up > 0, heights[up].id > l else { return sea + heights[up].z }
        let a = heights[up - 1], b = heights[up]
        return sea + a.z + (b.z - a.z) * (l - a.id) / (b.id - a.id)
    }
    /// Which of `levels` a level of the model belongs to: the nearest.
    func floor(of level: Double) -> Int {
        levels.indices.min { (abs(levels[$0].id - level), $0) < (
            abs(levels[$1].id - level),
            $1
        ) } ?? 0
    }
}
