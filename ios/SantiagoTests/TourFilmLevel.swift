// LOGIC_TEST
import CoreLocation
import Metal
import simd
@testable import Santiago

/// A square whose land is as smooth as it is where one walks on it: the heights the land has there show each opening down to a passage as a crater, as the measured ground goes down in it.
/// The land's own vertices are put onto one gently bent plane, fitted through what lies level. For the film alone.
@MainActor final class FilmLevel {
    /// As in `FilmLevel.source`. `from`: the frame's middle from the eye, and its scale; `axis`: along and to the right; `box`: metres along from, to, to the right from, to; `a`, `b`: the plane's six numbers, how high the world has grown, 1 if there is one.
    private struct Shape { var from = SIMD4<Float>(), axis = SIMD4<Float>(), box = SIMD4<Float>(), a = SIMD4<Float>(), b = SIMD4<Float>() }
    private var box: [Double]?, axis = FilmAxis(toward: 0), frame: LocalFrame?, plane: [Double]?, version = -1
    private weak var land: LandPart?

    init(_ land: LandPart) {
        self.land = land
        land.film = { [weak self] e, f in
            var s = self?.shape(f) ?? Shape()
            e.setVertexBytes(&s, length: MemoryLayout<Shape>.stride, index: 4)
        }
    }

    func set(_ box: [Double]?, axis: FilmAxis, frame: LocalFrame) { (self.box, self.axis, self.frame, plane, version) = (box, axis, frame, nil, -1) }

    private func shape(_ f: WorldFrame) -> Shape? {
        guard let box, let frame, let land else { return nil }
        if land.version != version { (version, plane) = (land.version, fit(box, frame, land)) }
        guard let k = plane?.map({ Float($0) }) else { return nil }
        let p = f.place(frame)
        return Shape(from: SIMD4(p.offset, p.scale), axis: SIMD4<Float>(lowHalf: SIMD2<Float>(axis.along), highHalf: SIMD2<Float>(axis.right)), box: SIMD4<Float>(box.map { Float($0) }), a: SIMD4(k[0], k[1], k[2], k[3]), b: SIMD4(k[4], k[5], p.rise, 1))
    }

    /// The least squares through all heights in the square, again and again without those that lie far off: the holes, and what is no ground.
    private func fit(_ box: [Double], _ frame: LocalFrame, _ land: LandPart) -> [Double]? {
        var points: [(terms: [Double], z: Double)] = []
        for i in 0...40 { for j in 0...40 {
            let q = SIMD2(box[0] + (box[1] - box[0]) * Double(i) / 40, box[2] + (box[3] - box[2]) * Double(j) / 40), x = q.x / 100, y = q.y / 100
            if let z = land.height(at: frame.place(axis.back(q))) { points.append(([1, x, y, x * x, x * y, y * y], z)) }
        } }
        guard points.count > 800 else { return nil }
        let middle = points.map(\.z).sorted()[points.count / 2]
        var used = points.filter { abs($0.z - middle) < 1.5 }, k = [Double](repeating: 0, count: 6)
        for _ in 0..<6 {
            var m = [[Double]](repeating: [Double](repeating: 0, count: 7), count: 6)
            for p in used { for r in 0..<6 { for c in 0..<6 { m[r][c] += p.terms[r] * p.terms[c] }; m[r][6] += p.terms[r] * p.z } }
            for i in 0..<6 {
                guard let best = (i..<6).max(by: { abs(m[$0][i]) < abs(m[$1][i]) }), abs(m[best][i]) > 1e-9 else { return nil }
                m.swapAt(i, best)
                for r in 0..<6 where r != i { let q = m[r][i] / m[i][i]; for c in i..<7 { m[r][c] -= q * m[i][c] } }
            }
            k = (0..<6).map { m[$0][6] / m[$0][$0] }
            func off(_ p: (terms: [Double], z: Double)) -> Double { abs(zip(p.terms, k).reduce(0) { $0 + $1.0 * $1.1 } - p.z) }
            let limit = max(0.12, points.map(off).sorted()[points.count / 2] * 2)
            let next = points.filter { off($0) < limit }
            guard next.count > 200 else { break }
            used = next
        }
        print("LEVEL \(k.map { String(format: "%.2f", $0) }.joined(separator: " ")), through \(used.count) of \(points.count)")
        return k
    }

    static let source: String = {
        var s = LandShader.source
        func put(_ new: String, _ old: String, before: Bool = false) { precondition(s.components(separatedBy: old).count == 2, "the land's shader has changed: \(old)"); s = s.replacingOccurrences(of: old, with: before ? new + old : old + new) }
        put("struct FilmLevel { float4 from, axis, box, a, b; };\n    ", "vertex LandPoint landVertex(", before: true)
        put(", constant FilmLevel& l [[buffer(4)]]", "const device LandVertex* points [[buffer(3)]]")
        put("""

                float2 local = (p.xy - l.from.xy) / max(l.from.w, 1e-6), q = float2(dot(local, l.axis.xy), dot(local, l.axis.zw)), t1 = q / 100;
                float level = l.b.w > 0 ? smoothstep(0.0, 5.0, min(min(q.x - l.box.x, l.box.y - q.x), min(q.y - l.box.z, l.box.w - q.y))) : 0;
                if (level > 0) p.z = mix(p.z, (l.a.x + dot(l.a.yz, t1) + l.a.w * t1.x * t1.x + l.b.x * t1.x * t1.y + l.b.y * t1.y * t1.y) * l.b.z + l.from.z, level);
        """, "p.z += float(v.step) * t.heights.z * m;")
        put("\n        o.lean *= 1 - level;", "o.lean = mix(float2(v.lean), float2(v.above), m) / 127 * t.heights.z;")
        return s
    }()
}
