import CoreLocation
import Foundation
import simd

/// A station whose levels can be looked at on the map, ready to be drawn: the shared rules make it once from the station that is open there, away from the main thread.
nonisolated struct LevelScene: Sendable {
    struct Level: Sendable {
        let id: Double, z: Double
        /// "−1", and what it is called in a list.
        let tag: String, name: String
    }
    let key: String, name: String
    /// Round the model's origin.
    let frame: LocalFrame
    /// Metres above the sea of its level 0.
    let sea: Double
    /// Those one can choose, the lowest first, as `mesh.floors`.
    let levels: [Level]
    private let model: Station3D.Model
    let mesh: LevelMesh
    /// What there is to read on them.
    let signs: [LevelSign]
    let rails: LevelRails
    /// Each of them on the flat map.
    let plans: [LevelOutline]
    /// Where which platform is, and what else stops there, as the rules want it back.
    private let standing: String
    /// From the model's metres, which are even over the station and a little shorter than the map's, to those of `frame`.
    private let scale: [Double]
    /// The station at the rules, where its floors have other numbers on its signs than in its model.
    private let numbers: UInt64?
    /// The numbers (UIC) of the stops whose platforms these are.
    let stops: Set<String>

    private struct Question: Encodable { var station: UInt64, scale: [Double], cell: Double, flat = true,
                                             surveyed = true
    }
    private struct Head: Decodable {
        struct Grid: Decodable { let low: [Double], cell: Double, width: Int, height: Int }
        struct Floor: Decodable {
            let id: Double, z: Double, tag: String, name: LevelName, soil: Double, top: Double, solid: [Int],
                glass: [Int], field: Int, room: Int, near: Int, under: [Int], rings: [UInt32], cover: [[Double]],
                plan: LevelOutline.Plan
        }
        struct Sign: Decodable {
            let floor: Int, kind: LevelSign.Kind, text: String, xy: [Double], stop: String?, from: Double, to: Double?
        }
        struct Rail: Decodable { let line: [[Double]], up: Double, floor: Int }
        let key: String, name: String, street: Double?, floors: [Floor], grid: Grid, signs: [Sign], rails: [Rail],
            onward: [Rail], stops: [String], plain: Bool, standing: String
        /// What follows, and how many there are of each.
        let vertices: Int, indices: Int, ringed: Int, tracks: Int, doors: Int, masks: Int
    }

    /// nil: it has no levels to choose from, or nobody knows how high it stands.
    /// - Parameters:
    ///   - cell: metres between two points of the fields (the tests look at the large stations a little coarser)
    ///   - land: the height of the land
    init?(
        _ model: Station3D.Model,
        _ solid: Station3D.Solid,
        stations: StationFile?,
        cell: Double = LevelMesh.cell,
        land: (CLLocationCoordinate2D) -> Double?
    ) {
        let origin = model.toCoordinate(.zero), f = LocalFrame(origin),
            scale = (f.metres(model.toCoordinate(SIMD2(100, 100))) - f.metres(origin)) / 100
        guard let id = try? model.drawn(with: solid) else { return nil }
        let head: Head
        var packed: SceneBatch
        do {
            let (some, rest) = try LevelRules.request(
                "scene",
                Question(station: id, scale: [scale.x, scale.y], cell: cell),
                as: Head?.self
            )
            guard let some else { return nil }
            (head, packed) = (some, rest)
        } catch {
            StationViewer.log.error("\(String(describing: error), privacy: .public)")
            return nil
        }
        // (one after the other, as they are packed)
        let vertices: [LevelVertex] = packed.array(head.vertices / MemoryLayout<LevelVertex>.stride),
            indices: [UInt32] = packed.array(head.indices),
            points: [Float] = packed.array(4 * head.ringed), asked: [Float] = packed.array(6 * head.ringed),
            tracks: [Float] = packed.array(3 * head.tracks), doors: [Float] = packed.array(3 * head.doors),
            masks: [UInt8] = packed.array(head.masks)

        let surveyed = (stations?.rows.indices.filter { n in
            simd_length(f.metres(stations!.rows[n].place)) < stations!.rows[n].reach + 400
        } ?? []).compactMap { n in
            (try? stations!.plan(n)).map { StationRails(
                $0.tracks,
                frame: stations!.rows[n].frame,
                level: stations!.rows[n].level
            ) }
        }
        let street = Street(
            street: head.street,
            tracks: head.street == nil ? Street.heights(tracks, f) { p in
                surveyed.lazy.compactMap { $0.height(at: p) }.first
            } : [],
            doors: head.street == nil ? Street.heights(doors, f, land) : []
        )
        guard let sea: Double = LevelRules.find("sea", street) else { return nil }

        (key, name, frame, self.sea) = (head.key, head.name, f, sea)
        (self.model, self.scale, standing, stops) = (model, [scale.x, scale.y], head.standing, Set(head.stops))
        numbers = head.plain ? nil : id
        levels = head.floors.map { Level(id: $0.id, z: $0.z, tag: $0.tag, name: $0.name.said) }
        let grid = head.grid, size = grid.width * grid.height
        func field(_ n: Int) -> LevelField {
            LevelField(
                low: SIMD2(grid.low[0], grid.low[1]),
                cell: grid.cell,
                width: grid.width,
                height: grid.height,
                bytes: Array(masks[n * size ..< (n + 1) * size])
            )
        }
        var ring = 0
        mesh = LevelMesh(vertices: vertices, indices: indices, floors: head.floors.map { l in
            let from = ring
            ring += l.rings.reduce(0) { $0 + Int($1) }
            return LevelMesh.Floor(
                id: l.id,
                z: l.z,
                soil: l.soil,
                top: l.top,
                solid: l.solid[0] ..< l.solid[0] + l.solid[1],
                glass: l.glass[0] ..< l.glass[0] + l.glass[1],
                field: field(l.field),
                room: l.room == 0 ? nil : field(l.room),
                near: field(l.near),
                under: l.under,
                rings: LevelRings(
                    sizes: l.rings,
                    points: Array(points[4 * from ..< 4 * ring]),
                    asked: Array(asked[6 * from ..< 6 * ring])
                ),
                cover: l.cover.map { SIMD2($0[0], $0[1]) }
            )
        })
        func lines(_ all: [Head.Rail]) -> [LevelRails.Line] {
            all.map { ($0.line.map { SIMD2($0[0], $0[1]) }, sea + $0.up, $0.floor) }
        }
        rails = LevelRails(lines(head.rails), onward: lines(head.onward))
        signs = head.signs.map { s in
            LevelSign(
                floor: s.floor,
                kind: s.kind,
                text: [.passage, .exit, .up].contains(s.kind) ? StationRouter.placeName(s.text) : s.text,
                place: f.place(SIMD2(s.xy[0], s.xy[1])),
                stop: s.stop,
                zooms: ZoomSpan(from: s.from, to: s.to ?? .infinity)
            )
        }
        plans = head.floors.map { LevelOutline($0.plan, f) }
    }

    /// What the rules ask to know how high its street is: how high places of its tracks and doors are over level 0, and above the sea.
    private struct Street: Encodable {
        let street: Double?, tracks: [[Double?]], doors: [[Double?]]
        /// (these heights are those of the rails' heads)
        var heads = true

        static func heights(
            _ places: [Float],
            _ f: LocalFrame,
            _ height: (CLLocationCoordinate2D) -> Double?
        ) -> [[Double?]] {
            stride(from: 0, to: places.count, by: 3).map { k in
                [Double(places[k + 2]), height(f.place(SIMD2(Double(places[k]), Double(places[k + 1]))))]
            }
        }
    }

    private struct Boarding: Encodable {
        let standing: String, mode: String?, platform: String, at: [Double], walk: Double?
    }
    /// The level a ride is boarded or left at. A train's is that of its platform; is that not known, the one its walk has there, or that of all its trains. Any other's is that of the stop nearest to it.
    /// - Returns: nil: a train's that nobody knows
    func level(of mode: LineMode?, platform label: String, at c: CLLocationCoordinate2D,
               walk: Double? = nil) -> Double?
    {
        let p = frame.metres(c)
        return LevelRules.find("board", Boarding(
            standing: standing,
            mode: mode?.rawValue,
            platform: label,
            at: [p.x, p.y],
            walk: walk
        ))
    }
    /// The level of a platform: "41", "41/42", "7 AB".
    func platform(_ label: String) -> Double? {
        LevelRules.find("board", Boarding(
            standing: standing,
            mode: LineMode.train.rawValue,
            platform: label,
            at: Self.nowhere,
            walk: nil
        ))
    }
    /// Where its trains stop, if all of them do so on one level.
    var trains: Double? { platform("") }
    /// (far from all that stops there)
    private static let nowhere = [1e9, 1e9]

    /// One line of a walk, with the level at each of its places by the numbers of the signs.
    private struct Walk: Encodable {
        struct Part: Encodable { let line: [[Double]], levels: [Double?] }
        let key: String, station: UInt64?, scale: [Double], parts: [Part], inside: [Bool]
    }
    /// A walk's part in the station; nil: it has none there.
    func walk(_ line: [CLLocationCoordinate2D], levels: [Double?]) -> LevelGuide.Walk? {
        let places = line.map(frame.metres)
        return LevelRules.find("walk", Walk(
            key: key,
            station: numbers,
            scale: scale,
            parts: [.init(line: places.map { [$0.x, $0.y] }, levels: levels)],
            inside: places.map(holds)
        ))
    }

    /// Whether a place is in the station: on or beside one of its levels.
    func holds(_ c: CLLocationCoordinate2D) -> Bool {
        holds(frame.metres(c))
    }
    private func holds(_ p: SIMD2<Double>) -> Bool {
        mesh.floors.contains { $0.field.contains(p) }
    }
    /// Metres from the box round its floors.
    func away(_ c: CLLocationCoordinate2D) -> Double {
        guard let f = mesh.floors.first?.field else { return .greatestFiniteMagnitude }
        let p = frame.metres(c)
        return simd_length(simd_max(simd_max(f.corner - p, p - f.corner - f.size), .zero))
    }
    /// The model's level for a level of the journey (`LevelNumbers`), at a place on the way.
    func level(numbered n: Double, at c: CLLocationCoordinate2D) -> Double {
        model.level(numbered: n, at: model.toLocal(c))
    }
    /// Metres above the sea of a level of the model, or of a place on the stairs between two.
    func height(ofLevel l: Double) -> Double {
        sea + model.z(l)
    }
}

/// A level as a plan, for the map that lies flat: outlines on the map.
nonisolated struct LevelOutline: Sendable {
    typealias Ring = [CLLocationCoordinate2D]
    /// What one looks into, each with its holes.
    let ground: [[Ring]]
    let floors: [(rings: [Ring], isPlatform: Bool)]
    let stairs: [Ring], walls: [Ring], tracks: [Ring]

    /// As the rules have it, in metres.
    struct Plan: Decodable {
        typealias Line = [[Double]]
        struct Slab: Decodable { let rings: [Line], platform: Bool }
        struct Flight: Decodable { let ring: Line }
        let ground: [[Line]], floors: [Slab], stairs: [Flight], walls: [Line], tracks: [Line]
    }
    init(_ p: Plan, _ f: LocalFrame) {
        func on(_ l: Plan.Line) -> Ring {
            l.map { f.place(SIMD2($0[0], $0[1])) }
        }
        ground = p.ground.map { $0.map(on) }
        floors = p.floors.map { ($0.rings.map(on), $0.platform) }
        (stairs, walls, tracks) = (p.stairs.map { on($0.ring) }, p.walls.map(on), p.tracks.map(on))
    }
}
