import Foundation

nonisolated extension [Station3D.Level] {
    /// What the signs call these floors, or places on the stairs between two.
    func numbers(_ at: [Double]) -> [Double] {
        Station.floorNumbers(map { .init(id: $0.id, number: $0.number) }, at: at)
    }
    func number(_ l: Double) -> Double {
        numbers([l]).first ?? l
    }
    /// "1", "−1", "0".
    func tag(_ l: Double) -> String {
        StationLabels.signed(number(l))
    }
}
