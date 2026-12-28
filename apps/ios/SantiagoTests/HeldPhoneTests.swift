// LOGIC_TEST
import CoreGraphics
import ImageIO
import simd
import XCTest
@testable import Santiago

/// Which way the phone is held, by gravity: the readers' picture stands upright by it, and what is marked on it.
final class HeldPhoneTests: XCTestCase {
    /// The phone turned clockwise by so many degrees from upright, and the camera looking up by `pitch`: ARKit's transform of its camera.
    private func camera(clockwise: Double, pitch: Double = 0) -> simd_float4x4 {
        // upright, the camera's x points down, its y to the right, its z back to the holder
        let upright = simd_float3x3(SIMD3(0, -1, 0), SIMD3(1, 0, 0), SIMD3(0, 0, 1))
        let rolled = simd_float3x3(simd_quatf(angle: Float(-clockwise * .pi / 180), axis: SIMD3(0, 0, 1))) * upright
        let r = simd_float3x3(simd_quatf(angle: Float(pitch * .pi / 180), axis: SIMD3(1, 0, 0))) * rolled
        return simd_float4x4(SIMD4(r.columns.0, 0), SIMD4(r.columns.1, 0), SIMD4(r.columns.2, 0), SIMD4(0, 0, 0, 1))
    }

    func testTheFourWays() {
        // (turned clockwise the left edge comes up; the sensor's picture is upright as it comes with the right one up)
        let ways: [(Double, ScreenEdge, CGImagePropertyOrientation)] = [
            (0, .top, .right),
            (90, .left, .down),
            (180, .bottom, .left),
            (270, .right, .up)
        ]
        for (turned, edge, orientation) in ways {
            for pitch in [-50.0, 0, 40] {
                var h = HeldPhone()
                h.feel(camera: camera(clockwise: turned, pitch: pitch))
                XCTAssertEqual(h.up, edge, "\(turned)°, looking up by \(pitch)°")
            }
            XCTAssertEqual(edge.orientation, orientation)
        }
    }

    /// The motion sensors say the same where ARKit does not run.
    func testByGravityAlone() {
        for (right, top, edge) in [(0.0, 1.0, ScreenEdge.top), (1, 0, .right), (0, -1, .bottom), (-1, 0, .left)] {
            var h = HeldPhone()
            h.feel(right: right, top: top)
            XCTAssertEqual(h.up, edge)
        }
    }

    func testItDoesNotJumpInTheMiddle() {
        var h = HeldPhone()
        func at(_ clockwise: Double) -> ScreenEdge {
            h.feel(camera: camera(clockwise: clockwise)); return h.up
        }
        XCTAssertEqual([30, 44, 46, 54].map(at), [.top, .top, .top, .top])
        XCTAssertEqual(at(56), .left)
        XCTAssertEqual([46, 44, 36].map(at), [.left, .left, .left], "and back only as far past the middle")
        XCTAssertEqual(at(34), .top)
        XCTAssertEqual([-54, -56, -46, -36, -34].map(at), [.top, .right, .right, .right, .top])
        XCTAssertEqual([180, 130, 124].map(at), [.bottom, .bottom, .left], "over the far side too")
    }

    func testLyingFlatItStaysAsItWas() {
        var h = HeldPhone()
        h.feel(camera: camera(clockwise: 90))
        h.feel(camera: camera(clockwise: 0, pitch: -85))
        XCTAssertEqual(h.up, .left)
        h.feel(right: .nan, top: .nan)
        XCTAssertEqual(h.up, .left)
    }

    /// The marks are laid out upright and turned with the phone about the middle: a point of the screen is found again there.
    func testPointsOfTheScreen() {
        let screen = CGSize(width: 400, height: 800), p = CGPoint(x: 100, y: 50)
        XCTAssertEqual(
            ScreenEdge.allCases.map { $0.upright(screen) },
            [screen, CGSize(width: 800, height: 400), screen, CGSize(width: 800, height: 400)]
        )
        XCTAssertEqual(
            ScreenEdge.allCases.map { $0.upright(p, on: screen) },
            [p, CGPoint(x: 50, y: 300), CGPoint(x: 300, y: 750), CGPoint(x: 750, y: 100)]
        )
        for e in ScreenEdge.allCases {
            let q = e.upright(p, on: screen), u = e.upright(screen), a = e.degrees * .pi / 180, x = q.x - u.width / 2,
                y = q.y - u.height / 2
            XCTAssertEqual(x * cos(a) - y * sin(a) + 200, p.x, accuracy: 1e-9)
            XCTAssertEqual(x * sin(a) + y * cos(a) + 400, p.y, accuracy: 1e-9)
        }
    }
}
