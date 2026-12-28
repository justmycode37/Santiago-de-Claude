import CoreLocation
import Foundation
import simd

/// On what the traveller stands in the world in 3D: a place on the map alone does not say whether they are on a bridge or under it. All there is at that place counts, and what is known of them: whether
/// their journey rides or walks here, which way and how fast they go, how high the iPhone says they are, and how high they were just before; nobody is thirty metres higher within a step.
nonisolated struct Footing: Sendable {
    enum On: Sendable { case land, deck, rails, floor, ride }
    /// Something one can stand on. `at`: the nearest place of it, for a fix may lie some metres beside a bridge.
    struct Place: Sendable { var on: On, way = WorldWay.path, sea: Double, at: CLLocationCoordinate2D }
    /// What the journey has them do here.
    enum Goes: Sendable, Equatable { case rides(WorldWay), walks(under: Bool) }
    struct Fix: Sendable {
        var at: CLLocationCoordinate2D, time: Double, accuracy = 10.0
        /// Metres above the sea, and how far that may be off; nil: not known. Metres a second.
        var altitude: Double?, vertical: Double?, speed: Double?
        /// Degrees from north.
        var course: Double?
        var goes: Goes?
    }

    /// What they stand on.
    private(set) var on: Place?
    /// All they may stand on, each with how much speaks against it.
    private var guesses: [(place: Place, cost: Double)] = [], last: Fix?

    /// Seconds in which half of what spoke for something is forgotten, and how much more has to speak for another one for it to be that: it never goes to and fro between two.
    private static let half = 14.0, sure = 1.0
    /// Faster than anybody runs, metres a second.
    private static let fast = 7.0
    /// Metres under a bridge from which on somebody walks there, and what then speaks against being on it.
    private static let headroom = 4.0, onTop = 1.2
    /// After so many seconds or metres without a word it begins anew.
    private static let gap = (seconds: 60.0, metres: 1500.0)

    mutating func leave() {
        self = Footing()
    }

    /// - Parameter places: all there is to stand on at the fix
    @discardableResult mutating func take(_ f: Fix, _ places: [Place]) -> Place? {
        guard !places.isEmpty else { return on }
        let moved = last.map { LiveGeo.distM($0.at, f.at) } ?? 0
        if let l = last, f.time - l.time > Self.gap.seconds || f.time < l.time || moved > Self.gap.metres { leave() }
        let kept = pow(0.5, max(0.2, f.time - (last?.time ?? f.time)) / Self.half), was = guesses
        // (on foot stairs may lead up; whatever drives climbs slowly)
        let climbs = 3 + moved * ((f.speed ?? 0) > Self.fast ? 0.08 : 0.4)
        func leap(_ a: Place, _ b: Place) -> Double {
            min(5, max(0, abs(a.sea - b.sea) - climbs) / 2)
        }
        guesses = places.map { p in
            var now = Self.against(p, f)
            // (somebody on foot, and nothing says how they came here: under a high bridge there is room for them, and more ways lead by there than over it; over a brook there is none)
            if was.isEmpty, f.goes == nil, (f.speed ?? 0) <= Self.fast, p.on == .deck, p.way != .rail,
               let low = places.first(where: { $0.on == .land })?.sea, p.sea - low > Self.headroom { now += Self.onTop }
            guard !was.isEmpty else { return (p, now) }
            return (p, was.reduce(.infinity) { min($0, $1.cost * kept + leap($1.place, p)) } + now * (1 - kept))
        }
        let least = guesses.reduce(.infinity) { min($0, $1.cost) }
        for i in guesses.indices { guesses[i].cost -= least }
        last = f
        // What they stood on goes on here, unless it is by now rather something else.
        let same = on
            .flatMap { o in
                guesses.filter { $0.place.on == o.on && $0.place.way == o.way && leap(o, $0.place) == 0 }
                    .min { abs($0.place.sea - o.sea) < abs($1.place.sea - o.sea) }
            }
        on = same.flatMap { $0.cost <= Self.sure ? $0.place : nil } ?? guesses.min { $0.cost < $1.cost }?.place
        return on
    }

    /// How much speaks against standing on something: 1 or less is little, 5 nearly rules it out.
    static func against(_ p: Place, _ f: Fix) -> Double {
        let isFast = (f.speed ?? 0) > fast
        var c = switch (f.goes, p.on) {
        case (.rides, .ride): 0.0
        case (.rides, .land): 3.0
        case (.rides(let way), _): way == p.way ? 1.0 : 4.0
        case (.walks, .ride): 5.0
        case (.walks, .land): 0.8
        case (.walks, .deck): p.way == .rail ? 4.0 : p.way == .road ? 0.2 : 0.0
        case (.walks(let under), .floor): p.way == .rail ? 5.0 : under ? 0.0 : 1.5
        case (.walks, .rails): 2.0
        // (nobody knows what they do: whoever is fast is in something, and all others are on foot)
        case (nil, .ride): 1.0
        case (nil, .land): isFast ? 1.5 : 0.7
        case (nil, .deck): switch p
            .way { case .rail, .rope: isFast ? 0.0 : 3; case .road: isFast ? 0.0 : 0.3; case .path: isFast ? 2.0 : 0 }
        case (nil, .floor): isFast && p.way != .path || !isFast && p.way == .path ? 0.8 : 3.0
        case (nil, .rails): isFast ? 0.0 : 2.0
        }
        let off = LiveGeo.distM(p.at, f.at) / max(5, f.accuracy)
        c += off * off / 2
        // (a height that is only guessed says nothing)
        if let sea = f.altitude, let v = f.vertical, v > 0, v < 16 { let d = (sea - p.sea) / (max(3, v) + 3); c += min(
            8,
            d * d / 2
        ) }
        return c
    }

    /// The same thing at another place, as the dot glides on: of all there is there what goes on at the height it had.
    static func same(_ p: Place, among there: [Place]) -> Place? {
        there.filter { $0.on == p.on && $0.way == p.way && abs($0.sea - p.sea) < 4 }
            .min { abs($0.sea - p.sea) < abs($1.sea - p.sea) }
    }
}

/// A height that follows what it is told in each frame, and goes over softly where that is another at once: from the ground onto a bridge, or as finer land comes.
nonisolated struct SteadyHeight: Sendable {
    private var sea: Double?, off = 0.0, since = -Double.infinity
    static let takes = 0.5
    /// Metres from one frame to the next that are no slope any more.
    static let leap = 1.0

    /// - Parameter isCalm: Reduce Motion: it is there at once
    mutating func set(_ new: Double?, isCalm: Bool = false, now: Double) -> Double? {
        guard let new else { return seen(now) }
        if let was = sea,
           !isCalm { if abs(new - was) > Self.leap { (off, since) = (seen(now)! - new, now) } } else { off = 0 }
        sea = new
        return seen(now)
    }
    func seen(_ now: Double) -> Double? {
        let t = min(1, max(0, (now - since) / Self.takes))
        return sea.map { $0 + off * (1 - t * t * (3 - 2 * t)) }
    }
    func isMoving(_ now: Double) -> Bool {
        off != 0 && now - since < Self.takes
    }
}
