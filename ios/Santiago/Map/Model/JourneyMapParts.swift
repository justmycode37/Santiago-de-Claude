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
        /// How much of it lies behind the traveller (0…1, as `MapShape.trim` counts).
        var passed = 0.0
        var color: LineColor?
        /// What a ride goes with: its tunnels are those of its rails.
        var mode: LineMode?
        var way: WorldWay {
            switch mode {
            case .train, .tram, .cable: .rail
            case .bus: .road
            case .boat, nil: .path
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
        var done: Bool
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

    /// - Parameter rerouted: walks asked again from where the traveller was, by step
    init(_ journey: Journey, progress p: Progress? = nil, rerouted: [Int: [CLLocationCoordinate2D]] = [:]) {
        var previousTo: Kante_V1_StopCall?, previousDone = false
        for (i, part) in journey.parts.enumerated() {
            switch part {
            case .ride(let r):
                let path = JourneyGeometry.ridePath(r), color = LineColors.color(for: r.line)
                add(path, .ride, step: i, from: 0, p, color, r.line.mode)
                ride(r, step: i, path: path, color: color, p, previousTo: previousTo, previousDone: previousDone)
                previousTo = r.to
                previousDone = p.map { i < $0.step } ?? false
            case .walk(let w):
                if let way = rerouted[i], way.count > 1 { add(way, .walk, step: i, from: 0, p) } else { walk(w, step: i, p) }
            }
        }
        if case .walk? = journey.parts.first { start = lines.first?.coordinates.first }
        end = lines.last?.coordinates.last
    }

    /// Adds a line that starts `from` kilometres into its step.
    private mutating func add(_ c: [CLLocationCoordinate2D], _ kind: Line.Kind, step: Int, from: Double, _ p: Progress?, _ color: LineColor? = nil, _ mode: LineMode? = nil) {
        guard c.count > 1 else { return }
        var line = Line(id: "\(step).\(lines.count { $0.step == step })", kind: kind, step: step, coordinates: c, color: color, mode: mode)
        if let p, step <= p.step { line.passed = step < p.step ? 1 : Self.share(of: c, atKm: p.km - from) }
        lines.append(line)
    }

    private mutating func ride(_ r: JourneyRide, step i: Int, path: [CLLocationCoordinate2D], color: LineColor, _ p: Progress?,
                               previousTo: Kante_V1_StopCall?, previousDone: Bool) {
        let at = r.stops.map { $0.quay.pos.coordinate }
        let shown = at.indices.filter { !at[$0].isZeroCoordinate }
        guard shown.count > 1, shown.first == 0, shown.last == at.count - 1 else { return }
        let places = shown.map { at[$0] }
        let from = r.from.stopName, to = r.to.stopName
        // how far along the line each stop is, only while the traveller is on it
        var kms: [Double]?
        if let p, p.step == i {
            let cum = LiveGeo.cumKm(path)
            var last = -Double.infinity
            kms = places.map { c in last = LiveGeo.project(c, onto: path, cum, from: last)?.km ?? last; return last }
        }
        func passed(_ m: Int) -> Bool {
            guard let p else { return false }
            return i < p.step || (kms.map { p.km > 0 && $0[m] <= p.km + 0.03 } ?? false)
        }
        let next = kms.flatMap { k in p!.km > 0 ? k.firstIndex { $0 > p!.km + 0.03 } : nil }
        let change = previousTo.map { !$0.quay.stationID.isEmpty && $0.quay.stationID == r.from.quay.stationID } ?? false
        for m in places.indices {
            let ends = m == 0 || m == places.count - 1
            var s = Stop(step: i, coordinate: places[m], end: ends, showAt: Self.stopZoom(places, ends ? 0 : m), done: passed(m), next: next == m, color: color)
            let name = Self.stopLabel(from: from, to: to, name: r.stops[shown[m]].stopName)
            if m == 0 {
                // (a change is named by the ride that arrives there)
                if !change || previousDone { s.name = name }
            } else if m == places.count - 1 {
                s.done = p.map { i < $0.step } ?? false
                s.name = name
            } else if next == nil || s.next {
                s.name = name
            }
            stops.append(s)
        }
        if !passed(0) {
            let label = QuayText.label(r.from).map { QuayText.split($0).num } ?? ""
            signs.append(Sign(step: i, coordinate: places[0], label: label, noun: label.isEmpty ? "" : QuayText.noun(for: r.line)))
        }
    }

    init() {}

    mutating func walk(_ w: Kante_V1_Walk, step i: Int, _ p: Progress?) {
        let path = Polyline.decode(w.geometry)
        guard path.count > 1 else {
            add([w.from.pos.coordinate, w.to.pos.coordinate].filter { !$0.isZeroCoordinate }, .guess, step: i, from: 0, p)
            return
        }
        guard !w.approximate else { add(path, .guess, step: i, from: 0, p); return }
        // the ends may be a guess: from the pin to the first street
        let last = path.count - 1
        let a = w.hasApproxStart && Int(w.approxStart) < last ? Int(w.approxStart) : 0
        let b = w.hasApproxEnd && Int(w.approxEnd) >= a ? min(Int(w.approxEnd), last) : last
        let cum = LiveGeo.cumKm(path)
        if a > 0 { add(Array(path[0...a]), .guess, step: i, from: 0, p) }
        var roofs: [Int: Kante_V1_CoverKind] = [:]
        for c in w.covered where c.to > c.from { for j in Int(c.from)..<min(Int(c.to), last) { roofs[j] = c.kind } }
        func level(_ j: Int) -> Float { j < w.levels.count && w.levels[j].hasLevel ? w.levels[j].level : 0 }
        var k = a, wasUnder = false, wasCovered = false
        func close(_ end: Int, _ parts: inout JourneyMapParts) {
            guard end > k else { return }
            let piece = Array(path[k...end])
            parts.add(piece, wasUnder ? .under : .walk, step: i, from: cum[k], p)
            if wasCovered { parts.add(piece, .covered, step: i, from: cum[k], p) }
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
        if b < last { add(Array(path[b...]), .guess, step: i, from: cum[b], p) }
        for s in w.steps where s.hasLevel && s.hasToLevel && s.level != s.toLevel && Int(s.from) <= last {
            let way: Level.Way? = switch s.kind {
            case .stairsUp, .stairsDown: .stairs
            case .escalatorUp, .escalatorDown: .escalator
            case .lift: .lift
            case .rampUp, .rampDown: .ramp
            default: nil
            }
            guard let way else { continue }
            levels.append(Level(step: i, coordinate: path[Int(s.from)], up: s.toLevel > s.level, level: QuayText.level(s.toLevel), way: way,
                                done: p.map { i < $0.step || (i == $0.step && cum[Int(s.from)] <= $0.km) } ?? false))
        }
        if w.kind == .egress || w.kind == .direct, w.hasDoor { door = w.door.pos.coordinate }
    }

    // MARK: - Rules

    /// Which share of a line (0…1) its first `km` are on the map, where a kilometre is longer the further north it is: over
    /// a whole ride that makes a few hundred metres.
    static func share(of c: [CLLocationCoordinate2D], atKm km: Double) -> Double {
        let cum = LiveGeo.cumKm(c)
        guard km > 0, let all = cum.last, all > 0 else { return 0 }
        guard km < all, let j = cum.firstIndex(where: { $0 >= km }), j > 0 else { return 1 }
        var lengths = [0.0]
        for (a, b) in zip(c, c.dropFirst()) {
            lengths.append(lengths[lengths.count - 1] + hypot((b.longitude - a.longitude) / 360, MapFit.mercatorY(b.latitude) - MapFit.mercatorY(a.latitude)))
        }
        let part = (km - cum[j - 1]) / max(cum[j] - cum[j - 1], 1e-12)
        return (lengths[j - 1] + (lengths[j] - lengths[j - 1]) * part) / max(lengths[lengths.count - 1], 1e-15)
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

    /// The outline of a ride's line, on the light and on the dark map: a deeper (dark: lighter) tone of a colour that would not
    /// stand out on it, else none.
    static func edge(_ color: UInt32, dark: Bool) -> UInt32? {
        let ground: UInt32 = dark ? 0x151515 : 0xFFFFFF
        return LineColors.contrast(color, ground) >= (dark ? 2 : 3) ? nil : VehicleLook.shade(color, dark ? 1.45 : 0.72)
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
    static func arrows(_ c: [CLLocationCoordinate2D], every: Double, in box: GeoBox, limit: Int = 60) -> [Arrow] {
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
