import CoreLocation
import Foundation

/// A level has one number in the whole app: the one of OpenStreetMap. The journey planner's platforms and steps have it, and so has SBB's own plan (Zürich HB: platforms 31–34 on −4). The 3D models count
/// the floors they are built of, so that two underpasses of different depth are two floors; here is what those are called that have another number. Compared at all 235 stations on 27 December 2026:
/// the planner's platforms and its walks between them against the models' floors (docs/world-levels.md).
nonisolated enum LevelNumbers {
    /// Station, floor of its model, number.
    static let other: [String: [Double: Double]] = [
        // Löwenstrasse, Museumstrasse; the SZU's platforms, on the second level down as the passages are
        "zurich": [-5: -4, -4: -3, -3: -2],
        "burgdorf": [-2: -1],
        "interlaken-west": [-2: -1],
        "langenthal": [-3: -1, -2: -1],
        // (nobody numbers the galleries under the hill: they go on from there)
        "lugano": [-4: -3, -3: -2, -2: -1],
    ]

    static func numbered(_ levels: [Station3D.Level], at key: String) -> [Station3D.Level] {
        guard let other = other[key] else { return levels }
        return levels.map { l in var l = l; l.number = other[l.id] ?? l.id; return l }
    }
}

nonisolated extension [Station3D.Level] {
    /// The number of a floor, or of a place on the stairs between two. The floors are sorted.
    func number(_ l: Double) -> Double {
        guard contains(where: { $0.number != $0.id }), let up = firstIndex(where: { $0.id >= l }) else { return l }
        let b = self[up]
        guard up > 0, b.id > l else { return b.number + l - b.id }
        let a = self[up - 1]
        return a.number + (b.number - a.number) * (l - a.id) / (b.id - a.id)
    }
    /// "1", "−1", "0".
    func tag(_ l: Double) -> String {
        StationLabels.signed(number(l))
    }
}

/// The way back: which floor of its model a level of a journey is. Two floors with one number are told apart by where one walks.
nonisolated struct NumberedFloors: Sendable {
    private let levels: [Station3D.Level]
    /// The places one walks on a floor that shares its number.
    private var places: [Double: [Station3D.XY]] = [:]
    /// Every floor has its own number.
    let isPlain: Bool

    /// - Parameter place: a place of the model in the frame in which it is asked for one
    init(_ m: Station3D.Model, place: (Station3D.XY) -> SIMD2<Double>) {
        levels = m.levels.sorted { $0.id < $1.id }
        isPlain = levels.allSatisfy { $0.number == $0.id }
        for (_, same) in Dictionary(grouping: levels, by: \.number)
            where same
            .count >
            1 { for l in same { places[l.id] = m.graph.nodes.filter { $0.level == l.id }.map { place($0.xy) } } }
    }

    func floor(_ number: Double, at p: Station3D.XY) -> Double {
        guard !isPlain else { return number }
        let low = number.rounded(.down), up = number.rounded(.up), a = whole(low, p)
        return low == up ? a : a + (whole(up, p) - a) * (number - low)
    }
    private func whole(_ n: Double, _ p: Station3D.XY) -> Double {
        let same = levels.filter { $0.number == n }
        guard same.count > 1 else { return same.first?.id ?? n }
        func away(_ l: Station3D.Level) -> Double {
            places[l.id]?.reduce(.infinity) { let d = $1 - p; return min(
                $0,
                d.x * d.x + d.y * d.y
            ) } ?? .infinity
        }
        return same.map { ($0.id, away($0)) }.min { $0.1 < $1.1 }?.0 ?? n
    }
}
