import CoreLocation
import simd

/// Where the tunnels of roads open (`tunnelPortals` in the web's src/bridge-decks.ts, `updatePortals` in src/app/xray.ts), from the pieces the map's tiles
/// cut them into. A place is in metres from the middle of the map.
nonisolated enum TunnelPortals {
    typealias Line = [SIMD2<Double>]

    /// - Parameters:
    ///   - major: tunnels of roads that lead somewhere; minor: those of streets, where only longer ones count
    ///   - tracks: rails in the open, near which there are no signs
    static func find(major: [[CLLocationCoordinate2D]], minor: [[CLLocationCoordinate2D]], tracks: [[CLLocationCoordinate2D]], in box: GeoBox) -> [CLLocationCoordinate2D] {
        let mid = box.center, metres = SIMD2(cos(mid.latitude * .pi / 180) * 111_320, 111_320)
        func flat(_ lines: [[CLLocationCoordinate2D]]) -> [Line] { lines.map { $0.map { SIMD2($0.longitude - mid.longitude, $0.latitude - mid.latitude) * metres } } }
        // (not at the very edge: half a sign says little)
        let reach = SIMD2(box.east - box.west, box.north - box.south) * metres * 0.47, rails = flat(tracks)
        func isSeen(_ p: SIMD2<Double>) -> Bool { abs(p.x) < reach.x && abs(p.y) < reach.y && !rails.contains { distance(p, to: $0) <= 8 } }
        return (ends(of: flat(major), where: isSeen) + ends(of: flat(minor), atLeast: 150, where: isSeen)).map {
            CLLocationCoordinate2D(latitude: mid.latitude + $0.y / metres.y, longitude: mid.longitude + $0.x / metres.x)
        }
    }

    /// The ends no other piece goes on from, of tunnels long enough as a whole.
    static func ends(of pieces: [Line], atLeast metres: Double = 40, where isSeen: (SIMD2<Double>) -> Bool = { _ in true }) -> [SIMD2<Double>] {
        let lines = once(pieces.filter { $0.count > 1 })
        var parent = Array(lines.indices), free: [(line: Int, at: SIMD2<Double>)] = []
        func root(_ i: Int) -> Int { var k = i; while parent[k] != k { k = parent[k] }; return k }
        for (i, l) in lines.enumerated() {
            for end in [l[0], l[l.count - 1]] {
                let near = lines.indices.filter { $0 != i }.map { ($0, distance(end, to: lines[$0])) }.min { $0.1 < $1.1 }
                if let near, near.1 <= 3 { parent[root(i)] = root(near.0) } else { free.append((i, end)) }
            }
        }
        var long: [Int: Double] = [:]
        for (i, l) in lines.enumerated() { long[root(i), default: 0] += length(l) }
        return free.filter { long[root($0.line)]! >= metres && isSeen($0.at) }.map(\.at)
    }

    /// MapLibre has tiles of a smaller zoom, too, to show while the others come: a piece that is there in both counts once, as the finer has it.
    private static func once(_ pieces: [Line]) -> [Line] {
        func isSame(_ a: Line, _ b: Line) -> Bool {
            let (from, to) = (a[0], a[a.count - 1]), (start, end) = (b[0], b[b.count - 1])
            return min(max(simd_distance(from, start), simd_distance(to, end)), max(simd_distance(from, end), simd_distance(to, start))) < 5 && abs(length(a) - length(b)) < 10
        }
        return pieces.sorted { $0.count > $1.count }.reduce(into: []) { all, l in if !all.contains(where: { isSame($0, l) }) { all.append(l) } }
    }

    private static func length(_ l: Line) -> Double { zip(l, l.dropFirst()).reduce(0) { $0 + simd_distance($1.0, $1.1) } }

    private static func distance(_ p: SIMD2<Double>, to l: Line) -> Double {
        var best = Double.infinity
        for (a, b) in zip(l, l.dropFirst()) {
            let d = b - a, t = simd_clamp(simd_dot(p - a, d) / max(simd_length_squared(d), 1e-9), 0, 1)
            best = min(best, simd_distance(p, a + d * t))
        }
        return best
    }
}
