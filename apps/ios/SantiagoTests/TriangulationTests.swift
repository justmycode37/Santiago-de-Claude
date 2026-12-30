// LOGIC_TEST
import XCTest
@testable import Santiago

/// Areas cut into triangles for the station view.
final class TriangulationTests: XCTestCase {
    override func setUpWithError() throws {
        try RulesDoor.open()
    }

    private typealias XY = SIMD2<Double>
    private func covered(_ rings: [[XY]]) -> Double {
        let t = Triangulation.triangles(rings)
        return stride(from: 0, to: t.count, by: 3).reduce(0) { total, i in
            total + Triangulation.area([t[i], t[i + 1], t[i + 2]])
        }
    }

    func testHolesStayOpen() {
        let square = [XY(0, 0), XY(20, 0), XY(20, 20), XY(0, 20)]
        func hole(_ x: Double, _ y: Double, _ r: Double = 1) -> [XY] {
            [
                XY(x - r, y - r),
                XY(x + r, y - r),
                XY(x + r, y + r),
                XY(x - r, y + r)
            ]
        }
        XCTAssertEqual(covered([square]), 400, accuracy: 1e-6)
        XCTAssertEqual(covered([square.reversed()]), 400, accuracy: 1e-6)
        XCTAssertEqual(
            covered([square, hole(5, 5), hole(5, 12), hole(14, 5, 2), hole(12, 14)]),
            400 - 4 * 3 - 16,
            accuracy: 1e-6
        )
        let l = [XY(0, 0), XY(30, 0), XY(30, 10), XY(10, 10), XY(10, 30), XY(0, 30)]
        XCTAssertEqual(covered([l, hole(5, 20), hole(20, 5)]), 500 - 8, accuracy: 1e-6)
    }

    func testRoundRingWithManyHoles() {
        func circle(_ c: XY, _ r: Double, _ n: Int) -> [XY] {
            (0 ..< n).map { k in
                let a = Double(k) / Double(n) * 2 * .pi; return c + XY(
                    cos(a),
                    sin(a)
                ) * r
            }
        }
        let rings = [circle(.zero, 50, 90)] + (0 ..< 30).map { k in let a = Double(k) / 30 * 2 * .pi; return circle(
            XY(cos(a), sin(a)) * (k % 2 == 0 ? 30 : 18),
            1.2,
            9
        ) }
        let want = rings.enumerated().reduce(0) { $0 + abs(Triangulation.area($1.element)) * ($1.offset == 0 ? 1 : -1) }
        XCTAssertEqual(covered(rings), want, accuracy: 1e-6)
    }
}
