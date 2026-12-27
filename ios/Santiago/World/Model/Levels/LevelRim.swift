import CoreLocation
import Foundation
import simd

/// The cut through the ground round the place one looks into: from the ground of a floor up to the land. Made anew when finer land has come.
nonisolated struct LevelRim: Sendable {
    private(set) var vertices: [LevelVertex] = [], indices: [UInt32] = []
    /// The land along it, to see whether another one makes a difference, metres above the sea.
    private(set) var land: [Float] = []

    /// So far outside of the edge it stands, under the land: the land hides its upper end, which need not be as high as that to a hand's breadth.
    static let back = 1.2

    /// - Parameters:
    ///   - frame: what the field's metres are measured from
    ///   - sea: metres above the sea of the station's level 0
    init(_ f: LevelMesh.Floor, frame: LocalFrame, sea: Double, land height: (CLLocationCoordinate2D) -> Double?) {
        let edge = f.field.edge()
        vertices.reserveCapacity(edge.count * 4)
        func short(_ v: Double) -> Int16 { Int16(max(-32767, min(32767, (v / LevelMesh.step).rounded()))) }
        for e in edge {
            var at: [UInt32] = []
            for (p, n) in [(e.a, e.na), (e.b, e.nb)] {
                let q = p - SIMD2<Double>(n) * Self.back, h = height(frame.place(q)) ?? sea
                land.append(Float(h))
                for z in [min(f.top, h - sea) - 0.4, h - sea - 0.05] {
                    at.append(UInt32(vertices.count))
                    vertices.append(LevelVertex(x: short(q.x), y: short(q.y), z: short(z), tone: LevelTone.rim.rawValue, nx: Int8(n.x * 127), ny: Int8(n.y * 127), nz: 0, v: Int16(max(-32767, min(32767, (z - f.soil) * 32)))))
                }
            }
            indices += [at[0], at[2], at[3], at[0], at[3], at[1]]
        }
    }

    /// Whether the land along it is another one now, by more than one sees.
    func isOff(_ f: LevelMesh.Floor, frame: LocalFrame, land height: (CLLocationCoordinate2D) -> Double?) -> Bool {
        var k = 0
        for e in f.field.edge() {
            for (p, n) in [(e.a, e.na), (e.b, e.nb)] {
                if k % 8 == 0, let h = height(frame.place(p - SIMD2<Double>(n) * Self.back)), abs(Float(h) - land[k]) > 0.3 { return true }
                k += 1
            }
        }
        return false
    }
}
