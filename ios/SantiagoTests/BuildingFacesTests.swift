// LOGIC_TEST
import simd
import Testing
@testable import Santiago

/// One calm tone for each face of a building, however many pieces it was measured in. Lengths in tenths of a metre.
@Suite struct BuildingFacesTests {
    private typealias P = SIMD3<Int32>
    /// Rectangles of four points each, in turn round them.
    private func faces(_ all: [[P]]) -> BuildingFaces {
        var points: [P] = [], list: [SIMD3<Int32>] = []
        for q in all { let n = Int32(points.count); points += q; list += [SIMD3(n, n + 1, n + 2), SIMD3(n, n + 2, n + 3)] }
        return BuildingFaces(points, isFoot: points.map { _ in false }, list)
    }
    private func normals(_ f: BuildingFaces) -> [SIMD3<Float>] { f.faces.map { f.normals[Int($0)] } }

    @Test func aWallInManyPiecesIsOne() {
        // 20 m of wall in four pieces, one of them 10 cm out of line, and the back of the first
        let f = faces([[P(0, 0, 0), P(50, 0, 0), P(50, 0, 60), P(0, 0, 60)], [P(50, 0, 0), P(100, 1, 0), P(100, 1, 60), P(50, 0, 60)],
                       [P(100, 1, 0), P(150, 0, 0), P(150, 0, 60), P(100, 1, 60)], [P(150, 0, 0), P(200, 0, 0), P(200, 0, 60), P(150, 0, 60)],
                       [P(0, 0, 0), P(0, 0, 60), P(50, 0, 60), P(50, 0, 0)]])
        #expect(Set(f.faces).count == 1 && abs(f.normals[0].y) > 0.999)
        #expect(f.triangles.count < 10, "the back is not drawn a second time")
    }

    @Test func theTwoSidesOfARoofStayTwo() {
        // 30° on each side, 8 m deep: the ridge is hard
        let f = faces([[P(0, 0, 0), P(200, 0, 0), P(200, 80, 46), P(0, 80, 46)], [P(0, 80, 46), P(200, 80, 46), P(200, 160, 0), P(0, 160, 0)]])
        let n = normals(f)
        #expect(Set(f.faces).count == 2 && simd_dot(n[0], n[2]) < 0.6 && n.allSatisfy { $0.z > 0.8 })
        for (t, face) in zip(f.triangles, f.faces) { for p in [t.x, t.y, t.z] { #expect(f.normal(face, at: p) == f.normals[Int(face)]) } }
    }

    @Test func crumbsHaveTheirNeighboursTone() {
        // a roof with a board of 30 cm along its eave
        let f = faces([[P(0, 0, 60), P(100, 0, 60), P(100, 80, 60), P(0, 80, 60)], [P(0, 0, 56), P(100, 0, 56), P(100, 0, 60), P(0, 0, 60)]])
        #expect(Set(f.faces).count == 2 && normals(f).allSatisfy { $0.z > 0.999 })
    }

    @Test func aPointOnANeighboursEdgeIsInBoth() {
        // a roof 20 m long beside two of 10 m: the point between those two is on the long one's edge
        let f = faces([[P(0, 0, 60), P(200, 0, 60), P(200, 80, 60), P(0, 80, 60)], [P(0, 80, 60), P(100, 80, 60), P(100, 160, 60), P(0, 160, 60)],
                       [P(100, 80, 60), P(200, 80, 60), P(200, 160, 60), P(100, 160, 60)]])
        var edges: [Set<Int32>: Int] = [:]
        for t in f.triangles { for e in [[t.x, t.y], [t.y, t.z], [t.z, t.x]] { edges[Set(e), default: 0] += 1 } }
        // only the outside is open
        #expect(f.triangles.count == 7 && Set(f.faces).count == 1)
        #expect(edges.values.filter { $0 == 1 }.count == 7)
        let area = f.triangles.reduce(Float(0)) { $0 + simd_length(simd_cross(f.at($1.y) - f.at($1.x), f.at($1.z) - f.at($1.x))) / 2 }
        #expect(abs(area - 200 * 160) < 1)
    }

    @Test func aPillarIsNoStripeOnItsWall() {
        // a wall 20 m long and 8 m high, its middle 1 m further out; the roof over it, and the wall beside the pillar is higher than the pillar
        let f = faces([[P(0, 0, 0), P(100, 0, 0), P(100, 0, 80), P(0, 0, 80)], [P(100, 0, 0), P(100, -10, 0), P(100, -10, 70), P(100, 0, 70)],
                       [P(100, -10, 0), P(200, -10, 0), P(200, -10, 80), P(100, -10, 80)], [P(0, 0, 80), P(200, 0, 80), P(200, 90, 80), P(0, 90, 80)]])
        for (t, n) in zip(f.triangles, normals(f)) {
            let z = [t.x, t.y, t.z].map { f.at($0).z }
            #expect(z.allSatisfy { $0 == 80 } ? n.z > 0.999 : abs(n.y) > 0.999, "the pillar's side has the wall's tone")
        }
    }

    @Test func aChimneyKeepsItsSides() {
        let f = faces([[P(0, 0, 60), P(100, 0, 60), P(100, 80, 60), P(0, 80, 60)], [P(40, 40, 60), P(50, 40, 60), P(50, 40, 80), P(40, 40, 80)],
                       [P(50, 40, 60), P(50, 50, 60), P(50, 50, 80), P(50, 40, 80)]])
        #expect(normals(f)[2...].allSatisfy { abs($0.z) < 0.01 })
    }

    @Test func gapsOfAFewCentimetresClose() {
        let f = faces([[P(0, 0, 60), P(100, 0, 60), P(100, 80, 60), P(0, 80, 60)], [P(102, 1, 60), P(200, 0, 60), P(200, 80, 60), P(102, 80, 61)]])
        #expect(f.points.count == 6 && Set(f.faces).count == 1)
    }

    @Test func aRoundRoofIsRound() {
        // a barrel of eight strips, 2 m wide each and 15° apart
        var at = SIMD2<Float>(0, 0), rows: [P] = [P(0, 0, 0)]
        for k in 0..<8 { let a = (52.5 - Float(k) * 15) * .pi / 180; at += SIMD2(cos(a), sin(a)) * 20; rows.append(P(0, Int32(at.x.rounded()), Int32(at.y.rounded()))) }
        let f = faces((0..<8).map { [rows[$0], rows[$0] &+ P(200, 0, 0), rows[$0 + 1] &+ P(200, 0, 0), rows[$0 + 1]] })
        #expect(Set(f.faces).count == 8)
        // at a joint both strips have the same light
        var by: [Int32: [SIMD3<Float>]] = [:]
        for (t, face) in zip(f.triangles, f.faces) { for p in [t.x, t.y, t.z] { by[p, default: []].append(f.normal(face, at: p)) } }
        #expect(by.values.allSatisfy { v in v.allSatisfy { simd_dot($0, v[0]) > 0.999 } })
        #expect(by.count == 18)
    }

    @Test func coarserIsLess() {
        let f = faces([[P(0, 0, 0), P(200, 0, 0), P(200, 0, 60), P(0, 0, 60)], [P(0, 0, 60), P(200, 0, 60), P(200, 80, 60), P(0, 80, 60)], [P(50, 40, 60), P(58, 40, 60), P(58, 40, 68), P(50, 40, 68)]])
        #expect(f.coarser(12).count <= f.triangles.count && f.coarser(35).count == 4)
        #expect(f.coarser(35).allSatisfy { $0.corners.x != $0.corners.y && $0.corners.y != $0.corners.z })
    }
}
