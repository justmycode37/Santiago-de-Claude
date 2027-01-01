// LOGIC_TEST
import XCTest
@testable import Santiago

/// How much of the screen the 3D station's card takes.
final class Station3DCardTests: XCTestCase {
    func testTheButtonsStayClearOfTheCard() {
        func covered(_ height: CGFloat, low: CGFloat) -> CGFloat {
            Station3DRest.covered(by: height, low: low, of: 800)
        }
        XCTAssertEqual(covered(170, low: 170), 170)
        XCTAssertEqual(covered(400, low: 170), 400)
        XCTAssertEqual(covered(780, low: 170), 400, "pulled up: the scene keeps its place")
        XCTAssertEqual(covered(520, low: 520), 520, "large text: more than half, and all of it counts")
        XCTAssertEqual(covered(780, low: 780), 640, "some of the scene is left")
    }
}
