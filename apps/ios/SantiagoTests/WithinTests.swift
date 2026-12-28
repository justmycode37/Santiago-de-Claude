// LOGIC_TEST
import XCTest
@testable import Santiago

/// The search's and the trip's time limits (`Within.seconds`), with a time that passes when the test says so.
@MainActor
final class WithinTests: XCTestCase {
    private let clock = StoppedClock()

    override func setUp() async throws {
        clock.stop(for: self)
    }

    func testTheAnswerInTimeAndNobodyWaitsOn() async {
        let answer = await Within.seconds(4) { "there" }
        XCTAssertEqual(answer, "there")
        await eventually("its limit is still waited for") { !self.clock.isWaited(4) }
        let none = await Within.seconds(4) { () -> String? in nil }
        XCTAssertNil(none)
    }

    func testTooLateIsNilAndTheWorkGoesOn() async {
        let gate = Gate(), done = expectation(description: "it is finished all the same")
        async let answer = Within.seconds(4) { () -> String? in
            await gate.wait()
            XCTAssertFalse(Task.isCancelled)
            done.fulfill()
            return "late"
        }
        await clock.pass(4)
        let got = await answer
        XCTAssertNil(got)
        await gate.open()
        await fulfillment(of: [done], timeout: 30)
    }

    /// Also where the work waits for something that does not hear of it, as another task's answer.
    func testCancelledItIsOverAtOnce() async {
        let gate = Gate(), heard = expectation(description: "the work is cancelled")
        let asking = Task { () -> String? in
            await Within.seconds(4) {
                await gate.wait()
                XCTAssertTrue(Task.isCancelled)
                heard.fulfill()
                return "given up"
            }
        }
        await clock.isAwaited(4)
        asking.cancel()
        let got = await asking.value // (the gate is shut and the time stands still)
        XCTAssertNil(got)
        await eventually("its limit is still waited for") { !self.clock.isWaited(4) }
        await gate.open()
        await fulfillment(of: [heard], timeout: 30)
    }

    func testCancelledBeforeItBegins() async {
        let gate = Gate()
        let asking = Task { () -> String? in
            await gate.wait()
            return await Within.seconds(4) { await gate.wait(); return Task.isCancelled ? nil : "there" }
        }
        asking.cancel()
        await gate.open()
        let got = await asking.value
        XCTAssertNil(got)
    }
}
