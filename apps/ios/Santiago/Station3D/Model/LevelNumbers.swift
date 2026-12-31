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
        Self.signed(number(l))
    }
    /// "1", "−1", "0.5": as the journey's steps write it (`QuayText.level`), so without a plus.
    static func signed(_ l: Double, isRightToLeft: Bool = AppText.language.isRightToLeft) -> String {
        let r = (l * 10).rounded() / 10
        return SignedNumber.kept(
            (r < 0 ? "−" : "") + (abs(r) == abs(r).rounded() ? String(Int(abs(r))) : String(abs(r))),
            isRightToLeft: isRightToLeft
        )
    }
}
