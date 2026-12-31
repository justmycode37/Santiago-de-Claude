import Foundation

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
