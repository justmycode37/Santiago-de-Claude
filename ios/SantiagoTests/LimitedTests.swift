// LOGIC_TEST
import XCTest
@testable import Santiago

final class LimitedTests: XCTestCase {
    func testTheOldestGoesFirst() {
        var kept = Limited<String, Int>(2)
        (kept["a"], kept["b"]) = (1, 2)
        kept["a"] = 3
        XCTAssertEqual([kept["a"], kept["b"]], [3, 2], "the same one again takes no room")
        kept["c"] = 4
        XCTAssertNil(kept["b"], "set longest ago")
        XCTAssertEqual([kept["a"], kept["c"]], [3, 4])
        XCTAssertEqual(kept.count, 2)
    }

    func testWhatIsTakenOutMakesRoom() {
        var kept = Limited<String, Int>(2)
        (kept["a"], kept["b"]) = (1, 2)
        kept["b"] = nil
        kept["c"] = 3
        XCTAssertEqual([kept["a"], kept["b"], kept["c"]], [1, nil, 3])
        kept["x"] = nil
        XCTAssertEqual(kept.count, 2)
    }
}
