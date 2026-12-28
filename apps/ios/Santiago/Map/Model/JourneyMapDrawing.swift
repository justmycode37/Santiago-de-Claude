import CoreLocation
import Foundation

/// The journey on the map from one look to the next. A followed journey is another one every few seconds, with its live times, and the
/// traveller is somewhere else every second: its ways are read, its stops looked for along them, only when they are others, and what lies
/// behind the traveller goes on in steps that can be seen.
nonisolated struct JourneyMapDrawing: Sendable {
    typealias Progress = JourneyMapParts.Progress

    private(set) var parts: JourneyMapParts?
    private var ways = JourneyMapParts.Ways()
    private var journey: Journey?, rerouted: [Int: JourneyMapParts.Moved] = [:], fromTraveller: Set<Int> = []
    /// What is written on its boards and floors is in the app's language, which may change; its words may come later than the language itself.
    private var language: AppLanguage?, nouns: [String] = []
    /// Where the traveller is as it is drawn.
    private var at: Progress?

    /// How many ways have been read so far, and how often the whole was put together.
    var reads: Int { ways.reads }
    private(set) var builds = 0
    /// What the ways of its trains were last looked for with: how many had been read, and where its stops were (another platform is another track).
    private var asked: (reads: Int, stops: [Int: [CLLocationCoordinate2D]]) = (0, [:])
    /// How often the ways of its trains were laid anew, and what its tunnels were last looked for with.
    private var lays = 0, bored: (reads: Int, lays: Int) = (0, 0)

    /// - Parameters:
    ///   - rerouted: walks that go another way than planned, by step
    ///   - fromTraveller: those of them that start where the traveller was
    mutating func show(
        _ new: Journey?,
        rerouted: [Int: JourneyMapParts.Moved] = [:],
        fromTraveller: Set<Int> = [],
        progress: Progress? = nil,
        language: AppLanguage = AppText.language
    ) {
        guard let new
        else { (parts, journey, at, ways, asked, bored) = (nil, nil, nil, .init(), (0, [:]), (0, 0)); return }
        let nouns = new.rides.map { QuayText.noun(for: $0.line) }
        if let journey, parts != nil, language == self.language, nouns == self.nouns, Self.isSame(journey, new),
           self.rerouted == rerouted, self.fromTraveller == fromTraveller { return }
        if journey?.id != new.id { (ways, asked, bored) = (.init(), (0, [:]), (0, 0)) }
        (journey, self.rerouted, self.fromTraveller, self.language, self.nouns, at) = (
            new,
            rerouted,
            fromTraveller,
            language,
            nouns,
            progress
        )
        builds += 1
        parts = JourneyMapParts(new, progress: progress, rerouted: rerouted, fromTraveller: fromTraveller, ways: &ways)
    }

    /// Its rides, when a way or a platform is another one since this was last asked: a train's is led to its platforms, and comes back with `lay`.
    mutating func takeNew() -> [Int: JourneyRide] {
        guard let journey else { return [:] }
        let rides = Dictionary(uniqueKeysWithValues: journey.parts.enumerated().compactMap { i, part in
            if case .ride(let r) = part { (
                i,
                r
            ) } else { nil }
        })
        let stops = rides.mapValues(Self.places)
        guard reads != asked.reads || !Self.isSame(stops, asked.stops) else { return [:] }
        asked = (reads, stops)
        return rides
    }
    /// The rides on rails, by step, of which it is not known yet which tracks they go on: drawn now their line would go aside in a moment, by tens of metres in a tunnel.
    var waiting: Set<Int> {
        guard let journey, !ways.fresh.isEmpty else { return [] }
        return ways.fresh
            .filter { i in
                if journey.parts.indices.contains(i),
                   case .ride(let r) = journey.parts[i] { TrackNet.lays(r.mode) } else { false }
            }
    }
    /// It takes too long: they are drawn as the engine has them. False: none was waited for.
    mutating func stopWaiting() -> Bool {
        defer { ways.settle() }
        return !waiting.isEmpty
    }

    /// - Parameter lines: the ways that are not the engine's, by step
    /// - Parameter of: the rides they were looked for; what has become another one meanwhile stays
    /// - Returns: something looks different
    mutating func lay(_ lines: [Int: LiveLine], of rides: [Int: JourneyRide]) -> Bool {
        guard let journey else { return false }
        let waited = waiting
        var isNew = false
        for (i, was) in rides {
            guard journey.parts.indices.contains(i), case .ride(let r) = journey.parts[i], JourneyMapParts.Ways.isSame(
                was.legs,
                r.legs
            ), Self.isSame([i: Self.places(was)], [i: Self.places(r)]) else { continue }
            if ways.lay(lines[i], r, step: i) { isNew = true }
        }
        if isNew {
            (builds, lays) = (builds + 1, lays + 1)
            parts = JourneyMapParts(
                journey,
                progress: at,
                rerouted: rerouted,
                fromTraveller: fromTraveller,
                ways: &ways
            )
        }
        return isNew || waiting != waited
    }
    /// The lines of its rides, when one is another than when this was last asked: their tunnels are shares of a line's length.
    mutating func takeRides() -> [JourneyMapParts.Line] {
        guard let parts, bored != (reads, lays) else { return [] }
        bored = (reads, lays)
        return parts.lines.filter { $0.kind == .ride }
    }
    private static func places(_ r: JourneyRide) -> [CLLocationCoordinate2D] {
        r.stops.map(\.quay.pos.coordinate)
    }

    /// The traveller has gone on. Within a step nothing is drawn anew for less than two points on the screen.
    /// - Returns: what looks different now: the lines, and what stands along them
    mutating func go(to p: Progress?, metresPerPoint: Double) -> (lines: Bool, marks: Bool) {
        guard let was = parts, p != at else { return (false, false) }
        if let p, let at, p.step == at.step, abs(p.km - at.km) * 1000 < 2 * metresPerPoint { return (false, false) }
        at = p
        var new = was
        new.go(to: p)
        parts = new
        return (new.lines.map(\.passed) != was.lines.map(\.passed), !new.hasSameMarks(as: was))
    }

    /// The same on the map, whatever its times are.
    private static func isSame(_ a: Journey, _ b: Journey) -> Bool {
        a.id == b.id && a.parts.count == b.parts.count && zip(a.parts, b.parts).allSatisfy { pair in
            switch pair {
            case (.ride(let r), .ride(let s)):
                r.line == s.line && JourneyMapParts.Ways.isSame(r.legs, s.legs) && r.stops.count == s.stops
                    .count && QuayText.label(r.from) == QuayText.label(s.from)
                    && zip(r.stops, s.stops).allSatisfy { $0.quay == $1.quay && $0.stopName == $1.stopName }
            case (.walk(let v), .walk(let w)): v.timeless == w.timeless
            default: false
            }
        }
    }
    private static func isSame(_ a: [Int: [CLLocationCoordinate2D]], _ b: [Int: [CLLocationCoordinate2D]]) -> Bool {
        a.count == b.count && a
            .allSatisfy { step, way in
                b[step].map { $0.count == way.count && zip($0, way).allSatisfy { $0.isSame(as: $1) } } ?? false
            }
    }
}

nonisolated extension Kante_V1_Walk {
    /// The same walk at any time.
    var timeless: Self {
        var w = self
        (w.dep, w.arr) = (0, 0)
        return w
    }
}
