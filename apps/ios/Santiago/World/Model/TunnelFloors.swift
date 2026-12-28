import CoreLocation
import Foundation
import simd

/// How high the way lies in tunnels: whoever goes through one stands on its floor, not on the hill over it. In short ones and underpasses, whose floor is known from both mouths, that is told by place and
/// direction (`floor`); in the long ones of roads, which may have streets over them, only to a ride that goes in at one mouth and comes out of the other (`through`).
nonisolated struct TunnelFloors: Sendable {
    /// A straight piece of a floor: where it begins and where it leads, metres round the country's middle; how long, how high and how steep it is, and how far beside its middle one is still in it.
    private struct Piece: Sendable { var from: SIMD2<Double>, along: SIMD2<Double>, long: Double, sea: Double,
                                         rise: Double, half: Double, way: TunnelFile.Way
    }
    private var cells: [SIMD2<Int32>: [Piece]] = [:]
    /// The ways that go over them nearly along them (without a height; `half`: how far beside one is still on it).
    private var over: [SIMD2<Int32>: [Piece]] = [:]
    /// An end of a long tunnel, and which way it goes in there.
    private struct Mouth: Sendable { var at: SIMD2<Double>, inward: SIMD2<Double>, passage: Int, isLast: Bool }
    private var mouths: [SIMD2<Int32>: [Mouth]] = [:]
    /// The long tunnels, and how many metres in each of their places is.
    private var passages: [(line: [SIMD3<Double>], run: [Double])] = []

    private static let frame = LocalFrame(CLLocationCoordinate2D(latitude: 46.8, longitude: 8.2)), cell = 64.0
    /// Metres the ways of the maps and the survey's may be apart.
    static let room = 2.0

    /// Metres that may be missing between what the file has of a floor from both mouths.
    static let gap = 12.0

    init(_ file: TunnelFile) {
        /// A floor from its mouth inwards, and which way it goes at its inner end.
        struct Half { var line: [SIMD3<Double>], toward: SIMD2<Double>, half: Double, way: TunnelFile.Way, front: Int }
        var some: [Half] = [], ends: [SIMD2<Int32>: [Int]] = [:]
        for (i, f) in file.fronts.enumerated() {
            let own = LocalFrame(f.place), at = Self.frame.metres(f.place), scale = own.metre / Self.frame.metre
            for h in file.holes[f.holes] {
                let line = file.points[h.line].map { SIMD3(at.x + $0.x * scale, at.y + $0.y * scale, f.sea + $0.z) }
                guard line.count > 1, case let a = line[line.count - 2], case let b = line[line.count - 1],
                      case let d = SIMD2(
                          b.x - a.x,
                          b.y - a.y
                      ), simd_length(d) > 0.01 else { continue }
                ends[Self.square(SIMD2(b.x, b.y)), default: []].append(some.count)
                some.append(Half(
                    line: line,
                    toward: simd_normalize(d),
                    half: (h.wide / 2 + Self.room) * scale,
                    way: h.way,
                    front: i
                ))
            }
        }
        for (i, h) in some.enumerated() {
            // The half that comes towards it from the other mouth.
            let e = h.line[h.line.count - 1], end = SIMD2(e.x, e.y), low = Self.square(end - Self.gap),
                high = Self.square(end + Self.gap)
            var other: (i: Int, away: Double)?
            for x in low.x ... high.x { for y in low.y ... high.y { for j in ends[SIMD2(x, y)] ?? [] {
                let o = some[j], q = o.line[o.line.count - 1], away = simd_distance(SIMD2(q.x, q.y), end)
                guard o.front != h.front, o.way.isRail == h.way.isRail, away < min(Self.gap, other?.away ?? .infinity),
                      abs(q.z - e.z) < 1.5, simd_dot(
                          o.toward,
                          h.toward
                      ) < -0.7 else { continue }
                other = (j, away)
            } } }
            guard let other else { continue }
            for (a, b) in zip(h.line, h.line.dropFirst()) { Self.add(a, b, h.half, h.way, to: &cells) }
            if i < other.i { Self.add(e, some[other.i].line[some[other.i].line.count - 1], h.half, h.way, to: &cells) }
        }
        for o in file.overs {
            let line = file.overPlaces[o.places].map { q in Self.frame.metres(CLLocationCoordinate2D(
                latitude: Double(q.y) / 4e6,
                longitude: Double(q.x) / 4e6
            )) }
            for (a, b) in zip(line, line.dropFirst()) { Self.add(
                SIMD3(a.x, a.y, 0),
                SIMD3(b.x, b.y, 0),
                Self.room + 4,
                o.way,
                to: &over
            ) }
        }
        for p in file.passages {
            let line = file.places[p.places].map { q in
                let at = Self.frame.metres(CLLocationCoordinate2D(
                    latitude: Double(q.y) / 4e6,
                    longitude: Double(q.x) / 4e6
                ))
                return SIMD3(at.x, at.y, Double(q.z) / 100)
            }
            var run = [0.0]
            for (a, b) in zip(line, line.dropFirst()) { run.append(run[run.count - 1] + simd_distance(
                SIMD2(a.x, a.y),
                SIMD2(b.x, b.y)
            )) }
            guard let long = run.last, long > 50 else { continue }
            for isLast in [false, true] {
                // (which way it goes in there, over some metres)
                let at = Self.place(line, run, isLast ? long : 0), to = Self.place(line, run, isLast ? long - 15 : 15),
                    v = SIMD2(
                        to.x - at.x,
                        to.y - at.y
                    )
                guard simd_length(v) > 5 else { continue }
                let m = Mouth(
                    at: SIMD2(at.x, at.y),
                    inward: simd_normalize(v),
                    passage: passages.count,
                    isLast: isLast
                ),
                      low = Self.square(m.at - Self.beside), high = Self.square(m.at + Self.beside)
                for x in low.x ... high.x { for y in low.y ... high.y { mouths[SIMD2(x, y), default: []].append(m) } }
            }
            passages.append((line, run))
        }
    }
    /// So many metres in.
    private static func place(_ line: [SIMD3<Double>], _ run: [Double], _ s: Double) -> SIMD3<Double> {
        let k = max(1, run.firstIndex { $0 >= s } ?? run.count - 1), l = run[k] - run[k - 1]
        return line[k - 1] + (line[k] - line[k - 1]) * (l > 0 ? min(1, max(0, (s - run[k - 1]) / l)) : 0)
    }
    private static func add(
        _ a: SIMD3<Double>,
        _ b: SIMD3<Double>,
        _ half: Double,
        _ way: TunnelFile.Way,
        to cells: inout [SIMD2<Int32>: [Piece]]
    ) {
        let p = SIMD2(a.x, a.y), q = SIMD2(b.x, b.y), long = simd_distance(p, q)
        guard long > 0.05 else { return }
        let low = square(simd_min(p, q) - half), high = square(simd_max(p, q) + half), piece = Piece(
            from: p,
            along: (q - p) / long,
            long: long,
            sea: a.z,
            rise: (b.z - a.z) / long,
            half: half,
            way: way
        )
        for x in low.x ... high.x { for y in low.y ... high.y { cells[SIMD2(x, y), default: []].append(piece) } }
    }
    /// (A place that is nowhere, or beyond all measure, is in some square as well, and on nothing in it.)
    private static func square(_ p: SIMD2<Double>) -> SIMD2<Int32> {
        func one(_ v: Double) -> Int32 {
            v.isNaN ? 0 : Int32(max(-1e9, min(1e9, (v / cell).rounded(.down))))
        }
        return SIMD2(one(p.x), one(p.y))
    }

    /// Calls `add` with the height of each floor one may be on here, metres above the sea, and how far beside its middle it is; with none that a way goes over nearly along it which is nearer still.
    /// - Parameter toward: where one goes, of any length: what only crosses is another way; zero: not known, and so none
    func each(at c: CLLocationCoordinate2D, toward: SIMD2<Double>, on way: WorldWay, _ add: (Double, Double) -> Void) {
        let p = Self.frame.metres(c), square = Self.square(p)
        guard let near = cells[square] else { return }
        let above = above(p, toward, way, square)
        for f in near { if let a = Self.away(f, p, toward, way), a.metres <= above { add(
            f.sea + f.rise * a.along,
            a.beside
        ) } }
    }

    /// Metres a ride's way may pass beside the middle of a mouth it goes into.
    static let beside = 12.0

    /// The floor, metres above the sea, at each place of a way (latitude, longitude) that is in a long tunnel. It is in one if it goes in at one mouth and comes out of the other after as many metres as the tunnel is long: a street over it does
    /// neither, and a road over the pass is longer.
    /// - Parameter places: `step` metres from one to the next
    func through(_ places: [CLLocationCoordinate2D], _ toward: [SIMD2<Double>],
                 step: Double) -> [SIMD2<Double>: Double]
    {
        guard !mouths.isEmpty else { return [:] }
        /// The place where it passes a mouth, and how far beside that.
        typealias Pass = (k: Int, away: Double)
        struct Key: Hashable { var passage: Int, isLast: Bool }
        // (some places in a row are near a mouth: the nearest one counts)
        let same = 10
        var into: [Key: Pass] = [:], found: [(from: Pass, to: Pass, at: Key)] = []
        for (k, c) in places.enumerated() {
            let p = Self.frame.metres(c)
            for m in mouths[Self.square(p)] ?? [] {
                let away = simd_distance(p, m.at), goes = simd_dot(toward[k], m.inward), key = Key(
                    passage: m.passage,
                    isLast: m.isLast
                )
                guard away < Self.beside, abs(goes) > 0.7 * simd_length(toward[k]) else { continue }
                if goes > 0 {
                    if let was = into[key], k - was.k <= same, was.away <= away { continue }
                    into[key] = (k, away)
                } else if let from = into[Key(passage: m.passage, isLast: !m.isLast)],
                          case let long = passages[m.passage].run.last ?? 0,
                          abs(Double(k - from.k) * step - long) < 40 + 0.05 * long
                {
                    let start = Key(passage: m.passage, isLast: !m.isLast)
                    if let i = found.lastIndex(where: { $0.at == start }),
                       k - found[i].to.k <= same
                    { if away < found[i].to.away { found[i].to = (
                        k,
                        away
                    ) } } else { found.append((from, (k, away), start)) }
                }
            }
        }
        var out: [SIMD2<Double>: Double] = [:]
        // (of two tubes side by side the one it is nearer to)
        for f in found.sorted(by: { $0.from.away + $0.to.away > $1.from.away + $1.to.away }) {
            let (line, run) = passages[f.at.passage], long = run.last ?? 0
            for k in f.from.k ... f.to.k {
                let s = Double(k - f.from.k) / Double(max(1, f.to.k - f.from.k)) * long
                out[SIMD2(places[k].latitude, places[k].longitude)] = Self.place(line, run, f.at.isLast ? long - s : s)
                    .z
            }
        }
        return out
    }

    /// Metres it counts as beside a way, for each radian one goes another way than that. (A railway may cross over another at 10°, 200 m long: where they cross only the direction tells which one is on.)
    static let turn = 15.0

    /// The floor one is on here: the nearest, by place and by direction; nil: there is none, or a way that goes over it nearly along it is nearer still.
    func floor(at c: CLLocationCoordinate2D, toward: SIMD2<Double>, on way: WorldWay) -> Double? {
        let p = Self.frame.metres(c), square = Self.square(p)
        guard let near = cells[square] else { return nil }
        var best: (sea: Double, away: Double)?
        for f in near { if let a = Self.away(f, p, toward, way), a.metres < best?.away ?? .infinity { best = (
            f.sea + f.rise * a.along,
            a.metres
        ) } }
        guard let best, best.away <= above(p, toward, way, square) else { return nil }
        return best.sea
    }
    /// How far one is from being on the nearest way that goes over a floor here.
    private func above(_ p: SIMD2<Double>, _ toward: SIMD2<Double>, _ way: WorldWay, _ square: SIMD2<Int32>) -> Double {
        (over[square] ?? []).reduce(.infinity) { min($0, Self.away($1, p, toward, way, more: 1)?.metres ?? .infinity) }
    }
    /// How far one is from being on a piece, by place and by direction; how far along it one is, and how far beside its middle. nil: not on it.
    /// - Parameter more: metres beyond its ends
    private static func away(_ f: Piece, _ p: SIMD2<Double>, _ toward: SIMD2<Double>, _ way: WorldWay,
                             more: Double = 0) -> (metres: Double, along: Double, beside: Double)?
    {
        let long = simd_length(toward)
        guard long > 0, way.goes(in: f.way) else { return nil }
        let v = p - f.from, s = simd_dot(v, f.along), straight = abs(simd_dot(toward, f.along)) / long,
            beside = abs(v.x * f.along.y - v.y * f.along.x)
        guard s >= -more, s <= f.long + more, straight > 0.85, beside < f.half else { return nil }
        // (on foot one is on the path rather than on the road that lies under it)
        return (beside + turn * acos(min(1, straight)) - (way == .path && f.way == .path ? 1 : 0), s, beside)
    }
}

nonisolated extension WorldWay {
    /// Whether it goes where a tunnel for that is. (On foot one goes along roads, too, but no motorway.)
    func goes(in t: TunnelFile.Way) -> Bool {
        switch self {
        case .rail: t.isRail
        case .road: !t.isRail && t != .path
        case .path: !t.isRail && t != .motorway
        case .rope: false
        }
    }
}
