// LOGIC_TEST
import XCTest
@testable import Santiago

/// What is felt on a trip under way: each event once, never two at a time (docs/design.md, "Haptics").
final class LiveTripFeelTests: XCTestCase {
    private let now = Town.noon
    private var feel = TripFeel()
    private func see(
        _ kind: Guidance.Kind,
        _ action: Guidance.Action,
        step: Int = 0,
        buzz: Bool = true,
        _ change: (inout Guidance) -> Void = { _ in }
    ) -> TripFeel.Said {
        var g = Guidance(kind: kind, action: action, key: "\(action)|\(step)", step: step)
        change(&g)
        return feel.look(g, buzz: buzz, now: now)
    }

    func testATripFromItsStartToItsEnd() {
        feel = TripFeel(.start)
        XCTAssertEqual(see(.gps, .walk) { $0.cue = "Turn left" }.haptic, .start, "the first cue is not felt beside it")
        XCTAssertNil(see(.gps, .walk) { $0.cue = "Turn left" }.haptic)
        let turn = see(.gps, .walk) { $0.cue = "Turn right" }
        XCTAssertEqual([turn.haptic], [.next])
        XCTAssertEqual(turn.spoken, ["Turn right"])
        XCTAssertNil(see(.gps, .wait).haptic)
        XCTAssertEqual(see(.gps, .ride, step: 1).haptic, .next, "on board")
        XCTAssertNil(see(.gps, .wait).haptic, "a position that flickers …")
        XCTAssertNil(see(.gps, .ride, step: 1).haptic, "… is felt once")
        XCTAssertNil(
            see(.gps, .alight, step: 1) { $0.arrivesAt = now + 1800 }.haptic,
            "the next stop, but half an hour away"
        )
        for left in [300.0, 120, 91] {
            XCTAssertNil(see(.gps, .alight, step: 1) { $0.arrivesAt = now + left }.haptic)
        }
        XCTAssertNil(see(.gps, .alight, step: 1) { $0.arrivesAt = now + 60; $0.beforeLastDeparture = true }.haptic)
        let off = see(.gps, .alight, step: 1) { $0.arrivesAt = now + 90 }
        XCTAssertEqual(off.haptic, .getOff)
        XCTAssertTrue(off.isAlight)
        XCTAssertNil(see(.gps, .alight, step: 1) { $0.arrivesAt = now + 80 }.haptic)
        XCTAssertEqual(see(.gps, .walk, step: 2).haptic, .next, "off the train")
        XCTAssertEqual(see(.gps, .arrived, step: 3).haptic, .arrived)
        XCTAssertNil(see(.gps, .arrived, step: 3).haptic)
    }

    /// Told to get off, they change what comes after that stop: the way on begins with the same ride, or ends it elsewhere.
    func testWhereTheyGetOffIsNotSaidAgainOnAnotherJourney() {
        func trip(_ off: String, before: Bool = false) -> JourneyTimeline {
            let a = Fx.ride(
                "a",
                line: Fx.s3,
                headsign: "Thun",
                from: Fx.call(1, "Biel", dep: Fx.at(0)),
                to: Fx.call(4, "Bern", arr: Fx.at(20))
            )
            let b = Fx.ride(
                "b",
                line: Fx.ic,
                headsign: "Brig",
                from: Fx.call(1, "Bern", dep: Fx.at(30)),
                to: Fx.call(off == "Thun" ? 2 : 3, off, arr: Fx.at(50))
            )
            return JourneyTimeline(Journey(Fx.journey(off, before ? [a, b] : [b])), destination: "Home")
        }
        func told(_ ride: Int) -> TripFeel.Said {
            var g = Guidance(kind: .gps, action: .alight, key: Guidance.alightKey(ride), step: ride)
            g.arrivesAt = now + 90
            return feel.look(g, buzz: true, now: now)
        }
        feel = TripFeel()
        XCTAssertTrue(told(1).isAlight)
        feel.goOn(from: trip("Thun", before: true), to: trip("Thun"))
        let again = told(0)
        XCTAssertFalse(again.isAlight, "it is the first ride by now")
        XCTAssertEqual(again.haptic, .success, "only that the way on is there")
        XCTAssertEqual(again.spoken, [])
        feel.goOn(from: trip("Thun"), to: trip("Spiez"))
        XCTAssertTrue(told(0).isAlight, "another stop")
    }

    func testWithoutTheBuzzTheirStopIsStillSaid() {
        let off = see(.gps, .alight, buzz: false) { $0.arrivesAt = now + 90 }
        XCTAssertNil(off.haptic)
        XCTAssertTrue(off.isAlight)
        XCTAssertEqual(off.spoken.count, 1)
    }

    func testTheirStopWithoutAPosition() {
        func soon(_ kind: Guidance.Kind) -> Guidance {
            var g = Guidance(
                kind: kind,
                action: .alight,
                key: "alight|1",
                step: 1
            ); g.arrivesAt = now + 80; return g
        }
        XCTAssertNil(feel.look(soon(.estimated), buzz: true, now: now).haptic, "the alarm says it")
        feel.heard(soon(.estimated), now: now)
        XCTAssertNil(feel.look(soon(.gps), buzz: true, now: now).haptic, "not twice")
        // no alarm may come: felt on screen, kept for it out of sight
        feel = TripFeel()
        XCTAssertFalse(feel.look(soon(.estimated), buzz: true, hasAlarms: false, isSeen: false, now: now).isAlight)
        XCTAssertEqual(feel.look(soon(.estimated), buzz: true, hasAlarms: false, now: now).haptic, .getOff)
    }

    func testWhatGoesWrong() {
        _ = see(.gps, .walk)
        XCTAssertEqual(see(.trouble, .offRoute) { $0.key = "off" }.haptic, .warning)
        XCTAssertNil(see(.trouble, .offRoute) { $0.key = "off" }.haptic)
        feel.rerouted()
        XCTAssertEqual(see(.gps, .walk).haptic, .next, "a new way")
        XCTAssertEqual(see(.trouble, .offRoute) { $0.key = "off" }.haptic, .warning, "left once more")
        XCTAssertEqual(see(.gps, .wait) { $0.moved = .init(kind: .platform, from: "7", to: "5") }.haptic, .warning)
        XCTAssertNil(see(.gps, .wait) { $0.moved = .init(kind: .platform, from: "7", to: "5") }.haptic)
        XCTAssertNil(see(.gps, .walk) { $0.hurry = LiveText.runOrWait(leftS: 900, walkS: 100) }.haptic, "time to spare")
        XCTAssertEqual(see(.gps, .walk) { $0.hurry = LiveText.runOrWait(leftS: 200, walkS: 160) }.haptic, .warning)
        XCTAssertNil(see(.gps, .walk) { $0.hurry = LiveText.runOrWait(leftS: 100, walkS: 160) }.haptic, "once a step")
        XCTAssertEqual(see(.trouble, .missed).haptic, .failure)
        XCTAssertEqual(see(.trouble, .cancelled).haptic, .failure)
    }

    func testPlannedAnewAndBeforeThereIsAnythingToSay() {
        feel = TripFeel(.success)
        XCTAssertEqual(feel.look(nil, buzz: true, now: now).haptic, .success)
        XCTAssertNil(feel.look(nil, buzz: true, now: now).haptic)
        feel = TripFeel(.success)
        XCTAssertEqual(see(.trouble, .cancelled).haptic, .failure, "what is wrong with it says more")
    }
}
