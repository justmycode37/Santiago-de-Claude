// LOGIC_TEST
import CoreGraphics
import simd
import XCTest
@testable import Santiago

/// The arrow on the ground of the AR guidance: it lies where the way goes and is seen from the camera as anything there.
final class GroundArrowTests: XCTestCase {
    private let screen = CGSize(width: 390, height: 844)

    /// The phone held upright, looking so many degrees from north and up by `pitch`; the sensor's picture is 1920 by 1440.
    private func lens(heading: Double, pitch: Double = 0) -> CameraLens {
        let upright = simd_float3x3(SIMD3(0, -1, 0), SIMD3(1, 0, 0), SIMD3(0, 0, 1))
        let r = simd_float3x3(simd_quatf(angle: Float(-heading * .pi / 180), axis: SIMD3(0, 1, 0))) *
            simd_float3x3(simd_quatf(angle: Float(pitch * .pi / 180), axis: SIMD3(1, 0, 0))) * upright
        return CameraLens(
            transform: simd_float4x4(
                SIMD4(r.columns.0, 0),
                SIMD4(r.columns.1, 0),
                SIMD4(r.columns.2, 0),
                SIMD4(0, 0, 0, 1)
            ),
            intrinsics: simd_float3x3(SIMD3(1450, 0, 0), SIMD3(0, 1450, 0), SIMD3(960, 720, 1)),
            resolution: CGSize(width: 1920, height: 1440)
        )
    }

    func testAPlaceInTheWorldLiesOnTheScreenWhereTheCameraSeesIt() throws {
        let look = lens(heading: 90) // (to the east: +x)
        let middle = try XCTUnwrap(look.place(SIMD3(4, 0, 0), on: screen))
        XCTAssertEqual(middle.at.x, 195, accuracy: 0.01)
        XCTAssertEqual(middle.at.y, 422, accuracy: 0.01)
        let low = try XCTUnwrap(look.place(SIMD3(4, -1, 0), on: screen))
        XCTAssertEqual(low.at.x, 195, accuracy: 0.01)
        XCTAssertEqual(low.at.y, 422 + low.scale, accuracy: 0.01) // (a metre further down)
        let south = try XCTUnwrap(look.place(SIMD3(4, 0, 0.5), on: screen))
        XCTAssertEqual(south.at.x, 195 + south.scale / 2, accuracy: 0.01) // (on the right, looking east)
        XCTAssertNil(look.place(SIMD3(-4, 0, 0), on: screen))
    }

    func testItLiesAheadOnTheWayAndNotBehindTheCamera() throws {
        var arrow = GroundArrow()
        let along = lens(heading: 30, pitch: -30)
        arrow.point(30, from: along.transform)
        let near = try XCTUnwrap(arrow.outline(0, seen: along, on: screen)),
            far = try XCTUnwrap(arrow.outline(2, seen: along, on: screen))
        XCTAssertEqual(near.path.boundingBox.midX, 195, accuracy: 0.5)
        XCTAssertLessThan(far.path.boundingBox.midY, near.path.boundingBox.midY)
        XCTAssertLessThan(far.path.boundingBox.width, near.path.boundingBox.width)
        XCTAssertLessThan(far.edge, near.edge)
        XCTAssertNil(arrow.outline(0, seen: lens(heading: 210), on: screen))
        // (another way: it turns there the short way round, little by little)
        arrow.point(350, from: along.transform)
        XCTAssertEqual(try XCTUnwrap(arrow.bearing), 22, accuracy: 0.01)
        arrow.point(nil, from: along.transform)
        XCTAssertNil(arrow.outline(0, seen: along, on: screen))
    }
}
