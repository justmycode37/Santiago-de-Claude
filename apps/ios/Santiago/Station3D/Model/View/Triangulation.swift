import Foundation

/// Cuts a polygon with holes into triangles: the holes are joined to the outline, then ears are cut off (the method of
/// Mapbox's earcut). Indices count through the rings one after the other.
nonisolated enum Triangulation {
    typealias XY = SIMD2<Double>

    private final class Node {
        let i: Int, p: XY
        unowned(unsafe) var prev: Node!, next: Node!
        init(_ i: Int, _ p: XY) {
            self.i = i; self.p = p
        }
    }

    static func area(_ r: [XY]) -> Double {
        var s = 0.0
        for k in r.indices { let a = r[k], b = r[(k + 1) % r.count]; s += a.x * b.y - b.x * a.y }
        return s / 2
    }

    static func triangles(_ rings: [[XY]]) -> [(Int, Int, Int)] {
        var pool: [Node] = []
        func list(_ r: [XY], from: Int, ccw: Bool) -> Node? {
            guard r.count > 2 else { return nil }
            var first: Node?, last: Node?
            let order = (area(r) > 0) == ccw ? Array(r.indices) : r.indices.reversed()
            for k in order {
                if let l = last, distance(l.p, r[k]) < 1e-6 { continue }
                let n = Node(from + k, r[k])
                pool.append(n)
                if let l = last { l.next = n; n.prev = l } else { first = n }
                last = n
            }
            guard let f = first, var l = last, f !== l else { return nil }
            if distance(f.p, l.p) < 1e-6 { l = l.prev }
            l.next = f; f.prev = l
            return f
        }
        guard let outline = rings.first, var start = list(outline, from: 0, ccw: true) else { return [] }
        var at = outline.count
        var holes: [Node] = []
        for h in rings.dropFirst() {
            if let n = list(h, from: at, ccw: false) {
                var left = n, q = n.next!
                while q !==
                    n { if q.p.x < left.p.x || (q.p.x == left.p.x && q.p.y < left.p.y) { left = q }; q = q.next }
                holes.append(left)
            }
            at += h.count
        }
        for h in holes.sorted(by: { $0.p.x < $1.p.x }) {
            guard let b = bridge(h, start) else { continue }
            // a double edge from b to the hole and back
            let b2 = Node(b.i, b.p), h2 = Node(h.i, h.p), bn = b.next!, hp = h.prev!
            pool += [b2, h2]
            b.next = h; h.prev = b
            h2.next = b2; b2.prev = h2
            b2.next = bn; bn.prev = b2
            hp.next = h2; h2.prev = hp
            start = b
        }
        var out: [(Int, Int, Int)] = []
        cut(start, &out)
        withExtendedLifetime(pool) {}
        return out
    }

    private static func distance(_ a: XY, _ b: XY) -> Double {
        abs(a.x - b.x) + abs(a.y - b.y)
    }
    private static func turn(_ a: XY, _ b: XY,
                             _ c: XY) -> Double
    {
        (b.x - a.x) * (c.y - a.y) - (b.y - a.y) * (c.x - a.x)
    }
    private static func inside(_ p: XY, _ a: XY, _ b: XY,
                               _ c: XY) -> Bool
    {
        turn(a, b, p) >= 0 && turn(b, c, p) >= 0 && turn(
            c,
            a,
            p
        ) >= 0
    }

    /// The point of the outline a hole is joined to: seen from the hole's leftmost point, looking left.
    private static func bridge(_ h: Node, _ start: Node) -> Node? {
        let hp = h.p
        var qx = -Double.infinity, m: Node?
        var p = start
        repeat {
            let a = p.p, b = p.next.p
            // (the outline runs counter-clockwise: an edge going down has the inside to its right)
            if hp.y <= a.y && hp.y >= b.y && a.y != b.y {
                let x = a.x + (hp.y - a.y) * (b.x - a.x) / (b.y - a.y)
                if x <= hp.x && x > qx {
                    qx = x
                    m = a.x < b.x ? p : p.next
                    if x == hp.x { return m }
                }
            }
            p = p.next
        } while p !== start
        guard var best = m else { return nil }
        let stop = best, mp = best.p
        var tanMin = Double.infinity
        p = best
        repeat {
            if hp.x >= p.p.x && p.p.x >= mp.x && hp.x != p.p.x,
               within(p.p, hp, mp, XY(qx, hp.y))
            {
                let t = abs(hp.y - p.p.y) / (hp.x - p.p.x)
                if sees(p, h), t < tanMin || (t == tanMin && p.p.x > best.p.x) { best = p; tanMin = t }
            }
            p = p.next
        } while p !== stop
        return best
    }
    /// In the triangle, whichever way round it is.
    private static func within(_ p: XY, _ a: XY, _ b: XY, _ c: XY) -> Bool {
        let u = turn(a, b, p), v = turn(b, c, p), w = turn(c, a, p)
        return (u >= 0 && v >= 0 && w >= 0) || (u <= 0 && v <= 0 && w <= 0)
    }
    /// The way from a to b starts on the inside of the outline at a.
    private static func sees(_ a: Node, _ b: Node) -> Bool {
        turn(a.prev.p, a.p, a.next.p) > 0 ? turn(a.p, b.p, a.next.p) <= 0 && turn(a.p, a.prev.p, b.p) <= 0
            : turn(a.p, b.p, a.prev.p) > 0 || turn(a.p, a.next.p, b.p) > 0
    }

    private static func cut(_ from: Node, _ out: inout [(Int, Int, Int)]) {
        var ear = from, stop = from, left = 0
        var n = 1, q = from.next!
        while q !== from { n += 1; q = q.next }
        var relaxed = false
        while n > 2 {
            let a = ear.prev!, b = ear, c = ear.next!, t = turn(a.p, b.p, c.p)
            if abs(t) < 1e-12 || isEar(ear, relaxed: relaxed) {
                if abs(t) >= 1e-12 { out.append((a.i, b.i, c.i)) }
                a.next = c; c.prev = a
                n -= 1; left = 0
                ear = c.next; stop = c.next
                continue
            }
            ear = c
            left += 1
            if ear === stop || left > n {
                // (a ring that crosses itself: the convex corners as they come)
                if relaxed { return }
                relaxed = true; left = 0; stop = ear
            }
        }
    }
    private static func isEar(_ e: Node, relaxed: Bool) -> Bool {
        let a = e.prev!, b = e, c = e.next!
        if turn(a.p, b.p, c.p) <= 0 { return false }
        if relaxed { return true }
        let x0 = min(a.p.x, b.p.x, c.p.x), x1 = max(a.p.x, b.p.x, c.p.x), y0 = min(a.p.y, b.p.y, c.p.y), y1 = max(
            a.p.y,
            b.p.y,
            c.p.y
        )
        var p = c.next!
        while p !== a {
            let q = p.p
            if q.x >= x0 && q.x <= x1 && q.y >= y0 && q.y <= y1 && q != a.p && q != b.p && q != c.p && inside(
                q,
                a.p,
                b.p,
                c.p
            ) && turn(p.prev.p, q, p.next.p) <= 0 { return false }
            p = p.next
        }
        return true
    }
}
