import CoreLocation
import Foundation

// "Walk uphill", "Walk downhill" at the start of a walk (`hillStart` of apps/web/src/walk-start.ts, `walkingGrade` of apps/web/src/app/tracking.ts): said only where the land on both sides of them, and the
// streets there, leave no doubt. That is seldom, one steep start in ten; measured on 720 starts in four towns it was never wrong (docs/live.md).

nonisolated extension WalkCues {
    enum Hill: Sendable, Equatable {
        case up, down
        var text: String { self == .up ? String(localized: "Walk uphill") : String(localized: "Walk downhill") }
    }

    /// A piece of a street; `isSeparated`: on a bridge, in a tunnel or a stairway, which the land's height says nothing about.
    struct Street: Sendable { var a: CLLocationCoordinate2D, b: CLLocationCoordinate2D, isSeparated: Bool }

    /// Streets further from the start do not count, metres.
    private static let hillReach = 73.0
    /// Some places along what is looked at, from behind them to its end: is the land known there?
    static func hillPoints(_ w: WalkParts) -> [CLLocationCoordinate2D] {
        guard let point = start(w, atLeast: 65) else { return [] }
        let origin = point(0), back = (LiveGeo.bearing(origin, point(30)) + 180) * LiveGeo.rad
        return [LiveGeo.offset(origin, east: 18 * sin(back), north: 18 * cos(back))] + [0, 15, 30, 48, 65].map(point)
    }

    /// Whether it may be said of this walk at all, `at` being where they stand: at its start, on a mapped way at street level.
    static func mayTellHill(_ w: WalkParts, at fix: LiveFix?, now: Double) -> Bool {
        guard let fix, fix.accuracy > 0, fix.accuracy <= 15, now - fix.time <= 20_000, let origin = w.coordinates.first,
              LiveGeo.distM(
                  fix.coordinate,
                  origin
              ) <= 15 else { return false }
        let f = w.facts
        return !f.approximate && f.stairsUp == 0 && f.stairsDown == 0 && f.lifts == 0 && f.escalators == 0 && w.covered
            .isEmpty && w.floors.isEmpty && start(
                w,
                atLeast: 65
            ) != nil
    }

    /// - Parameters:
    ///   - height: metres above the sea; nil where it is not known: then nothing is said
    ///   - streets: those near the start (only asked for if the land says something)
    static func hill(_ w: WalkParts, height: (CLLocationCoordinate2D) -> Double?, streets: () -> [Street]) -> Hill? {
        guard let point = start(w, atLeast: 65) else { return nil }
        let origin = point(0), course = LiveGeo.bearing(origin, point(30)), east = sin(course * LiveGeo.rad),
            north = cos(course * LiveGeo.rad)
        func along(_ m: Double) -> CLLocationCoordinate2D {
            m < 0 ? LiveGeo.offset(
                origin,
                east: m * east,
                north: m * north
            ) : point(m)
        }
        for m in stride(from: 0.0, to: 30, by: 5) {
            let a = point(m), b = point(m + 10)
            if LiveGeo.distM(a, b) < 8 || LiveGeo.turn(LiveGeo.bearing(a, b), course) > 30 { return nil }
        }
        guard let first = height(origin), let later = height(point(30)), first != later else { return nil }
        let sign = later > first ? 1.0 : -1
        // (from 15 m behind them to 15 m on, in the middle and 3 m to each side)
        for m in stride(from: -15.0, through: 15, by: 5) {
            for side in [0.0, -3, 3] {
                func at(_ d: Double) -> Double? {
                    height(LiveGeo.offset(
                        along(m + d),
                        east: side * north,
                        north: -side * east
                    ))
                }
                guard let h = at(0), let near = at(17), let far = at(30), let on = at(50), sign * (far - h) >= 2.4,
                      sign * (near - h) >= 0.68, sign * (on - h) >= 1.5 else { return nil }
            }
        }
        let checks = (0 ... 10).map { along(Double($0) * 5 - 15) }
        var covered = Set<Int>()
        for s in streets() {
            let d = LiveGeo.project(origin, onSegment: s.a, s.b).d
            if d > hillReach { continue }
            let angle = LiveGeo.turn(course, LiveGeo.bearing(s.a, s.b)), isAligned = min(angle, 180 - angle) <= 30
            if d <= 20, s.isSeparated || !isAligned { return nil }
            guard isAligned || s.isSeparated else { continue }
            for (i, p) in checks.enumerated() where LiveGeo.project(p, onSegment: s.a, s.b).d <= 7 {
                if s.isSeparated { return nil }
                covered.insert(i)
            }
        }
        return covered.count == checks.count ? (sign > 0 ? .up : .down) : nil
    }
}
