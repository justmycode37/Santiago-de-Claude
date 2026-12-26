import CoreLocation
import Foundation

/// The chosen journey as things to draw (src/app/journey-map.ts, `stepFeatures` of journey-steps.ts): which lines, stops
/// and signs, from which zoom. How they look is `JourneyMapLayer`'s.
nonisolated struct JourneyMapParts: Sendable {
    struct Line: Sendable, Equatable, Identifiable {
        enum Kind: String, Sendable {
            case ride
            /// A walk along streets and paths, over ground.
            case walk
            /// …below ground.
            case under
            /// Only a straight line or a guess.
            case guess
            /// Laid over a walk under a roof.
            case covered
        }
        /// The same while the traveller goes along it.
        var id: String
        var kind: Kind
        var step: Int
        var coordinates: [CLLocationCoordinate2D]
        /// How many kilometres into its step it starts, and its length measured.
        var from = 0.0
        var measure = Measure([])
        /// How much of it lies behind the traveller (0…1, as `MapShape.trim` counts).
        var passed = 0.0
        var color: LineColor?
        /// The floors a walk goes over, where it leaves the ground.
        var floors: Floors?
        /// What a ride goes with: its tunnels are those of its rails.
        var mode: LineMode?
        /// It hangs on a cableway's rope.
        var isOnRope = false
        var way: WorldWay {
            if isOnRope { return .rope }
            return switch mode {
            case .train, .tram, .cable: .rail
            case .bus: .road
            case .boat, nil: .path
            }
        }

        /// The way ahead and the way behind you are one line in two strengths.
        struct Floors: Sendable {
            /// The floor each of its points is on, and the points at which a lift is taken.
            var levels: [Double], lifts: Set<Int>
            /// The stops it may belong to (their numbers), the one it goes to first: how high the floors are is the station's.
            var stops: [String]
        }
        struct Piece: Equatable, Sendable { var id: String, trim: ClosedRange<Double>?, isDone: Bool }
        var pieces: [Piece] {
            (passed > 0 ? [Piece(id: "done", trim: passed < 1 ? 0...passed : nil, isDone: true)] : [])
                + (passed < 1 ? [Piece(id: "", trim: passed > 0 ? passed...1 : nil, isDone: false)] : [])
        }

        /// The same, cut where the line goes into a tunnel and comes out.
        func pieces(tunnels: [ClosedRange<Double>]) -> [(piece: Piece, isUnder: Bool)] {
            pieces.flatMap { p in
                let all = p.trim ?? 0...1
                var out: [(piece: Piece, isUnder: Bool)] = [], at = all.lowerBound
                for (n, t) in tunnels.enumerated() {
                    let from = max(t.lowerBound, at), to = min(t.upperBound, all.upperBound)
                    guard to > from else { continue }
                    if from > at { out.append((Piece(id: "\(p.id)o\(n)", trim: at...from, isDone: p.isDone), false)) }
                    out.append((Piece(id: "\(p.id)u\(n)", trim: from...to, isDone: p.isDone), true))
                    at = to
                }
                guard !out.isEmpty else { return [(p, false)] }
                if at < all.upperBound { out.append((Piece(id: "\(p.id)o", trim: at...all.upperBound, isDone: p.isDone), false)) }
                return out
            }
        }

        static func == (a: Line, b: Line) -> Bool {
            a.id == b.id && a.kind == b.kind && a.step == b.step && a.passed == b.passed && a.color == b.color && a.coordinates.count == b.coordinates.count
        }
    }

    struct Stop: Sendable {
        var step: Int
        var coordinate: CLLocationCoordinate2D
        var name: String?
        /// Where the ride is boarded or left.
        var end: Bool
        /// From which zoom it is drawn.
        var showAt: Double
        var done: Bool
        /// The next one on the way.
        var next = false
        /// One changes here: from the ride that arrives to this one.
        var isChange = false
        /// The traveller is on their way here to get off: its name leaves room for the sign below it.
        var isAlighting = false
        var color: LineColor
    }

    /// The board where a ride is boarded: "Platform 7".
    struct Sign: Sendable {
        var step: Int
        var coordinate: CLLocationCoordinate2D
        var label: String
        var noun: String
    }

    /// A walk changes its level here.
    struct Level: Sendable {
        enum Way: String, Sendable { case stairs, escalator, lift, ramp }
        var step: Int
        var coordinate: CLLocationCoordinate2D
        var up: Bool
        var level: String
        var way: Way
        /// How far into its step it is, km.
        var km = 0.0
        var done = false
    }

    var lines: [Line] = []
    var stops: [Stop] = []
    var signs: [Sign] = []
    var levels: [Level] = []
    /// Where a walk goes below ground or comes up.
    var portals: [(step: Int, coordinate: CLLocationCoordinate2D)] = []
    /// The door the last walk ends at.
    var door: CLLocationCoordinate2D?
    /// Where the journey starts, when it starts on foot, and where it ends.
    var start: CLLocationCoordinate2D?
    var end: CLLocationCoordinate2D?

    /// Where the traveller is on the journey.
    struct Progress: Sendable, Equatable { var step: Int; var km: Double }

    /// A ride's stops, for what of them changes as the traveller goes along (`go`).
    private struct Ride: Sendable {
        var step: Int
        /// Its places in `stops`, and what each is called.
        var stops: Range<Int>
        var names: [String]
        /// Its first stop is where the ride before arrives, and has its name from there.
        var isChange: Bool
        /// The step of the ride before.
        var previous: Int?
        var sign: Sign
        var way: Way
        /// How far along the way each stop is; looked for once the traveller is on it.
        var kms: [Double]?
    }
    private var rides: [Ride] = []

    /// - Parameter rerouted: walks that go another way than planned, by step
    init(_ journey: Journey, progress: Progress? = nil, rerouted: [Int: [CLLocationCoordinate2D]] = [:]) {
        var ways = Ways()
        self.init(journey, progress: progress, rerouted: rerouted, ways: &ways)
    }

    /// - Parameters:
    ///   - fromTraveller: the walks that start where the traveller was
    ///   - ways: those read already
    init(_ journey: Journey, progress: Progress?, rerouted: [Int: [CLLocationCoordinate2D]], fromTraveller: Set<Int> = [], ways: inout Ways) {
        var previous: (step: Int, to: Kante_V1_StopCall)?
        for (i, part) in journey.parts.enumerated() {
            switch part {
            case .ride(let r):
                let way = ways.ride(r, step: i), color = LineColors.color(for: r.line)
                add(way, .ride, step: i, from: 0, color, r.line.mode, isOnRope: r.mode == .cableway)
                ride(r, step: i, way: way, color: color, previous: previous)
                previous = (i, r.to)
            case .walk(let w):
                if let way = rerouted[i], way.count > 1 { add(Way(way), .walk, step: i, from: 0) } else {
                    let next = journey.parts[(i + 1)...].lazy.compactMap(\.ride).first
                    walk(w, step: i, way: ways.walk(w, step: i), stops: [next?.from.uic, previous?.to.uic].compactMap(\.self))
                }
            }
        }
        if case .walk? = journey.parts.first { start = lines.first?.coordinates.first }
        end = lines.last?.coordinates.last
        link(journey, fromTraveller: fromTraveller)
        go(to: progress)
    }

    /// Further apart than this a ride and a walk are not linked: a line there would lead over other tracks. (From the middle of a wide platform it is up to 7 m to its own track.)
    static let linkM = 9.0

    /// The step from the train to the platform and onto the next one: the journey is one line. (A walk ends at the platform's edge, a train's line on its track.)
    /// - Parameter fromTraveller: the walks that start where the traveller is, not at a ride
    private mutating func link(_ journey: Journey, fromTraveller: Set<Int>) {
        for i in journey.parts.indices where journey.parts[i].walk != nil {
            let own = lines.filter { $0.step == i && $0.kind != .covered }
            guard let first = own.first, let last = own.last, let a = first.coordinates.first, let b = last.coordinates.last else { continue }
            func add(_ name: String, _ line: [CLLocationCoordinate2D], like l: Line, from: Double) {
                guard case let m = OutsideModel.distanceM(line[0], line[1]), m > 0.3, m <= Self.linkM else { return }
                lines.append(Line(id: "\(i).\(name)", kind: l.kind, step: i, coordinates: line, from: from, measure: Measure(line)))
            }
            if !fromTraveller.contains(i), let off = lines.last(where: { $0.step == i - 1 && $0.kind == .ride })?.coordinates.last { add("off", [off, a], like: first, from: 0) }
            if let on = lines.first(where: { $0.step == i + 1 && $0.kind == .ride })?.coordinates.first { add("on", [b, on], like: last, from: last.from + (last.measure.cum.last ?? 0)) }
        }
    }

    // MARK: - The traveller goes along it

    /// Everything as it is with the traveller at `p`: nothing is read or measured again for it, but for the stops of a ride just begun.
    mutating func go(to p: Progress?) {
        for n in lines.indices {
            let step = lines[n].step
            lines[n].passed = p.map { step < $0.step ? 1 : step > $0.step ? 0 : lines[n].measure.share(atKm: $0.km - lines[n].from) } ?? 0
        }
        for n in levels.indices { levels[n].done = p.map { levels[n].step < $0.step || (levels[n].step == $0.step && levels[n].km <= $0.km) } ?? false }
        signs = []
        for n in rides.indices {
            let km = p.flatMap { $0.step == rides[n].step ? $0.km : nil }, isPast = p.map { rides[n].step < $0.step } ?? false
            if km != nil, rides[n].kms == nil { rides[n].kms = places(of: rides[n]) }
            let r = rides[n], at = km == nil ? [] : r.kms ?? [], here = km ?? 0
            func passed(_ m: Int) -> Bool { isPast || (here > 0 && at.indices.contains(m) && at[m] <= here + 0.03) }
            let next = here > 0 ? at.firstIndex { $0 > here + 0.03 } : nil, last = r.stops.count - 1
            let isNamedBefore = p.map { p in r.previous.map { $0 < p.step } ?? false } ?? false
            for (m, k) in r.stops.enumerated() {
                stops[k].done = m == last ? isPast : passed(m)
                stops[k].next = next == m
                stops[k].isChange = m == 0 && r.isChange && !stops[k].done
                stops[k].isAlighting = m == last && next != nil
                // (a change is named by the ride that arrives there)
                let isNamed = m == 0 ? !r.isChange || isNamedBefore : m == last || next == nil || next == m
                stops[k].name = isNamed ? r.names[m] : nil
            }
            if !passed(0) { signs.append(r.sign) }
        }
    }

    /// How far along its way each stop of a ride is.
    private func places(of r: Ride) -> [Double] {
        var last = -Double.infinity
        return stops[r.stops].map { s in
            last = LiveGeo.project(s.coordinate, onto: r.way.coordinates, r.way.measure.cum, from: last)?.km ?? last
            return last
        }
    }

    /// Nothing else than the lines has changed: the stops, signs and arrows are as they were.
    func hasSameMarks(as o: JourneyMapParts) -> Bool {
        stops.count == o.stops.count && zip(stops, o.stops).allSatisfy { $0.done == $1.done && $0.next == $1.next }
            && signs.map(\.step) == o.signs.map(\.step) && levels.map(\.done) == o.levels.map(\.done)
            && lines.count == o.lines.count && zip(lines, o.lines).allSatisfy { $0.kind == .ride || $0.passed == $1.passed }
    }

    // MARK: - What it is made of

    /// Adds a line that starts `from` kilometres into its step.
    private mutating func add(_ way: Way, _ kind: Line.Kind, step: Int, from: Double, _ color: LineColor? = nil, _ mode: LineMode? = nil, isOnRope: Bool = false, floors: Line.Floors? = nil) {
        guard way.coordinates.count > 1 else { return }
        lines.append(Line(id: "\(step).\(lines.count { $0.step == step })", kind: kind, step: step, coordinates: way.coordinates, from: from, measure: way.measure, color: color, floors: floors, mode: mode, isOnRope: isOnRope))
    }

    private mutating func ride(_ r: JourneyRide, step i: Int, way: Way, color: LineColor, previous: (step: Int, to: Kante_V1_StopCall)?) {
        let at = r.stops.map { $0.quay.pos.coordinate }
        let shown = at.indices.filter { !at[$0].isZeroCoordinate }
        guard shown.count > 1, shown.first == 0, shown.last == at.count - 1 else { return }
        let places = shown.map { at[$0] }
        let from = r.from.stopName, to = r.to.stopName
        let first = stops.count, label = QuayText.label(r.from).map { QuayText.split($0).num } ?? ""
        for m in places.indices {
            let ends = m == 0 || m == places.count - 1
            stops.append(Stop(step: i, coordinate: places[m], end: ends, showAt: Self.stopZoom(places, ends ? 0 : m), done: false, color: color))
        }
        rides.append(Ride(step: i, stops: first..<stops.count, names: shown.map { Self.stopLabel(from: from, to: to, name: r.stops[$0].stopName) },
                          isChange: previous.map { !$0.to.quay.stationID.isEmpty && $0.to.quay.stationID == r.from.quay.stationID } ?? false, previous: previous?.step,
                          sign: Sign(step: i, coordinate: places[0], label: label, noun: label.isEmpty ? "" : QuayText.noun(for: r.line)), way: way))
    }

    init() {}

    /// - Parameters:
    ///   - way: that of the walk, as the engine has it
    ///   - stops: those at its ends, the one it goes to first
    mutating func walk(_ w: Kante_V1_Walk, step i: Int, way: Way, stops: [String] = []) {
        let path = way.coordinates
        guard path.count > 1 else {
            add(Way([w.from.pos.coordinate, w.to.pos.coordinate].filter { !$0.isZeroCoordinate }), .guess, step: i, from: 0)
            return
        }
        guard !w.approximate else { add(way, .guess, step: i, from: 0); return }
        // the ends may be a guess: from the pin to the first street
        let last = path.count - 1
        let a = w.hasApproxStart && Int(w.approxStart) < last ? Int(w.approxStart) : 0
        let b = w.hasApproxEnd && Int(w.approxEnd) >= a ? min(Int(w.approxEnd), last) : last
        let cum = way.measure.cum
        if a > 0 { add(Way(Array(path[0...a])), .guess, step: i, from: 0) }
        var roofs: [Int: Kante_V1_CoverKind] = [:]
        for c in w.covered where c.to > c.from { for j in Int(c.from)..<min(Int(c.to), last) { roofs[j] = c.kind } }
        func level(_ j: Int) -> Float { j < w.levels.count && w.levels[j].hasLevel ? w.levels[j].level : 0 }
        let lifts = Set(w.steps.lazy.filter { $0.kind == .lift }.map { Int($0.from) })
        var k = a, wasUnder = false, wasCovered = false
        func close(_ end: Int, _ parts: inout JourneyMapParts) {
            guard end > k else { return }
            let piece = Way(Array(path[k...end])), levels = (k...end).map { Double(level($0)) }
            let floors = levels.contains { $0 != 0 } ? Line.Floors(levels: levels, lifts: Set(lifts.map { $0 - k }), stops: stops) : nil
            parts.add(piece, wasUnder ? .under : .walk, step: i, from: cum[k], floors: floors)
            if wasCovered { parts.add(piece, .covered, step: i, from: cum[k], floors: floors) }
        }
        if b > a {
            for j in a..<b {
                let under = min(level(j), level(j + 1)) < 0 || roofs[j] == .underpass, covered = roofs[j] != nil && !under
                if j > a, under != wasUnder || covered != wasCovered {
                    close(j, &self)
                    if under != wasUnder { portals.append((i, path[j])) }
                    k = j
                }
                (wasUnder, wasCovered) = (under, covered)
            }
            close(b, &self)
        }
        if b < last { add(Way(Array(path[b...])), .guess, step: i, from: cum[b]) }
        for s in w.steps where s.hasLevel && s.hasToLevel && s.level != s.toLevel && Int(s.from) <= last {
            let way: Level.Way? = switch s.kind {
            case .stairsUp, .stairsDown: .stairs
            case .escalatorUp, .escalatorDown: .escalator
            case .lift: .lift
            case .rampUp, .rampDown: .ramp
            default: nil
            }
            guard let way else { continue }
            levels.append(Level(step: i, coordinate: path[Int(s.from)], up: s.toLevel > s.level, level: QuayText.level(s.toLevel), way: way, km: cum[Int(s.from)]))
        }
        if w.kind == .egress || w.kind == .direct, w.hasDoor { door = w.door.pos.coordinate }
    }

    // MARK: - Rules

    /// Which share of a line (0…1) its first `km` are on the map.
    static func share(of c: [CLLocationCoordinate2D], atKm km: Double) -> Double { Measure(c).share(atKm: km) }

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
        init(_ c: [CLLocationCoordinate2D]) { (coordinates, measure) = (c, Measure(c)) }
        init(_ l: LiveLine) { (coordinates, measure) = (l.points, Measure(l.points, cum: l.cum)) }
    }

    /// The ways of a journey's rides and walks as they were read from what the engine sent: read again only where that is another one. (The journey
    /// itself is another one every half a minute, with its live times.)
    struct Ways: Sendable {
        private var rides: [Int: (legs: [Kante_V1_RideLeg], way: Way)] = [:], walks: [Int: (geometry: String, way: Way)] = [:]
        /// How many have been read.
        private(set) var reads = 0

        mutating func ride(_ r: JourneyRide, step: Int) -> Way {
            if let hit = rides[step], Self.isSame(hit.legs, r.legs) { return hit.way }
            reads += 1
            let way = Way(JourneyGeometry.ridePath(r))
            rides[step] = (r.legs, way)
            led.remove(step)
            return way
        }
        /// Those that are led.
        private var led: Set<Int> = []
        /// A train's as it is led over the points to its platforms (`TrackWays`); nil: the engine's again. False: it was that already.
        mutating func lay(_ line: LiveLine?, _ r: JourneyRide, step: Int) -> Bool {
            guard line != nil || led.contains(step) else { return false }
            if line == nil { led.remove(step) } else { led.insert(step) }
            rides[step] = (r.legs, line.map(Way.init) ?? Way(JourneyGeometry.ridePath(r)))
            return true
        }
        /// (their times are others with every answer; one without a way goes straight through its stops)
        static func isSame(_ a: [Kante_V1_RideLeg], _ b: [Kante_V1_RideLeg]) -> Bool {
            a.count == b.count && zip(a, b).allSatisfy { $0.path == $1.path && $0.geometry == $1.geometry && !($0.path.isEmpty && $0.geometry.isEmpty) || $0 == $1 }
        }
        mutating func walk(_ w: Kante_V1_Walk, step: Int) -> Way {
            if let hit = walks[step], hit.geometry == w.geometry { return hit.way }
            reads += 1
            let way = Way(Polyline.decode(w.geometry))
            walks[step] = (w.geometry, way)
            return way
        }
    }

    /// From which zoom a stop of a ride is drawn: once it is 24 points from its neighbours (its ends: 16 from each other).
    static func stopZoom(_ stops: [CLLocationCoordinate2D], _ i: Int) -> Double {
        guard stops.indices.contains(i), stops.count > 1 else { return 0 }
        let end = i == 0 || i == stops.count - 1
        let span = end ? LiveGeo.distM(stops[0], stops[stops.count - 1]) : min(LiveGeo.distM(stops[i - 1], stops[i]), LiveGeo.distM(stops[i], stops[i + 1]))
        if end, span < 1 { return 0 }
        return min(16, log2((end ? 16 : 24) * MapZoom.metresPerPoint(zoom: 0, latitude: stops[i].latitude) / max(1, span)).rounded(.up))
    }

    /// A stop's name on a ride within one town, without the town: "Zürich, ETH" → "ETH".
    static func stopLabel(from: String, to: String, name: String) -> String {
        guard let comma = from.range(of: ", "), comma.lowerBound > from.startIndex else { return name }
        let town = String(from[..<comma.upperBound])
        return to.hasPrefix(town) && name.hasPrefix(town) ? String(name.dropFirst(town.count)) : name
    }

    /// The outline of a ride's line, on the light and on the dark map (`routeColors` in src/line-colors.ts).
    static func edge(_ color: UInt32, dark: Bool) -> UInt32 {
        let ground: UInt32 = dark ? 0x10151E : 0xFFFFFF
        return LineColors.contrast(color, ground) >= 3 ? ground : dark ? 0xF5F7FC : 0x151C26
    }

    /// Whether the way is drawn as on a plan, on a ground without names, rails and houses (`updateTransitView` in src/app/journey-map.ts): a journey
    /// with a ride, from further away than its streets are of use.
    func isPlan(focus: Int?, zoom: Double) -> Bool {
        guard lines.contains(where: { $0.kind == .ride }) else { return false }
        return zoom < (focus == nil || lines.contains { $0.step == focus && $0.kind == .ride } ? 16.5 : 12)
    }

    /// How strongly a part is drawn: what is behind the traveller faint, and the other steps than the one looked at fainter.
    static func strength(done: Bool, step: Int, focus: Int?, dim: Double = 0.4, on: Double = 1) -> Double {
        (done ? 0.27 : 1) * (focus == nil || focus == step ? on : dim)
    }

    /// An arrow along a walk.
    struct Arrow {
        /// Its number along the line, whether or not those before it are in sight.
        var n: Int
        var coordinate: CLLocationCoordinate2D
        var bearing: Double
        /// How far along the line it is (0…1).
        var share: Double
    }

    /// The arrows along a walk: points `every` metres apart with the direction there.
    static func arrows(_ c: [CLLocationCoordinate2D], every: Double, in box: GeoBox, limit: Int = 120) -> [Arrow] {
        let cum = LiveGeo.cumKm(c)
        guard let km = cum.last, every > 0 else { return [] }
        var out: [Arrow] = [], j = 1, n = 0, at = every / 2000
        while at < km, out.count < limit {
            while j < cum.count - 1, cum[j] < at { j += 1 }
            let p = LiveGeo.pointAt(c, cum, km: at)
            if box.contains(p) { out.append(Arrow(n: n, coordinate: p, bearing: LiveGeo.bearing(c[j - 1], c[j]), share: at / km)) }
            at += every / 1000
            n += 1
        }
        return out
    }
}

nonisolated extension WalkFloors {
    /// Where a walk's line leaves the ground.
    /// - Parameters:
    ///   - levels: the floor each point of the line is on
    ///   - lifts: the points at which a lift is taken
    ///   - height: of a floor, metres over the ground
    static func of(_ levels: [Double], _ measure: JourneyMapParts.Measure, lifts: Set<Int> = [], height: (Double) -> Double) -> [WalkFloors] {
        let m = measure.cum.map { $0 * 1000 }
        guard levels.count == m.count, m.count > 1 else { return [] }
        var out: [WalkFloors] = [], i = 0
        while i < levels.count {
            guard levels[i] != 0 else { i += 1; continue }
            var to = i
            while to + 1 < levels.count, levels[to + 1] != 0 { to += 1 }
            let from = max(0, i - 1)
            to = min(levels.count - 1, to + 1)
            i = to + 1
            let start = m[from], end = m[to], z = (from...to).map { height(levels[$0]) }
            guard end > start else { continue }
            /// Where it climbs: in the middle between the two points, as long as stairs are.
            let climbs = (from..<to).compactMap { k -> (a: Double, b: Double, dz: Double)? in
                let dz = z[k + 1 - from] - z[k - from]
                guard dz != 0 else { return nil }
                let long = lifts.contains(k) || lifts.contains(k + 1) ? min(Self.lift, end - start) : min(end - start, abs(dz) * run), a = min(max((m[k + 1] + m[k] - long) / 2, start), end - long)
                return (a, a + long, dz)
            }
            let marks = Set([start, end] + climbs.flatMap { [$0.a, $0.b] }).sorted()
            out.append(WalkFloors(range: measure.share(atKm: start / 1000)...measure.share(atKm: end / 1000),
                                  steps: marks.map { d in SIMD2(measure.share(atKm: d / 1000), climbs.reduce(z[0]) { $0 + $1.dz * min(1, max(0, (d - $1.a) / ($1.b - $1.a))) }) },
                                  starts: levels[from] == 0, ends: levels[to] == 0))
        }
        return out
    }
}
