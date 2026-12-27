import CoreLocation
import Foundation
import simd
@testable import Santiago
nonisolated enum LiveGeo { static func distM(_ a: CLLocationCoordinate2D, _ b: CLLocationCoordinate2D) -> Double { let f = LocalFrame(a), p = f.metres(b); return simd_length(p) } }
enum T {
    nonisolated static func holes(in i: BridgeIndex) -> (asked: Int, holes: [(id: UInt32, n: Int, at: CLLocationCoordinate2D)], lanes: Int) {
        struct Ask { var at: SIMD2<Double>, z: Double, id: UInt32, place: CLLocationCoordinate2D, isEnd: Bool }
        let f = i.file, unit = 4e7 / 1.5
        // (Mercator's square in some 1.5 m: straight lines stay straight, and what lies in a triangle stays in it)
        func flat(_ p: CLLocationCoordinate2D) -> SIMD2<Double> { SIMD2(LocalFrame.x(p.longitude), LocalFrame.y(p.latitude)) * unit }
        func box(_ p: SIMD2<Double>) -> SIMD2<Int32> { SIMD2(Int32((p.x / 4).rounded(.down)), Int32((p.y / 4).rounded(.down))) }
        /// What `body` makes of each of so many parts, on all cores.
        func shared<T>(_ parts: Int, _ body: (Int) -> T) -> [T] {
            var out = [T?](repeating: nil, count: parts)
            let lock = NSLock()
            DispatchQueue.concurrentPerform(iterations: parts) { k in let made = body(k); lock.withLock { out[k] = made } }
            return out.map { $0! }
        }
        let parts = 64, asked = shared(parts) { part -> [Ask] in
            var asked: [Ask] = []
            for n in stride(from: part, to: f.pieces.count, by: parts) where BridgeJoints.has(f.pieces[n].way) {
                let p = f.pieces[n], points = i.led[n]?.points ?? Array(f.points[p.points]), far = i.led[n] == nil ? 40.0 : 160
                for e in 0..<2 where e == 0 ? p.goesOn.first : p.goesOn.last {
                    var run = 0.0, last: (at: CLLocationCoordinate2D, z: Double)?
                    for k in e == 0 ? Array(points.indices) : points.indices.reversed() where run < far {
                        let a = BridgeFile.place(points[k]), z = Double(points[k].z) / 100
                        if let l = last {
                            let long = LiveGeo.distM(l.at, a)
                            for s in stride(from: 0.5, through: max(0.5, min(long, far - run)), by: 0.5) where s < long {
                                let q = CLLocationCoordinate2D(latitude: l.at.latitude + (a.latitude - l.at.latitude) * s / long, longitude: l.at.longitude + (a.longitude - l.at.longitude) * s / long)
                                asked.append(Ask(at: flat(q), z: l.z + (z - l.z) * s / long, id: p.id, place: q, isEnd: false))
                            }
                            run += long
                        }
                        // (its last point lies on the very edge of the deck, on one side or the other of it by the mesh's rounding: from there on it is asked about as its first one)
                        if run < far { asked.append(Ask(at: flat(a), z: z, id: p.id, place: a, isEnd: last == nil || k == (e == 0 ? points.count - 1 : 0))) }
                        last = (a, z)
                    }
                }
            }
            return asked
        }.flatMap { $0 }
        var boxes: [SIMD2<Int32>: [Int]] = [:]
        for n in asked.indices { boxes[box(asked[n].at), default: []].append(n) }
        let squares = Array(i.cells), found = shared(squares.count) { [boxes] k -> (places: [Int], lanes: Int) in
            var found: [Int] = [], lanes = 0
            for isLong in [true, false] {
                let low = Double(squares[k].value.low) - 6, m = BridgeMesh(i, squares[k].key, isLong: isLong) { _, _ in low }
                lanes += m.hooks.count
                func at(_ v: BridgeMesh.Vertex) -> SIMD3<Double> { SIMD3((m.frame.x + Double(v.x) * m.step * m.frame.metre) * unit, (m.frame.y - Double(v.y) * m.step * m.frame.metre) * unit, m.base + Double(v.z) * m.step) }
                for t in stride(from: 0, to: m.part(.solid).upperBound, by: 3) {
                    let v = (m.vertices[Int(m.indices[t])], m.vertices[Int(m.indices[t + 1])], m.vertices[Int(m.indices[t + 2])])
                    guard v.0.nz > 60, v.1.nz > 60, v.2.nz > 60, v.0.tone < BridgeMesh.body else { continue }
                    let a = at(v.0), b = at(v.1), c = at(v.2), least = simd_min(simd_min(a, b), c), most = simd_max(simd_max(a, b), c), low = box(SIMD2(least.x, least.y)), high = box(SIMD2(most.x, most.y))
                    let u = b - a, w = c - a, d = u.x * w.y - u.y * w.x
                    guard abs(d) > 1e-9 else { continue }
                    for y in low.y...high.y { for x in low.x...high.x { for n in boxes[SIMD2(x, y)] ?? [] {
                        let q = asked[n].at - SIMD2(a.x, a.y), s = (q.x * w.y - q.y * w.x) / d, r = (u.x * q.y - u.y * q.x) / d
                        if s > -0.01, r > -0.01, s + r < 1.01, abs(a.z + u.z * s + w.z * r - asked[n].z) < 1.5 { found.append(n) }
                    } } }
                }
            }
            return (found, lanes)
        }
        var isCovered = [Bool](repeating: false, count: asked.count), holes: [UInt32: (n: Int, at: CLLocationCoordinate2D)] = [:], tip = 0
        for l in found { for n in l.places { isCovered[n] = true } }
        for (a, isCovered) in zip(asked, isCovered) {
            // (a line that ends past the other edge of the road it comes to, by 2 m at the most, stands out no more: that is no hole)
            tip = isCovered ? 0 : a.isEnd ? 1 : tip > 0 ? tip + 1 : 0
            if !isCovered, tip == 0 || tip > 5 { holes[a.id, default: (0, a.place)].n += tip == 6 ? 6 : 1 }
        }
        return (asked.count, holes.map { ($0.key, $0.value.n, $0.value.at) }, found.reduce(0) { $0 + $1.lanes })
    }

}
let index = BridgeIndex(BridgeFile(try! Data(contentsOf: URL(fileURLWithPath: CommandLine.arguments[1])))!)
let r = T.holes(in: index)
print(r.asked, "asked;", r.lanes, "lanes;", index.led.count, "known;", r.holes.count, "decks with a hole")
for h in r.holes.sorted(by: { $0.n > $1.n }).prefix(60) { print("  \(String(h.id, radix: 16)) \(Double(h.n) / 2) m at \(h.at.latitude), \(h.at.longitude)") }
