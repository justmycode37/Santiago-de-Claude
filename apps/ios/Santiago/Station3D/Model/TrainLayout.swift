import Foundation

/// Where a train stands at a platform of a station model (apps/web/src/train-layout.ts): each coach on the track as a stretch
/// along the platform, from the sectors the formation gives each coach and the platform's sectors in the model. The
/// formation says which sectors a coach is in, not where in them, so the coaches are laid end to end at their real
/// lengths and the whole train is slid along to where it fits the sectors best. Without coaches, the stretch of the
/// sectors the timetable gives the train is filled with coaches of a usual length.
nonisolated struct TrainLayout: Sendable {
    typealias XY = Station3D.XY
    enum Kind: String, Sendable { case train, tram, bus }

    struct Sector: Sendable,
        Decodable { var name: String; var s0: Double; var s1: Double; var a: XY; var b: XY; var mid: XY }
    struct Car: Sendable, Decodable {
        var coach: TrainCoach?
        /// Index into the coaches given; `TrainLayout.filler + k` for a train laid out without its formation; -1: a part
        /// of a tram or bus.
        var idx: Int
        var s0: Double
        var s1: Double
        var a: XY
        var b: XY
        var noseA = false
        var noseB = false
        var doors: [Door] = []
    }

    static let coachM = 26.5
    static let filler = 1000

    var kind = Kind.train
    var ref: String
    var level: Double
    var sectors: [Sector]
    var cars: [Car]
    /// Unit vector from the track towards the platform.
    var side: XY
    /// The platform edge as a polyline (s = metres from its first point) and the offset to the track at each point.
    fileprivate var edge: [XY]
    fileprivate var acc: [Double]
    fileprivate var off: [XY]
    /// Where the train stands is a guess (no track found, or no sectors): no door is planned from it.
    var guessed: Bool
    var approx: Bool
    /// Narrow gauge: a single-deck regional train.
    var narrow: Bool

    private func seg(_ s: Double) -> Int {
        var i = 0
        while i < edge.count - 2 && acc[i + 1] < s { i += 1 }
        return i
    }
    /// The point on the track at s.
    func at(_ s: Double) -> XY {
        let i = seg(s), L = max(acc[i + 1] - acc[i], 1e-9), t = (s - acc[i]) / L
        let p = edge[i] + (edge[i + 1] - edge[i]) * t
        let o = off[i] + (off[i + 1] - off[i]) * max(0, min(1, t))
        return p + o
    }
    /// The platform edge's direction at s.
    func dir(_ s: Double) -> XY {
        let i = seg(s), d = edge[i + 1] - edge[i], l = d.length
        return l > 0 ? d / l : XY(1, 0)
    }

    // MARK: - Doors

    static let doorInM = 2.9
    static let noseDoorM = 4.4

    /// A coach door: where along the platform, the spot on the platform in front of it and inside the coach.
    struct Door: Hashable, Sendable, Decodable { var s: Double; var xy: XY; var inside: XY; var sector: String? }

    /// The doors of coach `idx` (none for a locomotive or a van).
    func doors(of idx: Int) -> [Door] {
        cars.first { $0.idx == idx }?.doors ?? []
    }

    // MARK: - Layout

    private static func nearestOn(_ line: [XY], _ p: XY) -> (q: XY, d: Double, end: Bool) {
        var best = (q: line[0], d: Double.infinity, end: false)
        let n = line.count - 1
        for i in 0 ..< max(0, n) {
            let a = line[i], ab = line[i + 1] - a
            let L2 = max(ab.x * ab.x + ab.y * ab.y, 1e-9)
            let raw = ((p.x - a.x) * ab.x + (p.y - a.y) * ab.y) / L2, t = max(0, min(1, raw))
            let q = a + ab * t, d = (p - q).length
            if d < best.d { best = (q, d, (i == 0 && raw < 0) || (i == n - 1 && raw > 1)) }
        }
        return best
    }

    private static func trackDir(_ line: [XY], _ q: XY) -> XY {
        var best = 0, bd = Double.infinity
        for i in 0 ..< max(0, line.count - 1) {
            let d = nearestOn([line[i], line[i + 1]], q).d
            if d < bd { bd = d; best = i }
        }
        let d = line[best + 1] - line[best]
        return d / max(d.length, 1e-9)
    }

    private struct Platform: Encodable {
        struct Span: Encodable { var name: String; var a, b: XY; var line: [XY]? }
        struct Track: Encodable { var tagged: Bool; var level: Double; var kind: String?; var line: [XY] }
        var spans: [Span]
        var marks: [Station3D.Sector]
        var tracks: [Track]
        var stop: XY?
        var level: Double
        var nodes: [XY]
        var coaches: [TrainCoach]
        var sectors: [String]
        var approx: Bool
        var around: XY?
        var maxLen: Double?
    }

    private struct Placement: Decodable {
        var sectors: [Sector]
        var cars: [Car]
        var side: XY
        var edge, off: [XY]
        var acc: [Double]
        var guessed, approx, narrow: Bool
    }

    /// Lays a train along platform `ref`. `coaches`: the formation at this stop (nil: not known, the train fills
    /// `sectors`); `approx`: without sectors in the model, along the platform's own line (a guess, for drawing only);
    /// `around` / `maxLen`: without coaches, only that much of the stretch, nearest `around`.
    static func layout(
        _ model: Station3D.Model,
        ref: String,
        coaches: [TrainCoach]?,
        sectors: [String] = [],
        approx: Bool = false,
        around: XY? = nil,
        maxLen: Double? = nil
    ) -> TrainLayout? {
        let key = StationRouter.platformKey(ref)
        let stop = model.stops.first { $0.mode == "train" && StationRouter.platformKey($0.ref) == key }
        let spans = model.sectorSpans.filter { StationRouter.platformKey($0.ref) == key }
        let marks = model.sectors.filter { StationRouter.platformKey($0.ref) == key && $0.xy != nil }
        let tracks = model.tracks.map {
            Platform.Track(tagged: $0.ref != nil && StationRouter.platformKey($0.ref) == key,
                           level: $0.level, kind: $0.kind, line: $0.line)
        }
        let nodes = (stop?.nodes ?? []).compactMap { i in
            model.graph.nodes.indices.contains(i) ? model.graph.nodes[i].xy : nil
        }
        let platform = Platform(
            spans: spans.map { .init(name: $0.name, a: $0.a, b: $0.b, line: $0.line) },
            marks: marks, tracks: tracks, stop: stop?.xy, level: stop?.level ?? 0, nodes: nodes,
            coaches: coaches ?? [], sectors: sectors, approx: approx, around: around, maxLen: maxLen
        )
        guard var layout: Placement = Rules.ask(.formation, ["layout": platform]) else { return nil }
        for i in layout.cars.indices {
            let idx = layout.cars[i].idx
            if let coaches, coaches.indices.contains(idx) { layout.cars[i].coach = coaches[idx] }
        }
        return TrainLayout(ref: ref, level: platform.level, sectors: layout.sectors, cars: layout.cars,
                           side: layout.side, edge: layout.edge, acc: layout.acc, off: layout.off,
                           guessed: layout.guessed, approx: layout.approx, narrow: layout.narrow)
    }

    // MARK: - Trams and buses

    /// Metres of each part of the vehicle, back to front.
    private static let trams = [9.0, 9, 9, 9], buses = [11.0, 7]
    /// How far a bus stands from its pole.
    private static let kerbM = 1.7

    /// A tram or a bus at its stop: its front at the end of the stop's edge (or at the pole), pointing the way it goes.
    /// Nil when the way it goes or where the stop is is not known. `at`: where the stop is by the timetable.
    static func atStop(
        _ model: Station3D.Model,
        kind: Kind,
        uic: String,
        ref: String,
        at local: XY?,
        heading: Double?,
        level: Double? = nil
    ) -> TrainLayout? {
        let stops = model.stops.filter { $0.uic == uic && $0.mode != "train" }
        let stop = stops.first { !ref.isEmpty && StationRouter.platformKey($0.ref) == StationRouter.platformKey(ref) }
            ?? (local.flatMap { l in stops.min { ($0.xy - l).length < ($1.xy - l).length } } ?? stops.first)
        guard let pole = stop?.xy ?? local, let heading else { return nil }
        let level = stop?.level ?? level ?? 0, h = XY(sin(heading * .pi / 180), cos(heading * .pi / 180))
        var best: (q: XY, d: Double, line: [XY])?
        if kind == .tram {
            for t in model.tracks
                where (t.kind == "tram" || t.kind == "light_rail") && abs(t.level - level) < 0.6 && t.line.count >= 2
            {
                let n = nearestOn(t.line, pole)
                if n.d < (best?.d ?? 12) { best = (n.q, n.d, t.line) }
            }
        }
        let d = best.map { trackDir($0.line, $0.q) } ?? h
        let dir = best != nil && d.x * h.x + d.y * h.y < 0 ? d * -1 : d
        let parts = kind == .tram ? trams : buses, L = parts.reduce(0, +)
        let along = (stop?.nodes ?? []).compactMap { n -> Double? in
            guard model.graph.nodes.indices.contains(n) else { return nil }
            let p = model.graph.nodes[n].xy - pole
            return p.x * dir.x + p.y * dir.y
        }
        let far = along.count > 1 && along.max()! - along.min()! >= 10 ? along.max()! : 0
        let front = (best?.q ?? pole + XY(-h.y, h.x) * kerbM) + dir * far, back = front - dir * L
        var out = TrainLayout(
            kind: kind,
            ref: ref,
            level: level,
            sectors: [],
            cars: [],
            side: XY(dir.y, -dir.x),
            edge: [back, front],
            acc: [0, L],
            off: [.zero, .zero],
            guessed: best == nil && kind == .tram,
            approx: false,
            narrow: false
        )
        var s = 0.0
        for (i, m) in parts.enumerated() {
            out.cars.append(Car(coach: nil, idx: -1, s0: s, s1: s + m, a: back + dir * s, b: back + dir * (s + m),
                                noseA: kind == .tram && i == 0, noseB: kind == .tram && i == parts.count - 1))
            s += m
        }
        return out
    }
}
