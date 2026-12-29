import Foundation

/// Which level a piece of a station gets.
nonisolated enum StationDetail {
    /// Metres from which on each coarser level does and beyond which there is nothing, on a phone held upright.
    static let reach = (middle: 340.0, far: 1200.0, none: 4500.0)
    /// Points something of one metre is wide one metre away, on that phone.
    static let focal = 1311.0
    /// Triangles of all stations in view.
    static let most = 120_000

    /// - Parameters:
    ///   - tight: 1, or less where there are too many triangles
    ///   - now: what it has: another one only when it is clearly due
    static func level(away: Double, focal: Double, tight: Double, now: StationLevel?) -> StationLevel? {
        let k = min(1.5, focal / Self.focal)
        func isPast(_ border: Double, _ was: Bool?) -> Bool {
            away > border * (was.map { $0 ? 0.93 : 1.07 } ?? 1)
        }
        if isPast(reach.none * k, now.map { _ in false }) { return nil }
        if isPast(reach.far * k * tight, now.map { $0 == .far }) { return .far }
        return isPast(reach.middle * k * tight, now.map { $0 != .near }) ? .middle : .near
    }

    static func tight(_ pieces: [(away: Double, triangles: SIMD3<Int32>)], focal: Double, most: Int = most,
                      now: Double) -> Double
    {
        func sum(_ t: Double) -> Int {
            var n = 0
            for p in pieces {
                if let l = level(away: p.away, focal: focal, tight: t, now: nil) { n += Int(p.triangles[l.rawValue]) }
            }
            return n
        }
        var t = now
        while t > 0.05, sum(t) > most { t *= 0.85 }
        while t < 1, sum(min(1, t / 0.85)) < most * 4 / 5 { t = min(1, t / 0.85) }
        return t
    }
}

/// A piece on its way from one level to another: the new one comes in as the old one goes, in patterns that fit together.
nonisolated struct StationFade: Sendable, Equatable {
    static let takes = 0.25
    private(set) var level: StationLevel?, before: StationLevel?
    private var began = -Double.infinity

    /// - Returns: whether it is there or on its way; a change under way is finished first
    /// There from now on, without a change to be seen.
    init(at l: StationLevel? = nil) {
        level = l
    }

    @discardableResult mutating func go(to l: StationLevel?, at now: Double) -> Bool {
        guard l != level, !isMoving(now) else { return l == level }
        (before, level, began) = (level, l, now)
        return true
    }
    func isMoving(_ now: Double) -> Bool {
        now - began < Self.takes
    }
    func share(_ now: Double) -> Double {
        min(1, max(0, (now - began) / Self.takes))
    }
}
