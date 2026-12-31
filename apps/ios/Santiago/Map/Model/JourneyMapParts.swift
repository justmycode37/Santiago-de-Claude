import CoreLocation
import Foundation

/// The chosen journey as the map gets it: its parts for the engine, which chooses what of them is seen and how, on the flat map and in the world in 3D
/// (`TransitLines`), and the way of each, measured, for how far the traveller is on it.
nonisolated struct JourneyMapParts: Sendable {
    struct Line: Sendable, Equatable, Identifiable {
        enum Kind: String, Sendable { case ride, walk }
        /// The same while the traveller goes along it.
        var id: String
        var kind: Kind
        var step: Int
        /// Which of the `legs` it is the way of.
        var leg = 0
        var coordinates: [CLLocationCoordinate2D]
        /// Of a walk: the station level at each of its points, those on the stairs in shares; none: not known.
        var levels: [Double] = []
        /// Of a walk: from which to which point it goes through underpasses.
        var underpasses: [Range<Int>] = []
        /// How many kilometres into its step it starts, and its length measured.
        var from = 0.0
        var measure = Measure([])
        /// What a ride goes with: its tunnels are those of its rails.
        var mode: LineMode?
        /// It hangs on a cableway's rope.
        var isOnRope = false
        /// What drives there, for the heights of its way; nil: it lies on the land, on water or on a rope.
        var ride: Kante_V1_Mode? {
            guard kind == .ride, !isOnRope else { return nil }
            return switch mode {
            case .train: .rail
            case .tram: .tram
            case .bus: .bus
            case .cable: .funicular
            case .boat, nil: nil
            }
        }
        var way: WorldWay {
            if isOnRope { return .rope }
            return switch mode {
            case .train, .tram, .cable: .rail
            case .bus: .road
            case .boat, nil: .path
            }
        }

        /// Whether the piece after one of its points is below the ground.
        func isUnder(at i: Int) -> Bool {
            levels.indices.contains(i + 1) && min(levels[i], levels[i + 1]) < 0 || underpasses
                .contains { $0.contains(i) }
        }

        static func == (a: Line, b: Line) -> Bool {
            a.id == b.id && a.kind == b.kind && a.step == b.step
                && a.coordinates.count == b.coordinates.count
        }
    }

    var lines: [Line] = []
    var legs: [TransitLeg] = []

    /// A walk that goes another way than planned: from another platform, by the station's own way that came later, or from where the traveller is.
    struct Moved: Sendable, Equatable {
        var line: [CLLocationCoordinate2D]
        /// So many of its points are the way they had gone before they left it.
        var behind = 0
        var pastLevels: [Double] = []
        /// The walk of what comes after them, with its levels, stairs and roofs; nil: only its line is known.
        var walk: Kante_V1_Walk?

        static func == (a: Self, b: Self) -> Bool {
            a.behind == b.behind && a.pastLevels == b.pastLevels && a.line.count == b.line.count && zip(a.line, b.line)
                .allSatisfy { $0.isSame(as: $1) } && a.walk.map(\.timeless) == b.walk.map(\.timeless)
        }
    }

    /// Where the traveller is on the journey.
    struct Progress: Sendable, Equatable { var step: Int; var km: Double }

    /// - Parameter rerouted: walks that go another way than planned, by step
    init(_ journey: Journey, rerouted: [Int: Moved] = [:]) {
        var ways = Ways()
        self.init(journey, rerouted: rerouted, ways: &ways)
    }

    /// - Parameters:
    ///   - fromTraveller: the walks that start where the traveller was
    ///   - ways: those read already
    init(
        _ journey: Journey,
        rerouted: [Int: Moved],
        fromTraveller: Set<Int> = [],
        ways: inout Ways
    ) {
        for (i, part) in journey.parts.enumerated() {
            switch part {
            case .ride(let r):
                let way = ways.ride(r, step: i)
                legs.append(TransitLeg(r, step: i, way: way.coordinates, bores: way.levels, isLed: ways.isLed(step: i)))
                add(way, .ride, step: i, from: 0, r.line.mode, isOnRope: r.mode == .cableway)
            case .walk(let w):
                if let now = rerouted[i], now.line.count > 1 { walk(now, step: i) } else { walk(
                    w,
                    step: i,
                    way: ways.walk(w, step: i)
                ) }
                if fromTraveller.contains(i), let n = legs.firstIndex(where: { $0.step == i }) {
                    legs[n].detached = true
                }
            }
        }
    }

    // MARK: - What it is made of

    /// Adds the way of the leg told last, which starts `from` kilometres into its step.
    private mutating func add(
        _ way: Way,
        _ kind: Line.Kind,
        step: Int,
        from: Double,
        _ mode: LineMode? = nil,
        isOnRope: Bool = false,
        levels: [Double] = [],
        underpasses: [Range<Int>] = []
    ) {
        guard way.coordinates.count > 1 else { return }
        lines.append(Line(
            id: "\(step).\(lines.count { $0.step == step })",
            kind: kind,
            step: step,
            leg: legs.count - 1,
            coordinates: way.coordinates,
            levels: levels,
            underpasses: underpasses,
            from: from,
            measure: way.measure,
            mode: mode,
            isOnRope: isOnRope
        ))
    }

    init() {}

    private mutating func walk(_ now: Moved, step i: Int) {
        guard let w = now.walk,
              now.line.count - now.behind > 1
        else {
            legs.append(TransitLeg(step: i, path: now.line))
            add(Way(now.line), .walk, step: i, from: 0)
            return
        }
        // (up to where the new way begins)
        let gone = Way(Array(now.line[...now.behind]))
        if now.behind > 0 {
            let floors = now.pastLevels.count == now.behind ? now.pastLevels + [now.pastLevels.last ?? 0] : []
            legs.append(TransitLeg(step: i, path: gone.coordinates, floors: floors))
            add(gone, .walk, step: i, from: 0, levels: floors)
        }
        walk(w, step: i, way: Way(Array(now.line[now.behind...])), from: gone.measure.cum.last ?? 0, isMoved: true)
    }

    /// - Parameters:
    ///   - way: that of the walk, as the engine has it
    ///   - start: how far into its step it begins, km
    ///   - isMoved: that way is not the walk's own
    mutating func walk(
        _ w: Kante_V1_Walk,
        step i: Int,
        way: Way,
        from start: Double = 0,
        isMoved: Bool = false
    ) {
        let path = way.coordinates
        guard path.count > 1 else {
            let ends = [w.from.pos.coordinate, w.to.pos.coordinate].filter { !$0.isZeroCoordinate }
            legs.append(TransitLeg(w, step: i, way: ends, floors: []))
            add(Way(ends), .walk, step: i, from: start)
            return
        }
        let floors = Self.levels(w, way.measure.cum)
        legs.append(TransitLeg(w, step: i, way: path, floors: floors, isMoved: isMoved))
        let underpasses = w.covered.filter { $0.kind == .underpass && $0.to > $0.from }
            .map { Int($0.from) ..< Int($0.to) }
        add(way, .walk, step: i, from: start, levels: floors, underpasses: underpasses)
    }

    /// The level at each point of a walk: on stairs, by how far along them it is.
    private static func levels(_ w: Kante_V1_Walk, _ cum: [Double]) -> [Double] {
        guard w.levels.contains(where: { $0.hasLevel && $0.level != 0 }) || w.steps
            .contains(where: { $0.hasToLevel && $0.toLevel != 0 }) else { return [] }
        var last = 0.0
        var out = cum.indices
            .map { j in if j < w.levels.count, w.levels[j].hasLevel { last = Double(w.levels[j].level) }; return last }
        for s in w.steps
            where s.hasLevel && s.hasToLevel && s.level != s.toLevel && s.from <= s.to && Int(s.to) < out.count
        {
            let a = Int(s.from), b = Int(s.to), long = cum[b] - cum[a]
            for j in a ...
                b
            {
                out[j] = Double(s.level) + Double(s.toLevel - s.level) *
                    (j == b ? 1 : long > 0 ? (cum[j] - cum[a]) / long : 0)
            }
        }
        return out
    }

    // MARK: - Rules

    /// Which share of a line (0…1) its first `km` are on the map.
    static func share(of c: [CLLocationCoordinate2D], atKm km: Double) -> Double {
        Measure(c).share(atKm: km)
    }

    /// A line's length up to each of its points: in kilometres, and on the map, where a kilometre is longer the further north it is: over a whole
    /// ride that makes a few hundred metres.
    struct Measure: Sendable {
        private(set) var cum = [0.0]
        private var lengths = [0.0]

        /// - Parameter cum: how far along each point is, where that is measured as another way (`LiveLine`)
        init(_ c: [CLLocationCoordinate2D], cum own: [Double]? = nil) {
            guard c.count > 1 else { return }
            cum = own ?? LiveGeo.cumKm(c)
            lengths.reserveCapacity(c.count)
            var y = MapFit.mercatorY(c[0].latitude)
            for (a, b) in zip(c, c.dropFirst()) {
                let next = MapFit.mercatorY(b.latitude)
                lengths.append(lengths[lengths.count - 1] + hypot((b.longitude - a.longitude) / 360, next - y))
                y = next
            }
        }

        /// Which share of it lies before one of its points.
        func share(at i: Int) -> Double {
            lengths[min(i, lengths.count - 1)] / max(lengths[lengths.count - 1], 1e-15)
        }
        /// Which share of the line (0…1) its first `km` are on the map.
        func share(atKm km: Double) -> Double {
            guard km > 0, let all = cum.last, all > 0 else { return 0 }
            guard km < all else { return 1 }
            let j = LiveGeo.segAt(cum, km), part = (km - cum[j - 1]) / max(cum[j] - cum[j - 1], 1e-12)
            return (lengths[j - 1] + (lengths[j] - lengths[j - 1]) * part) / max(lengths[lengths.count - 1], 1e-15)
        }
    }

    /// Points in a row, measured.
    struct Way: Sendable {
        var coordinates: [CLLocationCoordinate2D]
        var measure: Measure
        /// As the line's it was laid on.
        var levels: [Int]?
        init(_ c: [CLLocationCoordinate2D]) {
            (coordinates, measure) = (c, Measure(c))
        }
        init(_ l: LiveLine) {
            (coordinates, measure, levels) = (l.points, Measure(l.points, cum: l.cum), l.levels)
        }
    }

    /// The ways of a journey's rides and walks as they were read from what the engine sent: read again only where that is another one. (The journey
    /// itself is another one every half a minute, with its live times.)
    struct Ways: Sendable {
        private var rides: [Int: (legs: [Kante_V1_RideLeg], way: Way)] = [:], walks: [Int: (
            geometry: String,
            way: Way
        )] = [:]
        /// How many have been read.
        private(set) var reads = 0
        /// The rides that were read and not looked for on the tracks since.
        private(set) var fresh: Set<Int> = []
        mutating func settle() {
            fresh = []
        }

        mutating func ride(_ r: JourneyRide, step: Int) -> Way {
            if let hit = rides[step], Self.isSame(hit.legs, r.legs) { return hit.way }
            reads += 1
            let way = Way(JourneyGeometry.ridePath(r))
            rides[step] = (r.legs, way)
            led.remove(step)
            fresh.insert(step)
            return way
        }
        /// Those that are led.
        private var led: Set<Int> = []
        func isLed(step: Int) -> Bool {
            led.contains(step)
        }
        /// A train's as it is led over the points to its platforms (`TrackWays`); nil: the engine's again. False: it was that already.
        mutating func lay(_ line: LiveLine?, _ r: JourneyRide, step: Int) -> Bool {
            fresh.remove(step)
            guard line != nil || led.contains(step) else { return false }
            if line == nil { led.remove(step) } else { led.insert(step) }
            rides[step] = (r.legs, line.map(Way.init) ?? Way(JourneyGeometry.ridePath(r)))
            return true
        }
        /// (their times are others with every answer; one without a way goes straight through its stops)
        static func isSame(_ a: [Kante_V1_RideLeg], _ b: [Kante_V1_RideLeg]) -> Bool {
            a.count == b.count && zip(a, b)
                .allSatisfy {
                    $0.path == $1.path && $0.geometry == $1
                        .geometry && !($0.path.isEmpty && $0.geometry.isEmpty) || $0 == $1
                }
        }
        mutating func walk(_ w: Kante_V1_Walk, step: Int) -> Way {
            if let hit = walks[step], hit.geometry == w.geometry { return hit.way }
            reads += 1
            let way = Way(Polyline.decode(w.geometry))
            walks[step] = (w.geometry, way)
            return way
        }
    }
}
