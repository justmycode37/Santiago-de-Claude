// LOGIC_TEST
import XCTest
@testable import Santiago

final class JourneyLineColorTests: XCTestCase {
    func testPlaceholder() { XCTAssertEqual(LineColors.refOf("S 7"), "S7") }
}
