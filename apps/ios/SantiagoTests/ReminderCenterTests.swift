// LOGIC_TEST
import UserNotifications
import XCTest
@testable import Santiago

/// What is booked with iOS and known after the app was ended. When each notice comes is for the rules (engine/rust/crates/rules/src/reminders.rs) and
/// `LiveTripRemindersTests`.
final class ReminderCenterTests: XCTestCase {
    private let suite = "reminder-center-tests", now = Town.noon
    private var defaults: UserDefaults!, notices: FakeNotices!, reminders: ReminderCenter!

    override func setUp() async throws {
        try RulesDoor.open()
        defaults = UserDefaults(suiteName: suite)
        defaults.removePersistentDomain(forName: suite)
        notices = FakeNotices()
        start()
    }
    override func tearDown() async throws {
        defaults.removePersistentDomain(forName: suite)
    }
    /// The app is started, with what was kept.
    private func start() {
        reminders = ReminderCenter(center: notices, defaults: defaults, now: { [now] in now })
    }
    /// A train in so many minutes, half an hour long.
    private func train(_ id: String, in minutes: Double) -> Traveller {
        let t = now + minutes * 60, a = Town.stop(1, "a", "Bern", Town.at(0, 0), at: t),
            b = Town.stop(2, "b", "Zug", Town.at(20_000, 0), at: t + 1800)
        var m = Traveller([Town.ride(id, a, b, category: "IC", mode: .rail)], to: "Zug")
        m.now = now
        return m
    }
    private func shared(_ t: JourneyTimeline) -> SharedJourney {
        SharedJourney(
            from: JourneyEnd(title: "Bern", at: Town.at(0, 0)),
            to: JourneyEnd(title: "Zug", at: Town.at(20_000, 0)),
            arriveBy: false,
            at: Int(now),
            rides: t.journey.ridesKey
        )
    }
    private func booked(_ id: String) throws -> UNNotificationRequest {
        try XCTUnwrap(notices.pending[id], id)
    }
    private func wait(_ r: UNNotificationRequest) throws -> Double {
        try XCTUnwrap(r.trigger as? UNTimeIntervalNotificationTrigger).timeInterval
    }

    func testATimeToLeaveBringsItsJourneyAlong() async throws {
        let t = train("a", in: 120).f.trip, journey = shared(t), isSet = await reminders.toggleLeave(
            t,
            journey: journey
        )
        XCTAssertTrue(isSet)
        let content = try booked(TripReminders.leaveID).content
        start()
        XCTAssertTrue(reminders.rules.isLeaveSet(t))
        var got: ReminderCenter.Answer?
        reminders.acted = { got = $0 }
        await reminders.answer(content, ReminderCenter.Action.start.rawValue)
        XCTAssertEqual(got?.action, .start)
        XCTAssertEqual(got?.trip, TripReminders.tripID(t))
        XCTAssertEqual(got?.journey, journey)
        // five minutes more, and it can be started then as well
        got = nil
        await reminders.answer(content, ReminderCenter.Action.snooze.rawValue)
        XCTAssertNil(got)
        let again = try booked(TripReminders.leaveID)
        XCTAssertEqual(try wait(again), 300)
        await reminders.answer(again.content, UNNotificationDefaultActionIdentifier)
        XCTAssertEqual(got?.journey, journey)
    }

    /// "5 more minutes" pressed before the first unlock: only the time that is left is waited. It is known after the app was ended, as is one beside another trip's.
    func testFiveMoreMinutesCountFromWhenTheyWereAskedFor() async throws {
        let a = train("a", in: 4).f.trip, b = train("b", in: 300).f.trip
        _ = await reminders.toggleLeave(a, journey: nil)
        let content = try booked(TripReminders.leaveID).content
        await reminders.answer(content, ReminderCenter.Action.snooze.rawValue, ago: 100)
        XCTAssertEqual(try wait(booked(TripReminders.leaveID)), 200)
        start()
        XCTAssertEqual(reminders.rules.leave?.at, now + 200)
        XCTAssertTrue(reminders.rules.isLeaveSet(a))
        reminders.takeBack(try XCTUnwrap(reminders.rules.leave))
        XCTAssertNil(notices.pending[TripReminders.leaveID])

        _ = await reminders.toggleLeave(b, journey: nil)
        await reminders.answer(content, ReminderCenter.Action.snooze.rawValue)
        start()
        XCTAssertEqual(Set(notices.pending.keys), [TripReminders.leaveID, TripReminders.snoozedID])
        XCTAssertTrue(reminders.rules.isLeaveSet(a) && reminders.rules.isLeaveSet(b))
    }

    func testAPinThatHasItsNameIsKeptSo() async throws {
        let t = train("a", in: 60).f.trip
        _ = await reminders.toggleLeave(t, journey: shared(t))
        reminders.namePins { var p = $0; if p.title == "Zug" { p.title = "Kramgasse 1" }; return p }
        XCTAssertEqual(reminders.rules.leave?.destination, "Kramgasse 1")
        start()
        XCTAssertEqual(reminders.rules.leave?.destination, "Kramgasse 1", "and after the app was ended")
    }

    /// An alarm to get off that nobody knows of any more is taken back, one of the trip that was followed is not. On screen both notices to get off are heard for as long as
    /// the trip goes on, and the time to leave always; the trip's page says what else changes.
    func testAlarmsToGetOff() async throws {
        let m = train("a", in: 5), stray = TripReminders.stopPrefix + "stray"
        reminders.run(reminders.rules.syncStops(m.f, wanted: true, now: now))
        let own = Set(notices.stops), id = try XCTUnwrap(own.first)
        XCTAssertEqual(own.count, 1)
        notices.add(UNNotificationRequest(identifier: stray, content: UNNotificationContent(), trigger: nil))
        start()
        XCTAssertEqual(reminders.rules.stopIDs, own)
        await reminders.removeStrays()
        XCTAssertEqual(Set(notices.stops), own)

        func shown(_ id: String, _ kind: TripNotice.Kind) -> UNNotificationPresentationOptions {
            reminders.shown(id, kind.rawValue)
        }
        XCTAssertEqual(shown(id, .stop), [.banner, .sound, .list])
        XCTAssertEqual(shown(TripReminders.changeID, .change), [], "the page says it")
        XCTAssertEqual(shown(TripReminders.leaveID, .leave), [.banner, .sound, .list])
        reminders.run(reminders.rules.stop())
        XCTAssertEqual(shown(id, .stop), [], "over")
        XCTAssertEqual(notices.stops, [])
    }
}
