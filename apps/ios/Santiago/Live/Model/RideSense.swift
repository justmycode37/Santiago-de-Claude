import CoreLocation
import Foundation

/// Whether they go as fast as a vehicle, told from fixes however rough: only then it is worth asking for better ones (`LocationNeed.vehicle`), and for a while after, as a train stands at a stop for some minutes.
nonisolated struct RideSense: Sendable {
    private var fixes: [LiveFix] = []
    private var wentAt = -Double.infinity
    /// So fast nobody walks or runs (m/s), looked at over so many seconds; it is over after so many without that.
    private static let fast = 6.0, within = 15.0 ... 180.0, restS = 240.0

    mutating func take(_ f: LiveFix) {
        let t = f.time / 1000
        // (the app has gone on at another time)
        if let z = fixes.last, f.time < z.time - 60_000 { self = RideSense() }
        fixes = fixes.filter { t - $0.time / 1000 < Self.within.upperBound } + [f]
        // (two rough ones may be far from each other though nobody moved: what counts is what is beyond their errors)
        if fixes.contains(where: { a in
            let s = t - a.time / 1000
            return Self.within.contains(s) && LiveGeo
                .distM(a.coordinate, f.coordinate) - 1.5 * (a.accuracy + f.accuracy) > Self
                .fast * s
        }) { wentAt = t }
    }

    /// - Parameter isRiding: the tracker has them in a vehicle, or sees them go
    mutating func wants(isRiding: Bool, at t: Double) -> Bool {
        if isRiding { wentAt = max(wentAt, t) }
        return t - wentAt < Self.restS
    }
}
