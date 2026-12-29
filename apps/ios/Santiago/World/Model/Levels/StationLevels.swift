import CoreLocation
import Foundation
import simd

/// Which floors of a station the map offers, and how high above the sea its street is.
nonisolated enum StationLevels {
    /// Stations that have a plan but no model (`StationLayout`), and whose floors' heights are known all the same: of the street above the sea, and of each floor over it, metres.
    /// (Zürich Flughafen: docs/station3d-solid.md. ATLAS has the platforms at 413.0 m and the street at 430.5 m; the hall between them has no floor in the plan.
    /// Some of its lifts and stairs end on −3, which is the same floor: a hand lower, so that a height still says which level it is.)
    static let measured: [String: (street: Double, floors: [Double: Double])] = [
        "rail-8503016": (430.5, [-3: -17.6, -2: -17.5, -1: -6, 0: 0, 0.5: 2.2, 1: 4.5, 2: 9]),
    ]

    /// The model or the plan whose levels the map shows for a station, by its number; nil: neither, or nobody knows how high they lie.
    static func key(uic: String?) -> String? {
        uic.flatMap { u in
            Station3DCatalog.modelKey(for: u) ?? Station3DCatalog.uic(of: u).map(StationLayout.key)
                .flatMap { measured[$0] == nil ? nil : $0 }
        }
    }

    /// A plan at its true heights, with the platforms its labels name. All else stays as it is.
    static func placed(_ model: Station3D.Model,
                       _ solid: Station3D.Solid) -> (model: Station3D.Model, solid: Station3D.Solid)
    {
        guard let own = measured[solid.key] else { return (model, solid) }
        var m = model, s = solid
        if m.stops.isEmpty, let uic = StationLayout.uic(ofKey: solid.key) {
            m.stops = solid.labels.filter { $0.kind == "platform" }.compactMap { l in
                solid.levels.min { abs($0.z - l.z) < abs($1.z - l.z) }.map { .init(
                    uic: uic,
                    ref: l.text,
                    level: $0.id,
                    xy: .init(l.x, l.y),
                    node: -1
                ) }
            }
        }
        let known = solid.levels.compactMap { l in own.floors[l.id].map { (was: l.z, is: $0) } }
            .sorted { $0.was < $1.was }
        func z(_ v: Double) -> Double {
            guard let n = known.firstIndex(where: { $0.was >= v })
            else { return (known.last?.is ?? 0) + v - (known.last?.was ?? 0) }
            guard n > 0 else { return known[0].is + v - known[0].was }
            let a = known[n - 1], b = known[n]
            return a.is + (b.is - a.is) * (v - a.was) / (b.was - a.was)
        }
        for i in m.levels.indices { m.levels[i].z = z(m.levels[i].z) }
        for i in s.levels.indices { s.levels[i].z = z(s.levels[i].z) }
        for i in s.slabs.indices { s.slabs[i].z = z(s.slabs[i].z) }
        for i in s.walls.indices { s.walls[i].z = z(s.walls[i].z) }
        for i in s.rooms.indices { s.rooms[i].z = z(s.rooms[i].z) }
        for i in s.labels.indices { s.labels[i].z = z(s.labels[i].z) }
        // (a track lies so far under its platforms in every plan)
        for i in s.tracks
            .indices { let deep = s.tracks[i].kind == "tram" ? 0 : 1.1; s.tracks[i].z = z(s.tracks[i].z + deep) - deep }
        for i in s.connectors.indices {
            for k in s.connectors[i].pts.indices { s.connectors[i].pts[k].z = z(s.connectors[i].pts[k].z) }
            s.connectors[i].zs = s.connectors[i].zs.map(z)
        }
        return (m, s)
    }

    /// Smaller than this a floor is no place to look at, square metres.
    static let least = 60.0

    /// The floors one can look at, the lowest first: those the model has a floor of. Fewer than two: there is nothing to choose, and no button.
    static func offered(_ solid: Station3D.Solid) -> [Station3D.Level] {
        let some = solid.levels.sorted { $0.id < $1.id }.filter { l in
            solid.slabs
                .reduce(0) { $0 + ($1.level == l.id && !$1.rings.isEmpty ? abs(Triangulation.area($1.rings[0])) : 0)
                } >=
                least
        }
        return some.count > 1 ? some : []
    }

    /// Metres above the sea of the model's level 0. The model only knows how far apart its floors are: its tracks are laid on the surveyed rails of the same place. Without any, its doors to the street stand on the land.
    /// - Parameters:
    ///   - rail: the height of a rail there; nil beside the tracks
    ///   - land: the height of the land
    static func street(
        _ model: Station3D.Model,
        _ solid: Station3D.Solid,
        rail: (CLLocationCoordinate2D) -> Double?,
        land: (CLLocationCoordinate2D) -> Double?
    ) -> Double? {
        if let own = measured[solid.key] { return own.street }
        var some: [Double] = []
        for t in solid.tracks where t.kind != "tram" {
            for (a, b) in zip(t.line, t.line.dropFirst()) {
                let n = max(1, Int(Plane.length(a, b) / 10))
                // (a rail's head lies a hand's breadth over its bed)
                for k in 0 ..<
                    n
                {
                    if let h = rail(model.toCoordinate(a + (b - a) * ((Double(k) + 0.5) / Double(n)))) {
                        some.append(h - t.z - 0.2)
                    }
                }
            }
        }
        // (a station under another has rails over its own: only heights many agree on count)
        if some.count >= 5, let m = most(some) { return m }
        let doors = model.entrances.compactMap { e in land(model.toCoordinate(e.xy)).map { $0 - model.z(e.level) } }
        return doors.isEmpty ? nil : most(doors)
    }

    /// The middle of those that lie closest together.
    static func most(_ some: [Double]) -> Double? {
        let s = some.sorted(), half = (s.count + 1) / 2
        guard let i = (0 ... (s.count - half)).min(by: { s[$0 + half - 1] - s[$0] < s[$1 + half - 1] - s[$1] })
        else { return nil }
        return s[i + half / 2]
    }
}
