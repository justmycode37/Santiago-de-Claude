import CoreLocation
import Foundation
import simd

/// How high the rails lie in a tunnel, for trains and for the journey's line: straight from the way's height before one portal to that
/// before the other. OpenStreetMap has no heights of rails, and cuts a tunnel into several lines; those that meet are one here. Where
/// tunnels branch inside a mountain the branch is as high as the portals round it make it, the nearer ones more.
nonisolated struct TunnelHeights: Sendable {
    private var trains: TunnelNet, trams: TunnelNet

    /// - Parameters: the lines of `rail-tunnels.txt`
    init(trains: [[CLLocationCoordinate2D]], trams: [[CLLocationCoordinate2D]] = []) {
        (self.trains, self.trams) = (
            TunnelNet(trains),
            TunnelNet(trams)
        )
    }

    /// Metres above the sea; nil outside of a tunnel, and while the land before one of its portals is not known.
    /// - Parameters:
    ///   - version: the portals' heights are remembered for as long as it stays the same (`MapWorld.landVersion`)
    ///   - way: the height of the rails outside of a tunnel, on a bridge too, and where they go there, east and north (`WorldContext.way`)
    mutating func height(
        at c: CLLocationCoordinate2D,
        _ mode: Kante_V1_Mode,
        version: Int,
        way: (CLLocationCoordinate2D, SIMD2<Double>) -> Double?
    ) -> Double? {
        mode == .tram || mode == .metro ? trams.height(at: c, version, way) : trains.height(at: c, version, way)
    }

    /// The portals of the tunnel a place is in; empty outside.
    func portals(at c: CLLocationCoordinate2D,
                 _ mode: Kante_V1_Mode) -> [CLLocationCoordinate2D]
    {
        mode == .tram || mode == .metro ? trams
            .portals(at: c) : trains.portals(at: c)
    }
}

/// Tunnels that hang together: ways between nodes, a node being a portal or a place where three or more ways meet.
private nonisolated struct TunnelNet: Sendable {
    private struct Way: Sendable { var from: Int, to: Int, length: Double }
    /// A straight piece of a way: its ends in metres round the country's middle, and how far along the way they are.
    private struct Piece: Sendable { var a: SIMD2<Double>, b: SIMD2<Double>, way: Int, start: Double }
    private struct Whole: Sendable { var portals: [Int], forks: [Int], ways: [Int] }

    /// By node, for the portals: a place a little outside, and the direction out. The land at the portal itself is often the top of the rock.
    private var outsides: [Int: (at: CLLocationCoordinate2D, toward: SIMD2<Double>)] = [:]
    private var nodes: [CLLocationCoordinate2D] = [], ways: [Way] = [], pieces: [Piece] = [],
                cells: [SIMD2<Int32>: [Int32]] = [:]
    private var wholes: [Whole] = [], wholeOf: [Int] = []
    /// By whole: the portals' heights, and all nodes' from them.
    private var known: [Int: (version: Int, portals: [Double], nodes: [Int: Double])] = [:]

    private static let frame = LocalFrame(CLLocationCoordinate2D(latitude: 46.8, longitude: 8.2))
    /// Metres: ends this near are one; a train is drawn at most this far off its line; the squares pieces are looked up in.
    private static let joint = 3.0, snap = 4.0, cell = 64.0

    private static func square(_ p: SIMD2<Double>, _ size: Double) -> SIMD2<Int32> {
        SIMD2(
            Int32((p.x / size).rounded(.down)),
            Int32((p.y / size).rounded(.down))
        )
    }

    init(_ lines: [[CLLocationCoordinate2D]]) {
        let lines = lines.filter { $0.count > 1 }.map { $0.map(Self.frame.metres) }
        // Ends that are one place get one number; so does a corner of another line an end lies on: the line is cut there.
        var places: [SIMD2<Double>] = [], near: [SIMD2<Int32>: [Int]] = [:]
        func place(_ p: SIMD2<Double>) -> Int? {
            let k = Self.square(p, Self.joint)
            var best: (Int, Double)?
            for x in k.x - 1 ... k.x + 1 { for y in k.y - 1 ... k.y + 1 { for i in near[SIMD2(x, y)] ?? [] {
                let d = simd_length(places[i] - p)
                if d <= Self.joint, d < best?.1 ?? .infinity { best = (i, d) }
            } } }
            return best?.0
        }
        for l in lines { for e in [l[0], l[l.count - 1]] where place(e) == nil { near[
            Self.square(e, Self.joint),
            default: []
        ].append(places.count); places.append(e) } }
        var parts: [(from: Int, to: Int, points: [SIMD2<Double>])] = []
        for l in lines {
            var from = place(l[0])!, points = [l[0]]
            for (i, p) in l.enumerated().dropFirst() {
                points.append(p)
                guard let to = place(p), to != from || i == l.count - 1 else { continue }
                if to != from { parts.append((from, to, points)) }
                (from, points) = (to, [p])
            }
        }
        // Where just two parts meet the tunnel goes on: one way from fork or portal to the next.
        var at = [[Int]](repeating: [], count: places.count), used = [Bool](repeating: false, count: parts.count)
        for (i, p) in parts.enumerated() { at[p.from].append(i); at[p.to].append(i) }
        var number: [Int: Int] = [:]
        func node(_ p: Int) -> Int {
            if let n = number[p] { return n }
            number[p] = nodes.count
            nodes.append(Self.frame.place(places[p]))
            return nodes.count - 1
        }
        func follow(_ start: Int, _ first: Int) {
            var here = start, part = first, along = 0.0
            let way = ways.count
            while true {
                used[part] = true
                let p = parts[part], points = p.from == here ? p.points : p.points.reversed()
                for (a, b) in zip(points, points.dropFirst()) where a != b {
                    let i = Int32(pieces.count), low = Self.square(simd_min(a, b) - Self.snap, Self.cell),
                        high = Self.square(
                            simd_max(a, b) + Self.snap,
                            Self.cell
                        )
                    pieces.append(Piece(a: a, b: b, way: way, start: along))
                    along += simd_length(b - a)
                    // (only the squares the piece itself comes near: a long one crosses few of its box)
                    for x in low.x ... high.x { for y in low.y ... high.y {
                        let middle = (SIMD2(Double(x), Double(y)) + 0.5) * Self.cell
                        if Self.away(middle, a, b).distance <= Self.cell * 0.71 + Self.snap { cells[
                            SIMD2(x, y),
                            default: []
                        ].append(i) }
                    } }
                }
                here = p.from == here ? p.to : p.from
                guard at[here].count == 2, here != start, let next = at[here].first(where: { !used[$0] }) else { break }
                part = next
            }
            ways.append(Way(from: node(start), to: node(here), length: max(along, 0.01)))
        }
        for p in places.indices where at[p].count != 2 { for i in at[p] where !used[i] { follow(p, i) } }
        for p in places.indices where at[p].count == 1 {
            let part = parts[at[p][0]], points = part.from == p ? part.points : part.points.reversed()
            // (the last metres of a line may point anywhere)
            guard let n = number[p],
                  let inside = points.first(where: { simd_length($0 - points[0]) >= WorldLines.outside }) ?? points
                      .last,
                  inside != points[0] else { continue }
            let out = simd_normalize(points[0] - inside)
            outsides[n] = (Self.frame.place(points[0] + out * WorldLines.outside), out)
        }
        // (what goes round in a circle has no portal: it is left without heights)
        for i in parts.indices where !used[i] { follow(parts[i].from, i) }

        var touching = [[Int]](repeating: [], count: nodes.count)
        for (i, w) in ways.enumerated() { touching[w.from].append(i); touching[w.to].append(i) }
        wholeOf = [Int](repeating: -1, count: nodes.count)
        for n in nodes.indices where wholeOf[n] < 0 {
            var whole = Whole(portals: [], forks: [], ways: []), open = [n]
            wholeOf[n] = wholes.count
            while let k = open.popLast() {
                if touching[k].count == 1 { whole.portals.append(k) } else { whole.forks.append(k) }
                for w in touching[k] {
                    if ways[w].from == k { whole.ways.append(w) }
                    for o in [ways[w].from, ways[w].to]
                        where wholeOf[o] < 0 { wholeOf[o] = wholes.count; open.append(o) }
                }
            }
            wholes.append(whole)
        }
    }

    private static func away(_ p: SIMD2<Double>, _ a: SIMD2<Double>,
                             _ b: SIMD2<Double>) -> (distance: Double, share: Double)
    {
        let d = b - a, t = min(1, max(0, simd_dot(p - a, d) / simd_dot(d, d)))
        return (simd_length(a + d * t - p), t)
    }

    /// The way a place is on, and how far along it (0…1).
    private func find(_ c: CLLocationCoordinate2D) -> (way: Int, share: Double)? {
        let p = Self.frame.metres(c)
        var best: (piece: Piece, share: Double, distance: Double)?
        for i in cells[Self.square(p, Self.cell)] ?? [] {
            let q = pieces[Int(i)], (d, t) = Self.away(p, q.a, q.b)
            if d <= Self.snap, d < best?.distance ?? .infinity { best = (q, t, d) }
        }
        return best.map { (
            $0.piece.way,
            min(1, ($0.piece.start + simd_length($0.piece.b - $0.piece.a) * $0.share) / ways[$0.piece.way].length)
        ) }
    }

    func portals(at c: CLLocationCoordinate2D) -> [CLLocationCoordinate2D] {
        find(c)
            .map { wholes[wholeOf[ways[$0.way].from]].portals.map { nodes[$0] } } ?? []
    }

    mutating func height(
        at c: CLLocationCoordinate2D,
        _ version: Int,
        _ way: (CLLocationCoordinate2D, SIMD2<Double>) -> Double?
    ) -> Double? {
        guard let f = find(c) else { return nil }
        let w = ways[f.way], k = wholeOf[w.from]
        if known[k]?.version != version {
            let heights = wholes[k].portals.compactMap { n in outsides[n].flatMap { way($0.at, $0.toward) } }
            if heights.isEmpty || heights.count < wholes[k].portals.count { known[k] = (version, [], [:]) }
            else if let old = known[k], old.portals == heights {
                known[k]!.version = version
            } else { known[k] = (version, heights, solve(wholes[k], heights)) }
        }
        guard let a = known[k]?.nodes[w.from], let b = known[k]?.nodes[w.to] else { return nil }
        return a + (b - a) * f.share
    }

    /// The heights of the forks: each is the mean of what the ways from it lead to, the shorter the way the more it counts.
    private func solve(_ whole: Whole, _ heights: [Double]) -> [Int: Double] {
        var out = Dictionary(uniqueKeysWithValues: zip(whole.portals, heights))
        let n = whole.forks.count, index = Dictionary(uniqueKeysWithValues: whole.forks.enumerated().map { ($1, $0) })
        guard n > 0 else { return out }
        var m = [[Double]](repeating: [Double](repeating: 0, count: n + 1), count: n)
        for i in whole.ways {
            let w = ways[i], pull = 1 / w.length
            guard w.from != w.to else { continue }
            for (a, b) in [(w.from, w.to), (w.to, w.from)] {
                guard let row = index[a] else { continue }
                m[row][row] += pull
                if let column = index[b] { m[row][column] -= pull } else { m[row][n] += pull * out[b]! }
            }
        }
        // (each row's own number is the largest in it: nothing has to be swapped)
        for i in 0 ..< n {
            guard m[i][i] > 1e-12 else { continue }
            for r in (i + 1) ..< n where m[r][i] != 0 {
                let k = m[r][i] / m[i][i]
                for c in i ... n { m[r][c] -= k * m[i][c] }
            }
        }
        for i in stride(from: n - 1, through: 0, by: -1) where m[i][i] > 1e-12 {
            var v = m[i][n]
            for c in (i + 1) ..< n { v -= m[i][c] * (out[whole.forks[c]] ?? 0) }
            out[whole.forks[i]] = v / m[i][i]
        }
        return out
    }
}
