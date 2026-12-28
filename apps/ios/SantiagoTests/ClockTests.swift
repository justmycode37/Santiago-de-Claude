import Foundation
import Testing
@testable import Santiago

// LOGIC_TEST
// The cases of apps/web/tests/test_clock.mts for the page clock (apps/web/src/now.ts).
struct ClockTests {
    /// A clock whose sources a test moves by hand.
    nonisolated final class Hands: @unchecked Sendable {
        var wall = 1_796_569_200.0 // 2026-12-06T15:00Z
        var steady = 1000.0
        var source: AppClock.Source { .init(wall: { self.wall }, steady: { self.steady }) }
        func pass(_ s: Double) {
            wall += s; steady += s
        }
    }

    static func utc(_ s: String) -> Date {
        ISO8601DateFormatter().date(from: s)!
    }

    @Test(arguments: [
        ("2026-11-23T08:00", "2026-11-23T07:00:00Z"), ("2026-11-23 08:00", "2026-11-23T07:00:00Z"),
        ("2026-07-01T08:05", "2026-07-01T06:05:00Z"), ("2026-11-23", "2026-11-22T23:00:00Z"),
        ("2026-11-23T07:00Z", "2026-11-23T07:00:00Z"), ("2026-11-23T02:00-05:00", "2026-11-23T07:00:00Z"),
        ("2026-11-23T08:00:00+0100", "2026-11-23T07:00:00Z"), ("2026-11-23T08:00:00.000+01:00", "2026-11-23T07:00:00Z"),
        ("2026-10-25 02:30", "2026-10-25T00:30:00Z"), // the hour that comes twice: the first
    ])
    func reads(_ text: String, _ want: String) {
        #expect(AppClock.parse(text) == Self.utc(want))
    }

    @Test(arguments: ["", "tomorrow", "2026-13-45T08:00", "2026-02-30", "2026-11-23T25:00", "23.11.2026"])
    func refuses(_ text: String) {
        #expect(AppClock.parse(text) == nil)
    }

    @Test func simulated() {
        let hands = Hands(), clock = AppClock(source: hands.source, at: "2026-11-23T08:00")
        let at = AppClock.parse("2026-11-23T08:00")!.timeIntervalSince1970
        #expect(clock.isSimulated && clock.seconds == at && clock.simS == UInt32(at))
        hands.pass(90)
        #expect(clock.seconds == at + 90)
        // an answer's Date header says nothing about a simulated time; the engine's own `t` does
        clock.note(header: "Sun, 06 Dec 2026 15:11:30 GMT")
        #expect(clock.seconds == at + 90 && abs(clock.engineNow - (at + 90)) < 0.001)
        clock.note(engine: at + 89.7)
        hands.pass(1)
        #expect(abs(clock.engineNow - (at + 90.7)) < 1e-6 && clock.seconds == at + 91)
        let era = clock.era
        clock.stop()
        #expect(!clock.isSimulated && clock.seconds == hands.wall && clock.simS == nil && clock.era == era + 1)
        clock.start(at: AppClock.parse("2026-12-24 18:30")!)
        #expect(clock.isSimulated && clock.now == AppClock.parse("2026-12-24 18:30"))
    }

    /// What the widgets are told of the phone's clock: its own error, not the time the app is tried out at.
    @Test func thePhonesErrorIsNotTheSimulatedTime() {
        let hands = Hands(), clock = AppClock(source: hands.source)
        #expect(clock.phoneError == 0)
        clock.note(engine: hands.wall + 90)
        #expect(abs(clock.phoneError - 90) < 0.001)
        clock.start(at: Date(timeIntervalSince1970: hands.wall + 86_400))
        #expect(abs(clock.phoneError - 90) < 0.001)
    }

    /// It holds until somebody sets the phone's clock, or starts the phone anew.
    @Test func thePhonesErrorIsForgottenOnceItsClockIsSet() {
        let c = PhoneClock(error: 90, wall: 1_796_569_200, steady: 1000)
        #expect(c.error(wall: 1_796_569_200 + 86_400, steady: 1000 + 86_402) == 90)
        #expect(c.error(wall: 1_796_569_200 + 90 + 60, steady: 1060) == 0, "set right")
        #expect(c.error(wall: 1_796_569_200 + 600, steady: 20) == 0, "started anew")
        let name = "clock-tests", store = OutsideStore(defaults: UserDefaults(suiteName: name)!)
        defer { store.defaults.removePersistentDomain(forName: name) }
        #expect(!store.tell(clockError: 0) && store.clockError == 0)
        #expect(store.tell(clockError: 90) && store.clockError == 90 && !store.tell(clockError: 90))
        #expect(store.tell(clockError: 0) && store.clockError == 0)
    }

    @Test func engineTimeNeverGoesBack() {
        let hands = Hands(), clock = AppClock(source: hands.source)
        #expect(clock.engineNow == clock.seconds)
        let t0 = hands.wall
        clock.note(engine: t0)
        hands.pass(0.5)
        #expect(abs(clock.engineNow - (t0 + 0.5)) < 1e-6)
        var last = clock.engineNow
        for k in 0 ..< 200 {
            if k % 15 == 0 { clock.note(engine: hands.wall - (k % 30 == 0 ? 0.1 : 0.9)) }
            hands.pass(1)
            #expect(clock.engineNow >= last)
            last = clock.engineNow
        }
    }

    @Test func anAnswerOfAnotherEraIsIgnored() {
        let hands = Hands(), clock = AppClock(source: hands.source), era = clock.era
        clock.start(at: Self.utc("2026-01-01T00:00:00Z"))
        clock.note(engine: 1300, sentIn: era)
        #expect(clock.engineNow == clock.seconds)
    }

    @Test func aPhoneWhoseClockIsOff() {
        let hands = Hands(), clock = AppClock(source: hands.source)
        var engine = hands.wall
        func answer() {
            engine += 0.2; hands.pass(0.2); clock.note(engine: engine.rounded(.down))
        }
        func pass(_ s: Double) {
            engine += s; hands.pass(s)
        }
        hands.wall += 5 // five seconds: left alone
        answer()
        #expect(clock.seconds == hands.wall)
        hands.wall += 415 // seven minutes: corrected
        for _ in 0 ..< 3 { pass(1); answer() }
        #expect(abs(clock.seconds - engine) < 2)
        hands.wall = engine // set right again
        pass(1); answer()
        #expect(clock.seconds == hands.wall)
    }

    @Test func readsTheHeader() {
        let hands = Hands(), clock = AppClock(source: hands.source)
        clock.note(header: "Sun, 06 Dec 2026 15:10:00 GMT")
        #expect(abs(clock.seconds - (hands.wall + 600)) < 1)
        clock.note(header: "nonsense")
        #expect(abs(clock.seconds - (hands.wall + 600)) < 1)
    }

    @Test func aSlowAnswerSaysNothing() {
        let hands = Hands(), clock = AppClock(source: hands.source)
        let sent = clock.steadyNow
        hands.pass(600) // on the way for ten minutes, as when the app was asleep
        clock.note(header: "Sun, 06 Dec 2026 15:00:00 GMT", sent: sent)
        #expect(clock.seconds == hands.wall)
        clock.note(header: "Sun, 06 Dec 2026 15:20:00 GMT", sent: clock.steadyNow - 1)
        #expect(abs(clock.seconds - (hands.wall + 600)) < 1)
    }

    /// apps/web/src/engine.ts: a simulated time goes with what depends on the time, unless the question has its own.
    @Test func theEngineIsAskedForTheSimulatedTime() {
        #expect(EngineTime.at(42, Kante_V1_DeparturesRequest()).time == 42)
        #expect(EngineTime.at(42, Kante_V1_DeparturesRequest.with { $0.time = 7 }).time == 7)
        #expect(EngineTime.at(42, Kante_V1_TripRequest()).t == 42)
        #expect(EngineTime.at(42, Kante_V1_VehiclesRequest()).t == 42)
        #expect(EngineTime.at(42, Kante_V1_DueRequest()).t == 42)
        #expect(EngineTime.at(42, Kante_V1_PlanRequest()).time == 42)
        #expect(!EngineTime.at(42, Kante_V1_PlanRequest.with { $0.page = "later" }).hasTime)
        #expect(EngineTime.at(42, Kante_V1_WalkRequest()).time == 42)
        #expect(!EngineTime.at(nil, Kante_V1_WalkRequest()).hasTime)
        #expect(EngineTime.at(42, Kante_V1_SearchRequest.with { $0.q = "Bern" }).q == "Bern")
    }
}
