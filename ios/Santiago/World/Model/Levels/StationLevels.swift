import CoreLocation
import Foundation
import simd

/// Which floors of a station the map offers, and how high above the sea its street is.
nonisolated enum StationLevels {
    /// Smaller than this a floor is no place to look at, square metres.
    static let least = 60.0

    /// The floors one can look at, the lowest first: those the model has a floor of. Fewer than two: there is nothing to choose, and no button.
    static func offered(_ solid: Station3D.Solid) -> [Station3D.Level] {
        let some = solid.levels.sorted { $0.id < $1.id }.filter { l in
            solid.slabs.reduce(0) { $0 + ($1.level == l.id && !$1.rings.isEmpty ? abs(Triangulation.area($1.rings[0])) : 0) } >= least
        }
        return some.count > 1 ? some : []
    }

    /// Metres above the sea of the model's level 0. The model only knows how far apart its floors are: its tracks are laid on the surveyed rails of the same place. Without any, its doors to the street stand on the land.
    /// - Parameters:
    ///   - rail: the height of a rail there; nil beside the tracks
    ///   - land: the height of the land
    static func street(_ model: Station3D.Model, _ solid: Station3D.Solid, rail: (CLLocationCoordinate2D) -> Double?, land: (CLLocationCoordinate2D) -> Double?) -> Double? {
        var some: [Double] = []
        for t in solid.tracks where t.kind != "tram" {
            for (a, b) in zip(t.line, t.line.dropFirst()) {
                let n = max(1, Int(Plane.length(a, b) / 10))
                // (a rail's head lies a hand's breadth over its bed)
                for k in 0..<n { if let h = rail(model.toCoordinate(a + (b - a) * ((Double(k) + 0.5) / Double(n)))) { some.append(h - t.z - 0.2) } }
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
        guard let i = (0...(s.count - half)).min(by: { s[$0 + half - 1] - s[$0] < s[$1 + half - 1] - s[$1] }) else { return nil }
        return s[i + half / 2]
    }
}
