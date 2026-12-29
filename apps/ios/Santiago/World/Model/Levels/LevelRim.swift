import CoreLocation
import Foundation
import simd

/// The cut through the ground round the place one looks into: an even wall from the ground of a floor up to the land, and on it a smooth rounded edge that lies a hand's breadth over the land. Made anew when finer land has come.
nonisolated struct LevelRim: Sendable {
    private(set) var vertices: [LevelVertex] = [], indices: [UInt32] = []
    /// The land along it, to see whether another one makes a difference: places, and metres above the sea.
    private(set) var land: [(at: SIMD2<Double>, height: Float)] = []

    /// The edge from the wall outwards: metres from the outline, metres over the land, and how far it is turned up (0: upright, 1.57: flat).
    private static let lip: [(out: Double, up: Double, turned: Double)] = [
        (-0.15, -0.25, 0), (-0.1, -0.02, 0.5), (0.05, 0.12, 1.05), (0.3, 0.18, 1.57), (1.1, 0.18, 1.57), (
            1.4,
            0.1,
            2.2
        ),
    ]
    /// How far out it goes into the land, and how deep: under it however roughly it is drawn.
    private static let hem = (out: 1.75, deep: 0.9, turned: 2.6)
    /// Metres along it the land is evened over, to either side: the edge is one line, not a picture of each stone.
    private static let even = 7
    /// How high the cut must be for a wall, and for all of its edge, metres.
    private static let least = 0.25, whole = 1.2

    /// - Parameters:
    ///   - frame: what the field's metres are measured from
    ///   - sea: metres above the sea of the station's level 0
    init(_ f: LevelMesh.Floor, frame: LocalFrame, sea: Double, land height: (CLLocationCoordinate2D) -> Double?) {
        func short(_ v: Double) -> Int16 {
            Int16(max(-32767, min(32767, v.rounded())))
        }
        for r in f.field.rings() {
            let n = r.points.count
            // (the highest the land is under its edge, then the highest near by, then the mean of those: it lies over the land everywhere, and has no steps)
            var up = r.points.indices.map { i in [0.1, 1, 1.9].reduce(-Double.infinity) { max(
                $0,
                (height(frame.place(r.points[i] - r.inwards[i] * $1)) ?? sea) - sea
            ) } }
            for i in stride(from: 0, to: n, by: 8) { let p = r.points[i] - r.inwards[i]; land.append((
                p,
                Float(height(frame.place(p)) ?? sea)
            )) }
            let own = up, k = min(Self.even, (n - 1) / 2)
            up = up.indices.map { i in (-k ... k).reduce(-Double.infinity) { max($0, up[(i + $1 + n) % n]) } }
            up = up.indices.map { i in (-k ... k).reduce(0) { $0 + up[(i + $1 + n) % n] } / Double(2 * k + 1) }
            // (a place under the street has its edge all round, where the land beside it lies lower too: a model that somebody has cut out)
            if f.id < 0 { up = up.map { max($0, f.top + 0.1) } }

            let foot = f.top - 0.4, first = UInt32(vertices.count), across = UInt32(Self.lip.count + 3)
            for i in 0 ..< n {
                // (on the street, where the land is as high as the floor, the edge goes into it, softly)
                let t = f.id < 0 ? 1 : min(1, max(0, (up[i] - f.top - Self.least) / (Self.whole - Self.least))),
                    sunk = (1 - t * t * (3 - 2 * t)) * 0.9
                func corner(_ out: Double, _ z: Double, _ tone: LevelTone, _ u: Double) {
                    let q = r.points[i] - r.inwards[i] * out
                    vertices.append(LevelVertex(
                        x: short(q.x / LevelMesh.step),
                        y: short(q.y / LevelMesh.step),
                        z: short(z / LevelMesh.step),
                        tone: tone.rawValue,
                        nx: Int8((r.inwards[i].x * 127).rounded()),
                        ny: Int8((r.inwards[i].y * 127).rounded()),
                        nz: 0,
                        u: short(u),
                        v: short((z - f.top) * 32)
                    ))
                }
                let top = max(foot, up[i] - sunk), inner = Self.lip[0]
                corner(inner.out, foot, .rim, (top - f.top) * 32)
                corner(inner.out, max(foot, top + inner.up), .rim, (top - f.top) * 32)
                for l in Self.lip { corner(l.out, max(foot, top + l.up), .lip, l.turned * 1000) }
                corner(Self.hem.out, min(top, own[i]) - Self.hem.deep, .lip, Self.hem.turned * 1000)
            }
            for i in 0 ..< UInt32(n) {
                let j = (i + 1) % UInt32(n)
                guard f.id < 0 || max(up[Int(i)], up[Int(j)]) - f.top > Self.least else { continue }
                for c in 0 ..< across - 1 where c != 1 {
                    let a = first + i * across + c, b = first + j * across + c
                    indices += [a, b, b + 1, a, b + 1, a + 1]
                }
            }
        }
    }

    /// Whether the land along it is another one now, by more than one sees.
    func isOff(frame: LocalFrame, land height: (CLLocationCoordinate2D) -> Double?) -> Bool {
        land.contains { l in
            height(frame.place(l.at)).map { abs(Float($0) - l.height) > 0.12 } ?? false
        }
    }
}
