import CoreLocation
import Foundation
import simd

/// Which floors of a station the map offers, and how high above the sea its street is.
nonisolated enum StationLevels {
    /// Stations that have a plan but no model (`StationLayout`), and whose floors' heights are known all the same (`measured` in engine/rust/crates/ways/src/file/derived.rs).
    static let measured: Set<String> = ["rail-8503016"]

    /// The model or the plan whose levels the map shows for a station, by its number; nil: neither, or nobody knows how high they lie.
    static func key(uic: String?) -> String? {
        uic.flatMap { u in
            Station3DCatalog.modelKey(for: u) ?? Station3DCatalog.uic(of: u).map(StationLayout.key)
                .flatMap { measured.contains($0) ? $0 : nil }
        }
    }

    /// The floors one can look at, the lowest first. None: there is nothing to choose, and no button.
    static func offered(_ solid: Station3D.Solid) -> [Station3D.Level] {
        solid.levels.filter { solid.offered.contains($0.id) }.sorted { $0.id < $1.id }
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
        if let own = solid.street { return own }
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
