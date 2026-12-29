import CoreLocation
import Foundation
import simd

/// A name in the world.
nonisolated struct WorldName: Identifiable, Sendable, Equatable {
    var id: String, text: String
    var at: CLLocationCoordinate2D
    var kind: NameStyle.Kind, look: NameLook, stand: NameStand
    /// Whose name goes first where there is not room for all: smaller first. Rivers and streets come last: upright they take the room that along their line they do not.
    var importance: Double
    /// What it was read from, and the zoom it was chosen at; whether it is one of a line (a street, a river), which may have it again further on.
    var tile: TileKey, zoom: Double, isLine: Bool

    static func == (a: Self,
                    b: Self) -> Bool
    {
        a.id == b.id && a.look == b.look && a.stand == b.stand && a.importance == b.importance && a
            .at.latitude == b.at.latitude && a.at.longitude == b.at.longitude
    }
}

/// Which names of the flat map stand in the world: each at the zoom it is seen at where it is. In the middle that is the map's own zoom, so nothing changes as the map tilts; far away it
/// is a smaller one, with fewer names.
nonisolated enum WorldNames {
    /// swisstopo's finest tiles, and the smallest zoom names are read at.
    static let finest = 14, coarsest = 7.5
    private static let first = 7
    /// The tiles kept in view at most.
    static let most = 40

    /// The zoom at which the flat map shows things as large as they are here.
    static func zoom(_ f: WorldFrame, at p: SIMD3<Double>) -> Double {
        log2(f.points(at: p) / (512 * f.anchor.metre))
    }

    struct Wish: Equatable, Sendable { var key: TileKey, near: Double }

    /// The tiles whose names are seen, the nearest first.
    static func tiles(_ f: WorldFrame) -> [Wish] {
        var out: [Wish] = [], stack: [TileKey] = []
        let n = Double(1 << first), x = Int(f.anchor.x * n), y = Int(f.anchor.y * n)
        for dy in -1 ... 1 { for dx in -1 ... 1 { stack.append(TileKey(first, x + dx, y + dy)) } }
        while let k = stack.popLast() {
            let r = GroundPages.rect(k), m = f.anchor.metre
            let low = SIMD3((r.west - f.anchor.x) / m, (f.anchor.y - r.south) / m, f.up(0)), high = SIMD3(
                (r.east - f.anchor.x) / m,
                (f.anchor.y - r.north) / m,
                f.up(4700)
            )
            guard f.sees(low: simd_min(low, high), high: simd_max(low, high)) else { continue }
            let near = max(1, simd_length(simd_clamp(f.eye, low, high) - f.eye)),
                zoom = log2(f.focal / near / (512 * m))
            guard zoom >= coarsest else { continue }
            if Int(k.level) < finest, zoom >= Double(k.level) + 1 { for q in 0 ..< 4 { stack.append(GroundPages.child(
                k,
                q
            )) } } else { out.append(Wish(key: k, near: near)) }
        }
        return Array(out.sorted { $0.near < $1.near }.prefix(most))
    }

    /// The nearest coarser tile that is there: it stands in for one that is not.
    static func parent(_ k: TileKey, _ isThere: (TileKey) -> Bool) -> TileKey? {
        var k = k
        while k.level > first {
            k = GroundPages.parent(k)
            if isThere(k) { return k }
        }
        return nil
    }

    /// The names in these tiles, as they are seen in this frame.
    /// - Parameters:
    ///   - coarser: what is read in place of wished tiles that are not there yet, each only where those are that it stands in for
    ///   - land: metres above the sea; nil where it is not known. A summit knows its own.
    static func names(
        _ tiles: [(key: TileKey, tile: VectorTile)],
        coarser: [(key: TileKey, tile: VectorTile, gaps: [TileKey])] = [],
        _ style: NameStyle,
        _ f: WorldFrame,
        land: (CLLocationCoordinate2D) -> Double?
    ) -> [WorldName] {
        // (it is asked anew a few times a second: what comes in meanwhile is there already)
        let room = CGSize(width: f.size.width * 0.3, height: f.size.height * 0.2)
        var out: [WorldName] = [], there: [String: [(at: SIMD3<Double>, apart: Double)]] = [:]
        let gaps = tiles.map { _ in [MercatorRect]() } + coarser.map { $0.gaps.map(GroundPages.rect) }
        for (order, l) in style.layers.enumerated() {
            for (i, (key, tile)) in (tiles + coarser.map { ($0.key, $0.tile) }).enumerated() {
                guard let layer = tile.layers[l.from] else { continue }
                let r = GroundPages.rect(key), unit = r.width / Double(layer.extent)
                for g in layer.features {
                    guard let spot = spot(g, layer, l) else { continue }
                    if i >= tiles.count, !gaps[i].contains(where: { $0.holds(
                        r.west + spot.at.x * unit,
                        r.north + spot.at.y * unit
                    ) }) { continue }
                    let at = f.anchor.place(SIMD2(
                        r.west + spot.at.x * unit - f.anchor.x,
                        f.anchor.y - r.north - spot.at.y * unit
                    ) / f.anchor.metre)
                    let p = f.metres(at, height: land(at) ?? layer.value(g, "ele").number ?? f.shift)
                    guard let seen = f.point(p), seen.x > -room.width, seen.y > -room.height,
                          seen.x < f.size.width + room.width, seen.y < f.size.height + room.height else { continue }
                    let zoom = zoom(f, at: p)
                    guard zoom >= coarsest, let n = style.name(
                        l,
                        GroundStyle.Scene(zoom: zoom, layer: layer, feature: g)
                    ) else { continue }
                    let points = f.points(at: p)
                    // (a street has to be about as long as its name)
                    if l.isLine,
                       spot.length * unit / f.anchor.metre * points < Double(n.text.count) * n.look
                           .size * 0.45 { continue }
                    // The same name in the next tile, or in a coarser one of the same place: once is enough. A long river has it again further on.
                    let apart = apart(l.isLine) / points
                    let same = "\(l.from)|\(n.text)"
                    if there[same]?
                        .contains(where: { simd_length($0.at - p) < max($0.apart, apart) }) == true { continue }
                    there[same, default: []].append((p, apart))
                    out.append(WorldName(
                        id: "\(same)|\(Int((at.latitude * 200).rounded()))|\(Int((at.longitude * 200).rounded()))",
                        text: n.text,
                        at: at,
                        kind: l.kind,
                        look: n.look,
                        stand: n.stand,
                        importance: Double(l.isLine ? order + style.layers.count : order) * 1000 + min(
                            max(n.rank, 0),
                            999
                        ),
                        tile: key,
                        zoom: zoom,
                        isLine: l.isLine
                    ))
                }
            }
        }
        var ids = Set<String>()
        return out.filter { ids.insert($0.id).inserted }
    }

    /// Points from a name within which the same one is not written again.
    private static func apart(_ isLine: Bool) -> Double {
        isLine ? 320 : 120
    }

    /// Which of the names that are seen stand on although what they were read from is not among the wished tiles any more: those where a wished tile is not there yet. Not beside the same
    /// name, and not where the map has gone so far away that they would be much too large.
    static func staying(
        _ seen: [WorldName],
        gaps: [TileKey],
        beside found: [WorldName],
        _ f: WorldFrame,
        land: (CLLocationCoordinate2D) -> Double?
    ) -> [WorldName] {
        struct Same: Hashable { var text: String, kind: NameStyle.Kind }
        let gaps = gaps.map(GroundPages.rect), ids = Set(found.map(\.id))
        guard !gaps.isEmpty else { return [] }
        func at(_ n: WorldName) -> SIMD3<Double> {
            f.metres(n.at, height: land(n.at) ?? f.shift)
        }
        var there = Dictionary(grouping: found, by: { Same(text: $0.text, kind: $0.kind) }).mapValues { $0.map(at) }
        return seen.sorted { ($0.importance, $0.id) < ($1.importance, $1.id) }.filter { n in
            let m = LocalFrame(n.at)
            guard !ids.contains(n.id), gaps.contains(where: { $0.holds(m.x, m.y) }) else { return false }
            let p = at(n), same = Same(text: n.text, kind: n.kind), apart = apart(n.isLine) / f.points(at: p)
            guard zoom(f, at: p) > n.zoom - 1.5,
                  there[same]?.contains(where: { simd_length($0 - p) < apart }) != true else { return false }
            there[same, default: []].append(p)
            return true
        }
    }

    /// The same name in other colours, from the tile it was read from. nil: there is none in this style
    static func again(_ n: WorldName, _ tile: VectorTile, _ style: NameStyle) -> WorldName? {
        let r = GroundPages.rect(n.tile), m = LocalFrame(n.at)
        for l in style.layers where l.kind == n.kind && l.isLine == n.isLine {
            guard let layer = tile.layers[l.from] else { continue }
            let unit = r.width / Double(layer.extent)
            for g in layer.features {
                guard let spot = spot(g, layer, l), abs(r.west + spot.at.x * unit - m.x) < unit,
                      abs(r.north + spot.at.y * unit - m.y) < unit,
                      let to = style.name(l, GroundStyle.Scene(zoom: n.zoom, layer: layer, feature: g)),
                      to.text == n.text else { continue }
                var out = n
                (out.look, out.stand) = (to.look, to.stand)
                return out
            }
        }
        return nil
    }

    /// Where a feature's name stands, in the tile's numbers: the point itself, or the middle of its longest line.
    private static func spot(_ g: VectorTile.Feature, _ l: VectorTile.Layer,
                             _ s: NameStyle.Layer) -> (at: SIMD2<Double>, length: Double)?
    {
        func point(_ i: Int) -> SIMD2<Double> {
            SIMD2(Double(l.points[i].x), Double(l.points[i].y))
        }
        guard g.kind != .area, s.isLine == (g.kind == .line) else { return nil }
        guard g.kind == .line else {
            let p = point(l.lines[g.lines.lowerBound].lowerBound), n = Double(l.extent)
            // (a neighbour's, a little over the edge)
            return p.x >= 0 && p.y >= 0 && p.x < n && p.y < n ? (p, 0) : nil
        }
        var best: (line: Range<Int>, length: Double)?
        for i in g.lines {
            let r = l.lines[i], length = r.dropFirst().reduce(0) { $0 + simd_length(point($1) - point($1 - 1)) }
            if length > best?.length ?? 0 { best = (r, length) }
        }
        guard let best else { return nil }
        var rest = best.length / 2
        for i in best.line.dropFirst() {
            let a = point(i - 1), b = point(i), d = simd_length(b - a)
            if rest <= d, d > 0 { return (a + (b - a) * (rest / d), best.length) }
            rest -= d
        }
        return nil
    }
}

nonisolated extension WorldFrame {
    /// Whether land lies between the eye and a point so many metres above the ground at `c`. Buildings do not count.
    /// - Parameter land: its height above the sea
    func hides(_ c: CLLocationCoordinate2D, above: Double, land: (CLLocationCoordinate2D) -> Double?) -> Bool {
        guard rise > 0, let foot = land(c) else { return false }
        let from = metres(c, height: foot) + SIMD3(0, 0, above), away = simd_length(eye - from), d = (eye - from) / max(
            away,
            1
        )
        // What a slope would cut off by a few points is not hidden, and the ground right at the foot does not count: it is known only so well.
        let slack = 3 + away * 0.004, top = up(4700)
        var t = max(30, away * 0.01)
        while t < away {
            let q = from + d * t
            if q.z > top { return false }
            var gap = away * 0.05
            if let h = land(anchor.place(SIMD2(q.x, q.y))) {
                gap = q.z - up(h)
                if gap < -slack { return true }
            }
            t += max(25, away * 0.01, abs(gap) * 0.4)
        }
        return false
    }
}
