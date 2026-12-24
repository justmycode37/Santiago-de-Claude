import XCTest

/// A busy Mac takes many times longer: a test waits for what it expects, not for a time.
extension XCTestCase {
    /// - Returns: whether it came to it
    @MainActor func until(_ seconds: TimeInterval = 30, _ isThere: () -> Bool) -> Bool {
        let end = Date(timeIntervalSinceNow: seconds)
        while !isThere() {
            if Date() > end { return false }
            RunLoop.current.run(until: Date(timeIntervalSinceNow: 0.2))
        }
        return true
    }

    /// Waits until something has the same place on the screen three times, half a second apart.
    @MainActor func rest(of elements: XCUIElement...) {
        var last: [CGRect] = [], same = 0
        let isAtRest = until {
            let now = elements.map(\.frame)
            same = now == last ? same + 1 : 0
            last = now
            if same < 2 { RunLoop.current.run(until: Date(timeIntervalSinceNow: 0.3)) }
            return same >= 2
        }
        XCTAssertTrue(isAtRest, "still moving: \(last)")
    }

    /// Which of these is called exactly so and lies at the same height as `other`: a name can be on the screen, or on the page behind the map, twice.
    @MainActor func find(_ name: String, in all: XCUIElementQuery, beside other: XCUIElement) -> XCUIElement? {
        let y = other.frame.midY
        return all.matching(NSPredicate(format: "label == %@", name)).allElementsBoundByIndex.first { abs($0.frame.midY - y) < 22 }
    }
}
