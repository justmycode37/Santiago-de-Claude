import Foundation

/// A stretch of a run or trail skied or ridden, from one fix to a later one.
nonisolated struct SportStretch: Hashable, Sendable {
    enum Direction: String, Sendable { case down, flat, up }
    var direction = Direction.down
    /// `SkiGrade` or S0…S5.
    var grade: Int
    var seconds: Double
    var metres: Double
    /// Metres risen (bikes).
    var rise = 0.0
    /// The top speed so far on it (km/h).
    var top = 0.0
}

/// Measures your speed from the phone's fixes: which run or trail each is on, and how far along it you came since the last one
/// (src/extensions/sport-core.ts `stepTracker`, and `trackFix` of both add-ons). Nothing but the sums is kept.
nonisolated struct SportTracker: Sendable {
    /// Fixes less accurate than this are left out (m).
    static let maxAccuracy = 25.0
    /// Slower than this is standing still (km/h).
    static let minKmh = 3.0
    /// Standing still is waited out this long before the stretch ends (s); a crawl within the fixes' error, longer.
    static let holdS = 5.0, holdErrorS = 60.0
    /// A longer gap between two fixes is not measured (s).
    static let maxGapS = 20.0
    /// The top speed is the average over this long (s).
    static let topWindowS = 5.0
    /// The most a rider climbs in an hour (m), and the slope under which a trail is flat.
    static let maxClimb = 1800.0, flatSlope = 0.03

    struct Spot: Sendable {
        var time: Double
        var point: SportPoint
        var accuracy: Double
        /// The run or trail it is on; nil: on none.
        var way: Int?
        var along: Double
        var height: Double
        /// Metres gone up to here, straight from fix to fix.
        var gone: Double
    }

    enum Counted { case hold, none, stretch(SportStretch) }

    let sport: Sport
    private var area: SportArea?
    private var last: Spot?
    /// Where the stretch being held began.
    private var base: Spot?
    private var window: [(time: Double, along: Double)] = []
    private var jump: (time: Double, point: SportPoint)?

    init(_ sport: Sport) { self.sport = sport }

    /// The next fix, on this area's runs or trails: the stretch that ends at it, if one does.
    mutating func step(_ area: SportArea, _ fix: LiveFix, simulated: Bool = false) -> SportStretch? {
        guard !simulated, fix.accuracy <= Self.maxAccuracy else { return nil }
        let p = SportPoint(fix.coordinate)
        let before = self.area === area ? last : nil
        let dt = before.map { (fix.time - $0.time) / 1000 } ?? .infinity
        guard dt > 0 else { return nil }
        let moved = before.map { SportGeo.distM($0.point, p) } ?? 0
        let anew: Bool
        switch check(p, fix.time, dt, moved) {
        case .drop: return nil
        case .anew: anew = true
        case .ok: anew = false
        }
        let at = place(area, p), from = base ?? before
        let spot = Spot(time: fix.time, point: p, accuracy: fix.accuracy, way: anew ? nil : at.way, along: at.along, height: at.height, gone: (last?.gone ?? 0) + moved)
        self.area = area
        last = spot
        base = nil
        var counted = Counted.none
        if !anew, before != nil, dt <= Self.maxGapS, let from, let way = spot.way, from.way == way {
            counted = sport == .ski ? countSki(area.ways[way], from, spot) : countBike(area.ways[way], from, spot, speed: fix.speed)
        }
        switch counted {
        case .hold:
            base = from
            return nil
        case .none:
            window = [(fix.time, spot.along)]
            return nil
        case .stretch(var x):
            x.top = topSpeed(fix, spot.along, average: x.metres / x.seconds * 3.6)
            return x
        }
    }

    // MARK: Fixes that jump

    private enum Jump { case ok, drop, anew }

    /// A fix too far from the last one is an error, unless the next one is beside it: then the last one was.
    private mutating func check(_ p: SportPoint, _ time: Double, _ dt: Double, _ moved: Double) -> Jump {
        guard dt <= Self.maxGapS, moved / dt * 3.6 > sport.maxKmh else {
            jump = nil
            return .ok
        }
        let j = jump
        jump = (time, p)
        guard let j, moved - sport.maxKmh / 3.6 * dt >= sport.snapM else { return .drop }
        let jdt = (time - j.time) / 1000
        guard jdt > 0, jdt <= Self.maxGapS, SportGeo.distM(j.point, p) / jdt * 3.6 <= sport.maxKmh else { return .drop }
        jump = nil
        return .anew
    }

    // MARK: Which run or trail

    private func place(_ area: SportArea, _ p: SportPoint) -> (way: Int?, along: Double, height: Double) {
        switch sport {
        case .ski:
            // Runs of a known difficulty, skied one way; not one under a cabin nearer to you.
            guard let best = SportGeo.nearestWay(area.ways, p, within: sport.snapM, skip: { $0.grade == nil || $0.twoWay }) else { return (nil, 0, 0) }
            let inCabin = area.lifts.contains { $0.ridesDown && SportGeo.beside($0.path, p).d < best.at.d }
            return (inCabin ? nil : best.way, best.at.along, 0)
        case .mtb:
            guard let best = SportGeo.nearestWay(area.ways, p, within: sport.snapM),
                  !area.lifts.contains(where: { SportGeo.beside($0.path, p).d < best.at.d }) else { return (nil, 0, 0) }
            let z = BikeRouter.profile(area.ways[best.way]), i = best.at.i
            return (best.way, best.at.along, z[i - 1] + (z[i] - z[i - 1]) * best.at.t)
        }
    }

    private func countSki(_ run: SportWay, _ from: Spot, _ to: Spot) -> Counted {
        let s = (to.time - from.time) / 1000, m = to.along - from.along, kmh = m / s * 3.6
        if kmh < Self.minKmh, m > -sport.snapM, s < Self.holdS { return .hold }
        guard let grade = run.grade, kmh >= Self.minKmh, kmh <= sport.maxKmh, m <= SportGeo.distM(from.point, to.point) * 1.3 + 5 else { return .none }
        return .stretch(SportStretch(grade: grade, seconds: s, metres: m))
    }

    private func countBike(_ trail: SportWay, _ from: Spot, _ to: Spot, speed: Double?) -> Counted {
        if speed == 0 { return .none }
        let s = (to.time - from.time) / 1000, forward = to.along - from.along, m = abs(forward), kmh = m / s * 3.6
        let inError = m <= from.accuracy + to.accuracy, slow = inError || kmh < Self.minKmh
        if slow, s < (inError ? Self.holdErrorS : Self.holdS), trail.twoWay || forward > -sport.snapM { return .hold }
        if slow || kmh > sport.maxKmh || (!trail.twoWay && forward < 0) || m > (to.gone - from.gone) * 1.3 + 5 { return .none }
        let rise = to.height - from.height, slope = rise / m, d = BikeRouter.grade(trail)
        if slope > 0, slope > BikeRouter.steepest[d] || rise / s * 3600 > Self.maxClimb { return .none }
        let direction: SportStretch.Direction = slope < -Self.flatSlope ? .down : slope > Self.flatSlope ? .up : .flat
        return .stretch(SportStretch(direction: direction, grade: d, seconds: s, metres: m, rise: rise))
    }

    // MARK: Top speed

    /// The phone's own speed where it is plausible, else the average over the last five seconds.
    private mutating func topSpeed(_ fix: LiveFix, _ along: Double, average: Double) -> Double {
        window.append((fix.time, along))
        if let from = window.dropLast().lastIndex(where: { fix.time - $0.time >= Self.topWindowS * 1000 }) {
            window.removeFirst(from)
        }
        if let phone = fix.speed.map({ $0 * 3.6 }), phone.isFinite, phone > 0, phone <= min(sport.maxKmh, max(1.5 * average, average + 15)) { return phone }
        guard let w = window.first, fix.time - w.time >= Self.topWindowS * 1000 else { return 0 }
        let m = along - w.along
        return (sport == .mtb ? abs(m) : m) / (fix.time - w.time) * 3600
    }
}

nonisolated extension Sport {
    /// A fix this near a run or trail is on it (m).
    var snapM: Double { self == .ski ? 40 : 25 }
    /// Faster than this is an error (km/h).
    var maxKmh: Double { self == .ski ? 120 : 80 }
}
