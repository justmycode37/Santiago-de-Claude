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
}
