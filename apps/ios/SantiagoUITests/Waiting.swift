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

    /// Waits until something has the same place on the screen three times in a row, half a second apart. On a busy Mac one look alone can take
    /// many seconds: after half a minute it gives up only once it has looked eight times, and after three minutes in any case.
    @MainActor func rest(of elements: XCUIElement...) {
        let start = Date.now
        var last: [CGRect] = [], same = 0, looks = 0, looking = 0.0
        while true {
            let began = Date.now, now = elements.map(\.frame)
            (looks, looking) = (looks + 1, looking + Date.now.timeIntervalSince(began))
            same = now == last ? same + 1 : 0
            last = now
            if same >= 2 { return }
            let passed = Date.now.timeIntervalSince(start)
            if passed > 180 || passed > 30 && looks >= 8 {
                return XCTFail(String(
                    format: "still moving after %.0f s and %d looks of %.1f s each: ",
                    passed,
                    looks,
                    looking / Double(looks)
                ) + "\(last)")
            }
            RunLoop.current.run(until: Date(timeIntervalSinceNow: 0.5))
        }
    }

    /// Which of these is called exactly so and lies at the same height as `other`: a name can be on the screen, or on the page behind the map, twice.
    @MainActor func find(_ name: String, in all: XCUIElementQuery, beside other: XCUIElement) -> XCUIElement? {
        let y = other.frame.midY
        return all.matching(NSPredicate(format: "label == %@", name)).allElementsBoundByIndex
            .first { abs($0.frame.midY - y) < 22 }
    }
}
