// LOGIC_TEST
import XCTest
@testable import Santiago

/// What is felt on a trip under way: each event once, never two at a time (docs/design.md, "Haptics").
final class LiveTripFeelTests: XCTestCase {
    private let now = Town.noon
    private var feel = TripFeel()
    private func see(_ kind: Guidance.Kind, _ action: Guidance.Action, step: Int = 0, buzz: Bool = true, _ change: (inout Guidance) -> Void = { _ in }) -> TripFeel.Said {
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
        XCTAssertNil(see(.gps, .alight, step: 1) { $0.arrivesAt = now + 1800 }.haptic, "the next stop, but half an hour away")
        let off = see(.gps, .alight, step: 1) { $0.arrivesAt = now + 200 }
        XCTAssertEqual(off.haptic, .getOff)
        XCTAssertTrue(off.isAlight)
        XCTAssertNil(see(.gps, .alight, step: 1) { $0.arrivesAt = now + 100 }.haptic)
        XCTAssertEqual(see(.gps, .walk, step: 2).haptic, .next, "off the train")
        XCTAssertEqual(see(.gps, .arrived, step: 3).haptic, .arrived)
        XCTAssertNil(see(.gps, .arrived, step: 3).haptic)
    }

    func testWithoutTheBuzzTheirStopIsStillSaid() {
        let off = see(.gps, .alight, buzz: false) { $0.arrivesAt = now + 200 }
        XCTAssertNil(off.haptic)
        XCTAssertTrue(off.isAlight)
        XCTAssertEqual(off.spoken.count, 1)
    }

    func testTheirStopWithoutAPosition() {
        func soon(_ kind: Guidance.Kind) -> Guidance { var g = Guidance(kind: kind, action: .alight, key: "alight|1", step: 1); g.arrivesAt = now + 100; return g }
        XCTAssertNil(feel.look(soon(.estimated), buzz: true, now: now).haptic, "the alarm says it")
        feel.heard(soon(.estimated))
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
