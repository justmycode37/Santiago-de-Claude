// LOGIC_TEST
import Foundation
import Testing
@testable import Santiago

/// The home sheet stands still but for the minute, and for what has gone.
struct MinuteTicksTests {
    private func date(_ s: Double) -> Date { Date(timeIntervalSince1970: s) }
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
        #expect(ticks(MinuteTicks(offset: 10, goes: [date(6030)]), from: 6010, 3) == [6010, 6020.05, 6050.05], "both by the app's clock")
    }

    @Test func outOfSightItStandsStill() { #expect(ticks(MinuteTicks(isOn: false), from: 6010, 5) == [6010]) }

    @Test func aPictureDrawnEarlyOrAgain() {
        #expect(MinuteTicks.now(date(6060.05), offset: 0, clock: date(6059.99)) == date(6060.05))
        #expect(MinuteTicks.now(date(6060.05), offset: 0, clock: date(6093)) == date(6093))
        #expect(MinuteTicks.now(date(6060.05), offset: 100, clock: date(6093)) == date(6160.05))
    }

    @Test func theMinutesAreTheWebs() {
        #expect([3600, 3570, 3569, 91, 90, 89, 30, 29, 0].map { NearbyBoard.minutes(6000 + $0, now: 6000) } == [nil, nil, 59, 2, 2, 1, 1, 0, 0])
    }

    /// Whatever second it leaves at, the number that is drawn is right until the next tick.
    @Test func everyCountdownIsDrawnAsItSteps() {
        for leave in stride(from: 6300.0, to: 6360, by: 7) {
            let all = ticks(MinuteTicks(goes: [date(leave)], isCounted: true), from: 6010, 16)
            for (tick, next) in zip(all, all.dropFirst()) where tick <= leave {
                #expect(NearbyBoard.minutes(leave, now: tick) == NearbyBoard.minutes(leave, now: min(next, leave) - 0.06), "\(leave) at \(tick)")
            }
            #expect(all.contains(leave + MinuteTicks.after), "it has gone")
        }
        #expect(ticks(MinuteTicks(goes: [date(6100)], isCounted: true), from: 6005, 5) == [6005, 6010.05, 6060.05, 6070.05, 6100.05])
    }
}
