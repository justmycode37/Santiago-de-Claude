// LOGIC_TEST
import Foundation
import Testing
@testable import Santiago

/// The Now page stands still but for the minute, and for what has gone.
struct MinuteTicksTests {
    private func date(_ s: Double) -> Date {
        Date(timeIntervalSince1970: s)
    }
    private func ticks(_ t: MinuteTicks, from s: Double, _ n: Int) -> [Double] {
        t.entries(from: date(s), mode: .normal).prefix(n).map { ($0.timeIntervalSince1970 * 100).rounded() / 100 }
    }

    @Test func onTheMinuteOnly() {
        #expect(ticks(MinuteTicks(), from: 6010, 4) == [6010, 6060.05, 6120.05, 6180.05])
        #expect(ticks(MinuteTicks(), from: 6060, 2) == [6060, 6060.05])
    }

    @Test func theAppsClockHasItsOwnMinutes() {
        #expect(ticks(MinuteTicks(offset: 25), from: 6000, 3) == [6000, 6035.05, 6095.05])
        #expect(ticks(MinuteTicks(offset: -25), from: 6000, 3) == [6000, 6025.05, 6085.05])
    }

    @Test func whatHasGoneIsTakenAwayAtOnce() {
        let t = MinuteTicks(goes: [date(5990), date(6150), date(6030), date(6030), date(6120)])
        #expect(ticks(t, from: 6010, 6) == [6010, 6030.05, 6060.05, 6120.05, 6150.05, 6180.05])
        #expect(
            ticks(MinuteTicks(offset: 10, goes: [date(6030)]), from: 6010, 3) == [6010, 6020.05, 6050.05],
            "both by the app's clock"
        )
    }

    @Test func outOfSightItStandsStill() {
        #expect(ticks(MinuteTicks(isOn: false), from: 6010, 5) == [6010])
    }

    @Test func aPictureDrawnEarlyOrAgain() {
        #expect(MinuteTicks.now(date(6060.05), offset: 0, clock: date(6059.99)) == date(6060.05))
        #expect(MinuteTicks.now(date(6060.05), offset: 0, clock: date(6093)) == date(6093))
        #expect(MinuteTicks.now(date(6060.05), offset: 100, clock: date(6093)) == date(6160.05))
    }

    /// Whatever second it is to be left at, the countdown is right from one minute to the next, and never says too much.
    @Test func everyCountdownStepsOnTheMinute() {
        for leave in stride(from: 6300.0, to: 6360, by: 7) {
            for minute in 0 ..< 5 {
                let start = 6000 + Double(minute) * 60 + MinuteTicks.after, end = start + 59.9
                let shown = NowOption.minutes(leave, now: start)
                #expect(shown == NowOption.minutes(leave, now: end))
                #expect(Double(shown ?? 99) * 60 <= leave - end)
            }
        }
    }
}
