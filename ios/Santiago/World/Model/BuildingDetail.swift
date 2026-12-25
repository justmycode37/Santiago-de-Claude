import Foundation

/// How finely a cell's buildings are drawn.
nonisolated enum BuildingLevel: Int, CaseIterable, Sendable { case near, middle, far, block }

/// Which level a cell gets, for the picture to look the same and the triangles to stay within their share.
nonisolated enum BuildingDetail {
    /// What the coarser levels make one, metres (as `BuildingMesh` has them), and the points on the screen that may be off.
    static let grids = [1.2, 3.5, 6.5], off = [1.45, 1.8, 2.3]

    /// From how far away on each coarser level does, metres. `tight`: 1, or less where there are too many triangles.
    static func reach(focal: Double, tight: Double) -> (middle: Double, far: Double, block: Double) {
        func at(_ i: Int) -> Double { grids[i] * focal / off[i] * tight }
        return (at(0), at(1), at(2))
    }

    /// - Parameter now: the level it has: another one only when it is clearly due, or the two would take turns at the border
    static func level(away: Double, focal: Double, tight: Double, now: BuildingLevel?) -> BuildingLevel {
        let r = reach(focal: focal, tight: tight)
        func isPast(_ border: Double, _ was: Bool?) -> Bool { away > border * (was.map { $0 ? 0.92 : 1.08 } ?? 1) }
        if isPast(r.block, now.map { $0 == .block }) { return .block }
        if isPast(r.far, now.map { $0.rawValue >= 2 }) { return .far }
        return isPast(r.middle, now.map { $0 != .near }) ? .middle : .near
    }

    /// How far away cells are drawn for them to be `most` at most, metres; infinite when all may be.
    /// - Parameter now: what it was: it goes out again only when there is clearly room
    static func within(_ away: [Double], most: Int, now: Double) -> Double {
        var copy = away
        return within(&copy, most: most, now: now)
    }

    /// Zero-allocation in-place overload for per-frame `BuildingPart.choose`.
    static func within(_ away: inout [Double], most: Int, now: Double) -> Double {
        var there = 0
        for a in away where a <= now { there += 1 }
        if there <= most, now == .infinity || there > most * 3 / 4 { return now }
        guard away.count > most else { return .infinity }
        guard most > 0 else { return 0 }
        away.sort()
        return away[most - 1]
    }

    /// How much sooner the coarser levels have to come for the cells in view to stay within `most` triangles.
    /// - Parameters:
    ///   - cells: how far away each is, and its triangles at each level
    ///   - now: what it was: it opens up again only when there is clearly room
    static func tight(_ cells: [(away: Double, triangles: SIMD4<Int32>)], focal: Double, most: Int, now: Double) -> Double {
        func sum(_ t: Double) -> Int { cells.reduce(0) { $0 + Int($1.triangles[level(away: $1.away, focal: focal, tight: t, now: nil).rawValue]) } }
        var t = now
        while t > 0.05, sum(t) > most { t *= 0.85 }
        while t < 1, sum(min(1, t / 0.85)) < most * 4 / 5 { t = min(1, t / 0.85) }
        return t
    }
}

/// What is seen of a cell while its level changes: the new one comes in as the old one goes, in a pattern of pixels that
/// fits together, so there is neither a jump nor a hole.
nonisolated struct BuildingFade: Sendable, Equatable {
    static let takes = 0.25
    private(set) var level: BuildingLevel?, before: BuildingLevel?
    private var began = -Double.infinity

    /// There at once, without coming in; nil: not there.
    init(at level: BuildingLevel? = nil) { self.level = level }

    /// - Returns: whether it is on its way there; a change under way is finished first
    @discardableResult mutating func go(to l: BuildingLevel?, at now: Double) -> Bool {
        guard l != level, !isMoving(now) else { return l == level }
        (before, level, began) = (level, l, now)
        return true
    }

    func isMoving(_ now: Double) -> Bool { now - began < Self.takes }
    /// The share of the pixels that shows the new level, 0…1.
    func share(_ now: Double) -> Double { min(1, max(0, (now - began) / Self.takes)) }
    /// How the new level is drawn: the share of its pixels, and how much of its height it lacks. Houses that were not there grow out of their plans on the
    /// ground, unless the traveller wants less motion.
    func coming(_ now: Double, isCalm: Bool) -> (shown: Double, low: Double) {
        guard isMoving(now) else { return (1, 0) }
        let t = share(now)
        return before == nil && !isCalm ? (1, (1 - t) * (1 - t)) : (t, 0)
    }
    /// Neither there nor going.
    func isGone(_ now: Double) -> Bool { level == nil && !isMoving(now) }
}
